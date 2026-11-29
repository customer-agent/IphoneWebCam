import AVFoundation

enum MovieAssembler {
    // Keep independent, crash-recoverable chunks until the final remote MP4 is
    // acknowledged. Export rewrites the container without re-encoding H.264.
    static func prepare(_ info: SessionInfo, spool: Spool) async throws -> URL {
        guard let closed = spool.closed(info.id), closed.count > 0 else {
            throw CameraFailure.message("视频尚未结束，等待最后一个片段")
        }
        let fm = FileManager.default
        let output = spool.directory(info.id).appendingPathComponent("complete.mp4")
        if fm.fileExists(atPath: output.path) {
            _ = try await videoAsset(output)
            return output
        }
        let temporary = spool.directory(info.id).appendingPathComponent("complete.writing.mp4")
        if fm.fileExists(atPath: temporary.path) { try fm.removeItem(at: temporary) }
        let files = (0..<closed.count).map { spool.chunk(info.id, $0) }
        let bytes = try files.reduce(Int64(0)) { try $0 + WebDAVClient.size($1) }
        let available = (try fm.attributesOfFileSystem(forPath: spool.root.path)[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        guard available > bytes + 64 * 1024 * 1024 else {
            throw CameraFailure.message("手机空间不足以合成视频，请释放空间；原片段已保留")
        }
        let composition = AVMutableComposition()
        var sources: [AVURLAsset] = []
        defer { withExtendedLifetime(sources) {} }
        guard let track = composition.addMutableTrack(withMediaType: .video,
                                                      preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CameraFailure.message("无法创建视频合成轨道")
        }
        var cursor = CMTime.zero
        for file in files {
            try Task.checkCancellation()
            let asset = try await videoAsset(file)
            sources.append(asset)
            let source = asset.tracks(withMediaType: .video)[0]
            if cursor == .zero { track.preferredTransform = source.preferredTransform }
            try track.insertTimeRange(source.timeRange, of: source, at: cursor)
            cursor = CMTimeAdd(cursor, source.timeRange.duration)
        }
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough),
              exporter.supportedFileTypes.contains(.mp4) else {
            throw CameraFailure.message("设备无法将当前录像合成为 MP4，原片段已保留")
        }
        exporter.outputURL = temporary
        exporter.outputFileType = .mp4
        exporter.shouldOptimizeForNetworkUse = true
        do {
            try await withTaskCancellationHandler(operation: {
                try Task.checkCancellation()
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    exporter.exportAsynchronously {
                        if exporter.status == .completed { continuation.resume() }
                        else { continuation.resume(throwing: exporter.error ?? CameraFailure.message("MP4 合成未完成，原片段已保留")) }
                    }
                }
            }, onCancel: { exporter.cancelExport() })
            try Task.checkCancellation()
            let result = try await videoAsset(temporary)
            guard abs(CMTimeGetSeconds(result.duration) - CMTimeGetSeconds(cursor)) < 0.2 else {
                throw CameraFailure.message("MP4 合成时长校验失败，原片段已保留")
            }
            try fm.moveItem(at: temporary, to: output)
            return output
        } catch {
            try? fm.removeItem(at: temporary)
            throw error
        }
    }

    private static func videoAsset(_ file: URL) async throws -> AVURLAsset {
        let asset = AVURLAsset(url: file)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            asset.loadValuesAsynchronously(forKeys: ["tracks", "duration"]) {
                var error: NSError?
                for key in ["tracks", "duration"] {
                    guard asset.statusOfValue(forKey: key, error: &error) == .loaded else {
                        continuation.resume(throwing: error ?? CameraFailure.message("无法读取已完成视频片段")); return
                    }
                }
                continuation.resume()
            }
        }
        guard let track = asset.tracks(withMediaType: .video).first,
              CMTimeGetSeconds(track.timeRange.duration).isFinite,
              CMTimeGetSeconds(track.timeRange.duration) > 0 else {
            throw CameraFailure.message("录像片段没有有效视频，原文件已保留")
        }
        return asset
    }
}
