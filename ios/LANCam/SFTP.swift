import Foundation
import CryptoKit
import CSSH2

struct SFTPDestination: Codable, Equatable {
    var id = UUID().uuidString.lowercased()
    var url = ""
    var username = ""
    var hostKeySHA256: String?
    var credentialAccount: String { "sftp." + id }

    func validate() throws {
        _ = try SFTPAddress(url)
        guard !username.isEmpty, username.utf8.count <= 1024,
              username.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw CameraFailure.message("请填写有效的 SFTP 用户名")
        }
        if let pin = hostKeySHA256 {
            guard pin.hasPrefix("SHA256:"), pin.count == 50,
                  Data(base64Encoded: String(pin.dropFirst(7)) + "=")?.count == 32 else {
                throw CameraFailure.message("保存的服务器指纹无效，请重新核对")
            }
        }
    }
}

struct SFTPAddress {
    let host: String
    let port: Int
    let directory: String
    var identity: String { host + ":" + String(port) }

    init(_ raw: String) throws {
        guard let parts = destinationComponents(raw), parts.scheme?.lowercased() == "sftp",
              let host = parts.host, !host.isEmpty, !host.contains("%"),
              host.rangeOfCharacter(from: .controlCharacters) == nil,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.port == nil || (1...65535).contains(parts.port!), parts.url != nil,
              parts.path.hasPrefix("/"), parts.path.utf8.count <= 4096 else {
            throw CameraFailure.message("请输入 SFTP 目录地址，如 sftp://192.168.1.10:22/video/；账号请单独填写")
        }
        let encoded = parts.percentEncodedPath.lowercased()
        let elements = parts.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !encoded.contains("%2f"), !encoded.contains("%5c"), !parts.path.contains("\\"),
              parts.path.rangeOfCharacter(from: .controlCharacters) == nil,
              elements.allSatisfy({ $0 != "." && $0 != ".." }) else {
            throw CameraFailure.message("SFTP 目录不能包含 .、..、反斜杠或控制字符")
        }
        self.host = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        port = parts.port ?? 22
        directory = "/" + elements.joined(separator: "/")
    }
    func path(_ name: String) -> String { directory == "/" ? "/" + name : directory + "/" + name }
}

struct SFTPHostKeyChallenge: LocalizedError {
    let target: SFTPDestination
    let fingerprint: String
    var errorDescription: String? { "首次连接此 SFTP 服务器，请到设置中测试连接并核对服务器指纹" }
}

enum SFTPHostTrust {
    static func fingerprint(_ key: Data) -> String {
        "SHA256:" + Data(SHA256.hash(data: key)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
    // Must run after SSH handshake and BEFORE user authentication.
    static func verify(_ key: Data, target: SFTPDestination) throws {
        guard !key.isEmpty else { throw CameraFailure.message("SFTP 服务器未提供有效的主机公钥") }
        let actual = fingerprint(key)
        guard let expected = target.hostKeySHA256 else { throw SFTPHostKeyChallenge(target: target, fingerprint: actual) }
        guard actual == expected else {
            throw CameraFailure.message("SFTP 服务器指纹已改变，已停止连接且未发送密码。请联系服务器管理员核对；原指纹：\(expected)，当前指纹：\(actual)")
        }
    }
}

struct SFTPClient {
    let target: SFTPDestination
    let password: String
    func check() async throws {
        try await onFileShareQueue { cancellation in
            let store = try SFTPConnection(target: target, password: password, cancellation: cancellation)
            try FileSharePublishing.check(store: store)
        }
    }
    func upload(_ file: URL, info: SessionInfo) async throws {
        try await onFileShareQueue { cancellation in
            let store = try SFTPConnection(target: target, password: password, cancellation: cancellation)
            try FileSharePublishing.upload(file, name: WebDAVClient.filename(info), store: store)
        }
    }
}

private enum SSHRuntime { static let initialization = libssh2_init(0) }

private final class SFTPConnection: RemoteFileStore {
    private let session: OpaquePointer
    private let sftp: OpaquePointer
    private let descriptor: Int32
    private let address: SFTPAddress
    private let cancellation: TransferCancellation

    init(target: SFTPDestination, password: String, cancellation: TransferCancellation) throws {
        try target.validate()
        guard !password.isEmpty, !password.contains("\0"), password.utf8.count <= 4096 else {
            throw CameraFailure.message("请填写有效的 SFTP 密码")
        }
        guard SSHRuntime.initialization == 0 else { throw CameraFailure.message("无法初始化 SSH") }
        address = try SFTPAddress(target.url)
        self.cancellation = cancellation
        try cancellation.check()
        let descriptor = lancam_ssh_connect(address.host, String(address.port), 20_000)
        guard descriptor >= 0 else { throw FileShareFailure(operation: "SFTP 连接", code: errno) }
        guard let session = libssh2_session_init_ex(nil, nil, nil, nil) else {
            close(descriptor); throw CameraFailure.message("无法创建 SSH 会话")
        }
        var established = false
        defer {
            if !established {
                // Close first so failed setup cannot block again during cleanup.
                shutdown(descriptor, SHUT_RDWR)
                _ = libssh2_session_free(session)
                close(descriptor)
            }
        }
        libssh2_session_set_blocking(session, 1)
        libssh2_session_set_timeout(session, 20_000)
        let preferences = "ssh-ed25519,ecdsa-sha2-nistp256,ecdsa-sha2-nistp384,ecdsa-sha2-nistp521,rsa-sha2-512,rsa-sha2-256"
        guard libssh2_session_method_pref(session, LIBSSH2_METHOD_HOSTKEY, preferences) == 0,
              libssh2_session_handshake(session, descriptor) == 0 else {
            throw CameraFailure.message("SSH 握手失败，请检查端口和服务器支持的加密算法")
        }
        try cancellation.check()
        var keyLength = 0, keyType: Int32 = 0
        guard let key = libssh2_session_hostkey(session, &keyLength, &keyType), keyLength > 0 else {
            throw CameraFailure.message("SSH 服务器未提供主机公钥")
        }
        try SFTPHostTrust.verify(Data(bytes: key, count: keyLength), target: target)
        try cancellation.check()
        guard libssh2_userauth_password_ex(session, target.username, UInt32(target.username.utf8.count),
                                          password, UInt32(password.utf8.count), nil) == 0 else {
            throw CameraFailure.message("SFTP 登录失败，请检查用户名、密码，以及服务器是否允许密码登录")
        }
        guard let sftp = libssh2_sftp_init(session) else {
            throw CameraFailure.message("服务器未开启 SFTP 文件服务，或当前账号没有访问权限")
        }
        self.session = session; self.sftp = sftp; self.descriptor = descriptor
        established = true
    }

    deinit {
        // Drop the transport before cleanup; no network waits in destruction.
        shutdown(descriptor, SHUT_RDWR)
        _ = libssh2_sftp_shutdown(sftp)
        _ = libssh2_session_free(session)
        close(descriptor)
    }

    private func failure(_ operation: String) -> FileShareFailure {
        let transportError = libssh2_session_last_errno(session)
        if transportError != LIBSSH2_ERROR_SFTP_PROTOCOL {
            // A transport failure must not reuse a previous SFTP status, such
            // as ENOENT from the earlier existence check.
            return FileShareFailure(operation: "SFTP " + operation,
                                    code: transportError == LIBSSH2_ERROR_TIMEOUT ? ETIMEDOUT : EIO)
        }
        let status = libssh2_sftp_last_error(sftp)
        let code: Int32
        switch status {
        case UInt(LIBSSH2_FX_NO_SUCH_FILE), UInt(LIBSSH2_FX_NO_SUCH_PATH): code = ENOENT
        case UInt(LIBSSH2_FX_PERMISSION_DENIED), UInt(LIBSSH2_FX_WRITE_PROTECT): code = EACCES
        case UInt(LIBSSH2_FX_NO_SPACE_ON_FILESYSTEM), UInt(LIBSSH2_FX_QUOTA_EXCEEDED): code = ENOSPC
        case UInt(LIBSSH2_FX_FILE_ALREADY_EXISTS): code = EEXIST
        case UInt(LIBSSH2_FX_NOT_A_DIRECTORY): code = ENOTDIR
        default:
            code = libssh2_session_last_errno(session) == LIBSSH2_ERROR_TIMEOUT ? ETIMEDOUT : EIO
        }
        return FileShareFailure(operation: "SFTP " + operation, code: code)
    }

    private func check(_ result: Int32, _ operation: String) throws {
        if result < 0 { throw failure(operation) }
    }

    func size(_ path: String) throws -> UInt64? {
        try cancellation.check()
        let name = address.path(path)
        var attributes = LIBSSH2_SFTP_ATTRIBUTES()
        let result = libssh2_sftp_stat_ex(sftp, name, UInt32(name.utf8.count), LIBSSH2_SFTP_LSTAT, &attributes)
        if result < 0 {
            let error = failure("读取文件信息")
            if error.code == ENOENT { return nil }
            throw error
        }
        guard attributes.flags & UInt(LIBSSH2_SFTP_ATTR_SIZE) != 0,
              attributes.flags & UInt(LIBSSH2_SFTP_ATTR_PERMISSIONS) != 0,
              attributes.permissions & UInt(LIBSSH2_SFTP_S_IFMT) == UInt(LIBSSH2_SFTP_S_IFREG) else {
            throw CameraFailure.message("SFTP 目标不是普通文件，或服务器没有返回完整文件信息")
        }
        return attributes.filesize
    }

    private func open(_ path: String, flags: UInt) throws -> OpaquePointer {
        try cancellation.check()
        let name = address.path(path)
        guard let handle = libssh2_sftp_open_ex(sftp, name, UInt32(name.utf8.count), flags, 0o600, LIBSSH2_SFTP_OPENFILE) else {
            throw failure("打开文件")
        }
        return handle
    }

    func write(_ file: URL, to path: String) throws {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        let handle = try open(path, flags: UInt(LIBSSH2_FXF_WRITE | LIBSSH2_FXF_CREAT | LIBSSH2_FXF_TRUNC))
        var closed = false
        defer { if !closed { _ = libssh2_sftp_close_handle(handle) } }
        while let data = try input.read(upToCount: 128 * 1024), !data.isEmpty {
            try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                var sent = 0
                while sent < data.count {
                    try cancellation.check()
                    let count = libssh2_sftp_write(handle, bytes.baseAddress!.assumingMemoryBound(to: CChar.self).advanced(by: sent), data.count - sent)
                    if count < 0 { throw failure("写入录像") }
                    guard count > 0, count <= data.count - sent else { throw CameraFailure.message("SFTP 返回无效写入长度") }
                    sent += count
                }
            }
        }
        let sync = libssh2_sftp_fsync(handle)
        // fsync@openssh.com is optional. Successful writes, close, size and
        // rename are still mandatory when the server lacks this extension.
        if sync < 0 && libssh2_sftp_last_error(sftp) != UInt(LIBSSH2_FX_OP_UNSUPPORTED) { throw failure("确认写入") }
        let result = libssh2_sftp_close_handle(handle); closed = true
        try check(result, "关闭文件")
    }

    func digest(_ path: String) throws -> Data {
        let handle = try open(path, flags: UInt(LIBSSH2_FXF_READ))
        defer { _ = libssh2_sftp_close_handle(handle) }
        var hash = SHA256(), bytes = [CChar](repeating: 0, count: 128 * 1024)
        while true {
            try cancellation.check()
            let count = libssh2_sftp_read(handle, &bytes, bytes.count)
            if count < 0 { throw failure("校验录像") }
            if count == 0 { break }
            guard count <= bytes.count else { throw CameraFailure.message("SFTP 返回无效读取长度") }
            bytes.withUnsafeBytes { hash.update(data: Data($0.prefix(count))) }
        }
        return Data(hash.finalize())
    }

    func renameWithoutReplacing(_ source: String, to destination: String) throws {
        try cancellation.check()
        let from = address.path(source), to = address.path(destination)
        // Standard SFTP rename with flags=0. Never use the convenience macro
        // or posix-rename extension: both can replace an existing recording.
        try check(libssh2_sftp_rename_ex(sftp, from, UInt32(from.utf8.count), to, UInt32(to.utf8.count), 0), "保存最终文件")
    }

    func remove(_ path: String) throws {
        try cancellation.check()
        let name = address.path(path)
        let result = libssh2_sftp_unlink_ex(sftp, name, UInt32(name.utf8.count))
        if result < 0 {
            let error = failure("清理测试文件")
            if error.code != ENOENT { throw error }
        }
    }
}
