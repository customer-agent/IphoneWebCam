import UIKit
import Combine

// One model survives navigation, resizing and scene transitions.
@MainActor
final class CameraUIModel: ObservableObject {
    let camera: CameraEngine
    let uploader: Uploader
    @Published var settings = CameraSettings.load()
    @Published var token = Credential.load()
    @Published var webDAVPassword = ""
    @Published var smbPassword = ""
    @Published var sftpPassword = ""
    @Published var pendingSFTPHostKey: SFTPHostKeyChallenge?
    @Published var checking = false
    @Published var error = ""
    private var observations = Set<AnyCancellable>()

    var locked: Bool { camera.isRunning || camera.isFinishing || checking }

    init(camera: CameraEngine, uploader: Uploader) {
        self.camera = camera
        self.uploader = uploader
        if settings.sftp == nil { settings.sftp = SFTPDestination() }
        if let target = settings.sftp { sftpPassword = Credential.load(account: target.credentialAccount) }
        if settings.smb == nil { settings.smb = SMBDestination() }
        if let target = settings.smb { smbPassword = Credential.load(account: target.credentialAccount) }
        if settings.webDAV == nil { settings.webDAV = WebDAVDestination() }
        if let target = settings.webDAV { webDAVPassword = Credential.load(account: target.credentialAccount) }
        error = Spool.shared.recoveryError
        camera.objectWillChange.merge(with: uploader.objectWillChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &observations)
        uploader.onStorageFull = { [weak camera] in
            camera?.stop(reason: "目标存储空间不足，已停止新录像；手机待传片段已保留")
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
        pendingSFTPHostKey = nil
        defer { checking = false }
        do {
            try settings.validateDestination(pending: Spool.shared.sessions())
            if settings.usesAlipan, let target = settings.alipan {
                settings.save()
                try await uploader.checkAlipan(target)
            } else if settings.usesSFTP, let target = settings.sftp {
                guard !sftpPassword.isEmpty else { throw CameraFailure.message("请填写 SFTP 密码") }
                try Credential.save(sftpPassword, account: target.credentialAccount)
                settings.save()
                try await uploader.checkSFTP(target, password: sftpPassword)
            } else if settings.usesSMB, let target = settings.smb {
                guard !smbPassword.isEmpty else { throw CameraFailure.message("请填写 SMB 密码") }
                try Credential.save(smbPassword, account: target.credentialAccount)
                settings.save()
                try await uploader.checkSMB(target, password: smbPassword)
            } else if settings.usesWebDAV, let target = settings.webDAV {
                guard !webDAVPassword.isEmpty else { throw CameraFailure.message("请填写 WebDAV 密码或应用专用密码") }
                try Credential.save(webDAVPassword, account: target.credentialAccount)
                settings.save()
                try await uploader.checkWebDAV(target, password: webDAVPassword)
            } else {
                let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
                guard cleanToken.count >= 24 else {
                    throw CameraFailure.message("请填写 Linux 启动时生成的完整令牌")
                }
                try Credential.save(cleanToken)
                settings.save()
                uploader.start(token: cleanToken)
                try await uploader.check(endpoint: settings.serverURL, token: cleanToken)
            }
            if startRecording { camera.start(settings) }
            return true
        } catch let challenge as SFTPHostKeyChallenge {
            if !startRecording { pendingSFTPHostKey = challenge }
            error = challenge.localizedDescription
            return false
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func trustSFTPHost(_ challenge: SFTPHostKeyChallenge) async -> Bool {
        guard !locked, settings.usesSFTP, settings.sftp == challenge.target,
              Spool.shared.sessions().isEmpty else {
            error = "连接设置或待传队列已改变，请重新测试连接"; return false
        }
        settings.sftp?.hostKeySHA256 = challenge.fingerprint
        settings.save()
        return await connect(startRecording: false)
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
                    footer: "WebDAV：约每 1 分钟合成并上传一个完整 MP4。Linux 接收端：约每 2 秒上传片段。断网时暂存，确认保存后才删除手机副本。停止后请保持前台，等待待完成文件归零。")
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
        cache.text = String(format: "手机待传缓存：%.1f MiB（达 250 MiB 停录）", uploader.queuedMB)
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
    private let username = UITextField()
    private let password = UITextField()
    private let domain = UITextField()
    private let encryption = UISwitch()
    private var destinationButton: UIButton!
    private var connectionCells: [UITableViewCell] = []
    private var webDAVCells: [UITableViewCell] = []
    private var smbCells: [UITableViewCell] = []
    private var sftpCells: [UITableViewCell] = []
    private var alipanCells: [UITableViewCell] = []
    private let alipanAccount = CameraFormController.label(style: .caption1)
    private var alipanLoginButton: UIButton!
    private var alipanFolderButton: UIButton!
    private var alipanLogoutButton: UIButton!
    private let fingerprint = CameraFormController.label(style: .caption1)
    private var forgetHostButton: UIButton!
    private var lastDestination: UploadDestination?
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
        configureField(username, placeholder: "NAS 用户名", id: "webdav-username")
        configureField(password, placeholder: "密码或应用专用密码", id: "webdav-password")
        password.isSecureTextEntry = true
        configureField(domain, placeholder: "可留空；例如 WORKGROUP", id: "smb-domain")
        encryption.accessibilityIdentifier = "smb-encryption"
        encryption.accessibilityLabel = "SMB 3 加密"
        encryption.addTarget(self, action: #selector(changeEncryption), for: .valueChanged)
        destinationButton = Self.button("", id: "upload-destination", target: self, action: #selector(chooseDestination))
        checkButton = Self.button("保存设置并测试连接", id: "test-connection", target: self, action: #selector(checkConnection))
        forgetHostButton = Self.button("重新核对服务器指纹", id: "sftp-forget-host", target: self, action: #selector(forgetHost))
        alipanAccount.accessibilityIdentifier = "alipan-account"
        alipanLoginButton = Self.button("登录阿里云盘", id: "alipan-login", target: self, action: #selector(loginAlipan))
        alipanFolderButton = Self.button("选择上传目录", id: "alipan-folder", target: self, action: #selector(chooseAlipanFolder))
        alipanLogoutButton = Self.button("退出阿里云盘", id: "alipan-logout", target: self, action: #selector(logoutAlipan))
        fingerprint.accessibilityIdentifier = "sftp-host-fingerprint"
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
        let destinationCell = Self.cell([destinationButton])
        let endpointCell = Self.cell([Self.label("服务器／目录地址", style: .caption1), endpoint])
        let checkCell = Self.cell([checkButton])
        alipanCells = [destinationCell, Self.cell([alipanAccount, alipanLoginButton]),
                       Self.cell([alipanFolderButton, alipanLogoutButton]), checkCell]
        connectionCells = [destinationCell, endpointCell, Self.cell([Self.label("连接令牌", style: .caption1), token]), checkCell]
        let credentials = [Self.cell([Self.label("用户名", style: .caption1), username]),
                           Self.cell([Self.label("密码", style: .caption1), password])]
        webDAVCells = [destinationCell, endpointCell] + credentials + [checkCell]
        sftpCells = [destinationCell, endpointCell] + credentials + [
            Self.cell([fingerprint, forgetHostButton]), checkCell]
        smbCells = [destinationCell, endpointCell] + credentials + [
            Self.cell([Self.label("域", style: .caption1), domain]),
            Self.cell([Self.label("SMB 3 加密"), encryption]), checkCell]
        sections = [
            Section(title: "上传位置", cells: [], footer: nil),
            Section(title: "画面参数", cells: [], footer: nil),
            Section(title: "录像计划", cells: [Self.cell([recordLabel, record]), Self.cell([restLabel, rest]), Self.cell([fileButton])],
                    footer: "休息设为 0 即持续录像。休息时摄像头关闭、上传继续。停录时保留不足指定时长的最后一段。参数在下一次开始时生效。"),
            Section(title: "建议设置",
                    cells: [Self.cell([Self.label("旧款 iPhone 建议从 720p / 15 fps / 2 Mbps 开始，约 21.6 GB/天。当前只录视频，无音频。", style: .caption1),
                                      Self.label("WebDAV / SMB / SFTP / 阿里云盘约 1 分钟保存一个 MP4；不会自动删除 NAS 上的旧录像。手机合成期间需要额外空间，请保持 App 在前台等待上传。Linux 的空间上限以接收端配置为准。", style: .caption1)])],
                    footer: nil),
            Section(title: "关于", cells: [
                Self.cell([Self.button("隐私说明", id: "privacy-notice", target: self, action: #selector(showPrivacy))]),
                Self.cell([Self.button("开源许可", id: "open-source-licenses", target: self, action: #selector(showLicenses))])
            ], footer: nil)
        ]
        controls = [alipanLoginButton, alipanFolderButton, alipanLogoutButton, destinationButton, endpoint, token, username, password, domain, encryption, forgetHostButton, checkButton, resolutionButton, fpsButton, fileButton, focus, exposure, lens, bitrate, record, rest]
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

    @objc private func showPrivacy() {
        showDocument(title: "隐私说明", resource: "PrivacySummary")
    }

    @objc private func showLicenses() {
        showDocument(title: "开源许可", resource: "ThirdPartyNotices")
    }

    private func showDocument(title: String, resource: String) {
        view.endEditing(true)
        let document = CameraDocumentViewController(title: title, resource: resource)
        present(UINavigationController(rootViewController: document), animated: true)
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
        if !endpoint.isFirstResponder { endpoint.text = settings.destinationURL }
        if !token.isFirstResponder { token.text = model.token }
        if !username.isFirstResponder { username.text = settings.usesSFTP ? settings.sftp?.username : (settings.usesSMB ? settings.smb?.username : settings.webDAV?.username) }
        if !password.isFirstResponder { password.text = settings.usesSFTP ? model.sftpPassword : (settings.usesSMB ? model.smbPassword : model.webDAVPassword) }
        if !domain.isFirstResponder { domain.text = settings.smb?.domain }
        encryption.isOn = settings.smb?.encrypted ?? false
        username.accessibilityIdentifier = settings.usesSFTP ? "sftp-username" : (settings.usesSMB ? "smb-username" : "webdav-username")
        password.accessibilityIdentifier = settings.usesSFTP ? "sftp-password" : (settings.usesSMB ? "smb-password" : "webdav-password")
        fingerprint.text = settings.sftp?.hostKeySHA256.map { "已信任服务器指纹：\n" + $0 } ?? "尚未信任服务器；测试连接时请核对指纹"
        endpoint.placeholder = settings.usesSFTP ? "sftp://192.168.1.10:22/video/" : settings.usesSMB ? "smb://192.168.1.10/video/" : (settings.usesWebDAV ? "https://nas.local:5006/video/" : "http://192.168.1.10:8080")
        destinationButton.setTitle("上传到：" + settings.destinationName, for: .normal)
        focus.isOn = settings.automaticFocus
        exposure.value = settings.exposure
        lens.value = settings.lensPosition
        bitrate.value = Double(settings.bitrateMbps)
        record.value = Double(settings.recordMinutes)
        rest.value = Double(settings.restMinutes)
        resolutionButton.setTitle("分辨率：\(settings.resolution)p", for: .normal)
        fpsButton.setTitle("目标帧率：\(settings.fps) fps", for: .normal)
        fileButton.setTitle("单个保存文件：约 \(settings.effectiveFileMinutes) 分钟" + (settings.usesCompleteFiles ? "（完整 MP4）" : ""), for: .normal)
        bitrateLabel.text = "目标码率：\(settings.bitrateMbps) Mbps"
        exposureLabel.text = String(format: "曝光补偿：%+.2f EV", settings.exposure)
        lensLabel.text = String(format: "镜头位置：%.2f", settings.lensPosition)
        recordLabel.text = "每轮录像：\(settings.recordMinutes) 分钟"
        restLabel.text = "随后休息：\(settings.restMinutes) 分钟"
        controls.forEach { $0.isEnabled = !model.locked }
        endpoint.isEnabled = !model.locked && model.uploader.pendingSessions == 0
        destinationButton.isEnabled = endpoint.isEnabled
        username.isEnabled = endpoint.isEnabled
        domain.isEnabled = endpoint.isEnabled
        encryption.isEnabled = endpoint.isEnabled
        forgetHostButton.isEnabled = endpoint.isEnabled && settings.sftp?.hostKeySHA256 != nil
        let alipanReady = AlipanConfiguration.bundled.isConfigured
        let cloudToken = model.settings.alipan.flatMap { try? AlipanToken.load(account: $0.credentialAccount) }
        let authorized = (try? cloudToken?.validAccessToken()) != nil
        alipanAccount.text = !alipanReady ? "此版本暂未开放阿里云盘登录" : model.settings.alipan.map {
            $0.accountName + (authorized ? " · 已登录" : " · 请重新登录")
        } ?? "登录后，录像将自动上传到你选择的目录"
        alipanLoginButton.setTitle(model.settings.alipan == nil ? "登录阿里云盘" : "重新登录阿里云盘", for: .normal)
        alipanLoginButton.isEnabled = !model.locked && alipanReady
        alipanFolderButton.setTitle("上传目录：" + (model.settings.alipan?.folderName ?? "请先登录"), for: .normal)
        alipanFolderButton.isEnabled = endpoint.isEnabled && authorized
        alipanLogoutButton.isEnabled = endpoint.isEnabled && model.settings.alipan != nil
        fileButton.isEnabled = !model.locked && !settings.usesCompleteFiles
        checkButton.setTitle(model.checking ? "正在连接…" : "保存设置并测试连接", for: .normal)
        if lastDestination != (settings.uploadDestination ?? .receiver) {
            lastDestination = settings.uploadDestination ?? .receiver
            sections[0] = Section(title: "上传位置", cells: settings.usesAlipan ? alipanCells : settings.usesSFTP ? sftpCells : (settings.usesSMB ? smbCells : (settings.usesWebDAV ? webDAVCells : connectionCells)),
                footer: settings.usesAlipan
                    ? "在官方页面登录并授权；录像完成后自动上传。请保持 App 在前台。授权约 30 天有效，到期需重新登录；待传录像会保留。切换目录或账号前请等待队列清空。"
                    : settings.usesSFTP
                    ? "填写 SFTP 登录后可见的绝对目录路径，目录需要预先创建。支持密码登录，首次连接需与服务器管理员核对主机指纹；指纹改变时会停止连接。密码保存在本机钥匙串。"
                    : settings.usesSMB
                    ? "填写共享名称和已创建的目录，例如 smb://192.168.1.10/video/录像/。支持 SMB 2/3，要求服务器支持签名。不启用加密时仅限局域网 IP 或 .local 地址；开启加密需要 SMB 3。密码保存在本机钥匙串。"
                    : settings.usesWebDAV
                    ? "填写已创建的 WebDAV 目录。支持用户名／密码登录，密码保存在本机钥匙串。推荐可信 HTTPS；局域网 HTTP 未加密。测试会检查读写和重命名权限。待传队列清空后才能切换位置或账号。"
                    : "HTTP 仅限局域网，传输未加密；也支持可信证书的 HTTPS。令牌保存在本机钥匙串。待传队列清空前不能切换位置。")
            tableView.reloadData()
        }
        if lastFocus != settings.automaticFocus {
            lastFocus = settings.automaticFocus
            sections[1] = Section(title: "画面参数",
                                  cells: imageCells + (settings.automaticFocus ? [] : [lensCell]),
                                  footer: "曝光补偿改变实际录像明暗。设备不支持某项参数时会报错。")
            tableView.reloadData()
        }
    }

    @objc private func editFields() {
        if model.settings.usesSFTP {
            let changedURL = model.settings.sftp?.url != (endpoint.text ?? "")
            model.settings.sftp?.url = endpoint.text ?? ""
            model.settings.sftp?.username = username.text ?? ""
            if changedURL { model.settings.sftp?.hostKeySHA256 = nil }
            model.sftpPassword = password.text ?? ""
        } else if model.settings.usesSMB {
            model.settings.smb?.url = endpoint.text ?? ""
            model.settings.smb?.username = username.text ?? ""
            model.settings.smb?.domain = domain.text ?? ""
            model.smbPassword = password.text ?? ""
        } else if model.settings.usesWebDAV {
            model.settings.webDAV?.url = endpoint.text ?? ""
            model.settings.webDAV?.username = username.text ?? ""
            model.webDAVPassword = password.text ?? ""
        } else { model.settings.serverURL = endpoint.text ?? "" }
        model.token = token.text ?? ""
    }

    @objc private func chooseDestination(_ sender: UIButton) {
        view.endEditing(true)
        let alert = UIAlertController(title: "上传位置", message: nil, preferredStyle: .actionSheet)
        for (title, kind) in [("阿里云盘", UploadDestination.alipan), ("WebDAV / NAS", .webDAV), ("SMB / 电脑共享", .smb), ("SFTP / SSH", .sftp), ("Linux 接收端", .receiver)] {
            alert.addAction(UIAlertAction(title: title, style: .default) { _ in
                guard !self.model.locked, self.model.uploader.pendingSessions == 0 else { return }
                self.model.settings.uploadDestination = kind
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.popoverPresentationController?.sourceView = sender
        alert.popoverPresentationController?.sourceRect = sender.bounds
        present(alert, animated: true)
    }
    @objc private func loginAlipan() {
        guard let window = view.window else { return }
        Task {
            let ok = await model.loginAlipan(anchor: window)
            render()
            if !ok && !model.error.isEmpty { showConnectionResult(false) }
        }
    }

    @objc private func chooseAlipanFolder() {
        guard !model.locked, Spool.shared.sessions().isEmpty, let current = model.settings.alipan else { return }
        Task {
            model.checking = true
            defer { model.checking = false }
            do {
                let token = try AlipanToken.load(account: current.credentialAccount)
                let drive = try await AlipanClient().drive(token: token)
                guard drive.accountID == current.accountID else { throw AlipanFailure.account }
                let root = AlipanDestination(accountID: drive.accountID, accountName: drive.accountName,
                    driveID: drive.driveID, folderID: drive.rootID, folderName: "授权目录")
                let picker = AlipanFolderViewController(target: root, token: token) { [weak self] selected in
                    guard let self = self, !self.model.locked, Spool.shared.sessions().isEmpty,
                          self.model.settings.alipan?.accountID == selected.accountID else { return }
                    self.model.settings.alipan = selected
                    self.model.settings.save()
                    self.render()
                }
                present(UINavigationController(rootViewController: picker), animated: true)
            } catch {
                model.error = error.localizedDescription
                showConnectionResult(false)
            }
        }
    }

    @objc private func logoutAlipan() {
        guard !model.locked, Spool.shared.sessions().isEmpty, let target = model.settings.alipan else { return }
        do {
            try Credential.save("", account: target.credentialAccount)
            model.settings.alipan = nil
            model.settings.save()
            render()
        } catch { model.error = error.localizedDescription; showConnectionResult(false) }
    }

    @objc private func changeEncryption() { model.settings.smb?.encrypted = encryption.isOn }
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
            if let challenge = model.pendingSFTPHostKey {
                let host = (try? SFTPAddress(challenge.target.url).identity) ?? challenge.target.url
                let alert = UIAlertController(title: "核对 SFTP 服务器指纹",
                    message: host + "\n\n" + challenge.fingerprint + "\n\n请与 NAS 或服务器管理员提供的指纹核对。一致后才会发送登录密码。",
                    preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in self.model.pendingSFTPHostKey = nil })
                alert.addAction(UIAlertAction(title: "一致，信任并连接", style: .default) { _ in
                    Task {
                        let trusted = await self.model.trustSFTPHost(challenge)
                        self.showConnectionResult(trusted)
                    }
                })
                present(alert, animated: true)
            } else { showConnectionResult(ok) }
        }
    }

    private func showConnectionResult(_ ok: Bool) {
        guard view.window != nil, presentedViewController == nil else { return }
        let alert = UIAlertController(title: ok ? "连接成功" : "连接未完成",
                                      message: ok ? model.uploader.message : model.error, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }

    @objc private func forgetHost() {
        guard !model.locked, model.uploader.pendingSessions == 0 else { return }
        let alert = UIAlertController(title: "重新核对服务器指纹？",
            message: "仅在已确认服务器更换或重装后使用。下一次连接需要重新核对指纹。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "重新核对", style: .destructive) { _ in
            guard !self.model.locked, Spool.shared.sessions().isEmpty else { return }
            self.model.settings.sftp?.hostKeySHA256 = nil
            self.model.pendingSFTPHostKey = nil
            self.model.settings.save()
        })
        present(alert, animated: true)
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


@MainActor
final class CameraDocumentViewController: UIViewController {
    private let resource: String

    init(title: String, resource: String) {
        self.resource = resource
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }
    required init?(coder: NSCoder) { fatalError("Use init(title:resource:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let text = UITextView()
        text.translatesAutoresizingMaskIntoConstraints = false
        text.isEditable = false
        text.isSelectable = true
        text.font = .preferredFont(forTextStyle: .body)
        text.adjustsFontForContentSizeCategory = true
        text.textColor = .label
        text.backgroundColor = .systemBackground
        text.dataDetectorTypes = [.link]
        text.textContainerInset = UIEdgeInsets(top: 20, left: 16, bottom: 20, right: 16)
        text.accessibilityIdentifier = "legal-content"
        if let url = Bundle.main.url(forResource: resource, withExtension: "txt"),
           let contents = try? String(contentsOf: url, encoding: .utf8) {
            text.text = contents
        } else {
            text.text = "暂时无法读取文档，请重新打开 App。"
        }
        view.addSubview(text)
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            text.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            text.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            text.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])
        let done = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
        done.accessibilityIdentifier = "legal-done"
        navigationItem.rightBarButtonItem = done
    }

    @objc private func close() { dismiss(animated: true) }
}
