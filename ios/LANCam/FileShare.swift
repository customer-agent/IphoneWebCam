import Foundation
import CryptoKit

struct FileShareFailure: LocalizedError {
    let operation: String
    let code: Int32
    var isStorageFull: Bool { code == ENOSPC || code == EDQUOT }
    var errorDescription: String? {
        let detail: String
        switch code {
        case EACCES, EPERM: detail = "账号、密码或目录权限不正确"
        case ENOENT, ENOTDIR: detail = "共享或目录不存在，请先在服务器创建"
        case ENOSPC, EDQUOT: detail = "服务器空间或账号配额不足"
        case EEXIST: detail = "同名文件已存在，未覆盖已有录像"
        case ETIMEDOUT: detail = "连接超时，请检查网络和服务器地址"
        case ECONNREFUSED, ENETUNREACH, EHOSTUNREACH: detail = "无法连接服务器，请检查地址、端口和网络"
        default: detail = "服务器操作失败（\(code)），本地录像已保留"
        }
        return "\(operation)：\(detail)"
    }
}

// A single connection is confined to a worker queue. Every network operation
// has a protocol timeout and each data block observes cancellation/deadline.
final class TransferCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private let deadline = Date().addingTimeInterval(900)
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    func check() throws {
        lock.lock(); let stopped = cancelled; lock.unlock()
        if stopped { throw CancellationError() }
        if Date() >= deadline { throw FileShareFailure(operation: "上传", code: ETIMEDOUT) }
    }
}

private let fileShareQueue = DispatchQueue(label: "LANCam.file-share", qos: .utility)

func onFileShareQueue<T>(_ operation: @escaping (TransferCancellation) throws -> T) async throws -> T {
    let cancellation = TransferCancellation()
    return try await withTaskCancellationHandler(operation: {
        try await withCheckedThrowingContinuation { continuation in
            fileShareQueue.async {
                do {
                    try cancellation.check()
                    let result = try operation(cancellation)
                    try cancellation.check()
                    continuation.resume(returning: result)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }, onCancel: { cancellation.cancel() })
}

protocol RemoteFileStore {
    func size(_ path: String) throws -> UInt64?
    func write(_ file: URL, to path: String) throws
    func digest(_ path: String) throws -> Data
    func renameWithoutReplacing(_ source: String, to destination: String) throws
    func remove(_ path: String) throws
}

enum FileSharePublishing {
    static func digest(_ file: URL) throws -> Data {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var hash = SHA256()
        while let data = try input.read(upToCount: 256 * 1024), !data.isEmpty { hash.update(data: data) }
        return Data(hash.finalize())
    }

    static func upload(_ file: URL, name: String, store: RemoteFileStore) throws {
        let expected = UInt64(try WebDAVClient.size(file))
        if let size = try store.size(name) {
            // A lost rename reply may leave a finished file. Read it back on
            // retry; equal length alone must not acknowledge someone else's file.
            guard size == expected, try store.digest(name) == digest(file) else {
                throw CameraFailure.message("服务器已有同名但内容不同的文件；未覆盖，手机录像已保留")
            }
            return
        }
        let temporary = name + ".uploading"
        try store.write(file, to: temporary)
        guard try store.size(temporary) == expected else {
            throw CameraFailure.message("临时文件大小不完整；手机录像已保留，稍后重新上传")
        }
        try store.renameWithoutReplacing(temporary, to: name)
        guard try store.size(name) == expected else {
            throw CameraFailure.message("服务器未确认最终文件完整；手机录像已保留")
        }
    }

    static func check(store: RemoteFileStore) throws {
        let name = ".lancam-test-" + UUID().uuidString.lowercased()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try Data((UUID().uuidString + " LANCam connection test").utf8).write(to: file, options: .atomic)
        defer {
            try? FileManager.default.removeItem(at: file)
            try? store.remove(name + ".uploading")
            try? store.remove(name)
        }
        try upload(file, name: name, store: store)
        guard try store.digest(name) == digest(file) else { throw CameraFailure.message("连接测试文件校验失败") }
        try store.remove(name)
        guard try store.size(name) == nil else { throw CameraFailure.message("连接测试文件未能清理，请检查删除权限") }
    }
}
