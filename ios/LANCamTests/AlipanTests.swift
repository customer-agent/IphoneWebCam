import XCTest
@testable import LANCam

private final class AlipanMock: URLProtocol {
    typealias Reply = (URLRequest) throws -> (Int, [String: Any])
    private static let lock = NSLock()
    private static var reply: Reply?
    static func set(_ value: Reply?) { lock.lock(); defer { lock.unlock() }; reply = value }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); let handler = Self.reply; Self.lock.unlock()
        do {
            let (status, body) = try handler!(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: body))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
    static func data(_ request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { return data }
            data.append(contentsOf: buffer.prefix(count))
        }
    }
    static func body(_ request: URLRequest) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: data(request)) as? [String: Any] ?? [:]
    }
}

final class AlipanTests: XCTestCase {
    private var root: URL!
    private var spool: Spool!
    private var info: SessionInfo!
    private var file: URL!
    private var session: URLSession!
    private let target = AlipanDestination(accountID: "test-user", accountName: "Test", driveID: "test-drive", folderID: "root", folderName: "Test root")
    private let token = AlipanToken(accessToken: "synthetic-test-access", expiresAt: Date().addingTimeInterval(3600))
    private var created = 0
    private var completed = 0
    private var parts: [Int] = []
    private var failPart: Int?
    private var loseComplete = false
    private var wrongHash = false
    private var wrongSize = false
    private var wrongAccount = false
    private var full = false
    private var remoteComplete = false
    private var nameConflict = false
    private var fileListRequests = 0

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        spool = Spool(root: root)
        info = SessionInfo(id: UUID().uuidString.lowercased(), endpoint: "https://openapi.alipan.com",
            startedAt: "2026-01-01T00:00:00Z", width: 720, height: 1280, fps: 15, alipan: target)
        try spool.create(info)
        file = spool.chunk(info.id, 0)
        // Synthetic bytes exercise bounded multipart transport, never a personal recording.
        try Data(repeating: 73, count: AlipanClient.partSize + 127).write(to: file)
        try spool.close(info.id, count: 1)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AlipanMock.self]
        session = URLSession(configuration: config)
        created = 0; completed = 0; parts = []; failPart = nil
        loseComplete = false; wrongHash = false; wrongSize = false
        wrongAccount = false; full = false; remoteComplete = false; nameConflict = false; fileListRequests = 0
        installMock()
    }
    override func tearDownWithError() throws {
        session.invalidateAndCancel(); AlipanMock.set(nil)
        try FileManager.default.removeItem(at: root)
    }
    private func installMock() {
        AlipanMock.set { [unowned self] request in
            let path = request.url!.path
            if path == "/part" {
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                let number = Int(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first!.value!)!
                self.parts.append(number)
                XCTAssertEqual(AlipanMock.data(request).count, number == 1 ? AlipanClient.partSize : 127)
                if self.failPart == number { throw URLError(.networkConnectionLost) }
                return (200, [:])
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + self.token.accessToken)
            let body = try AlipanMock.body(request)
            switch path {
            case "/adrive/v1.0/user/getDriveInfo":
                return (200, ["user_id": self.wrongAccount ? "other-user" : self.target.accountID,
                              "default_drive_id": self.target.driveID, "name": "Test"])
            case "/adrive/v1.0/openFile/list":
                if body["type"] as? String == "file" {
                    self.fileListRequests += 1
                    if self.nameConflict {
                        return (200, ["items": [["name": WebDAVClient.filename(self.info), "file_id": "remote-file"]], "next_marker": ""])
                    }
                }
                return (200, ["items": [], "next_marker": ""])
            case "/adrive/v1.0/openFile/create":
                self.created += 1
                XCTAssertEqual(body["check_name_mode"] as? String, "refuse")
                XCTAssertNil(body["content_hash"])
                if self.nameConflict { return (409, ["code": "AlreadyExist.File"]) }
                if self.full { return (403, ["code": "QuotaExhausted.Drive", "message": "secret should not surface"]) }
                return (200, ["drive_id": self.target.driveID, "parent_file_id": self.target.folderID,
                    "file_id": "remote-file", "upload_id": "upload", "file_name": WebDAVClient.filename(self.info),
                    "exist": false, "rapid_upload": false])
            case "/adrive/v1.0/openFile/getUploadUrl":
                let number = (body["part_info_list"] as! [[String: Any]])[0]["part_number"] as! Int
                return (200, ["part_info_list": [["part_number": number,
                    "upload_url": "https://cn-beijing-data.aliyundrive.net/part?n=\(number)"]]])
            case "/adrive/v1.0/openFile/complete":
                self.completed += 1; self.remoteComplete = true
                if self.loseComplete { throw URLError(.networkConnectionLost) }
                return (200, ["file_id": "remote-file"])
            case "/adrive/v1.0/openFile/get":
                let digest = try AlipanClient.digest(self.file)
                return (200, ["drive_id": self.target.driveID, "parent_file_id": self.target.folderID,
                    "file_id": "remote-file", "name": WebDAVClient.filename(self.info), "type": "file",
                    "size": self.wrongSize ? digest.size + 1 : digest.size,
                    "content_hash": self.wrongHash ? "wrong-hash" : digest.sha1,
                    "status": self.remoteComplete ? "available" : "uploading", "content_hash_name": "sha1"])
            default: XCTFail("Unexpected mock API \(path)"); return (500, [:])
            }
        }
    }
    @MainActor private func uploader() -> Uploader {
        Uploader(spool: spool, alipanUpload: { target, file, info, spool in
            try await AlipanClient(session: self.session).upload(file, info: info, target: target, token: self.token, spool: spool)
        }, assemble: { _, _ in self.file })
    }
    func testPKCEUsesRFC7636S256AndValidatesEntireCallback() throws {
        XCTAssertEqual(AlipanAuthorization.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
                       "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let configuration = AlipanConfiguration(clientID: "test-app", redirectURI: "lancam-alipan://oauth/callback")
        let auth = try AlipanAuthorization(configuration: configuration)
        let second = try AlipanAuthorization(configuration: configuration)
        XCTAssertEqual(auth.verifier.count, 43); XCTAssertNotEqual(auth.verifier, second.verifier)
        XCTAssertNotEqual(auth.state, second.state)
        XCTAssertTrue(auth.url.absoluteString.contains("code_challenge_method=S256"))
        let valid = "lancam-alipan://oauth/callback?state=\(auth.state)&code=test-code"
        XCTAssertEqual(try auth.code(from: URL(string: valid)!), "test-code")
        for invalid in [valid + "&code=other", valid + "&state=other", valid + "&error=denied",
                        valid.replacingOccurrences(of: "oauth/", with: "other/"), valid + "#fragment",
                        "lancam-alipan://oauth/callback?code=test-code"] {
            XCTAssertThrowsError(try auth.code(from: URL(string: invalid)!))
        }
        XCTAssertThrowsError(try AlipanAuthorization(configuration: .init(clientID: "", redirectURI: configuration.redirectURI)))
    }
    func testTokenExchangeDoesNotSendASecretAndRejectsExpiredToken() async throws {
        let auth = try AlipanAuthorization(configuration: .init(clientID: "test-app", redirectURI: "lancam-alipan://oauth/callback"))
        AlipanMock.set { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            let body = try AlipanMock.body(request)
            XCTAssertNil(body["client_secret"]); XCTAssertNil(body["refresh_token"])
            XCTAssertEqual(body["code_verifier"] as? String, auth.verifier)
            XCTAssertEqual(body["client_id"] as? String, "test-app")
            return (200, ["token_type": "Bearer", "expires_in": 30 * 86400, "access_token": "synthetic-token"])
        }
        let token = try await AlipanClient(session: session).exchange(auth,
            callback: URL(string: "lancam-alipan://oauth/callback?state=\(auth.state)&code=test-code")!)
        XCTAssertEqual(try token.validAccessToken(), "synthetic-token")
        XCTAssertThrowsError(try token.validAccessToken(now: Date().addingTimeInterval(31 * 86400)))
    }
    func testFolderPaginationPassesMarkerAndValidatesDirectory() async throws {
        var markers: [String] = []
        AlipanMock.set { request in
            let body = try AlipanMock.body(request)
            markers.append(body["marker"] as! String)
            XCTAssertEqual(body["type"] as? String, "folder")
            return (200, ["items": [["file_id": "folder", "drive_id": self.target.driveID,
                "parent_file_id": "root", "type": "folder", "name": "录像"]],
                "next_marker": markers.count == 1 ? "next-page" : ""])
        }
        let client = AlipanClient(session: session)
        let first = try await client.folders(target: target, token: token)
        let second = try await client.folders(target: target, token: token, marker: first.nextMarker)
        XCTAssertEqual(markers, ["", "next-page"]); XCTAssertEqual(second.nextMarker, "")
        XCTAssertEqual(first.folders.first?.name, "录像")
    }
    func testPendingJobsCannotSwitchAccountFolderOrProtocol() throws {
        var settings = CameraSettings(); settings.uploadDestination = .alipan; settings.alipan = target
        try settings.validateDestination(pending: [info])
        settings.alipan?.folderName = "Renamed display label"
        try settings.validateDestination(pending: [info])
        settings.alipan?.folderID = "different-folder"
        XCTAssertThrowsError(try settings.validateDestination(pending: [info]))
        settings.uploadDestination = .receiver
        XCTAssertThrowsError(try settings.validateDestination(pending: [info]))
        var other = info!; other.alipan = nil
        settings.uploadDestination = .alipan; settings.alipan = target
        XCTAssertThrowsError(try settings.validateDestination(pending: [other]))
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(other)) as! [String: Any]
        json.removeValue(forKey: "alipan")
        XCTAssertNil(try JSONDecoder().decode(SessionInfo.self, from: JSONSerialization.data(withJSONObject: json)).alipan)
    }
    @MainActor func testInterruptedPartResumesWithoutResendingAcknowledgedPart() async throws {
        failPart = 2
        let uploader = uploader()
        do { _ = try await uploader.processNext(); XCTFail("Expected interruption") } catch {}
        XCTAssertEqual(spool.sessions().count, 1); XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        let progress = try String(contentsOf: spool.directory(info.id).appendingPathComponent("alipan-upload.json"))
        XCTAssertFalse(progress.contains(token.accessToken)); XCTAssertFalse(progress.contains("https://"))
        failPart = nil
        let result = try await uploader.processNext()
        XCTAssertTrue(result); XCTAssertEqual(parts, [1, 2, 2]); XCTAssertEqual(created, 1)
        XCTAssertEqual(completed, 1); XCTAssertTrue(spool.sessions().isEmpty)
        XCTAssertEqual(fileListRequests, 0)
    }
    @MainActor func testRemoteHashMismatchRetainsAllMediaUntilVerified() async throws {
        wrongHash = true
        let uploader = uploader()
        do { _ = try await uploader.processNext(); XCTFail("Expected wrong hash") } catch {}
        XCTAssertEqual(spool.sessions().count, 1); XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        wrongHash = false
        _ = try await uploader.processNext()
        XCTAssertEqual(created, 1); XCTAssertEqual(completed, 1); XCTAssertEqual(parts, [1, 2])
        XCTAssertTrue(spool.sessions().isEmpty)
    }
    @MainActor func testRemoteSizeMismatchRetainsMedia() async throws {
        wrongSize = true
        do { _ = try await uploader().processNext(); XCTFail("Expected size rejection") } catch {}
        XCTAssertEqual(spool.sessions().count, 1); XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }
    @MainActor func testLostCompleteResponseRecoversWithoutAnotherUpload() async throws {
        loseComplete = true
        let uploader = uploader()
        do { _ = try await uploader.processNext(); XCTFail("Expected lost response") } catch {}
        XCTAssertEqual(spool.sessions().count, 1)
        _ = try await uploader.processNext()
        XCTAssertEqual(created, 1); XCTAssertEqual(completed, 1); XCTAssertEqual(parts, [1, 2])
        XCTAssertTrue(spool.sessions().isEmpty)
    }
    @MainActor func testExistingCompletedFileIsVerifiedWithoutUploadingAgain() async throws {
        nameConflict = true; remoteComplete = true
        _ = try await uploader().processNext()
        XCTAssertTrue(parts.isEmpty); XCTAssertEqual(completed, 0)
        XCTAssertEqual(fileListRequests, 1); XCTAssertTrue(spool.sessions().isEmpty)
    }
    @MainActor func testConflictingFileWithDifferentContentIsNeverOverwritten() async throws {
        nameConflict = true; remoteComplete = true; wrongHash = true
        do { _ = try await uploader().processNext(); XCTFail("Expected conflict") } catch {}
        XCTAssertTrue(parts.isEmpty); XCTAssertEqual(completed, 0)
        XCTAssertEqual(spool.sessions().count, 1); XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }
    func testExpiredAuthorizationMakesNoNetworkRequest() async throws {
        AlipanMock.set { _ in XCTFail("Expired authorization must not be sent"); return (500, [:]) }
        let expired = AlipanToken(accessToken: "expired-test-token", expiresAt: Date().addingTimeInterval(-1))
        do {
            try await AlipanClient(session: session).upload(file, info: info, target: target, token: expired, spool: spool)
            XCTFail("Expected authorization failure")
        } catch { XCTAssertTrue(error is AlipanFailure) }
        XCTAssertEqual(spool.sessions().count, 1)
    }
    @MainActor func testCorruptCheckpointCannotBeReplacedByANewUpload() async throws {
        let checkpoint = spool.directory(info.id).appendingPathComponent("alipan-upload.json")
        try Data("incomplete-json".utf8).write(to: checkpoint)
        do { _ = try await uploader().processNext(); XCTFail("Expected checkpoint rejection") } catch {}
        XCTAssertEqual(created, 0); XCTAssertTrue(parts.isEmpty); XCTAssertEqual(spool.sessions().count, 1)
        XCTAssertEqual(try String(contentsOf: checkpoint), "incomplete-json")
    }
    @MainActor func testWrongAccountCannotCreateOrUpload() async throws {
        wrongAccount = true
        do { _ = try await uploader().processNext(); XCTFail("Expected wrong account") } catch {}
        XCTAssertEqual(created, 0); XCTAssertTrue(parts.isEmpty); XCTAssertEqual(spool.sessions().count, 1)
    }
    @MainActor func testQuotaStopsRecordingAndRedactsProviderError() async throws {
        full = true
        let uploader = uploader(); var stopped = false
        uploader.onStorageFull = { stopped = true }
        do { _ = try await uploader.processNext(); XCTFail("Expected quota failure") }
        catch { XCTAssertFalse(error.localizedDescription.contains("secret")) }
        XCTAssertTrue(stopped); XCTAssertEqual(spool.sessions().count, 1)
    }
    @MainActor func testCancellationAfterUploadDoesNotDeleteMedia() async throws {
        let uploader = Uploader(spool: spool, alipanUpload: { _, _, _, _ in
            withUnsafeCurrentTask { $0?.cancel() }
        }, assemble: { _, _ in self.file })
        let task = Task { try await uploader.processNext() }
        do { _ = try await task.value; XCTFail("Expected cancellation") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(spool.sessions().count, 1)
    }
    @MainActor func testUnclosedRecordingDoesNotStartUpload() async throws {
        try FileManager.default.removeItem(at: spool.directory(info.id).appendingPathComponent("closed.json"))
        let worked = try await uploader().processNext()
        XCTAssertFalse(worked); XCTAssertEqual(created, 0); XCTAssertEqual(spool.sessions().count, 1)
    }
    func testSignedUploadURLRejectsPlaintextCredentialsAndForeignHosts() throws {
        for raw in ["http://data.aliyundrive.net/file", "https://data.aliyundrive.net.evil.example/file",
                    "https://user:password@data.aliyundrive.net/file", "https://example.com/file", "https://data.aliyundrive.net:444/file"] {
            XCTAssertThrowsError(try AlipanClient.uploadURL(raw))
        }
        XCTAssertNoThrow(try AlipanClient.uploadURL("https://cn-beijing-data.aliyundrive.net/file?signature=test"))
    }
}
