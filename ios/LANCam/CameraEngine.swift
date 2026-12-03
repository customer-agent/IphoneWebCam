import AVFoundation
import UIKit
import Combine

private final class RecordingGroup {
    let info: SessionInfo
    let start: CMTime
    var next = 0
    var pending = 0
    var sealed = false
    var failed = false
    init(_ info: SessionInfo, start: CMTime) { self.info = info; self.start = start }
}

final class CameraEngine: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    @Published var isRunning = false
    @Published var isFinishing = false
    @Published var phase = "准备就绪"
    @Published var lastError = ""
    @Published var format = "后置摄像头 · 竖屏 · 无音频"
    @Published var deadline: Date?
    @Published var droppedFrames = 0

    private let queue = DispatchQueue(label: "LANCam.capture", qos: .userInitiated)
    private var output: AVCaptureVideoDataOutput?
    private var device: AVCaptureDevice?
    private var settings = CameraSettings()
    private var active = false
    private var capturing = false
    private var generation = 0
    private var group: RecordingGroup?
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var chunkStart: CMTime?
    private var chunkIndex = 0
    private var pendingWriters = 0
    private var dropped = 0
    private var observers: [NSObjectProtocol] = []

    override init() {
        super.init()
        for name in [AVCaptureSession.wasInterruptedNotification, AVCaptureSession.runtimeErrorNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: session, queue: nil) {
                [weak self] _ in self?.stop(reason: "摄像头被系统中断；已结束当前录像，请回到前台重新开始")
            })
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil) { [weak self] _ in
                if ProcessInfo.processInfo.thermalState == .critical {
                    self?.stop(reason: "设备温度达到系统临界等级，录像已停止")
                }
            })
    }
    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    func start(_ value: CameraSettings) {
        guard !isRunning, !isFinishing else { return }
        isRunning = true
        lastError = ""
        phase = "请求摄像头权限…"
        queue.async {
            self.generation += 1
            let ticket = self.generation
            AVCaptureDevice.requestAccess(for: .video) { granted in
                self.queue.async {
                    guard ticket == self.generation else { return }
                    guard granted else {
                        self.stopOnQueue("请在 iPhone 设置 → 隐私 → 相机中允许 LANCam 使用摄像头")
                        return
                    }
                    do {
                        try value.validateDestination(pending: Spool.shared.sessions())
                        guard (1...120).contains(value.recordMinutes), (0...120).contains(value.restMinutes),
                              [1, 5, 10, 30, 60].contains(value.fileMinutes),
                              [10, 15, 24, 30].contains(value.fps), [720, 1080].contains(value.resolution),
                              (1...8).contains(value.bitrateMbps) else {
                            throw CameraFailure.message("录像参数超出支持范围")
                        }
                        guard Spool.shared.canRecord else {
                            throw CameraFailure.message("手机缓存已达上限或剩余空间不足，请先补传")
                        }
                        self.settings = value
                        try self.configure()
                        self.active = true
                        self.dropped = 0
                        self.publish { self.droppedFrames = 0; UIApplication.shared.isIdleTimerDisabled = true }
                        self.beginCycle(ticket: ticket)
                    } catch { self.stopOnQueue(error.localizedDescription) }
                }
            }
        }
    }

    private func publish(_ body: @escaping () -> Void) { DispatchQueue.main.async(execute: body) }

    private func configure() throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            throw CameraFailure.message("找不到后置摄像头")
        }
        let captureInput = try AVCaptureDeviceInput(device: camera)
        guard session.canAddInput(captureInput) else { throw CameraFailure.message("无法接入摄像头") }
        session.addInput(captureInput)
        session.sessionPreset = .inputPriority
        let targetWidth = settings.resolution == 720 ? 1280 : 1920
        let targetHeight = settings.resolution
        guard let selected = camera.formats.first(where: { format in
            let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return dimensions.width == Int32(targetWidth) && dimensions.height == Int32(targetHeight) &&
                format.videoSupportedFrameRateRanges.contains {
                    $0.minFrameRate <= Double(self.settings.fps) && $0.maxFrameRate >= Double(self.settings.fps)
                }
        }) else { throw CameraFailure.message("这台设备不支持所选分辨率和帧率，请降低设置") }
        try camera.lockForConfiguration()
        defer { camera.unlockForConfiguration() }
        camera.activeFormat = selected
        let frameTime = CMTime(value: 1, timescale: CMTimeScale(settings.fps))
        camera.activeVideoMinFrameDuration = frameTime
        camera.activeVideoMaxFrameDuration = frameTime
        if camera.isExposureModeSupported(.continuousAutoExposure) { camera.exposureMode = .continuousAutoExposure }
        let bias = max(camera.minExposureTargetBias, min(camera.maxExposureTargetBias, settings.exposure))
        camera.setExposureTargetBias(bias, completionHandler: nil)
        if settings.automaticFocus {
            guard camera.isFocusModeSupported(.continuousAutoFocus) else {
                throw CameraFailure.message("当前摄像头不支持连续自动对焦")
            }
            camera.focusMode = .continuousAutoFocus
        } else {
            guard camera.isLockingFocusWithCustomLensPositionSupported else {
                throw CameraFailure.message("当前摄像头不支持手动镜头位置")
            }
            camera.setFocusModeLocked(lensPosition: settings.lensPosition, completionHandler: nil)
        }
        let dataOutput = AVCaptureVideoDataOutput()
        dataOutput.alwaysDiscardsLateVideoFrames = true
        dataOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        dataOutput.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(dataOutput) else { throw CameraFailure.message("无法创建视频采集输出") }
        session.addOutput(dataOutput)
        if let connection = dataOutput.connection(with: .video) {
            if connection.isVideoOrientationSupported { connection.videoOrientation = .portrait }
            if connection.isVideoStabilizationSupported { connection.preferredVideoStabilizationMode = .off }
        }
        device = camera
        output = dataOutput
        let fps = settings.fps
        publish { self.format = "\(targetHeight) × \(targetWidth) · \(fps) fps · 曝光 \(String(format: "%+.1f", bias)) EV" }
    }

    private func beginCycle(ticket: Int) {
        guard active, ticket == generation else { return }
        capturing = true
        session.startRunning()
        let length = TimeInterval(settings.recordMinutes * 60)
        let hasRest = settings.restMinutes > 0
        publish {
            self.phase = "正在录像并上传"
            self.deadline = hasRest ? Date().addingTimeInterval(length) : nil
        }
        guard hasRest else { return }
        queue.asyncAfter(deadline: .now() + length) {
            guard self.active, ticket == self.generation else { return }
            self.capturing = false
            self.finishChunk()
            self.sealGroup()
            self.session.stopRunning()
            let rest = TimeInterval(self.settings.restMinutes * 60)
            self.publish { self.phase = "定时休息 · 摄像头已关闭"; self.deadline = Date().addingTimeInterval(rest) }
            self.queue.asyncAfter(deadline: .now() + rest) { self.beginCycle(ticket: ticket) }
        }
    }

    func stop(reason: String? = nil) { queue.async { self.stopOnQueue(reason) } }

    private func stopOnQueue(_ reason: String?) {
        generation += 1
        active = false
        capturing = false
        finishChunk()
        sealGroup()
        if session.isRunning { session.stopRunning() }
        publish {
            self.isRunning = false
            self.phase = "已停止录像"
            self.deadline = nil
            if let reason = reason { self.lastError = reason }
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard active, capturing, CMSampleBufferDataIsReady(sampleBuffer),
              let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        do {
            if let existing = group,
               CMTimeGetSeconds(CMTimeSubtract(timestamp, existing.start)) >= Double(settings.effectiveFileMinutes * 60) {
                finishChunk()
                sealGroup()
            }
            if let begin = chunkStart, CMTimeGetSeconds(CMTimeSubtract(timestamp, begin)) >= 2.0 {
                finishChunk()
            }
            guard active, capturing else { return }
            if writer == nil {
                guard pendingWriters < 2 else {
                    throw CameraFailure.message("编码处理跟不上采集速度，已停录。请降低分辨率、帧率或码率")
                }
                guard Spool.shared.canRecord else {
                    throw CameraFailure.message("手机待传缓存达到 250 MiB 或剩余空间不足，已停止新录像；联网后会继续补传")
                }
                let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
                if group == nil {
                    let info = SessionInfo(id: UUID().uuidString.lowercased(), endpoint: settings.destinationURL,
                                           startedAt: ISO8601DateFormatter().string(from: Date()),
                                           width: width, height: height, fps: settings.fps,
                                           webDAV: settings.usesWebDAV ? settings.webDAV : nil,
                                           smb: settings.usesSMB ? settings.smb : nil,
                                           sftp: settings.usesSFTP ? settings.sftp : nil,
                                           alipan: settings.usesAlipan ? settings.alipan : nil)
                    try Spool.shared.create(info)
                    group = RecordingGroup(info, start: timestamp)
                }
                guard let current = group else { return }
                let index = current.next
                let writer = try AVAssetWriter(outputURL: Spool.shared.temporaryChunk(current.info.id, index), fileType: .mp4)
                let compression: [String: Any] = [
                    AVVideoAverageBitRateKey: settings.bitrateMbps * 1_000_000,
                    AVVideoExpectedSourceFrameRateKey: settings.fps,
                    AVVideoMaxKeyFrameIntervalKey: settings.fps * 2,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264MainAutoLevel
                ]
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: width, AVVideoHeightKey: height,
                    AVVideoCompressionPropertiesKey: compression
                ])
                input.expectsMediaDataInRealTime = true
                guard writer.canAdd(input) else { throw CameraFailure.message("设备无法创建 H.264 编码器") }
                writer.add(input)
                guard writer.startWriting() else {
                    throw writer.error ?? CameraFailure.message("H.264 录像启动失败")
                }
                writer.startSession(atSourceTime: timestamp)
                self.writer = writer
                self.input = input
                self.chunkStart = timestamp
                self.chunkIndex = index
                current.next += 1
            }
            if let input = input, input.isReadyForMoreMediaData {
                guard input.append(sampleBuffer) else {
                    throw writer?.error ?? CameraFailure.message("视频编码失败")
                }
            } else { countDrop() }
        } catch { stopOnQueue(error.localizedDescription) }
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) { if active && capturing { countDrop() } }

    private func countDrop() {
        dropped += 1
        let total = dropped
        publish { self.droppedFrames = total }
    }

    private func finishChunk() {
        guard let writer = writer, let input = input, let current = group else { return }
        let index = chunkIndex
        self.writer = nil
        self.input = nil
        self.chunkStart = nil
        guard writer.status == .writing else {
            current.failed = true
            stopOnQueue(writer.error?.localizedDescription ?? "编码器已停止，正在恢复已完成片段")
            return
        }
        input.markAsFinished()
        current.pending += 1
        pendingWriters += 1
        publish { self.isFinishing = true }
        writer.finishWriting {
            self.queue.async {
                current.pending -= 1
                self.pendingWriters -= 1
                if writer.status == .completed {
                    do { try Spool.shared.commitChunk(current.info.id, index) }
                    catch { current.failed = true; self.stopOnQueue(error.localizedDescription) }
                } else {
                    current.failed = true
                    self.stopOnQueue("分片写入失败。已完成片段已保留，重新打开应用可恢复；\(writer.error?.localizedDescription ?? "")")
                }
                self.closeIfReady(current)
                let finishing = self.pendingWriters > 0
                self.publish { self.isFinishing = finishing }
            }
        }
    }

    private func sealGroup() {
        guard let current = group else { return }
        current.sealed = true
        group = nil
        closeIfReady(current)
    }

    private func closeIfReady(_ current: RecordingGroup) {
        guard current.sealed, current.pending == 0 else { return }
        do {
            if current.failed { try Spool.shared.recover(current.info.id) }
            else if current.next > 0 { try Spool.shared.close(current.info.id, count: current.next) }
            else { try Spool.shared.remove(current.info.id) }
        } catch { stopOnQueue("保存片段索引失败：\(error.localizedDescription)") }
    }
}
