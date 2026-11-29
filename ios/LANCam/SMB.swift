import Foundation
import CryptoKit
import CSMB2

struct SMBDestination: Codable, Equatable {
    var id = UUID().uuidString.lowercased()
    var url = ""
    var username = ""
    var domain = ""
    var encrypted = false
    var credentialAccount: String { "smb." + id }

    func validate() throws {
        _ = try SMBAddress(url, encrypted: encrypted)
        guard !username.isEmpty, !username.contains("\0"), !domain.contains("\0"),
              username.rangeOfCharacter(from: .newlines) == nil,
              domain.rangeOfCharacter(from: .newlines) == nil else {
            throw CameraFailure.message("请填写有效的 SMB 用户名；域可留空")
        }
    }
}

struct SMBAddress {
    let server: String
    let share: String
    let directory: String

    init(_ raw: String, encrypted: Bool) throws {
        guard var parts = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "smb", let host = parts.host, !host.isEmpty,
              !host.contains("%"), !host.contains("\0"),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.port == nil || (1...65535).contains(parts.port!),
              parts.url != nil else {
            throw CameraFailure.message("请输入 SMB 共享地址，如 smb://192.168.1.10/video/录像/")
        }
        let encoded = parts.percentEncodedPath.lowercased()
        let elements = parts.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let share = elements.first, !encoded.contains("%2f"), !encoded.contains("%5c"),
              !parts.path.contains("\\"), !parts.path.contains("\0"),
              elements.allSatisfy({ $0 != "." && $0 != ".." && $0.rangeOfCharacter(from: .controlCharacters) == nil }) else {
            throw CameraFailure.message("SMB 地址需要共享名称；目录不能含有 .、.. 或反斜杠")
        }
        if !encrypted {
            // Signing authenticates messages; it does not hide video contents.
            // Require SMB 3 encryption outside the same explicit LAN policy as HTTP.
            parts.scheme = "http"; parts.path = ""
            guard let origin = parts.url, (try? receiverURL(origin.absoluteString)) != nil else {
                throw CameraFailure.message("未加密 SMB 仅允许局域网 IPv4 或 .local 地址；其他地址请开启 SMB 3 加密")
            }
        }
        self.server = host + ":" + String(parts.port ?? 445)
        self.share = share
        self.directory = elements.dropFirst().joined(separator: "/")
    }

    func path(_ name: String) -> String { directory.isEmpty ? name : directory + "/" + name }
}

struct SMBClient {
    let target: SMBDestination
    let password: String

    func check() async throws {
        try await onFileShareQueue { cancellation in
            let store = try SMBConnection(target: target, password: password, cancellation: cancellation)
            try FileSharePublishing.check(store: store)
        }
    }

    func upload(_ file: URL, info: SessionInfo) async throws {
        try await onFileShareQueue { cancellation in
            let store = try SMBConnection(target: target, password: password, cancellation: cancellation)
            try FileSharePublishing.upload(file, name: WebDAVClient.filename(info), store: store)
        }
    }
}

// libsmb2 7.0.0 is built from pinned sources as a separate dynamic framework.
// All use of a context stays on one worker queue, never the main/capture queue.
private final class SMBConnection: RemoteFileStore {
    private let context: OpaquePointer
    private let address: SMBAddress
    private let cancellation: TransferCancellation

    init(target: SMBDestination, password: String, cancellation: TransferCancellation) throws {
        try target.validate()
        guard !password.isEmpty, !password.contains("\0") else { throw CameraFailure.message("请填写有效的 SMB 密码") }
        address = try SMBAddress(target.url, encrypted: target.encrypted)
        self.cancellation = cancellation
        guard let context = smb2_init_context() else { throw CameraFailure.message("无法创建 SMB 连接") }
        smb2_set_timeout(context, 20)
        smb2_set_security_mode(context, UInt16(SMB2_NEGOTIATE_SIGNING_ENABLED | SMB2_NEGOTIATE_SIGNING_REQUIRED))
        smb2_set_sign(context, 1)
        smb2_set_seal(context, target.encrypted ? 1 : 0)
        smb2_set_authentication(context, Int32(SMB2_SEC_NTLMSSP.rawValue))
        smb2_set_user(context, target.username)
        smb2_set_password(context, password)
        smb2_set_domain(context, target.domain)
        let result = smb2_connect_share(context, address.server, address.share, target.username)
        if result < 0 {
            let status = UInt32(bitPattern: smb2_get_nterror(context))
            let authenticationFailed = [UInt32(SMB2_STATUS_LOGON_FAILURE), UInt32(SMB2_STATUS_ACCESS_DENIED),
                                        UInt32(SMB2_STATUS_WRONG_PASSWORD), UInt32(SMB2_STATUS_ACCOUNT_DISABLED),
                                        UInt32(SMB2_STATUS_PASSWORD_EXPIRED)].contains(status)
            smb2_destroy_context(context)
            throw FileShareFailure(operation: "SMB 登录（需支持签名" + (target.encrypted ? "及加密）" : "）"),
                                   code: authenticationFailed ? EACCES : -result)
        }
        self.context = context
    }

    deinit { smb2_destroy_context(context) }

    private func openFailure(_ operation: String) -> FileShareFailure {
        let status = UInt32(bitPattern: smb2_get_nterror(context))
        let code: Int32
        switch status {
        case UInt32(SMB2_STATUS_DISK_FULL), UInt32(SMB2_STATUS_QUOTA_EXCEEDED): code = ENOSPC
        case UInt32(SMB2_STATUS_OBJECT_NAME_NOT_FOUND), UInt32(SMB2_STATUS_OBJECT_PATH_NOT_FOUND): code = ENOENT
        default: code = EACCES
        }
        return FileShareFailure(operation: "SMB " + operation, code: code)
    }

    private func check(_ result: Int32, _ operation: String) throws {
        if result < 0 {
            let status = UInt32(bitPattern: smb2_get_nterror(context))
            let full = status == UInt32(SMB2_STATUS_DISK_FULL) || status == UInt32(SMB2_STATUS_QUOTA_EXCEEDED)
            throw FileShareFailure(operation: "SMB " + operation, code: full ? ENOSPC : -result)
        }
    }

    func size(_ path: String) throws -> UInt64? {
        try cancellation.check()
        var value = smb2_stat_64()
        let result = smb2_stat(context, address.path(path), &value)
        if result == -ENOENT { return nil }
        try check(result, "读取文件信息")
        guard value.smb2_type == SMB2_TYPE_FILE else { throw CameraFailure.message("SMB 目标不是普通文件") }
        return value.smb2_size
    }

    func write(_ file: URL, to path: String) throws {
        try cancellation.check()
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        guard let handle = smb2_open(context, address.path(path), O_WRONLY | O_CREAT | O_TRUNC) else {
            throw openFailure("创建临时文件")
        }
        var closed = false
        defer { if !closed { _ = smb2_close(context, handle) } }
        let block = Int(min(smb2_get_max_write_size(context), 256 * 1024))
        guard block > 0 else { throw CameraFailure.message("SMB 服务器未提供有效的写入大小") }
        var offset: UInt64 = 0
        while let data = try input.read(upToCount: block), !data.isEmpty {
            try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                var sent = 0
                while sent < data.count {
                    try cancellation.check()
                    let count = smb2_pwrite(context, handle, bytes.baseAddress!.assumingMemoryBound(to: UInt8.self).advanced(by: sent),
                                           UInt32(data.count - sent), offset)
                    try check(count, "写入录像")
                    guard count > 0, Int(count) <= data.count - sent else { throw CameraFailure.message("SMB 返回无效写入长度") }
                    sent += Int(count); offset += UInt64(count)
                }
            }
        }
        try check(smb2_fsync(context, handle), "确认写入")
        let result = smb2_close(context, handle); closed = true
        try check(result, "关闭文件")
    }

    func digest(_ path: String) throws -> Data {
        try cancellation.check()
        guard let handle = smb2_open(context, address.path(path), O_RDONLY) else {
            throw openFailure("读取校验文件")
        }
        defer { _ = smb2_close(context, handle) }
        var hash = SHA256(), offset: UInt64 = 0
        var bytes = [UInt8](repeating: 0, count: Int(min(smb2_get_max_read_size(context), 256 * 1024)))
        guard !bytes.isEmpty else { throw CameraFailure.message("SMB 服务器未提供有效的读取大小") }
        while true {
            try cancellation.check()
            let count = smb2_pread(context, handle, &bytes, UInt32(bytes.count), offset)
            try check(count, "校验录像")
            if count == 0 { break }
            guard Int(count) <= bytes.count else { throw CameraFailure.message("SMB 返回无效读取长度") }
            hash.update(data: Data(bytes.prefix(Int(count)))); offset += UInt64(count)
        }
        return Data(hash.finalize())
    }

    func renameWithoutReplacing(_ source: String, to destination: String) throws {
        try cancellation.check()
        // Upstream smb2_new_name_async sets replace_if_exist = 0.
        try check(smb2_rename(context, address.path(source), address.path(destination)), "保存最终文件")
    }

    func remove(_ path: String) throws {
        try cancellation.check()
        let result = smb2_unlink(context, address.path(path))
        if result != -ENOENT { try check(result, "清理测试文件") }
    }
}
