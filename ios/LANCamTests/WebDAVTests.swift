import XCTest
@testable import LANCam

private final class MockDAV: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, [String: String]))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let reply = try Self.handler!(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: reply.0,
                                           httpVersion: "HTTP/1.1", headerFields: reply.1)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

final class WebDAVTests: XCTestCase {
    private var root: URL!
    private var spool: Spool!
    private var info: SessionInfo!
    private var session: URLSession!
    private var remote: [String: Int64] = [:]
    private var calls: [String] = []
    private var putStatus = 201
    private var loseMoveReply = false
    private var wrongFinalSize = false
    private let bytes = Data("completed-video-network-fixture".utf8)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        spool = Spool(root: root)
        let target = WebDAVDestination(url: "https://nas.example.test/video/", username: "camera")
        info = SessionInfo(id: UUID().uuidString.lowercased(), endpoint: target.url,
                           startedAt: "2026-11-28T12:00:00Z", width: 720, height: 1280, fps: 15, webDAV: target)
        try spool.create(info)
        try bytes.write(to: spool.temporaryChunk(info.id, 0))
        try spool.commitChunk(info.id, 0)
        try spool.close(info.id, count: 1)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockDAV.self]
        session = URLSession(configuration: config)
        remote = [:]; calls = []; putStatus = 201; loseMoveReply = false; wrongFinalSize = false
        MockDAV.handler = { [unowned self] request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Basic " + Data("camera:secret".utf8).base64EncodedString())
            XCTAssertTrue(FileManager.default.fileExists(atPath: self.spool.chunk(self.info.id, 0).path), "Retain originals until every remote check succeeds")
            let path = request.url!.path, method = request.httpMethod!
            self.calls.append(method + " " + path)
            switch method {
            case "HEAD":
                guard let size = self.remote[path] else { return (404, [:]) }
                let wrong = self.wrongFinalSize && path.hasSuffix(".mp4")
                return (200, ["Content-Length": String(size + (wrong ? 1 : 0))])
            case "PUT":
                if self.putStatus != 201 { return (self.putStatus, [:]) }
                self.remote[path] = Int64(request.value(forHTTPHeaderField: "Content-Length") ?? "")
                    ?? Int64(request.httpBody?.count ?? 0)
                return (201, [:])
            case "MOVE":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Overwrite"), "F")
                let destination = URL(string: request.value(forHTTPHeaderField: "Destination")!)!.path
                if self.remote[destination] != nil { return (412, [:]) }
                guard let size = self.remote.removeValue(forKey: path) else { return (404, [:]) }
                self.remote[destination] = size
                if self.loseMoveReply { self.loseMoveReply = false; throw URLError(.networkConnectionLost) }
                return (201, [:])
            case "DELETE": self.remote.removeValue(forKey: path); return (204, [:])
            default: return (405, [:])
            }
        }
    }

    override func tearDownWithError() throws {
        session.invalidateAndCancel()
        MockDAV.handler = nil
        try FileManager.default.removeItem(at: root)
    }

    @MainActor
    private func client() -> Uploader {
        Uploader(spool: spool, webDAVSession: session, password: { _ in "secret" },
                 assemble: { info, spool in spool.chunk(info.id, 0) })
    }

    @MainActor
    func testFinalMP4VerifiedBeforeRemovingLocalVideo() async throws {
        let progress = try await client().processNext()
        XCTAssertTrue(progress)
        XCTAssertTrue(spool.sessions().isEmpty)
        XCTAssertEqual(remote.count, 1)
        XCTAssertEqual(remote.values.first, Int64(bytes.count))
        XCTAssertTrue(remote.keys.first!.hasSuffix(".mp4"))
        XCTAssertEqual(calls.map { $0.components(separatedBy: " ")[0] }, ["HEAD", "PUT", "HEAD", "MOVE", "HEAD"])
    }

    @MainActor
    func testInterruptedRenameIsRecoveredWithoutDuplicateUploadAfterRestart() async throws {
        loseMoveReply = true
        do { _ = try await client().processNext(); XCTFail("Expected lost reply") } catch {}
        XCTAssertEqual(spool.sessions().count, 1)
        XCTAssertEqual(remote.count, 1)
        try Spool(root: root).recover()
        calls.removeAll()
        _ = try await client().processNext()
        XCTAssertTrue(spool.sessions().isEmpty)
        XCTAssertEqual(calls.count, 1)
        XCTAssertTrue(calls[0].hasPrefix("HEAD "))
    }

    @MainActor
    func testWrongSizeDoesNotDeleteOrOverwriteVideo() async throws {
        wrongFinalSize = true
        do { _ = try await client().processNext(); XCTFail("Expected mismatch") } catch {}
        XCTAssertEqual(spool.sessions().count, 1)
        calls.removeAll()
        do { _ = try await client().processNext(); XCTFail("Expected mismatch on retry") } catch {}
        XCTAssertFalse(calls.contains { $0.hasPrefix("PUT ") || $0.hasPrefix("DELETE ") || $0.hasPrefix("MOVE ") })
        XCTAssertTrue(FileManager.default.fileExists(atPath: spool.chunk(info.id, 0).path))
    }

    @MainActor
    func testBadPasswordAndStorageFullRetainOriginals() async throws {
        let uploader = client()
        var stopped = false
        uploader.onStorageFull = { stopped = true }
        putStatus = 401
        do { _ = try await uploader.processNext(); XCTFail("Expected auth error") } catch {
            XCTAssertEqual((error as? WebDAVFailure)?.status, 401)
        }
        XCTAssertFalse(stopped)
        XCTAssertEqual(spool.sessions().count, 1)
        putStatus = 507
        do { _ = try await uploader.processNext(); XCTFail("Expected full storage") } catch {}
        XCTAssertTrue(stopped)
        XCTAssertTrue(FileManager.default.fileExists(atPath: spool.chunk(info.id, 0).path))
        putStatus = 201
        _ = try await uploader.processNext()
        XCTAssertTrue(spool.sessions().isEmpty)
    }

    @MainActor
    func testOpenSessionDoesNotUploadIncompleteMovie() async throws {
        try FileManager.default.removeItem(at: spool.directory(info.id).appendingPathComponent("closed.json"))
        let progress = try await client().processNext()
        XCTAssertFalse(progress)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(spool.sessions().count, 1)
    }

    func testConnectionProbeCleansUpOnlyItsOwnFiles() async throws {
        remote["/video/existing.mp4"] = 123
        try await WebDAVClient(target: info.webDAV!, password: "secret", session: session).check()
        XCTAssertEqual(remote, ["/video/existing.mp4": 123])
        XCTAssertTrue(calls.contains { $0.hasPrefix("MOVE ") })
    }

    func testExistingSettingsAndSpoolRemainReadable() throws {
        let old = Data(#"{"serverURL":"http://192.168.1.20:8080","fps":24,"resolution":1080,"bitrateMbps":3,"exposure":1,"automaticFocus":false,"lensPosition":0.7,"recordMinutes":7,"restMinutes":2,"fileMinutes":30}"#.utf8)
        var settings = try JSONDecoder().decode(CameraSettings.self, from: old)
        XCTAssertFalse(settings.usesWebDAV)
        XCTAssertEqual(settings.fps, 24)
        XCTAssertEqual(settings.effectiveFileMinutes, 30)
        settings.webDAV = info.webDAV
        settings.uploadDestination = .webDAV
        XCTAssertEqual(settings.effectiveFileMinutes, 1)
        XCTAssertEqual(settings.fileMinutes, 30)
        let oldInfo = Data(#"{"id":"old","endpoint":"http://192.168.1.20:8080","startedAt":"2026-11-28T12:00:00Z","width":720,"height":1280,"fps":15}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(SessionInfo.self, from: oldInfo).webDAV)
    }

    func testPendingQueuePreventsChangingDestinationOrAccount() throws {
        var settings = CameraSettings()
        settings.uploadDestination = .webDAV
        settings.webDAV = info.webDAV
        XCTAssertNoThrow(try settings.validateDestination(pending: [info]))
        settings.webDAV?.username = "another-account"
        XCTAssertThrowsError(try settings.validateDestination(pending: [info]))
        settings.webDAV = info.webDAV
        settings.webDAV?.url = "https://different.example.test/"
        XCTAssertThrowsError(try settings.validateDestination(pending: [info]))
        settings.uploadDestination = .receiver
        XCTAssertThrowsError(try settings.validateDestination(pending: [info]))
    }

    func testWebDAVPathsAndTransportValidation() throws {
        XCTAssertEqual(try webDAVURL("https://nas.example.test/my videos").path, "/my videos")
        XCTAssertTrue(try webDAVURL("http://192.168.1.20:5005/video").absoluteString.hasSuffix("/video/"))
        for invalid in ["http://public.example/video", "ftp://nas.local/video", "https://user:pass@nas.local/", "https://nas.local/video?password=secret", "https://nas.local/video#secret", "https://nas.local/video/../private"] {
            XCTAssertThrowsError(try webDAVURL(invalid), invalid)
        }
        let metadata = String(data: try JSONEncoder().encode(info), encoding: .utf8)!
        XCTAssertFalse(metadata.contains("secret"))
    }
}
