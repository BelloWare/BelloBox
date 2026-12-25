import AVFoundation

/// A recording cut off by a crash or a power cut stays in the recordings folder as its
/// capture file. The next start offers it once.
enum RecordingRecovery {
    static let marker = "-capture-"

    static func isPlayable(_ url: URL) async -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let asset = AVURLAsset(url: url)
        guard let (playable, duration) = try? await asset.load(.isPlayable, .duration) else { return false }
        return playable && duration.seconds > 0
    }

    /// The newest interrupted recording from before `start`, renamed so it is offered only once.
    static func recover(in folder: URL = RecordingEngine.recordingsFolder, before start: Date) async -> URL? {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        let old = files.compactMap { url -> (url: URL, date: Date)? in
            guard url.pathExtension == "mov", url.lastPathComponent.contains(marker),
                  let date = try? url.resourceValues(forKeys: keys).contentModificationDate, date < start else { return nil }
            return (url, date)
        }.sorted { $0.date > $1.date }
        for (url, _) in old where await isPlayable(url) {
            let name = url.lastPathComponent.components(separatedBy: marker)[0]
            var destination = folder.appendingPathComponent("\(name).mov")
            var number = 2
            while FileManager.default.fileExists(atPath: destination.path) {
                destination = folder.appendingPathComponent("\(name) \(number).mov")
                number += 1
            }
            guard (try? FileManager.default.moveItem(at: url, to: destination)) != nil else { continue }
            return destination
        }
        return nil
    }
}
