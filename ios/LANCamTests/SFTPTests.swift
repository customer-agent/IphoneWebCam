import XCTest
@testable import LANCam

final class SFTPTests: XCTestCase {
    func testAddressesKeepUnicodeAndRejectAmbiguousPaths() throws {
        let address = try SFTPAddress("sftp://nas.example.com:2222/video/录像/")
        XCTAssertEqual(address.host, "nas.example.com")
        XCTAssertEqual(address.port, 2222)
        XCTAssertEqual(address.path("movie.mp4"), "/video/录像/movie.mp4")
        XCTAssertEqual(try SFTPAddress("sftp://nas.local/").path("a"), "/a")
        XCTAssertEqual(try SFTPAddress("sftp://[::1]:2222/video/").host, "::1")
        for raw in ["ftp://nas.local/video", "sftp://nas.local", "sftp://user:pass@nas.local/video",
                    "sftp://nas.local:0/video", "sftp://nas.local/video/../private", "sftp://nas.local/video/%2e%2e/",
                    "sftp://nas.local/video/a%2fb", "sftp://nas.local/video/a%5cb", "sftp://nas.local/video/%00",
                    "sftp://nas.local/video?secret=1", "sftp://nas.local/video#secret"] {
            XCTAssertThrowsError(try SFTPAddress(raw), raw)
        }
    }

    func testHostKeyRequiresExplicitTrustAndRejectsChanges() throws {
        let key = Data("server-host-key-a".utf8)
        var target = SFTPDestination(url: "sftp://nas.local/video/", username: "camera")
        let expected = SFTPHostTrust.fingerprint(key)
        XCTAssertTrue(expected.hasPrefix("SHA256:"))
        XCTAssertEqual(expected.count, 50)
        XCTAssertThrowsError(try SFTPHostTrust.verify(key, target: target)) { error in
            let challenge = error as? SFTPHostKeyChallenge
            XCTAssertEqual(challenge?.target, target)
            XCTAssertEqual(challenge?.fingerprint, expected)
        }
        target.hostKeySHA256 = expected
        XCTAssertNoThrow(try target.validate())
        XCTAssertNoThrow(try SFTPHostTrust.verify(key, target: target))
        XCTAssertThrowsError(try SFTPHostTrust.verify(Data("changed-host-key".utf8), target: target)) { error in
            XCTAssertFalse(error is SFTPHostKeyChallenge, "A changed key must never become a first-use trust prompt")
        }
        XCTAssertThrowsError(try SFTPHostTrust.verify(Data(), target: target))
        target.hostKeySHA256 = "SHA256:invalid"
        XCTAssertThrowsError(try target.validate())
    }

    func testPendingQueueBindsAccountPathAndHostKeyWithoutPassword() throws {
        var settings = CameraSettings()
        let target = SFTPDestination(url: "sftp://nas.local/video", username: "camera",
                                     hostKeySHA256: SFTPHostTrust.fingerprint(Data("host".utf8)))
        settings.uploadDestination = .sftp; settings.sftp = target
        let item = SessionInfo(id: "sftp-queue", endpoint: target.url, startedAt: "2026-11-29T00:00:00Z",
                               width: 64, height: 96, fps: 10, sftp: target)
        XCTAssertNoThrow(try settings.validateDestination(pending: [item]))
        XCTAssertEqual(settings.effectiveFileMinutes, 1)
        for change in [0, 1, 2] {
            settings.sftp = target
            if change == 0 { settings.sftp?.username = "other" }
            if change == 1 { settings.sftp?.url = "sftp://another.local/video" }
            if change == 2 { settings.sftp?.hostKeySHA256 = nil }
            XCTAssertThrowsError(try settings.validateDestination(pending: [item]))
        }
        settings.uploadDestination = .webDAV
        settings.webDAV = WebDAVDestination(url: "https://nas.local/video", username: "camera")
        XCTAssertThrowsError(try settings.validateDestination(pending: [item]))
        let encoded = try JSONEncoder().encode(item)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("password"))
        XCTAssertEqual(try JSONDecoder().decode(SessionInfo.self, from: encoded).sftp, target)
        let old = Data(#"{"id":"old","endpoint":"http://192.168.1.2:8080","startedAt":"2026-11-29T00:00:00Z","width":64,"height":96,"fps":10}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(SessionInfo.self, from: old).sftp)
    }

    @MainActor
    func testUploaderWaitsForCompletionAndRetainsMediaUntilSuccessfulRetry() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let spool = Spool(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = SFTPDestination(url: "sftp://nas.local/video", username: "camera")
        let info = SessionInfo(id: "sftp-transfer", endpoint: target.url, startedAt: "2026-11-29T00:00:00Z",
                               width: 64, height: 96, fps: 10, sftp: target)
        try spool.create(info)
        let data = Data("finished-movie".utf8)
        try data.write(to: spool.chunk(info.id, 0))
        var mode: Int32 = EACCES, sends = 0, stopped = false
        let uploader = Uploader(spool: spool, password: { account in
            XCTAssertEqual(account, target.credentialAccount); return "test-secret"
        }, sftpUpload: { snapshot, password, file, item in
            sends += 1
            XCTAssertEqual(snapshot, target)
            XCTAssertEqual(password, "test-secret")
            XCTAssertEqual(try Data(contentsOf: file), data)
            XCTAssertEqual(spool.sessions().count, 1)
            if mode != 0 { throw FileShareFailure(operation: "SFTP test", code: mode) }
        }, assemble: { item, queue in queue.chunk(item.id, 0) })
        uploader.onStorageFull = { stopped = true }
        let waiting = try await uploader.processNext()
        XCTAssertFalse(waiting); XCTAssertEqual(sends, 0)
        try spool.close(info.id, count: 1)
        for failure in [EACCES, ETIMEDOUT, ENOSPC] {
            mode = failure
            do { _ = try await uploader.processNext(); XCTFail("Expected error") } catch {}
            XCTAssertEqual(spool.sessions().count, 1)
            XCTAssertEqual(try Data(contentsOf: spool.chunk(info.id, 0)), data)
        }
        XCTAssertTrue(stopped)
        mode = 0
        let uploaded = try await uploader.processNext()
        XCTAssertTrue(uploaded)
        XCTAssertTrue(spool.sessions().isEmpty)
        XCTAssertEqual(uploader.pendingSessions, 0)
    }

    @MainActor
    func testCancellationAfterTransferKeepsOriginals() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let spool = Spool(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = SFTPDestination(url: "sftp://nas.local/video", username: "camera")
        let info = SessionInfo(id: "sftp-cancel", endpoint: target.url, startedAt: "2026-11-29T00:00:00Z",
                               width: 64, height: 96, fps: 10, sftp: target)
        try spool.create(info)
        try Data([1, 2, 3]).write(to: spool.chunk(info.id, 0))
        try spool.close(info.id, count: 1)
        let uploader = Uploader(spool: spool, password: { _ in "secret" },
            sftpUpload: { _, _, _, _ in withUnsafeCurrentTask { $0?.cancel() } },
            assemble: { item, queue in queue.chunk(item.id, 0) })
        let task = Task { try await uploader.processNext() }
        do { _ = try await task.value; XCTFail("Expected cancellation") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(spool.sessions().count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: spool.chunk(info.id, 0).path))
    }
}
