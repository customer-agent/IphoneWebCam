import Foundation
import Combine

@MainActor
final class Uploader: ObservableObject {
    @Published var message = "尚未连接上传位置"
    @Published var queuedMB = 0.0
    @Published var pendingSessions = 0
    @Published var freeGB: Double?
    @Published var connected = false
    var onStorageFull: (() -> Void)?
    private var task: Task<Void, Never>?
    private var token = ""
    private let spool: Spool
    private let session: URLSession
    private let webDAVSession: URLSession
    private let password: (String) -> String
    private let smbUpload: (SMBDestination, String, URL, SessionInfo) async throws -> Void
    private let sftpUpload: (SFTPDestination, String, URL, SessionInfo) async throws -> Void
    private let alipanUpload: (AlipanDestination, URL, SessionInfo, Spool) async throws -> Void
    private let assemble: (SessionInfo, Spool) async throws -> URL

    init(spool: Spool = .shared, session: URLSession? = nil, webDAVSession: URLSession? = nil,
         password: @escaping (String) -> String = { Credential.load(account: $0) },
         smbUpload: @escaping (SMBDestination, String, URL, SessionInfo) async throws -> Void = { try await SMBClient(target: $0, password: $1).upload($2, info: $3) },
         sftpUpload: @escaping (SFTPDestination, String, URL, SessionInfo) async throws -> Void = { try await SFTPClient(target: $0, password: $1).upload($2, info: $3) },
         alipanUpload: @escaping (AlipanDestination, URL, SessionInfo, Spool) async throws -> Void = {
             try await AlipanClient().upload($1, info: $2, target: $0, token: AlipanToken.load(account: $0.credentialAccount), spool: $3)
         },
         assemble: @escaping (SessionInfo, Spool) async throws -> URL = { try await MovieAssembler.prepare($0, spool: $1) }) {
        self.spool = spool
        self.session = session ?? Self.makeSession()
        self.webDAVSession = webDAVSession ?? WebDAVClient.makeSession()
        self.password = password
        self.smbUpload = smbUpload
        self.sftpUpload = sftpUpload
        self.assemble = assemble
        self.alipanUpload = alipanUpload
        pendingSessions = spool.sessions().count
    }

    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }

    func start(token: String) {
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard task == nil else { return }
        task = Task { [weak self] in
            var retry: UInt64 = 1
            while !Task.isCancelled {
                guard let self = self else { return }
                do {
                    let didWork = try await self.processNext()
                    retry = 1
                    try await Task.sleep(nanoseconds: didWork ? 100_000_000 : 1_000_000_000)
                } catch is CancellationError {
                    return
                } catch {
                    self.connected = false
                    self.message = "待补传：\(error.localizedDescription)（\(retry) 秒后重试）"
                    try? await Task.sleep(nanoseconds: retry * 1_000_000_000)
                    retry = min(retry * 2, 30)
                }
            }
        }
    }

    func check(endpoint: String, token: String) async throws {
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard self.token.count >= 24 else { throw CameraFailure.message("连接令牌至少 24 个字符") }
        let base = try receiverURL(endpoint)
        let value = try await request(base: base, path: "api/status", method: "GET")
        guard (value["protocol"] as? Int) == 1, (value["service"] as? String) == "LANCam" else {
            throw CameraFailure.message("该地址不是配套的 LANCam 接收服务")
        }
        freeGB = (value["disk_free_bytes"] as? Double).map { $0 / 1e9 }
        connected = true
        message = "Linux 连接成功；\((value["delete_oldest"] as? Bool) == true ? "允许循环覆盖" : "满盘停止，保留已有录像")"
    }

    func checkWebDAV(_ target: WebDAVDestination, password: String) async throws {
        freeGB = nil
        connected = false
        try await WebDAVClient(target: target, password: password, session: webDAVSession).check()
        connected = true
        message = "WebDAV 连接成功，目录读写和重命名已通过测试"
    }

    func checkSMB(_ target: SMBDestination, password: String) async throws {
        freeGB = nil
        connected = false
        try await SMBClient(target: target, password: password).check()
        connected = true
        message = "SMB 连接成功，读写、校验和重命名已通过测试"
    }

    func checkSFTP(_ target: SFTPDestination, password: String) async throws {
        freeGB = nil
        connected = false
        try await SFTPClient(target: target, password: password).check()
        connected = true
        message = "SFTP 连接成功，读写、校验和重命名已通过测试"
    }

    func checkAlipan(_ target: AlipanDestination) async throws {
        freeGB = nil
        connected = false
        try await AlipanClient().check(target: target, token: AlipanToken.load(account: target.credentialAccount))
        connected = true
        message = "阿里云盘账号与目录可访问；录像完成后自动上传，上传时检查写入权限"
    }

    private func request(base: URL, path: String, method: String,
                         json: [String: Any]? = nil, file: URL? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = method
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let result: (Data, URLResponse)
        if let file = file {
            request.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            request.setValue(String(size), forHTTPHeaderField: "Content-Length")
            result = try await session.compatibleResponse(for: request, file: file)
        } else {
            if let json = json {
                request.httpBody = try JSONSerialization.data(withJSONObject: json)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            result = try await session.compatibleResponse(for: request)
        }
        guard let response = result.1 as? HTTPURLResponse else { throw CameraFailure.message("接收端响应无效") }
        let value = (try? JSONSerialization.jsonObject(with: result.0)) as? [String: Any] ?? [:]
        guard (200...299).contains(response.statusCode) else {
            if response.statusCode == 507 { onStorageFull?() }
            let detail = value["error"] as? String ?? "请求失败"
            throw CameraFailure.message("HTTP \(response.statusCode)：\(detail)")
        }
        return value
    }

    func processNext() async throws -> Bool {
        queuedMB = Double(spool.usedBytes) / 1024 / 1024
        let pending = spool.sessions()
        pendingSessions = pending.count
        guard let info = pending.first else { return false }
        if let target = info.alipan {
            guard spool.closed(info.id) != nil else {
                message = "阿里云盘：正在录制，文件完成后自动上传（约 1 分钟一个 MP4）"
                return false
            }
            message = "正在合成完整 MP4，原片段已保留"
            let file = try await assemble(info, spool)
            message = "正在上传完整 MP4 到阿里云盘"
            do { try await alipanUpload(target, file, info, spool) }
            catch {
                if case AlipanFailure.full = error { onStorageFull?() }
                throw error
            }
            try Task.checkCancellation()
            try spool.remove(info.id)
            pendingSessions = spool.sessions().count
            queuedMB = Double(spool.usedBytes) / 1024 / 1024
            connected = true
            message = "完整 MP4 已保存至阿里云盘，大小和 SHA-1 校验通过"
            return true
        }
        if let target = info.sftp {
            guard spool.closed(info.id) != nil else {
                message = "SFTP：正在录制，文件完成后自动上传（约 1 分钟一个 MP4）"
                return false
            }
            let secret = password(target.credentialAccount)
            guard !secret.isEmpty else { throw CameraFailure.message("请在设置中填写该 SFTP 账号的密码以继续补传") }
            message = "正在合成完整 MP4，原片段已保留"
            let file = try await assemble(info, spool)
            message = "正在上传完整 MP4 到 SFTP 目录"
            do { try await sftpUpload(target, secret, file, info) }
            catch {
                if (error as? FileShareFailure)?.isStorageFull == true { onStorageFull?() }
                throw error
            }
            try Task.checkCancellation()
            try spool.remove(info.id)
            pendingSessions = spool.sessions().count
            queuedMB = Double(spool.usedBytes) / 1024 / 1024
            connected = true
            message = "完整 MP4 已保存至 SFTP 目录，文件大小已核对"
            return true
        }
        if let target = info.smb {
            guard spool.closed(info.id) != nil else {
                message = "SMB：正在录制，文件完成后自动上传（约 1 分钟一个 MP4）"
                return false
            }
            let secret = password(target.credentialAccount)
            guard !secret.isEmpty else { throw CameraFailure.message("请在设置中填写该 SMB 账号的密码以继续补传") }
            message = "正在合成完整 MP4，原片段已保留"
            let file = try await assemble(info, spool)
            message = "正在上传完整 MP4 到 SMB 共享"
            do { try await smbUpload(target, secret, file, info) }
            catch {
                if (error as? FileShareFailure)?.isStorageFull == true { onStorageFull?() }
                throw error
            }
            try Task.checkCancellation()
            try spool.remove(info.id)
            pendingSessions = spool.sessions().count
            queuedMB = Double(spool.usedBytes) / 1024 / 1024
            connected = true
            message = "完整 MP4 已保存至 SMB 共享，文件大小已核对"
            return true
        }
        if let target = info.webDAV {
            guard spool.closed(info.id) != nil else {
                message = "WebDAV：正在录制，文件完成后自动上传（约 1 分钟一个 MP4）"
                return false
            }
            let secret = password(target.credentialAccount)
            guard !secret.isEmpty else { throw CameraFailure.message("请在设置中填写该 WebDAV 账号的密码以继续补传") }
            message = "正在合成完整 MP4，原片段已保留"
            let file = try await assemble(info, spool)
            message = "正在上传完整 MP4 到 WebDAV"
            do {
                try await WebDAVClient(target: target, password: secret, session: webDAVSession).upload(file, info: info)
            } catch {
                if (error as? WebDAVFailure)?.status == 507 { onStorageFull?() }
                throw error
            }
            try Task.checkCancellation()
            try spool.remove(info.id)
            pendingSessions = spool.sessions().count
            queuedMB = Double(spool.usedBytes) / 1024 / 1024
            connected = true
            message = "完整 MP4 已保存至 WebDAV，文件大小已核对"
            return true
        }
        guard !token.isEmpty else { return false }
        let base = try receiverURL(info.endpoint)
        let path = "api/sessions/\(info.id)"
        var ack = spool.ack(info.id)
        if !ack.created {
            let response = try await request(base: base, path: path, method: "PUT", json: info.payload)
            if ["complete", "deleted"].contains(response["state"] as? String ?? "") {
                try spool.remove(info.id)
                return true
            }
            ack.created = true
            try spool.saveAck(info.id, ack)
        }
        let file = spool.chunk(info.id, ack.next)
        if FileManager.default.fileExists(atPath: file.path) {
            let response = try await request(base: base, path: path + "/chunks/\(ack.next)", method: "PUT", file: file)
            guard (response["next_index"] as? Int ?? -1) > ack.next else {
                throw CameraFailure.message("服务端没有确认当前分片")
            }
            let old = ack.next
            ack.next += 1
            try spool.saveAck(info.id, ack)
            spool.removeChunk(info.id, old)
            connected = true
            message = "分片已确认保存至 Linux · 当前文件 \(ack.next) 个分片"
            return true
        }
        if let closed = spool.closed(info.id), closed.count == ack.next {
            let result: [String: Any]
            if ack.finishing {
                result = try await request(base: base, path: path, method: "GET")
            } else {
                result = try await request(base: base, path: path + "/finish", method: "POST", json: ["count": closed.count])
                ack.finishing = true
                try spool.saveAck(info.id, ack)
            }
            let state = result["state"] as? String ?? ""
            if ["complete", "deleted"].contains(state) {
                try spool.remove(info.id)
                message = "Linux 已完成一个 MP4 文件"
                return true
            }
            if state == "error" {
                ack.finishing = false
                try spool.saveAck(info.id, ack)
                throw CameraFailure.message(result["error"] as? String ?? "Linux 合并失败，原分片已保留")
            }
            message = "Linux 正在合并 MP4"
        }
        return false
    }
}

// URLSession's async convenience APIs require iOS 15. Bridge its original
// completion APIs so the same acknowledgement/retry logic runs on iOS 13.
private final class RequestCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var cancelled = false

    func install(_ task: URLSessionTask) {
        lock.lock()
        self.task = task
        let shouldCancel = cancelled
        lock.unlock()
        if shouldCancel { task.cancel() }
    }
    func cancel() {
        lock.lock()
        cancelled = true
        let current = task
        lock.unlock()
        current?.cancel()
    }
}

extension URLSession {
    func compatibleResponse(for request: URLRequest, file: URL? = nil) async throws -> (Data, URLResponse) {
        let cancellation = RequestCancellation()
        return try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let completion: @Sendable (Data?, URLResponse?, Error?) -> Void = { data, response, error in
                    if let error = error { continuation.resume(throwing: error) }
                    else if let response = response { continuation.resume(returning: (data ?? Data(), response)) }
                    else { continuation.resume(throwing: URLError(.badServerResponse)) }
                }
                let task: URLSessionTask
                if let file = file {
                    task = self.uploadTask(with: request, fromFile: file, completionHandler: completion)
                } else {
                    task = self.dataTask(with: request, completionHandler: completion)
                }
                cancellation.install(task)
                task.resume()
            }
        }, onCancel: { cancellation.cancel() })
    }
}
