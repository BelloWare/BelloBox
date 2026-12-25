import AVFoundation

/// Writes one part of a movie to a new file; the source is never touched.
enum RecordingTrimmer {
    enum TrimError: LocalizedError {
        case unavailable
        var errorDescription: String? { "This movie can't be trimmed." }
    }

    /// Only the end is cut: the pictures are copied as they are. A new beginning needs new
    /// pictures, because a movie that is merely told to start later still contains
    /// everything before that point.
    static func preset(start: CMTime) -> String {
        start <= CMTime(value: 1, timescale: 100) ? AVAssetExportPresetPassthrough : AVAssetExportPresetHighestQuality
    }

    static func trim(_ source: URL, to destination: URL, range: CMTimeRange) async throws {
        let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let whole = CMTimeRange(start: .zero, duration: try await asset.load(.duration))
        let range = range.intersection(whole)
        guard range.duration.seconds > 0.05, let export = AVAssetExportSession(asset: asset, presetName: preset(start: range.start)) else { throw TrimError.unavailable }
        let staged = RecordingFileStore.stagedURL(for: destination)
        defer { try? FileManager.default.removeItem(at: staged) }
        export.outputURL = staged
        export.outputFileType = .mov
        export.timeRange = range
        await withTaskCancellationHandler { await export.export() } onCancel: { export.cancelExport() }
        try Task.checkCancellation()
        guard export.status == .completed else { throw export.error ?? TrimError.unavailable }
        try RecordingFileStore.publish(staged, to: destination)
    }
}
