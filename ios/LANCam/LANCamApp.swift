import SwiftUI

@main
struct LANCamApp: App {
    init() {
        do { try Spool.shared.recover() }
        catch { Spool.shared.recoveryError = "缓存恢复失败：\(error.localizedDescription)" }
    }
    var body: some Scene { WindowGroup { ContentView() } }
}
