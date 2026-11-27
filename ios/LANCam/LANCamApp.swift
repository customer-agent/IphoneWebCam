import SwiftUI
import UIKit

// UIKit owns the window and observable objects on iOS 13 as well as newer OSes.
@main
@MainActor
final class LANCamApp: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private let camera = CameraEngine()
    private let uploader = Uploader()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        do { try Spool.shared.recover() }
        catch { Spool.shared.recoveryError = "缓存恢复失败：\(error.localizedDescription)" }
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIHostingController(rootView: ContentView(camera: camera, uploader: uploader))
        self.window = window
        window.makeKeyAndVisible()
        return true
    }
}
