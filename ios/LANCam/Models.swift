import Foundation
import Security

struct CameraSettings: Codable {
    var serverURL = "http://192.168.1.10:8080"
    var fps = 15
    var resolution = 720
    var bitrateMbps = 2
    var exposure: Float = 0
    var automaticFocus = true
    var lensPosition: Float = 0.5
    var recordMinutes = 25
    var restMinutes = 5
    var fileMinutes = 5
    // Optional fields preserve settings saved by releases before WebDAV.
    var uploadDestination: UploadDestination?
    var webDAV: WebDAVDestination?
    var smb: SMBDestination?
    var sftp: SFTPDestination?
    var alipan: AlipanDestination?

    var destinationName: String {
        switch uploadDestination ?? .receiver {
        case .receiver: return "Linux 接收端"
        case .webDAV: return "WebDAV / NAS"
        case .smb: return "SMB / 电脑共享"
        case .sftp: return "SFTP / SSH"
        case .alipan: return "阿里云盘"
        }
    }
    var usesWebDAV: Bool { uploadDestination == .webDAV }
    var usesSMB: Bool { uploadDestination == .smb }
    var usesSFTP: Bool { uploadDestination == .sftp }
    var usesAlipan: Bool { uploadDestination == .alipan }
    var usesCompleteFiles: Bool { usesWebDAV || usesSMB || usesSFTP || usesAlipan }
    var effectiveFileMinutes: Int { usesCompleteFiles ? 1 : fileMinutes }
    var destinationURL: String { usesAlipan ? "https://openapi.alipan.com" : usesSFTP ? (sftp?.url ?? "") : usesSMB ? (smb?.url ?? "") : (usesWebDAV ? (webDAV?.url ?? "") : serverURL) }

    func validateDestination(pending: [SessionInfo]) throws {
        if usesAlipan {
            guard let target = alipan else { throw CameraFailure.message("请登录阿里云盘并选择上传目录") }
            try target.validate()
            guard pending.allSatisfy({ $0.alipan?.sameLocation(as: target) == true && $0.sftp == nil && $0.smb == nil && $0.webDAV == nil }) else {
                throw AlipanFailure.account
            }
        } else if usesSFTP {
            guard let target = sftp else { throw CameraFailure.message("请填写 SFTP 设置") }
            try target.validate()
            guard pending.allSatisfy({ $0.alipan == nil && $0.sftp == target && $0.smb == nil && $0.webDAV == nil }) else {
                throw CameraFailure.message("请等待待传队列清空后再切换上传位置、账号或服务器指纹")
            }
        } else if usesSMB {
            guard let target = smb else { throw CameraFailure.message("请填写 SMB 设置") }
            try target.validate()
            guard pending.allSatisfy({ $0.alipan == nil && $0.smb == target && $0.webDAV == nil && $0.sftp == nil }) else {
                throw CameraFailure.message("请等待待传队列清空后再切换上传位置或账号")
            }
        } else if usesWebDAV {
            guard let target = webDAV else { throw CameraFailure.message("请填写 WebDAV 设置") }
            _ = try webDAVURL(target.url)
            guard !target.username.isEmpty, !target.username.contains(":"),
                  target.username.rangeOfCharacter(from: .newlines) == nil else {
                throw CameraFailure.message("请输入 WebDAV 用户名，不能包含冒号或换行")
            }
            guard pending.allSatisfy({ $0.alipan == nil && $0.webDAV == target && $0.smb == nil && $0.sftp == nil }) else {
                throw CameraFailure.message("请等待待传队列清空后再切换上传位置或账号")
            }
        } else {
            _ = try receiverURL(serverURL)
            guard pending.allSatisfy({ $0.alipan == nil && $0.webDAV == nil && $0.smb == nil && $0.sftp == nil && $0.endpoint == serverURL }) else {
                throw CameraFailure.message("请等待待传队列清空后再切换上传位置或账号")
            }
        }
    }

    static func load() -> CameraSettings {
        guard let data = UserDefaults.standard.data(forKey: "camera.settings"),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }
    func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: "camera.settings")
    }
}

enum CameraFailure: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let value): return value }
    }
}

enum Credential {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "LANCam.receiver",
        kSecAttrAccount as String: "token"
    ]
    static func load(account: String = "token") -> String {
        var q = query
        q[kSecAttrAccount as String] = account
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
    static func save(_ value: String, account: String = "token") throws {
        var query = self.query
        query[kSecAttrAccount as String] = account
        let data = Data(value.utf8)
        let update = SecItemUpdate(query as CFDictionary,
                                  [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else {
            throw CameraFailure.message("无法更新钥匙串中的连接令牌")
        }
        var q = query
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else {
            throw CameraFailure.message("无法保存连接令牌")
        }
    }
}

// iOS 13 Foundation does not automatically encode Unicode URL paths. Keep
// existing escapes and URI delimiters intact, then validate decoded components.
func destinationComponents(_ raw: String) -> URLComponents? {
    let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=%")
    guard let encoded = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        .addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
    return URLComponents(string: encoded)
}

func receiverURL(_ raw: String) throws -> URL {
    guard let components = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
          let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
          let host = components.host?.lowercased(), !host.isEmpty,
          components.user == nil, components.password == nil,
          components.query == nil, components.fragment == nil,
          components.port == nil || (1...65535).contains(components.port!),
          components.path.isEmpty || components.path == "/",
          let url = components.url else {
        throw CameraFailure.message("请输入接收端地址，如 http://192.168.1.10:8080")
    }
    if scheme == "http" {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let octets = parts.compactMap { Int($0) }
        let ipv4 = parts.count == 4 && octets.count == 4 && zip(parts, octets).allSatisfy {
            String($0.1) == String($0.0) && (0...255).contains($0.1)
        }
        let localIP = ipv4 && (octets[0] == 10 ||
            (octets[0] == 192 && octets[1] == 168) ||
            (octets[0] == 172 && (16...31).contains(octets[1])) ||
            (octets[0] == 169 && octets[1] == 254))
        guard localIP || host.hasSuffix(".local") else {
            throw CameraFailure.message("HTTP 仅允许局域网 IPv4 或 .local 地址；其他地址请用可信 HTTPS")
        }
    }
    return url
}

struct SessionInfo: Codable {
    let id: String
    let endpoint: String
    let startedAt: String
    let width: Int
    let height: Int
    let fps: Int
    // A queue item keeps its original target; passwords live only in Keychain.
    var webDAV: WebDAVDestination? = nil
    var smb: SMBDestination? = nil
    var sftp: SFTPDestination? = nil
    var alipan: AlipanDestination? = nil

    var payload: [String: Any] {
        ["width": width, "height": height, "fps": fps,
         "client_started_at": startedAt, "device": "iOS LANCam", "audio": false]
    }
}
struct UploadAck: Codable {
    var created = false
    var next = 0
    var finishing = false
}
struct ClosedSession: Codable { let count: Int }

final class Spool {
    static let shared = Spool()
    var recoveryError = ""
    let root: URL
    private let lock = NSRecursiveLock()
    private let fm = FileManager.default
    init(root customRoot: URL? = nil) {
        root = customRoot ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("LANCamSpool")
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        var value = root
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try? value.setResourceValues(attributes)
    }
    func directory(_ id: String) -> URL { root.appendingPathComponent(id) }
    func chunk(_ id: String, _ index: Int) -> URL {
        directory(id).appendingPathComponent(String(format: "%06d.mp4", index))
    }
    func temporaryChunk(_ id: String, _ index: Int) -> URL {
        directory(id).appendingPathComponent(String(format: "%06d.writing.mp4", index))
    }
    func write<T: Encodable>(_ value: T, to file: URL) throws {
        lock.lock(); defer { lock.unlock() }
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
    }
    func read<T: Decodable>(_ file: URL, as type: T.Type) -> T? {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
    func create(_ value: SessionInfo) throws {
        lock.lock(); defer { lock.unlock() }
        try fm.createDirectory(at: directory(value.id), withIntermediateDirectories: true)
        try write(value, to: directory(value.id).appendingPathComponent("info.json"))
    }
    func sessions() -> [SessionInfo] {
        lock.lock(); defer { lock.unlock() }
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { read($0.appendingPathComponent("info.json"), as: SessionInfo.self) }
            .sorted { $0.startedAt < $1.startedAt }
    }
    func ack(_ id: String) -> UploadAck {
        read(directory(id).appendingPathComponent("ack.json"), as: UploadAck.self) ?? UploadAck()
    }
    func saveAck(_ id: String, _ ack: UploadAck) throws {
        try write(ack, to: directory(id).appendingPathComponent("ack.json"))
    }
    func closed(_ id: String) -> ClosedSession? {
        read(directory(id).appendingPathComponent("closed.json"), as: ClosedSession.self)
    }
    func close(_ id: String, count: Int) throws {
        try write(ClosedSession(count: count), to: directory(id).appendingPathComponent("closed.json"))
    }
    func commitChunk(_ id: String, _ index: Int) throws {
        lock.lock(); defer { lock.unlock() }
        try fm.moveItem(at: temporaryChunk(id, index), to: chunk(id, index))
    }
    func removeChunk(_ id: String, _ index: Int) {
        lock.lock(); defer { lock.unlock() }
        try? fm.removeItem(at: chunk(id, index))
    }
    func remove(_ id: String) throws {
        lock.lock(); defer { lock.unlock() }
        try fm.removeItem(at: directory(id))
    }
    var usedBytes: Int64 {
        lock.lock(); defer { lock.unlock() }
        guard let iterator = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        return iterator.compactMap { $0 as? URL }.reduce(0) {
            $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }
    var canRecord: Bool {
        let free = (try? fm.attributesOfFileSystem(forPath: root.path)[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        return usedBytes < 250 * 1024 * 1024 && free > 256 * 1024 * 1024
    }
    // Run once before capture or uploads start. Finalized chunks survive process restarts.
    func recover() throws {
        lock.lock(); defer { lock.unlock() }
        for session in sessions() where closed(session.id) == nil {
            try recover(session.id)
        }
    }
    func recover(_ id: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard closed(id) == nil else { return }
            let ack = self.ack(id)
            let files = try fm.contentsOfDirectory(at: directory(id), includingPropertiesForKeys: nil)
            for file in files where file.lastPathComponent.hasSuffix(".writing.mp4") {
                try fm.removeItem(at: file) // No completed MP4 footer: at most the in-flight chunk.
            }
            let ready = files.filter {
                $0.pathExtension == "mp4" && !$0.lastPathComponent.hasSuffix(".writing.mp4") &&
                (Int($0.deletingPathExtension().lastPathComponent) ?? -1) >= ack.next
            }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            var next = ack.next
            for file in ready {
                let dest = chunk(id, next)
                if file != dest { try fm.moveItem(at: file, to: dest) }
                next += 1
            }
            if next == 0 { try remove(id) } else { try close(id, count: next) }
    }
}
