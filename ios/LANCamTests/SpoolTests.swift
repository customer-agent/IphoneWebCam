import XCTest
@testable import LANCam

final class SpoolTests: XCTestCase {
    private var root: URL!
    private var spool: Spool!
    private var info: SessionInfo!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        spool = Spool(root: root)
        info = SessionInfo(id: UUID().uuidString.lowercased(), endpoint: "http://192.168.1.10:8080",
                           startedAt: "2026-09-10T00:00:00Z", width: 720, height: 1280, fps: 15)
        try spool.create(info)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func ready(_ index: Int, content: String) throws {
        try Data(content.utf8).write(to: spool.temporaryChunk(info.id, index))
        try spool.commitChunk(info.id, index)
    }

    func testAnUnfinishedFileDoesNotBecomeUploadable() throws {
        try Data("unfinished".utf8).write(to: spool.temporaryChunk(info.id, 0))
        XCTAssertFalse(FileManager.default.fileExists(atPath: spool.chunk(info.id, 0).path))
        try spool.commitChunk(info.id, 0)
        XCTAssertEqual(try Data(contentsOf: spool.chunk(info.id, 0)), Data("unfinished".utf8))
    }

    func testRestartPreservesAcknowledgedPrefixAndRecoversRemainingFiles() throws {
        var ack = UploadAck()
        ack.created = true
        ack.next = 1
        try spool.saveAck(info.id, ack)
        try ready(1, content: "first-unacknowledged")
        try ready(3, content: "later-completed")
        try Data("incomplete".utf8).write(to: spool.temporaryChunk(info.id, 4))
        let restored = Spool(root: root)
        try restored.recover()
        XCTAssertEqual(restored.ack(info.id).next, 1)
        XCTAssertEqual(restored.closed(info.id)?.count, 3)
        XCTAssertEqual(try Data(contentsOf: restored.chunk(info.id, 1)), Data("first-unacknowledged".utf8))
        XCTAssertEqual(try Data(contentsOf: restored.chunk(info.id, 2)), Data("later-completed".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: restored.temporaryChunk(info.id, 4).path))
    }

    func testRecoveryDoesNotReopenAClosedSession() throws {
        try ready(0, content: "retained")
        try spool.close(info.id, count: 1)
        try Spool(root: root).recover()
        XCTAssertEqual(spool.closed(info.id)?.count, 1)
        XCTAssertEqual(try Data(contentsOf: spool.chunk(info.id, 0)), Data("retained".utf8))
    }

    func testRecoveryRemovesSessionWithNoCompletedMedia() throws {
        try Data("partial".utf8).write(to: spool.temporaryChunk(info.id, 0))
        try Spool(root: root).recover()
        XCTAssertTrue(spool.sessions().isEmpty)
    }
}
