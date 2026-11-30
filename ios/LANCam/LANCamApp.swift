import UIKit

// A single shared model owns capture and upload; windows belong to scenes.
@main
@MainActor
final class LANCamApp: UIResponder, UIApplicationDelegate {
    private(set) var model: CameraUIModel!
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
        if value?["destination"] == "sftp" {
            guard Spool.shared.sessions().isEmpty,
                  let endpoint = value?["server_url"], let username = value?["username"],
                  let password = value?["password"], !password.isEmpty,
                  let fingerprint = value?["host_key_sha256"] else {
                throw CameraFailure.message("SFTP 测试配置缺少信息，或待传队列尚未清空")
            }
            let target = SFTPDestination(url: endpoint, username: username, hostKeySHA256: fingerprint)
            try target.validate()
            var settings = CameraSettings.load()
            settings.sftp = target; settings.uploadDestination = .sftp
            try Credential.save(password, account: target.credentialAccount)
            settings.save()
            Task {
                do { try await uploader.checkSFTP(target, password: password) }
                catch { uploader.message = "SFTP 测试配置已导入，连接失败：\(error.localizedDescription)" }
            }
            return
        }
        if value?["destination"] == "smb" {
            guard Spool.shared.sessions().isEmpty,
                  let endpoint = value?["server_url"], let username = value?["username"],
                  let password = value?["password"], !password.isEmpty else {
                throw CameraFailure.message("SMB 测试配置缺少信息，或待传队列尚未清空")
            }
            let target = SMBDestination(url: endpoint, username: username, domain: value?["domain"] ?? "",
                                        encrypted: value?["encrypted"] == "true")
            try target.validate()
            var settings = CameraSettings.load()
            settings.smb = target
            settings.uploadDestination = .smb
            try Credential.save(password, account: target.credentialAccount)
            settings.save()
            Task {
                do { try await uploader.checkSMB(target, password: password) }
                catch { uploader.message = "SMB 测试配置已导入，连接失败：\(error.localizedDescription)" }
            }
            return
        }
        if value?["destination"] == "webdav" {
            guard Spool.shared.sessions().isEmpty,
                  let endpoint = value?["server_url"], let username = value?["username"],
                  let password = value?["password"], !password.isEmpty else {
                throw CameraFailure.message("WebDAV 测试配置缺少信息，或待传队列尚未清空")
            }
            _ = try webDAVURL(endpoint)
            var settings = CameraSettings.load()
            let target = WebDAVDestination(url: endpoint, username: username)
            settings.webDAV = target
            settings.uploadDestination = .webDAV
            try settings.validateDestination(pending: [])
            try Credential.save(password, account: target.credentialAccount)
            settings.save()
            Task {
                do { try await uploader.checkWebDAV(target, password: password) }
                catch { uploader.message = "WebDAV 测试配置已导入，连接失败：\(error.localizedDescription)" }
            }
            return
        }
        guard let endpoint = value?["server_url"], let rawToken = value?["token"] else {
            throw CameraFailure.message("测试配置缺少地址或令牌")
        }
        _ = try receiverURL(endpoint)
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.count >= 24 else { throw CameraFailure.message("测试令牌至少 24 个字符") }
        var settings = CameraSettings.load()
        guard Spool.shared.sessions().isEmpty else { throw CameraFailure.message("待传队列清空后再导入测试连接") }
        settings.uploadDestination = .receiver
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
        model = CameraUIModel(camera: camera, uploader: uploader)
        return true
    }
}

@MainActor
final class CameraSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene,
              let app = UIApplication.shared.delegate as? LANCamApp else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = CameraInterface.makeRoot(model: app.model)
        self.window = window
        window.makeKeyAndVisible()
    }
}
