import XCTest
@testable import LANCam

private final class MockReceiver: URLProtocol {
    typealias Reply = (URLRequest) throws -> (Int, [String: Any])
    private static let lock = NSLock()
    private static var responder: Reply?
    static func set(_ reply: Reply?) {
        lock.lock(); defer { lock.unlock() }
        responder = reply
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        let handler = Self.responder
        Self.lock.unlock()
        do {
            guard let handler = handler, let url = request.url else { throw URLError(.badURL) }
            let (status, body) = try handler(request)
            let data = try JSONSerialization.data(withJSONObject: body)
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

final class UploaderTests: XCTestCase {
    private var root: URL!
    private var spool: Spool!
    private var info: SessionInfo!
    private var session: URLSession!
    private let token = "unit-test-token-0123456789012345"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        spool = Spool(root: root)
        info = SessionInfo(id: UUID().uuidString.lowercased(), endpoint: "http://192.168.1.10:8080",
                           startedAt: "2026-09-10T00:00:00Z", width: 720, height: 1280, fps: 15)
        try spool.create(info)
        // Bytes are a queue fixture; real H.264 validation is covered by receiver tests.
        try Data("completed-clip-fixture".utf8).write(to: spool.temporaryChunk(info.id, 0))
        try spool.commitChunk(info.id, 0)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockReceiver.self]
        session = URLSession(configuration: config)
    }
    override func tearDownWithError() throws {
        session.invalidateAndCancel()
        MockReceiver.set(nil)
        try FileManager.default.removeItem(at: root)
    }

    private func respond(chunkStatus: Int = 200, nextIndex: Int = 1, throwOnChunk: Bool = false,
                         finishState: String = "finalizing", pollState: String = "complete") {
        let expected = token
        MockReceiver.set { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + expected)
            let path = request.url!.path
            if path == "/api/status" {
                return (200, ["service": "LANCam", "protocol": 1, "disk_free_bytes": 100_000_000_000.0])
            }
            if path.contains("/chunks/") {
                XCTAssertEqual(request.httpMethod, "PUT")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "video/mp4")
                if throwOnChunk { throw URLError(.networkConnectionLost) }
                return (chunkStatus, ["next_index": nextIndex, "error": "Storage full"])
            }
            if path.hasSuffix("/finish") {
                XCTAssertEqual(request.httpMethod, "POST")
                return (202, ["state": finishState])
            }
            return (200, ["state": request.httpMethod == "PUT" ? "receiving" : pollState])
        }
    }

    @MainActor
    private func client() async throws -> Uploader {
        let uploader = Uploader(spool: spool, session: session)
        try await uploader.check(endpoint: info.endpoint, token: token)
        return uploader
    }

    @MainActor
    func testDeletesLocalChunkOnlyAfterAnAcknowledgement() async throws {
        respond()
        let uploader = try await client()
        XCTAssertTrue(FileManager.default.fileExists(atPath: spool.chunk(info.id, 0).path))
        let progress = try await uploader.processNext()
        XCTAssertTrue(progress)
        XCTAssertEqual(spool.ack(info.id).next, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: spool.chunk(info.id, 0).path))
        XCTAssertEqual(spool.sessions().count, 1)
    }

    @MainActor
    func testConnectionLossRetainsTheChunkForRetry() async throws {
        respond(throwOnChunk: true)
        let uploader = try await client()
        do { _ = try await uploader.processNext(); XCTFail("Expected network failure") } catch {}
        XCTAssertEqual(spool.ack(info.id).next, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: spool.chunk(info.id, 0).path))
        respond()
        _ = try await uploader.processNext()
        XCTAssertEqual(spool.ack(info.id).next, 1)
    }

    @MainActor
    func testInvalidAckDoesNotDeleteMedia() async throws {
        respond(nextIndex: 0)
        let uploader = try await client()
        do { _ = try await uploader.processNext(); XCTFail("Expected invalid acknowledgement") } catch {}
        XCTAssertEqual(spool.ack(info.id).next, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: spool.chunk(info.id, 0).path))
    }

    @MainActor
    func testStorageFullNotifiesRecorderAndKeepsMedia() async throws {
        respond(chunkStatus: 507)
        let uploader = try await client()
        var notified = false
        uploader.onStorageFull = { notified = true }
        do { _ = try await uploader.processNext(); XCTFail("Expected HTTP 507") } catch {}
        XCTAssertTrue(notified)
        XCTAssertEqual(spool.ack(info.id).next, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: spool.chunk(info.id, 0).path))
    }

    @MainActor
    func testKeepsSessionUntilServerReportsCompletedMP4() async throws {
        respond()
        try spool.close(info.id, count: 1)
        let uploader = try await client()
        _ = try await uploader.processNext() // upload
        _ = try await uploader.processNext() // request finalization
        XCTAssertEqual(spool.sessions().count, 1)
        XCTAssertTrue(spool.ack(info.id).finishing)
        _ = try await uploader.processNext() // server confirms completed output
        XCTAssertTrue(spool.sessions().isEmpty)
    }
}
