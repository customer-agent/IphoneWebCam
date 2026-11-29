import AVFoundation
import XCTest
@testable import LANCam

final class MovieAssemblerTests: XCTestCase {
    func testTwoIndependentH264ClipsBecomeOnePlayableMovieAndSurviveRetry() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let spool = Spool(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let info = SessionInfo(id: UUID().uuidString.lowercased(), endpoint: "https://nas.example.test/",
                               startedAt: "2026-11-28T12:00:00Z", width: 64, height: 96, fps: 10,
                               webDAV: WebDAVDestination(url: "https://nas.example.test/", username: "camera"))
        try spool.create(info)
        for index in 0..<2 {
            try await writeClip(to: spool.temporaryChunk(info.id, index), start: index * 20)
            try spool.commitChunk(info.id, index)
        }
        try spool.close(info.id, count: 2)
        let output = try await MovieAssembler.prepare(info, spool: spool)
        let asset = AVURLAsset(url: output)
        XCTAssertEqual(CMTimeGetSeconds(asset.duration), 2, accuracy: 0.15)
        let track = try XCTUnwrap(asset.tracks(withMediaType: .video).first)
        XCTAssertEqual(track.naturalSize, CGSize(width: 64, height: 96))
        let reader = try AVAssetReader(asset: asset)
        let decoded = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(decoded)
        XCTAssertTrue(reader.startReading())
        var frames = 0
        while decoded.copyNextSampleBuffer() != nil { frames += 1 }
        XCTAssertEqual(reader.status, .completed, reader.error?.localizedDescription ?? "")
        XCTAssertEqual(frames, 20)
        let bytes = try Data(contentsOf: output)
        let retry = try await MovieAssembler.prepare(info, spool: spool)
        XCTAssertEqual(try Data(contentsOf: retry), bytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: spool.chunk(info.id, 0).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: spool.chunk(info.id, 1).path))
    }

    private func writeClip(to url: URL, start: Int) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 96,
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 10]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 96
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error! }
        writer.startSession(atSourceTime: CMTime(value: Int64(start), timescale: 10))
        for index in 0..<10 {
            for _ in 0..<500 {
                if input.isReadyForMoreMediaData { break }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            guard input.isReadyForMoreMediaData else { throw CameraFailure.message("Test encoder timed out") }
            var pixel: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pixel), kCVReturnSuccess)
            let buffer = try XCTUnwrap(pixel)
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), Int32(60 + start), CVPixelBufferGetBytesPerRow(buffer) * 96)
            CVPixelBufferUnlockBaseAddress(buffer, [])
            XCTAssertTrue(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(start + index), timescale: 10)))
        }
        writer.endSession(atSourceTime: CMTime(value: Int64(start + 10), timescale: 10))
        input.markAsFinished()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting { continuation.resume() }
        }
        XCTAssertEqual(writer.status, .completed, writer.error?.localizedDescription ?? "")
    }
}
