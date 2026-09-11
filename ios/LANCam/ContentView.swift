import SwiftUI

@MainActor
struct ContentView: View {
    @StateObject private var camera = CameraEngine()
    @StateObject private var uploader = Uploader()
    @State private var settings = CameraSettings.load()
    @State private var token = Credential.load()
    @State private var checking = false
    @State private var error = ""
    @Environment(\.scenePhase) private var scenePhase

    private var locked: Bool { camera.isRunning || camera.isFinishing || checking }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    ZStack(alignment: .bottomLeading) {
                        CameraPreview(session: camera.session).frame(height: 220)
                        Text(camera.isRunning ? camera.phase : "开始后显示真实摄像头画面")
                            .font(.caption).padding(8).foregroundColor(.white)
                            .background(Color.black.opacity(0.65))
                    }.listRowInsets(EdgeInsets())
                    Label(camera.phase, systemImage: camera.isRunning ? "record.circle" : "video")
                        .foregroundColor(camera.isRunning ? .red : .primary)
                    Text(camera.format).font(.caption).foregroundColor(.secondary)
                    if let deadline = camera.deadline {
                        HStack { Text("距下一阶段"); Spacer(); Text(deadline, style: .timer).monospacedDigit() }
                    }
                    if camera.isRunning {
                        Button("停止录像") { camera.stop() }.foregroundColor(.red)
                    } else {
                        Button(checking ? "正在连接…" : "开始录像并上传") { begin() }.disabled(locked)
                            .accessibilityIdentifier("start-recording")
                    }
                    if camera.isFinishing && !camera.isRunning { Text("正在结束最后一个分片…").font(.caption) }
                    if !error.isEmpty { Text(error).foregroundColor(.red).font(.caption).accessibilityIdentifier("error-message") }
                    if !camera.lastError.isEmpty { Text(camera.lastError).foregroundColor(.red).font(.caption) }
                } header: { Text("局域网摄像头") } footer: {
                    Text("保持此页面在前台，录像与定时休息期间均会保持常亮。锁屏、切换应用或系统中断会停录，需要手动重新开始。")
                }

                Section {
                    TextField("http://192.168.1.10:8080", text: $settings.serverURL)
                        .keyboardType(.URL).textInputAutocapitalization(.never).disableAutocorrection(true)
                        .disabled(uploader.pendingSessions > 0)
                        .accessibilityIdentifier("server-url")
                    SecureField("Linux 的 CAMERA_TOKEN", text: $token)
                        .textInputAutocapitalization(.never).disableAutocorrection(true)
                        .accessibilityIdentifier("receiver-token")
                    Button("保存设置并测试连接") { check() }.disabled(locked).accessibilityIdentifier("test-connection")
                } header: { Text("Linux 接收端") } footer: {
                    Text("HTTP 仅限局域网，传输未加密；也支持配置可信证书的 HTTPS。令牌保存在本机钥匙串。待传队列清空前不要切换接收主机。")
                }.disabled(locked)

                Section {
                    Label(uploader.message, systemImage: uploader.connected ? "checkmark.icloud" : "arrow.triangle.2.circlepath")
                        .font(.caption)
                    HStack { Text("手机待传缓存"); Spacer(); Text(String(format: "%.1f / 250 MiB", uploader.queuedMB)) }
                    HStack { Text("待完成文件"); Spacer(); Text("\(uploader.pendingSessions)") }
                    if let free = uploader.freeGB {
                        HStack { Text("连接测试时磁盘可用"); Spacer(); Text(String(format: "%.1f GB", free)) }
                    }
                    HStack { Text("本次未编码帧数"); Spacer(); Text("\(camera.droppedFrames)") }
                    Button("重新测试连接 / 更新令牌") { check() }.disabled(locked)
                } header: { Text("传输状态") } footer: {
                    Text("约每 2 秒上传一个 H.264 视频片段。断网时暂存，收到 Linux 确认后删除手机副本；缓存到上限即停录。停止后请保持前台，等待待完成文件归零。")
                }

                Section {
                    Picker("分辨率", selection: $settings.resolution) {
                        Text("720p（推荐）").tag(720)
                        Text("1080p").tag(1080)
                    }
                    Picker("目标帧率", selection: $settings.fps) {
                        ForEach([10, 15, 24, 30], id: \.self) { Text("\($0) fps").tag($0) }
                    }
                    Stepper("目标码率：\(settings.bitrateMbps) Mbps", value: $settings.bitrateMbps, in: 1...8)
                    VStack(alignment: .leading) {
                        Text("曝光补偿：\(String(format: "%+.1f", settings.exposure)) EV")
                        Slider(value: $settings.exposure, in: -2...2, step: 0.25)
                    }
                    Toggle("连续自动对焦", isOn: $settings.automaticFocus).accessibilityIdentifier("focus-auto")
                    if !settings.automaticFocus {
                        VStack(alignment: .leading) {
                            Text("镜头位置：\(String(format: "%.2f", settings.lensPosition))")
                            Slider(value: $settings.lensPosition, in: 0...1, step: 0.01).accessibilityIdentifier("lens-position")
                            HStack { Text("近焦端"); Spacer(); Text("远焦端") }.font(.caption).foregroundColor(.secondary)
                        }
                    }
                } header: { Text("画面参数") } footer: {
                    Text("曝光补偿改变实际录像明暗。手动对焦使用镜头位置，数值不代表米数。参数在下一次开始录像时生效；设备不支持时会报错。当前版本只录视频，无音频。")
                }.disabled(locked)

                Section {
                    Stepper("每轮录像：\(settings.recordMinutes) 分钟", value: $settings.recordMinutes, in: 1...120)
                    Stepper("随后休息：\(settings.restMinutes) 分钟", value: $settings.restMinutes, in: 0...120)
                    Picker("单个保存文件", selection: $settings.fileMinutes) {
                        ForEach([1, 5, 10, 30, 60], id: \.self) { Text("约 \($0) 分钟").tag($0) }
                    }
                } header: { Text("录像计划") } footer: {
                    Text("休息设为 0 即持续录像。休息时摄像头关闭、上传继续。Linux 自动合并小片段为指定时长的 MP4，停录时会保留不足该时长的最后一段。")
                }.disabled(locked)

                Section {
                    Text("建议旧款 iPhone 从 720p / 15 fps / 2 Mbps 开始。连续录制约 21.6 GB/天（按目标码率估算，不含额外开销）。")
                    Text("Linux 默认上限 1600 GB，并保留 50 GB 空间；实际剩余空间以连接测试为准。覆盖策略在服务器配置中修改。")
                } header: { Text("建议设置") }
            }
            .navigationTitle("LAN Camera")
            .navigationBarTitleDisplayMode(.inline)
        }
        .navigationViewStyle(.stack)
        .onAppear {
            if !Spool.shared.recoveryError.isEmpty { error = Spool.shared.recoveryError }
            uploader.onStorageFull = { camera.stop(reason: "Linux 磁盘空间不足，已停止新录像；手机待传片段已保留") }
            uploader.start(token: token)
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background { camera.stop(reason: "应用已进入后台，录像已停止。回到前台后请手动重新开始") }
        }
    }

    private func save() throws {
        _ = try receiverURL(settings.serverURL)
        guard token.trimmingCharacters(in: .whitespacesAndNewlines).count >= 24 else {
            throw CameraFailure.message("请填写 Linux 启动时生成的完整令牌")
        }
        try Credential.save(token.trimmingCharacters(in: .whitespacesAndNewlines))
        settings.save()
        uploader.start(token: token)
    }
    private func check() {
        checking = true; error = ""
        Task {
            defer { checking = false }
            do { try save(); try await uploader.check(endpoint: settings.serverURL, token: token) }
            catch { self.error = error.localizedDescription }
        }
    }
    private func begin() {
        checking = true; error = ""
        Task {
            defer { checking = false }
            do {
                try save()
                try await uploader.check(endpoint: settings.serverURL, token: token)
                camera.start(settings)
            } catch { self.error = error.localizedDescription }
        }
    }
}
