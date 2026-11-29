import UIKit
import Combine

// One model survives navigation, resizing and scene transitions.
@MainActor
final class CameraUIModel: ObservableObject {
    let camera: CameraEngine
    let uploader: Uploader
    @Published var settings = CameraSettings.load()
    @Published var token = Credential.load()
    @Published var checking = false
    @Published var error = ""
    private var observations = Set<AnyCancellable>()

    var locked: Bool { camera.isRunning || camera.isFinishing || checking }

    init(camera: CameraEngine, uploader: Uploader) {
        self.camera = camera
        self.uploader = uploader
        error = Spool.shared.recoveryError
        camera.objectWillChange.merge(with: uploader.objectWillChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &observations)
        uploader.onStorageFull = { [weak camera] in
            camera?.stop(reason: "Linux 磁盘空间不足，已停止新录像；手机待传片段已保留")
        }
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak camera] _ in
                camera?.stop(reason: "应用已进入后台，录像已停止。回到前台后请手动重新开始")
            }.store(in: &observations)
        uploader.start(token: token)
    }

    func connect(startRecording: Bool) async -> Bool {
        guard !locked else { return false }
        checking = true
        error = ""
        defer { checking = false }
        do {
            _ = try receiverURL(settings.serverURL)
            let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard cleanToken.count >= 24 else {
                throw CameraFailure.message("请填写 Linux 启动时生成的完整令牌")
            }
            try Credential.save(cleanToken)
            settings.save()
            uploader.start(token: cleanToken)
            try await uploader.check(endpoint: settings.serverURL, token: cleanToken)
            if startRecording { camera.start(settings) }
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}

@MainActor
enum CameraInterface {
    static func makeRoot(model: CameraUIModel) -> UIViewController {
        // Compact navigation uses real system tabs. Each presentation shares
        // the same model; resizing must never restart capture or lose edits.
        func compactTabs() -> UITabBarController {
            let tabs = UITabBarController()
            let recording = UINavigationController(rootViewController: RecordingViewController(model: model))
            recording.tabBarItem = UITabBarItem(title: "录像", image: UIImage(systemName: "video"), tag: 0)
            let settings = UINavigationController(rootViewController: CameraSettingsViewController(model: model))
            settings.tabBarItem = UITabBarItem(title: "设置", image: UIImage(systemName: "gear"), tag: 1)
            tabs.viewControllers = [recording, settings]
            return tabs
        }
        if #available(iOS 14.0, *) {
            let split = UISplitViewController(style: .doubleColumn)
            split.preferredDisplayMode = .oneBesideSecondary
            split.setViewController(UINavigationController(rootViewController:
                CameraSettingsViewController(model: model)), for: .primary)
            split.setViewController(UINavigationController(rootViewController:
                RecordingViewController(model: model)), for: .secondary)
            split.setViewController(compactTabs(), for: .compact)
            return split
        }
        return compactTabs()
    }
}

@MainActor
class CameraFormController: UITableViewController {
    struct Section {
        let title: String
        let cells: [UITableViewCell]
        let footer: String?
    }
    let model: CameraUIModel
    var sections: [Section] = []
    private var observation: AnyCancellable?

    init(model: CameraUIModel) {
        self.model = model
        super.init(style: .insetGrouped)
    }
    required init?(coder: NSCoder) { fatalError("Use init(model:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 64
        tableView.keyboardDismissMode = .interactive
        observation = model.objectWillChange.receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.render() }
    }
    func render() {}
    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].cells.count
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        sections[indexPath.section].cells[indexPath.row]
    }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        sections[section].title
    }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        sections[section].footer
    }

    func updateHeights() {
        guard isViewLoaded, view.window != nil else { return }
        UIView.performWithoutAnimation { tableView.reloadData(); tableView.layoutIfNeeded() }
    }

    static func label(_ text: String = "", style: UIFont.TextStyle = .body) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textColor = style == .caption1 ? .secondaryLabel : .label
        return label
    }

    static func cell(_ views: [UIView]) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        let arranged = views.map { view -> UIView in
            guard view is UISwitch || view is UIStepper else { return view }
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
            return UIStackView(arrangedSubviews: [view, UIView()])
        }
        let stack = UIStackView(arrangedSubviews: arranged)
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(stack)
        let margins = cell.contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            stack.topAnchor.constraint(equalTo: margins.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: margins.bottomAnchor, constant: -4)
        ])
        return cell
    }

    static func button(_ title: String, id: String, target: Any, action: Selector) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .preferredFont(forTextStyle: .body)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.titleLabel?.numberOfLines = 0
        button.accessibilityIdentifier = id
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.addTarget(target, action: action, for: .touchUpInside)
        return button
    }
}

@MainActor
final class RecordingViewController: CameraFormController {
    private let preview = PreviewUIView()
    private let phase = CameraFormController.label()
    private let format = CameraFormController.label(style: .caption1)
    private let countdown = CameraFormController.label()
    private let finishing = CameraFormController.label("正在结束最后一个分片…", style: .caption1)
    private let errorLabel = CameraFormController.label(style: .caption1)
    private let cameraError = CameraFormController.label(style: .caption1)
    private let transfer = CameraFormController.label(style: .caption1)
    private let cache = CameraFormController.label()
    private let pending = CameraFormController.label()
    private let disk = CameraFormController.label(style: .caption1)
    private let dropped = CameraFormController.label(style: .caption1)
    private let previewCaption = CameraFormController.label("开始后显示真实摄像头画面", style: .caption1)
    private var startButton: UIButton!
    private var timer: Timer?
    private var previousVisibility: [Bool] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = "局域网摄像头"
        tableView.accessibilityIdentifier = "recording-page"
        preview.backgroundColor = .black
        preview.videoLayer.videoGravity = .resizeAspect
        let aspect = preview.heightAnchor.constraint(equalTo: preview.widthAnchor, multiplier: 0.75)
        aspect.priority = .defaultHigh
        NSLayoutConstraint.activate([aspect, preview.heightAnchor.constraint(lessThanOrEqualToConstant: 360)])
        let caption = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        previewCaption.textAlignment = .center
        previewCaption.translatesAutoresizingMaskIntoConstraints = false
        caption.contentView.addSubview(previewCaption)
        NSLayoutConstraint.activate([
            previewCaption.leadingAnchor.constraint(equalTo: caption.contentView.layoutMarginsGuide.leadingAnchor),
            previewCaption.trailingAnchor.constraint(equalTo: caption.contentView.layoutMarginsGuide.trailingAnchor),
            previewCaption.topAnchor.constraint(equalTo: caption.contentView.topAnchor, constant: 8),
            previewCaption.bottomAnchor.constraint(equalTo: caption.contentView.bottomAnchor, constant: -8)
        ])
        startButton = Self.button("开始录像并上传", id: "start-recording", target: self, action: #selector(toggleRecording))
        if #available(iOS 15.0, *) { startButton.configuration = .filled() }
        errorLabel.textColor = .systemRed
        errorLabel.accessibilityIdentifier = "error-message"
        errorLabel.isAccessibilityElement = true
        cameraError.textColor = .systemRed
        sections = [
            Section(title: "画面", cells: [
                Self.cell([phase, format, countdown, finishing, errorLabel, cameraError, startButton]),
                Self.cell([preview, caption])
            ], footer: "保持 App 在前台。锁屏、切换应用或系统中断会停录，需要手动重新开始。画面保持竖向录制；界面可旋转和调整大小。"),
            Section(title: "传输状态", cells: [Self.cell([transfer, cache, pending, disk, dropped])],
                    footer: "约每 2 秒上传一个 H.264 视频片段。断网时暂存，接收端确认后才删除手机副本。停止后请保持前台，等待待完成文件归零。")
        ]
        render()
    }
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        preview.videoLayer.session = model.camera.session
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.updateCountdown() } }
        render()
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        timer?.invalidate()
        timer = nil
        preview.videoLayer.session = nil
    }
    deinit { timer?.invalidate() }

    private func updateCountdown() {
        guard let deadline = model.camera.deadline else { return }
        let seconds = max(0, Int(ceil(deadline.timeIntervalSinceNow)))
        countdown.text = String(format: "距下一阶段  %02d:%02d", seconds / 60, seconds % 60)
    }
    override func render() {
        guard isViewLoaded, startButton != nil else { return }
        let camera = model.camera, uploader = model.uploader
        phase.text = camera.phase
        phase.textColor = camera.isRunning ? .systemRed : .label
        format.text = camera.format
        countdown.isHidden = camera.deadline == nil
        updateCountdown()
        finishing.isHidden = !camera.isFinishing || camera.isRunning
        errorLabel.text = model.error
        errorLabel.isHidden = model.error.isEmpty
        cameraError.text = camera.lastError
        cameraError.isHidden = camera.lastError.isEmpty
        previewCaption.text = camera.isRunning ? camera.phase : "开始后显示真实摄像头画面"
        startButton.setTitle(camera.isRunning ? "停止录像" : (model.checking ? "正在连接…" : "开始录像并上传"), for: .normal)
        startButton.accessibilityIdentifier = camera.isRunning ? "stop-recording" : "start-recording"
        startButton.tintColor = camera.isRunning ? .systemRed : .systemBlue
        startButton.isEnabled = camera.isRunning || !model.locked
        transfer.text = uploader.message
        cache.text = String(format: "手机待传缓存：%.1f / 250 MiB", uploader.queuedMB)
        pending.text = "待完成文件：\(uploader.pendingSessions)"
        disk.text = uploader.freeGB.map { String(format: "连接测试时磁盘可用：%.1f GB", $0) }
        disk.isHidden = uploader.freeGB == nil
        dropped.text = "本次未编码帧数：\(camera.droppedFrames)"
        let visibility = [countdown, finishing, errorLabel, cameraError, disk].map(\.isHidden)
        if visibility != previousVisibility {
            previousVisibility = visibility
            updateHeights()
        }
    }
    @objc private func toggleRecording() {
        if model.camera.isRunning { model.camera.stop() }
        else { Task { await model.connect(startRecording: true) } }
    }
}

@MainActor
final class CameraSettingsViewController: CameraFormController, UITextFieldDelegate {
    private let endpoint = UITextField()
    private let token = UITextField()
    private let focus = UISwitch()
    private let exposure = UISlider()
    private let lens = UISlider()
    private let bitrate = UIStepper()
    private let record = UIStepper()
    private let rest = UIStepper()
    private let exposureLabel = CameraFormController.label()
    private let lensLabel = CameraFormController.label()
    private let bitrateLabel = CameraFormController.label()
    private let recordLabel = CameraFormController.label()
    private let restLabel = CameraFormController.label()
    private var resolutionButton: UIButton!
    private var fpsButton: UIButton!
    private var fileButton: UIButton!
    private var checkButton: UIButton!
    private var controls: [UIControl] = []
    private var imageCells: [UITableViewCell] = []
    private var lensCell: UITableViewCell!
    private var lastFocus: Bool?

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = "设置"
        tableView.accessibilityIdentifier = "settings-page"
        configureField(endpoint, placeholder: "http://192.168.1.10:8080", id: "server-url")
        endpoint.keyboardType = .URL
        configureField(token, placeholder: "Linux 的 CAMERA_TOKEN", id: "receiver-token")
        token.isSecureTextEntry = true
        checkButton = Self.button("保存设置并测试连接", id: "test-connection", target: self, action: #selector(checkConnection))
        resolutionButton = Self.button("", id: "resolution", target: self, action: #selector(chooseResolution))
        fpsButton = Self.button("", id: "frame-rate", target: self, action: #selector(chooseFPS))
        fileButton = Self.button("", id: "file-length", target: self, action: #selector(chooseFileLength))
        focus.accessibilityIdentifier = "focus-auto"
        focus.accessibilityLabel = "连续自动对焦"
        focus.addTarget(self, action: #selector(changeFocus), for: .valueChanged)
        configureSlider(exposure, minimum: -2, maximum: 2, id: "exposure", action: #selector(changeExposure))
        configureSlider(lens, minimum: 0, maximum: 1, id: "lens-position", action: #selector(changeLens))
        configureStepper(bitrate, minimum: 1, maximum: 8, id: "bitrate", action: #selector(changeBitrate))
        configureStepper(record, minimum: 1, maximum: 120, id: "record-length", action: #selector(changeRecord))
        configureStepper(rest, minimum: 0, maximum: 120, id: "rest-length", action: #selector(changeRest))
        imageCells = [
            Self.cell([resolutionButton]), Self.cell([fpsButton]),
            Self.cell([bitrateLabel, bitrate]), Self.cell([exposureLabel, exposure]),
            Self.cell([Self.label("连续自动对焦"), focus])
        ]
        lensCell = Self.cell([lensLabel, lens, Self.label("0 为近焦端，1 为远焦端；不代表米数。", style: .caption1)])
        sections = [
            Section(title: "Linux 接收端",
                    cells: [Self.cell([Self.label("服务器地址", style: .caption1), endpoint]),
                            Self.cell([Self.label("连接令牌", style: .caption1), token]), Self.cell([checkButton])],
                    footer: "HTTP 仅限局域网，传输未加密；也支持可信证书的 HTTPS。令牌保存在本机钥匙串。待传队列清空前不能切换主机。"),
            Section(title: "画面参数", cells: [], footer: nil),
            Section(title: "录像计划", cells: [Self.cell([recordLabel, record]), Self.cell([restLabel, rest]), Self.cell([fileButton])],
                    footer: "休息设为 0 即持续录像。休息时摄像头关闭、上传继续。停录时保留不足指定时长的最后一段。参数在下一次开始时生效。"),
            Section(title: "建议设置",
                    cells: [Self.cell([Self.label("旧款 iPhone 建议从 720p / 15 fps / 2 Mbps 开始，约 21.6 GB/天。当前只录视频，无音频。", style: .caption1),
                                      Self.label("Linux 默认上限 1600 GB，并保留 50 GB 空间；实际以接收端配置及连接测试为准。", style: .caption1)])],
                    footer: nil)
        ]
        controls = [endpoint, token, checkButton, resolutionButton, fpsButton, fileButton, focus, exposure, lens, bitrate, record, rest]
        render()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        render()
    }

    private func configureField(_ field: UITextField, placeholder: String, id: String) {
        field.placeholder = placeholder
        field.accessibilityIdentifier = id
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.returnKeyType = .done
        field.delegate = self
        field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        field.addTarget(self, action: #selector(editFields), for: .editingChanged)
    }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool { textField.resignFirstResponder(); return true }

    private func configureSlider(_ slider: UISlider, minimum: Float, maximum: Float, id: String, action: Selector) {
        slider.minimumValue = minimum
        slider.maximumValue = maximum
        slider.accessibilityIdentifier = id
        slider.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        slider.addTarget(self, action: action, for: .valueChanged)
    }
    private func configureStepper(_ stepper: UIStepper, minimum: Double, maximum: Double, id: String, action: Selector) {
        stepper.minimumValue = minimum
        stepper.maximumValue = maximum
        stepper.accessibilityIdentifier = id
        stepper.addTarget(self, action: action, for: .valueChanged)
    }

    override func render() {
        guard isViewLoaded, checkButton != nil else { return }
        let settings = model.settings
        if !endpoint.isFirstResponder { endpoint.text = settings.serverURL }
        if !token.isFirstResponder { token.text = model.token }
        focus.isOn = settings.automaticFocus
        exposure.value = settings.exposure
        lens.value = settings.lensPosition
        bitrate.value = Double(settings.bitrateMbps)
        record.value = Double(settings.recordMinutes)
        rest.value = Double(settings.restMinutes)
        resolutionButton.setTitle("分辨率：\(settings.resolution)p", for: .normal)
        fpsButton.setTitle("目标帧率：\(settings.fps) fps", for: .normal)
        fileButton.setTitle("单个保存文件：约 \(settings.fileMinutes) 分钟", for: .normal)
        bitrateLabel.text = "目标码率：\(settings.bitrateMbps) Mbps"
        exposureLabel.text = String(format: "曝光补偿：%+.2f EV", settings.exposure)
        lensLabel.text = String(format: "镜头位置：%.2f", settings.lensPosition)
        recordLabel.text = "每轮录像：\(settings.recordMinutes) 分钟"
        restLabel.text = "随后休息：\(settings.restMinutes) 分钟"
        controls.forEach { $0.isEnabled = !model.locked }
        endpoint.isEnabled = !model.locked && model.uploader.pendingSessions == 0
        checkButton.setTitle(model.checking ? "正在连接…" : "保存设置并测试连接", for: .normal)
        if lastFocus != settings.automaticFocus {
            lastFocus = settings.automaticFocus
            sections[1] = Section(title: "画面参数",
                                  cells: imageCells + (settings.automaticFocus ? [] : [lensCell]),
                                  footer: "曝光补偿改变实际录像明暗。设备不支持某项参数时会报错。")
            tableView.reloadData()
        }
    }

    @objc private func editFields() {
        model.settings.serverURL = endpoint.text ?? ""
        model.token = token.text ?? ""
    }
    @objc private func changeFocus() { model.settings.automaticFocus = focus.isOn }
    @objc private func changeExposure() { model.settings.exposure = (exposure.value * 4).rounded() / 4 }
    @objc private func changeLens() { model.settings.lensPosition = (lens.value * 100).rounded() / 100 }
    @objc private func changeBitrate() { model.settings.bitrateMbps = Int(bitrate.value) }
    @objc private func changeRecord() { model.settings.recordMinutes = Int(record.value) }
    @objc private func changeRest() { model.settings.restMinutes = Int(rest.value) }

    @objc private func checkConnection() {
        view.endEditing(true)
        Task {
            let ok = await model.connect(startRecording: false)
            guard view.window != nil, presentedViewController == nil else { return }
            let alert = UIAlertController(title: ok ? "连接成功" : "连接未完成",
                                          message: ok ? model.uploader.message : model.error, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
        }
    }

    private func choose(_ title: String, values: [Int], current: Int, sender: UIButton, apply: @escaping (Int) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        values.forEach { value in
            alert.addAction(UIAlertAction(title: "\(value)" + (value == current ? " ✓" : ""), style: .default) { _ in
                guard !self.model.locked else { return }
                apply(value)
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.popoverPresentationController?.sourceView = sender
        alert.popoverPresentationController?.sourceRect = sender.bounds
        present(alert, animated: true)
    }
    @objc private func chooseResolution(_ sender: UIButton) {
        choose("分辨率（p）", values: [720, 1080], current: model.settings.resolution, sender: sender) {
            self.model.settings.resolution = $0
        }
    }
    @objc private func chooseFPS(_ sender: UIButton) {
        choose("目标帧率（fps）", values: [10, 15, 24, 30], current: model.settings.fps, sender: sender) {
            self.model.settings.fps = $0
        }
    }
    @objc private func chooseFileLength(_ sender: UIButton) {
        choose("文件时长（分钟）", values: [1, 5, 10, 30, 60], current: model.settings.fileMinutes, sender: sender) {
            self.model.settings.fileMinutes = $0
        }
    }
}
