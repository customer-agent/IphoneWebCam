import Foundation

@main
struct SFTPIntegration {
    static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw CameraFailure.message("Integration: " + message) }
    }
    @MainActor
    static func main() async {
        do { try await run() }
        catch { print("FAIL", error.localizedDescription); exit(1) }
    }
    @MainActor
    static func run() async throws {
        let base = URL(fileURLWithPath: CommandLine.arguments[1])
        let config = try JSONSerialization.jsonObject(with: Data(contentsOf: base.appendingPathComponent("connection.json"))) as! [String: String]
        let target = SFTPDestination(url: config["server_url"]!, username: config["username"]!, hostKeySHA256: config["host_key_sha256"]!)
        let password = config["password"]!
        let client = SFTPClient(target: target, password: password)
        func events(_ name: String) throws -> Int {
            let text = try String(contentsOf: base.appendingPathComponent("events.jsonl"), encoding: .utf8)
            return text.split(separator: "\n").filter { $0.contains("\"" + name + "\"") }.count
        }
        func fault(_ values: [String: Bool]) throws {
            try JSONSerialization.data(withJSONObject: values).write(to: base.appendingPathComponent("fault.json"), options: .atomic)
        }
        let before = try events("auth_success") + events("auth_failure")
        var unknown = target; unknown.hostKeySHA256 = nil
        do { try await SFTPClient(target: unknown, password: password).check(); throw CameraFailure.message("Missing trust challenge") }
        catch let challenge as SFTPHostKeyChallenge { try require(challenge.fingerprint == target.hostKeySHA256, "Wrong fingerprint") }
        var changed = target; changed.hostKeySHA256 = SFTPHostTrust.fingerprint(Data("different-key".utf8))
        var rejectedChange = false
        do { try await SFTPClient(target: changed, password: password).check() }
        catch { rejectedChange = !(error is SFTPHostKeyChallenge) }
        try require(rejectedChange, "Changed pin was accepted")
        let after = try events("auth_success") + events("auth_failure")
        try require(after == before, "Password sent before host identity verification")
        let failedBefore = try events("auth_failure")
        var badPasswordRejected = false
        do { try await SFTPClient(target: target, password: "intentionally-wrong-test-password").check() }
        catch { badPasswordRejected = true }
        try require(badPasswordRejected, "Bad password accepted")
        let failedAfter = try events("auth_failure")
        try require(failedAfter == failedBefore + 1, "Password rejection did not reach server")
        try await client.check()
        let remote = base.appendingPathComponent("files/video/录像", isDirectory: true)
        let probeFiles = try FileManager.default.contentsOfDirectory(atPath: remote.path).filter { $0.hasPrefix(".lancam-test-") }
        try require(probeFiles.isEmpty, "Connection probe left files")
        let original = base.appendingPathComponent("synthetic.mp4")
        let expected = try Data(contentsOf: original)
        let spool = Spool(root: base.appendingPathComponent("spool-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: spool.root) }
        let info = SessionInfo(id: UUID().uuidString.lowercased(), endpoint: target.url,
                               startedAt: ISO8601DateFormatter().string(from: Date()), width: 64, height: 96, fps: 10, sftp: target)
        try spool.create(info)
        try expected.write(to: spool.chunk(info.id, 0))
        try spool.close(info.id, count: 1)
        let uploader = Uploader(spool: spool, password: { _ in password }, assemble: { item, queue in queue.chunk(item.id, 0) })
        var stopped = false
        uploader.onStorageFull = { stopped = true }
        try fault(["storage_full": true])
        var fullRejected = false
        do { _ = try await uploader.processNext() }
        catch { fullRejected = (error as? FileShareFailure)?.isStorageFull == true }
        try require(fullRejected && stopped && spool.sessions().count == 1, "Storage-full did not retain media and stop capture")
        try fault(["drop_next_write": true])
        var disconnected = false
        do { _ = try await uploader.processNext() } catch { disconnected = true }
        try require(disconnected && spool.sessions().count == 1, "Disconnected upload removed originals")
        try fault([:])
        _ = try await uploader.processNext()
        try require(spool.sessions().isEmpty, "Successful upload left queue")
        let final = remote.appendingPathComponent(WebDAVClient.filename(info))
        let received = try Data(contentsOf: final)
        try require(received == expected, "Received bytes differ")
        try await client.upload(original, info: info)
        var other = expected; other[0] ^= 0xff
        try other.write(to: final)
        var collisionRejected = false
        do { try await client.upload(original, info: info) } catch { collisionRejected = true }
        let unchanged = try Data(contentsOf: final)
        try require(collisionRejected && unchanged == other, "Same-size collision was overwritten")
        try expected.write(to: final)
        let result: [String: Any] = ["protocol": "SFTP", "host_key_checked_before_password": true,
            "changed_host_key_rejected": true, "bad_password_rejected": true,
            "probe_read_write_rename_delete": true, "storage_full_retains_originals_and_stops_capture": true,
            "interrupted_transfer_retained_and_retried": true, "queue_empty_after_confirmation": true,
            "uploaded_byte_exact": true, "retry_existing_final_by_sha256_readback": true,
            "same_size_collision_preserved": true, "bytes": expected.count,
            "sha256": try FileSharePublishing.digest(original).map { String(format: "%02x", $0) }.joined(),
            "synthetic_file": final.lastPathComponent]
        try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            .write(to: base.appendingPathComponent("integration-result.json"), options: .atomic)
        print("PASS", result.keys.sorted().joined(separator: ", "))
    }
}
