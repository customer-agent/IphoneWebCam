import Foundation

enum UploadDestination: String, Codable { case receiver, webDAV, smb }

struct WebDAVDestination: Codable, Equatable {
    var id = UUID().uuidString.lowercased()
    var url = ""
    var username = ""
    var credentialAccount: String { "webdav." + id }
}

func webDAVURL(_ raw: String) throws -> URL {
    guard var components = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
          components.query == nil, components.fragment == nil,
          components.user == nil, components.password == nil,
          !components.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
        throw CameraFailure.message("请输入 WebDAV 目录地址；用户名和密码请填在独立输入框")
    }
    var origin = components
    origin.path = ""
    _ = try receiverURL(origin.string ?? "") // Same HTTPS / private-LAN HTTP policy.
    if !components.path.hasSuffix("/") { components.path += "/" }
    guard let url = components.url else { throw CameraFailure.message("WebDAV 地址无效") }
    return url
}

struct WebDAVFailure: LocalizedError {
    let status: Int
    var errorDescription: String? {
        let detail: String
        switch status {
        case 301...399: detail = "地址发生跳转，请填写最终的 WebDAV 目录地址"
        case 401: detail = "用户名或密码不正确，请检查 NAS 账号或应用专用密码"
        case 403: detail = "没有目录的读写权限"
        case 404, 409: detail = "目录不存在，请先在 NAS 上创建目录并检查地址"
        case 405, 501: detail = "服务不支持所需的 WebDAV 操作，请确认填写的是 WebDAV 地址"
        case 412: detail = "同名文件已存在，已保留手机副本"
        case 423: detail = "文件被锁定，稍后重试"
        case 507: detail = "目标存储空间不足，已保留手机录像"
        default: detail = "上传未完成，已保留手机录像"
        }
        return "WebDAV HTTP \(status)：\(detail)"
    }
}

// A redirect must never send credentials or video to a different URL. Users
// can correct a reverse proxy's canonical URL in Settings instead.
final class WebDAVSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct WebDAVClient {
    let target: WebDAVDestination
    let password: String
    let session: URLSession

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 900
        config.waitsForConnectivity = false
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config, delegate: WebDAVSessionDelegate(), delegateQueue: nil)
    }

    private func send(_ url: URL, method: String, file: URL? = nil, body: Data? = nil,
                      headers: [String: String] = [:]) async throws -> HTTPURLResponse {
        guard !target.username.isEmpty, !target.username.contains(":"), !password.isEmpty else {
            throw CameraFailure.message("请填写 WebDAV 用户名和密码")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Basic " + Data((target.username + ":" + password).utf8).base64EncodedString(),
                         forHTTPHeaderField: "Authorization")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        if let file = file {
            let size = try Self.size(file)
            request.setValue(String(size), forHTTPHeaderField: "Content-Length")
            request.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
        } else if let body = body {
            request.httpBody = body
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        }
        let (_, response) = try await session.compatibleResponse(for: request, file: file)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return http
    }

    private func require(_ response: HTTPURLResponse, codes: [Int]) throws {
        guard codes.contains(response.statusCode) else { throw WebDAVFailure(status: response.statusCode) }
    }

    private func length(_ url: URL) async throws -> Int64? {
        let response = try await send(url, method: "HEAD")
        if response.statusCode == 404 { return nil }
        try require(response, codes: [200])
        guard let text = response.value(forHTTPHeaderField: "Content-Length"),
              let size = Int64(text), size >= 0 else {
            throw CameraFailure.message("WebDAV 未返回文件大小，无法确认上传，手机副本已保留")
        }
        return size
    }

    private func verify(_ url: URL, size: Int64) async throws {
        guard try await length(url) == size else {
            throw CameraFailure.message("WebDAV 文件大小未确认，手机副本已保留并将重试")
        }
    }

    private func move(_ source: URL, to destination: URL) async throws {
        let response = try await send(source, method: "MOVE", headers: [
            "Destination": destination.absoluteString, "Overwrite": "F"
        ])
        try require(response, codes: [201, 204])
    }

    private func removeProbe(_ url: URL) async throws {
        try require(try await send(url, method: "DELETE"), codes: [200, 204, 404])
    }

    // Exercise the same write/read/rename operations required for recordings.
    // Only these two randomly named connection-test files may be deleted.
    func check() async throws {
        let base = try webDAVURL(target.url)
        let name = "LANCam-connection-test-" + UUID().uuidString.lowercased()
        let temporary = base.appendingPathComponent(name + ".uploading")
        let final = base.appendingPathComponent(name + ".tmp")
        let body = Data("LANCam WebDAV connection test".utf8)
        do {
            try require(try await send(temporary, method: "PUT", body: body,
                                      headers: ["If-None-Match": "*"]), codes: [201, 204])
            try await verify(temporary, size: Int64(body.count))
            try await move(temporary, to: final)
            try await verify(final, size: Int64(body.count))
            try await removeProbe(final)
        } catch {
            try? await removeProbe(temporary)
            try? await removeProbe(final)
            throw error
        }
    }

    static func size(_ file: URL) throws -> Int64 {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 else { throw CameraFailure.message("待上传视频为空，已保留原片段") }
        return Int64(size)
    }

    static func filename(_ info: SessionInfo) -> String {
        let date = info.startedAt.filter { $0.isNumber || $0 == "T" || $0 == "Z" }
        return "LANCam-\(date)-\(info.id).mp4"
    }

    func upload(_ file: URL, info: SessionInfo) async throws {
        let base = try webDAVURL(target.url)
        let final = base.appendingPathComponent(Self.filename(info))
        let temporary = base.appendingPathComponent(Self.filename(info) + ".uploading")
        let size = try Self.size(file)
        // Covers a lost MOVE response or a restart after the remote commit.
        if let existing = try await length(final) {
            guard existing == size else {
                throw CameraFailure.message("WebDAV 同名文件大小不同，未覆盖；手机副本已保留")
            }
            return
        }
        try require(try await send(temporary, method: "PUT", file: file), codes: [200, 201, 204])
        try await verify(temporary, size: size)
        try await move(temporary, to: final)
        try await verify(final, size: size)
    }
}
