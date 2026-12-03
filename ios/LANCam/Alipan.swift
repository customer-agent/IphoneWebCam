import Foundation
import CryptoKit
import Security

// Public OAuth clients carry an application ID, never a client secret.
struct AlipanConfiguration {
    let clientID: String
    let redirectURI: String
    static var bundled: Self {
        Self(clientID: Bundle.main.object(forInfoDictionaryKey: "LANCamAlipanClientID") as? String ?? "",
             redirectURI: "lancam-alipan://oauth/callback")
    }
    var isConfigured: Bool {
        !clientID.isEmpty && clientID.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil
    }
}

struct AlipanDestination: Codable, Equatable {
    let accountID: String
    let accountName: String
    let driveID: String
    var folderID: String
    var folderName: String
    var credentialAccount: String { "alipan." + accountID }
    func sameLocation(as other: Self) -> Bool {
        accountID == other.accountID && driveID == other.driveID && folderID == other.folderID
    }
    func validate() throws {
        guard !accountID.isEmpty, !driveID.isEmpty, !folderID.isEmpty else {
            throw CameraFailure.message("请登录阿里云盘并选择上传目录")
        }
    }
}

struct AlipanToken: Codable {
    let accessToken: String
    let expiresAt: Date
    func validAccessToken(now: Date = Date()) throws -> String {
        guard !accessToken.isEmpty, expiresAt.timeIntervalSince(now) > 60 else { throw AlipanFailure.authorization }
        return accessToken
    }
    static func load(account: String) throws -> Self {
        guard let data = Credential.load(account: account).data(using: .utf8),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { throw AlipanFailure.authorization }
        return value
    }
    func save(account: String) throws {
        let data = try JSONEncoder().encode(self)
        try Credential.save(String(decoding: data, as: UTF8.self), account: account)
    }
}

enum AlipanFailure: LocalizedError {
    case authorization, response, network, denied, full, conflict, checkpoint, account, notConfigured
    var errorDescription: String? {
        switch self {
        case .authorization: return "阿里云盘授权已失效或尚未登录，请在设置中重新登录原账号；待传录像已保留"
        case .response: return "阿里云盘返回的确认不完整，已保留手机录像"
        case .network: return "阿里云盘连接中断，请检查网络后重试；待传录像已保留"
        case .denied: return "阿里云盘未授予所需权限，请检查应用权限和所选目录"
        case .full: return "阿里云盘空间不足，已保留手机录像"
        case .conflict: return "云端同名文件无法确认，已保留手机录像；请检查所选目录后重试"
        case .checkpoint: return "上传进度与本地录像不一致，已保留手机录像，请联系项目支持"
        case .account: return "待传录像属于另一账号或目录，请重新登录原账号"
        case .notConfigured: return "此版本尚未开放阿里云盘登录，请等待应用接入完成后的版本"
        }
    }
}

struct AlipanAuthorization {
    let configuration: AlipanConfiguration
    let verifier: String
    let state: String
    init(configuration: AlipanConfiguration = .bundled) throws {
        guard configuration.isConfigured else { throw AlipanFailure.notConfigured }
        self.configuration = configuration
        verifier = try Self.randomString()
        state = try Self.randomString()
    }
    private static func randomString() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw AlipanFailure.response }
        return base64URL(Data(bytes))
    }
    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func challenge(for verifier: String) -> String { base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }
    var url: URL {
        var url = URLComponents(string: "https://openapi.alipan.com/oauth/authorize")!
        url.queryItems = [
            URLQueryItem(name: "client_id", value: configuration.clientID),
            URLQueryItem(name: "redirect_uri", value: configuration.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "user:base,file:all:read,file:all:write"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: Self.challenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]
        return url.url!
    }
    func code(from callback: URL) throws -> String {
        guard let received = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              let expected = URLComponents(string: configuration.redirectURI),
              received.scheme == expected.scheme, received.host == expected.host,
              received.path == expected.path, received.port == nil,
              received.user == nil, received.password == nil, received.fragment == nil else { throw AlipanFailure.authorization }
        let values = received.queryItems ?? []
        func single(_ key: String) -> String? {
            let matches = values.filter { $0.name == key }
            return matches.count == 1 ? matches.first?.value : nil
        }
        guard single("state") == state, !values.contains(where: { $0.name == "error" }),
              let code = single("code"), !code.isEmpty else { throw AlipanFailure.authorization }
        return code
    }
}

struct AlipanDrive {
    let accountID: String
    let accountName: String
    let driveID: String
    let rootID: String
}
struct AlipanFolder { let id: String; let name: String }
struct AlipanFolderPage { let folders: [AlipanFolder]; let nextMarker: String }

// Only opaque IDs and progress are persisted here; tokens and signed URLs are not.
struct AlipanUploadCheckpoint: Codable {
    let fileID: String
    let uploadID: String
    let size: Int64
    let sha1: String
    var nextPart: Int
    var completing: Bool
}

struct AlipanClient {
    static let partSize = 4 * 1024 * 1024
    let session: URLSession
    init(session: URLSession = WebDAVClient.makeSession()) { self.session = session }

    // No redirects, shared cookies, cached credentials or provider response bodies in errors.
    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        do {
            let (data, response) = try await session.compatibleResponse(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw AlipanFailure.response }
            return (data, http)
        } catch is CancellationError { throw CancellationError() }
        catch let error as AlipanFailure { throw error }
        catch { throw AlipanFailure.network }
    }
    private func api(_ path: String, token: String? = nil, body: [String: Any] = [:]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "https://openapi.alipan.com" + path)!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let (data, response) = try await send(request)
        let value = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let code = value?["code"] as? String ?? ""
        if response.statusCode == 401 || ["AccessTokenInvalid", "AccessTokenExpired", "InvalidAccessToken"].contains(code) {
            throw AlipanFailure.authorization
        }
        if ["QuotaExhausted.Drive", "QuotaExhausted", "UserStorageQuotaExhausted"].contains(code) || response.statusCode == 507 { throw AlipanFailure.full }
        if response.statusCode == 403 { throw AlipanFailure.denied }
        if code == "AlreadyExist.File" || response.statusCode == 409 { throw AlipanFailure.conflict }
        guard (200...299).contains(response.statusCode), code.isEmpty,
              let object = value else { throw AlipanFailure.response }
        return object
    }
    private func string(_ value: [String: Any], _ key: String) throws -> String {
        guard let text = value[key] as? String, !text.isEmpty else { throw AlipanFailure.response }
        return text
    }
    func exchange(_ auth: AlipanAuthorization, callback: URL) async throws -> AlipanToken {
        let code = try auth.code(from: callback)
        let value = try await api("/oauth/access_token", body: ["client_id": auth.configuration.clientID,
            "grant_type": "authorization_code", "code": code, "code_verifier": auth.verifier])
        guard (value["token_type"] as? String)?.lowercased() == "bearer",
              let expiry = value["expires_in"] as? Double, expiry > 60, expiry <= 31 * 86400 else { throw AlipanFailure.response }
        return AlipanToken(accessToken: try string(value, "access_token"), expiresAt: Date().addingTimeInterval(expiry))
    }
    func drive(token: AlipanToken) async throws -> AlipanDrive {
        let value = try await api("/adrive/v1.0/user/getDriveInfo", token: token.validAccessToken())
        return AlipanDrive(accountID: try string(value, "user_id"), accountName: value["name"] as? String ?? "阿里云盘用户",
                           driveID: try string(value, "default_drive_id"), rootID: value["folder_id"] as? String ?? "root")
    }
    private func page(target: AlipanDestination, token: AlipanToken, marker: String, type: String) async throws -> [String: Any] {
        try target.validate()
        return try await api("/adrive/v1.0/openFile/list", token: token.validAccessToken(), body: [
            "drive_id": target.driveID, "parent_file_id": target.folderID, "type": type,
            "limit": 100, "marker": marker, "order_by": "name", "order_direction": "ASC"])
    }
    func folders(target: AlipanDestination, token: AlipanToken, marker: String = "") async throws -> AlipanFolderPage {
        let value = try await page(target: target, token: token, marker: marker, type: "folder")
        guard let items = value["items"] as? [[String: Any]] else { throw AlipanFailure.response }
        let folders = try items.map { item -> AlipanFolder in
            guard item["type"] as? String == "folder", item["drive_id"] as? String == target.driveID,
                  item["parent_file_id"] as? String == target.folderID else { throw AlipanFailure.response }
            return AlipanFolder(id: try string(item, "file_id"), name: try string(item, "name"))
        }
        return AlipanFolderPage(folders: folders, nextMarker: value["next_marker"] as? String ?? "")
    }
    func check(target: AlipanDestination, token: AlipanToken) async throws {
        let identity = try await drive(token: token)
        guard identity.accountID == target.accountID else { throw AlipanFailure.account }
        _ = try await folders(target: target, token: token)
    }
    static func digest(_ file: URL) throws -> (size: Int64, sha1: String) {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = Insecure.SHA1(), size: Int64 = 0
        while true {
            try Task.checkCancellation()
            let data = try handle.read(upToCount: partSize) ?? Data()
            if data.isEmpty { break }
            hash.update(data: data); size += Int64(data.count)
        }
        guard size > 0 else { throw AlipanFailure.response }
        return (size, hash.finalize().map { String(format: "%02x", $0) }.joined())
    }
    private func matches(_ value: [String: Any], target: AlipanDestination, name: String,
                         size: Int64, sha1: String, fileID: String? = nil) -> Bool {
        // Hash is computed by the provider: we deliberately do not supply it at create.
        guard value["drive_id"] as? String == target.driveID,
              value["parent_file_id"] as? String == target.folderID,
              value["name"] as? String == name, value["type"] as? String == "file",
              (value["size"] as? NSNumber)?.int64Value == size,
              (value["content_hash"] as? String)?.lowercased() == sha1,
              !(value["file_id"] as? String ?? "").isEmpty,
              fileID == nil || value["file_id"] as? String == fileID,
              value["trashed"] as? Bool != true else { return false }
        if let algorithm = value["content_hash_name"] as? String, algorithm.lowercased() != "sha1" { return false }
        if let status = value["status"] as? String, !["available", "complete"].contains(status) { return false }
        return true
    }
    private func metadata(_ id: String, target: AlipanDestination, token: AlipanToken) async throws -> [String: Any] {
        try await api("/adrive/v1.0/openFile/get", token: token.validAccessToken(), body: ["drive_id": target.driveID, "file_id": id])
    }
    private func confirmExisting(target: AlipanDestination, token: AlipanToken, name: String,
                                 size: Int64, sha1: String) async throws {
        var marker = "", seen = Set<String>()
        repeat {
            guard seen.insert(marker).inserted else { throw AlipanFailure.response }
            let value = try await page(target: target, token: token, marker: marker, type: "file")
            guard let files = value["items"] as? [[String: Any]] else { throw AlipanFailure.response }
            let sameName = files.filter { $0["name"] as? String == name }
            if !sameName.isEmpty {
                guard sameName.count == 1,
                      let id = sameName[0]["file_id"] as? String,
                      matches(try await metadata(id, target: target, token: token), target: target,
                              name: name, size: size, sha1: sha1, fileID: id) else { throw AlipanFailure.conflict }
                return
            }
            marker = value["next_marker"] as? String ?? ""
        } while !marker.isEmpty
        throw AlipanFailure.conflict
    }
    static func uploadURL(_ raw: String) throws -> URL {
        guard let parts = URLComponents(string: raw), parts.scheme == "https", parts.user == nil,
              parts.password == nil, parts.fragment == nil, parts.port == nil || parts.port == 443,
              let host = parts.host?.lowercased(),
              [".aliyundrive.net", ".aliyuncs.com", ".alipan.com"].contains(where: { host.hasSuffix($0) }),
              let url = parts.url else { throw AlipanFailure.response }
        return url
    }
    func upload(_ file: URL, info: SessionInfo, target: AlipanDestination, token: AlipanToken, spool: Spool) async throws {
        try await check(target: target, token: token)
        let fingerprint = try Self.digest(file)
        let name = WebDAVClient.filename(info)
        let checkpointFile = spool.directory(info.id).appendingPathComponent("alipan-upload.json")
        var checkpoint = spool.read(checkpointFile, as: AlipanUploadCheckpoint.self)
        if FileManager.default.fileExists(atPath: checkpointFile.path) && checkpoint == nil { throw AlipanFailure.checkpoint }
        let count = Int((fingerprint.size + Int64(Self.partSize) - 1) / Int64(Self.partSize))
        guard (1...10000).contains(count) else { throw AlipanFailure.response }
        if checkpoint == nil {
            let created: [String: Any]
            do {
                created = try await api("/adrive/v1.0/openFile/create", token: token.validAccessToken(), body: [
                    "drive_id": target.driveID, "parent_file_id": target.folderID, "name": name,
                    "type": "file", "check_name_mode": "refuse", "size": fingerprint.size,
                    "part_info_list": (1...count).map { ["part_number": $0] }])
            } catch AlipanFailure.conflict {
                try await confirmExisting(target: target, token: token, name: name, size: fingerprint.size, sha1: fingerprint.sha1)
                return
            }
            if created["exist"] as? Bool == true {
                try await confirmExisting(target: target, token: token, name: name, size: fingerprint.size, sha1: fingerprint.sha1)
                return
            }
            guard created["rapid_upload"] as? Bool != true,
                  created["drive_id"] as? String == target.driveID,
                  created["parent_file_id"] as? String == target.folderID,
                  created["file_name"] as? String == name else { throw AlipanFailure.response }
            checkpoint = AlipanUploadCheckpoint(fileID: try string(created, "file_id"), uploadID: try string(created, "upload_id"),
                size: fingerprint.size, sha1: fingerprint.sha1, nextPart: 1, completing: false)
            try spool.write(checkpoint!, to: checkpointFile)
        }
        guard var progress = checkpoint, progress.size == fingerprint.size, progress.sha1 == fingerprint.sha1,
              !progress.fileID.isEmpty, !progress.uploadID.isEmpty, (1...count + 1).contains(progress.nextPart) else { throw AlipanFailure.checkpoint }
        if progress.completing {
            let remote = try await metadata(progress.fileID, target: target, token: token)
            if matches(remote, target: target, name: name, size: progress.size, sha1: progress.sha1, fileID: progress.fileID) { return }
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        while progress.nextPart <= count {
            try Task.checkCancellation()
            let number = progress.nextPart
            let value = try await api("/adrive/v1.0/openFile/getUploadUrl", token: token.validAccessToken(), body: [
                "drive_id": target.driveID, "file_id": progress.fileID, "upload_id": progress.uploadID,
                "part_info_list": [["part_number": number]]])
            guard let parts = value["part_info_list"] as? [[String: Any]], parts.count == 1,
                  parts[0]["part_number"] as? Int == number else { throw AlipanFailure.response }
            let url = try Self.uploadURL(try string(parts[0], "upload_url"))
            let offset = Int64(number - 1) * Int64(Self.partSize)
            try handle.seek(toOffset: UInt64(offset))
            let bytes = try handle.read(upToCount: min(Self.partSize, Int(progress.size - offset))) ?? Data()
            guard bytes.count == min(Self.partSize, Int(progress.size - offset)) else { throw AlipanFailure.checkpoint }
            var request = URLRequest(url: url)
            request.httpMethod = "PUT"
            request.httpBody = bytes
            request.setValue(String(bytes.count), forHTTPHeaderField: "Content-Length")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            let (_, response) = try await send(request) // No OAuth header to object storage.
            guard (200...299).contains(response.statusCode) else { throw AlipanFailure.network }
            progress.nextPart += 1
            try spool.write(progress, to: checkpointFile)
        }
        progress.completing = true
        try spool.write(progress, to: checkpointFile)
        _ = try await api("/adrive/v1.0/openFile/complete", token: token.validAccessToken(), body: [
            "drive_id": target.driveID, "file_id": progress.fileID, "upload_id": progress.uploadID])
        let remote = try await metadata(progress.fileID, target: target, token: token)
        guard matches(remote, target: target, name: name, size: progress.size, sha1: progress.sha1, fileID: progress.fileID) else { throw AlipanFailure.response }
    }
}
