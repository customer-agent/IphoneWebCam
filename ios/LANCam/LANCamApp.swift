import SwiftUI
import UIKit

// UIKit owns the window and observable objects on iOS 13 as well as newer OSes.
@main
@MainActor
final class LANCamApp: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private let camera = CameraEngine()
    private let uploader = Uploader()

    #if DEBUG
    // The paired development host provisions this file into our app container.
    // It is consumed once; Release builds do not include this import path.
    private func importUSBTestConnection() throws {
        let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LANCamTestConnection.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let data = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        let value = try JSONSerialization.jsonObject(with: data) as? [String: String]
        guard let endpoint = value?["server_url"], let rawToken = value?["token"] else {
            throw CameraFailure.message("测试配置缺少地址或令牌")
        }
        _ = try receiverURL(endpoint)
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.count >= 24 else { throw CameraFailure.message("测试令牌至少 24 个字符") }
        var settings = CameraSettings.load()
        settings.serverURL = endpoint
        try Credential.save(token)
        settings.save()
        Task {
            do { try await uploader.check(endpoint: endpoint, token: token) }
            catch { uploader.message = "测试配置已导入，连接失败：\(error.localizedDescription)" }
        }
    }
    #endif

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        #if DEBUG
        do { try importUSBTestConnection() }
        catch { Spool.shared.recoveryError = "USB 测试配置导入失败：\(error.localizedDescription)" }
        #endif
        do { try Spool.shared.recover() }
        catch { Spool.shared.recoveryError = "缓存恢复失败：\(error.localizedDescription)" }
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIHostingController(rootView: ContentView(camera: camera, uploader: uploader))
        self.window = window
        window.makeKeyAndVisible()
        return true
    }
}
