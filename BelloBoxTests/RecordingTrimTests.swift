import AVFoundation
import XCTest
@testable import BelloBox

@MainActor
final class RecordingTrimTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("RecordingTrimTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func movie() async throws -> URL {
        let url = folder.appendingPathComponent("Recording.mov")
        try await SyntheticMediaFixture.writeMovie(to: url, size: CGSize(width: 160, height: 120), duration: 3, framesPerSecond: 20)
        return url
    }

    private func duration(_ url: URL) async throws -> Double { try await AVURLAsset(url: url).load(.duration).seconds }
    private func range(_ start: Double, _ end: Double) -> CMTimeRange {
        CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), end: CMTime(seconds: end, preferredTimescale: 600))
    }

    func testAPartIsKeptAndTheRecordingStays() async throws {
        let recording = try await movie()
        let before = try Data(contentsOf: recording)
        let model = RecordingReviewViewModel(fileURL: recording)
        await model.keep(range(1, 2))
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.isTrimmed)
        XCTAssertEqual(model.fileName, "Recording trimmed.mov")
        let kept = try await duration(model.fileURL)
        XCTAssertEqual(kept, 1, accuracy: 0.06)
        XCTAssertEqual(try Data(contentsOf: recording), before)

        let first = model.fileURL
        await model.keep(range(0, 0.5))
        let shorter = try await duration(model.fileURL)
        XCTAssertEqual(shorter, 0.5, accuracy: 0.11)
        XCTAssertEqual(model.fileName, "Recording trimmed 2.mov")
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path), "Only the part on show is kept")

        let last = model.fileURL
        model.restoreFullLength()
        XCTAssertEqual(model.fileURL, recording)
        XCTAssertFalse(FileManager.default.fileExists(atPath: last.path))
    }

    func testABeginningThatWasCutIsReallyGone() async throws {
        XCTAssertEqual(RecordingTrimmer.preset(start: .zero), AVAssetExportPresetPassthrough)
        XCTAssertNotEqual(RecordingTrimmer.preset(start: CMTime(seconds: 1, preferredTimescale: 600)), AVAssetExportPresetPassthrough)
        let recording = try await movie(), destination = folder.appendingPathComponent("part.mov")
        try await RecordingTrimmer.trim(recording, to: destination, range: range(1.5, 3))
        let track = try await AVURLAsset(url: destination).loadTracks(withMediaType: .video)[0]
        let media = try await track.load(.segments).reduce(0) { max($0, $1.timeMapping.source.end.seconds) }
        XCTAssertLessThan(media, 1.7, "No pictures from before the cut are left in the file")
    }

    func testAFailedTrimLeavesTheRecordingOnShow() async throws {
        let recording = try await movie()
        struct Broken: Error {}
        let model = RecordingReviewViewModel(fileURL: recording, trimMovie: { _, destination, _ in
            try Data([1]).write(to: destination)
            throw Broken()
        })
        await model.keep(range(1, 2))
        XCTAssertEqual(model.fileURL, recording)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isBusy)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["Recording.mov"])
    }

    func testThrowingTheRecordingAwayTakesItsTrimmedPartToo() async throws {
        let recording = try await movie()
        let model = RecordingReviewViewModel(fileURL: recording, removeRecording: { try FileManager.default.removeItem(at: $0) })
        await model.keep(range(0, 1))
        model.requestDiscard()
        model.discard()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }
}
