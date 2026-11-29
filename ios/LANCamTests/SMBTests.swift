import XCTest
import CryptoKit
@testable import LANCam

private final class MemoryShare: RemoteFileStore {
    var files: [String: Data] = [:]
    var writes = 0
    var loseRenameReply = false
    var truncateWrite = false
    var failWrite: Int32?
    func size(_ path: String) throws -> UInt64? { files[path].map { UInt64($0.count) } }
    func write(_ file: URL, to path: String) throws {
        writes += 1
        files[path] = try Data(contentsOf: file)
        if truncateWrite { files[path]?.removeLast() }
        if let code = failWrite { throw FileShareFailure(operation: "write", code: code) }
    }
    func digest(_ path: String) throws -> Data {
        guard let value = files[path] else { throw FileShareFailure(operation: "read", code: ENOENT) }
        return Data(SHA256.hash(data: value))
    }
    func renameWithoutReplacing(_ source: String, to destination: String) throws {
        guard files[destination] == nil else { throw FileShareFailure(operation: "rename", code: EEXIST) }
        guard let value = files.removeValue(forKey: source) else { throw FileShareFailure(operation: "rename", code: ENOENT) }
        files[destination] = value
        if loseRenameReply { loseRenameReply = false; throw FileShareFailure(operation: "rename", code: ETIMEDOUT) }
    }
    func remove(_ path: String) throws { files.removeValue(forKey: path) }
}

final class SMBTests: XCTestCase {
    private var root: URL!
    private var file: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        file = root.appendingPathComponent("test.mp4")
        try Data("completed-movie-bytes".utf8).write(to: file)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testAddressesAndEncryptionPolicy() throws {
        let address = try SMBAddress("smb://192.168.31.60:1445/video/录像/", encrypted: false)
        XCTAssertEqual(address.server, "192.168.31.60:1445")
        XCTAssertEqual(address.share, "video")
        XCTAssertEqual(address.path("a.mp4"), "录像/a.mp4")
        XCTAssertEqual(destinationComponents("smb://nas.local/video/录像/a%20b")?.percentEncodedPath,
                       "/video/%E5%BD%95%E5%83%8F/a%20b")
        XCTAssertEqual(try webDAVURL("https://nas.local/video/录像/").path, "/video/录像")
        XCTAssertNoThrow(try SMBAddress("smb://nas.local/share", encrypted: false))
        XCTAssertNoThrow(try SMBAddress("smb://nas.example.com/share", encrypted: true))
        for value in ["smb://nas.example.com/share", "smb://192.168.1.2", "smb://user:pw@192.168.1.2/share",
                      "smb://192.168.1.2/share/../private", "smb://192.168.1.2/share/%2e%2e/private",
                      "smb://192.168.1.2/share/a%2fb", "smb://192.168.1.2/share/a%5cb",
                      "smb://192.168.1.2/share/%00", "smb://192.168.1.2:0/share", "smb://192.168.1.2/share?x=1"] {
            XCTAssertThrowsError(try SMBAddress(value, encrypted: false), value)
        }
    }

    func testOldSettingsAndQueueKeepTheirOriginalDestination() throws {
        let old = CameraSettings()
        let restored = try JSONDecoder().decode(CameraSettings.self, from: JSONEncoder().encode(old))
        XCTAssertNil(restored.smb)
        XCTAssertFalse(restored.usesCompleteFiles)
        var settings = CameraSettings()
        let target = SMBDestination(url: "smb://nas.local/video", username: "camera")
        settings.smb = target; settings.uploadDestination = .smb
        let item = SessionInfo(id: UUID().uuidString, endpoint: target.url, startedAt: "2026-11-29T00:00:00Z",
                               width: 64, height: 96, fps: 10, smb: target)
        XCTAssertNoThrow(try settings.validateDestination(pending: [item]))
        XCTAssertEqual(settings.effectiveFileMinutes, 1)
        settings.smb?.username = "someone-else"
        XCTAssertThrowsError(try settings.validateDestination(pending: [item]))
        settings.uploadDestination = .receiver
        settings.serverURL = "http://192.168.1.2:8080"
        XCTAssertThrowsError(try settings.validateDestination(pending: [item]))
        let encoded = try JSONEncoder().encode(item)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("password"))
        XCTAssertEqual(try JSONDecoder().decode(SessionInfo.self, from: encoded).smb, target)
    }

    func testProbeChecksReadbackAndCleansUpOnlyItsOwnFiles() throws {
        let store = MemoryShare()
        store.files["existing.mp4"] = Data([1, 2, 3])
        try FileSharePublishing.check(store: store)
        XCTAssertEqual(store.files, ["existing.mp4": Data([1, 2, 3])])
    }

    func testLostRenameReplyIsRecoveredByReadbackWithoutReuploading() throws {
        let store = MemoryShare(); store.loseRenameReply = true
        XCTAssertThrowsError(try FileSharePublishing.upload(file, name: "movie.mp4", store: store))
        XCTAssertEqual(store.files.count, 1)
        try FileSharePublishing.upload(file, name: "movie.mp4", store: store)
        XCTAssertEqual(store.writes, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testSameSizeCollisionIsNotAcknowledgedOrOverwritten() throws {
        let store = MemoryShare()
        let existing = Data(repeating: 9, count: try Data(contentsOf: file).count)
        store.files["movie.mp4"] = existing
        XCTAssertThrowsError(try FileSharePublishing.upload(file, name: "movie.mp4", store: store))
        XCTAssertEqual(store.files["movie.mp4"], existing)
        XCTAssertEqual(store.writes, 0)
    }

    func testTruncatedUploadNeverBecomesFinal() throws {
        let store = MemoryShare(); store.truncateWrite = true
        XCTAssertThrowsError(try FileSharePublishing.upload(file, name: "movie.mp4", store: store))
        XCTAssertNil(store.files["movie.mp4"])
        store.truncateWrite = false
        try FileSharePublishing.upload(file, name: "movie.mp4", store: store)
        XCTAssertEqual(store.files["movie.mp4"], try Data(contentsOf: file))
        XCTAssertNil(store.files["movie.mp4.uploading"])
    }

    @MainActor
    func testUploaderKeepsOpenFilesAndDeletesOnlyAfterConfirmedUpload() async throws {
        let spool = Spool(root: root.appendingPathComponent("spool"))
        let target = SMBDestination(url: "smb://nas.local/video", username: "camera")
        let info = SessionInfo(id: UUID().uuidString, endpoint: target.url, startedAt: "2026-11-29T00:00:00Z",
                               width: 64, height: 96, fps: 10, smb: target)
        try spool.create(info)
        try Data("chunk".utf8).write(to: spool.chunk(info.id, 0))
        let store = MemoryShare()
        let file = self.file!
        let uploader = Uploader(spool: spool, password: { _ in "test" },
            smbUpload: { _, _, file, info in try FileSharePublishing.upload(file, name: WebDAVClient.filename(info), store: store) },
            assemble: { _, _ in file })
        let waiting = try await uploader.processNext()
        XCTAssertFalse(waiting)
        XCTAssertEqual(store.writes, 0)
        try spool.close(info.id, count: 1)
        store.failWrite = ENOSPC
        var full = false; uploader.onStorageFull = { full = true }
        do { _ = try await uploader.processNext(); XCTFail("Must retain full-storage failure") } catch {}
        XCTAssertTrue(full)
        XCTAssertEqual(spool.sessions().count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: spool.chunk(info.id, 0).path))
        store.failWrite = nil
        let completed = try await uploader.processNext()
        XCTAssertTrue(completed)
        XCTAssertEqual(spool.sessions().count, 0)
    }

    @MainActor
    func testCancellationKeepsQueueForNextLaunch() async throws {
        let spool = Spool(root: root.appendingPathComponent("spool"))
        let target = SMBDestination(url: "smb://nas.local/video", username: "camera")
        let info = SessionInfo(id: UUID().uuidString, endpoint: target.url, startedAt: "2026-11-29T00:00:00Z",
                               width: 64, height: 96, fps: 10, smb: target)
        try spool.create(info); try spool.close(info.id, count: 1)
        let file = self.file!
        let uploader = Uploader(spool: spool, password: { _ in "test" },
                                smbUpload: { _, _, _, _ in throw CancellationError() }, assemble: { _, _ in file })
        do { _ = try await uploader.processNext(); XCTFail("Cancelled") } catch is CancellationError {} catch { XCTFail("\(error)") }
        XCTAssertEqual(spool.sessions().count, 1)
    }
}
