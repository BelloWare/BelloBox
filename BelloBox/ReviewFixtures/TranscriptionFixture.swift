#if DEBUG
import AppKit

/// Speech without a microphone and a gateway without a network, for looking at
/// Live Transcribe and Hold to Talk.
final class FixtureMicrophone: CaptionInput {
    private var timer: Timer?
    private var tick = 0
    var failsAfter: Int?
    var interval = 0.1
    func authorize() async -> Bool { true }
    func start(deliver: @escaping (Data?) -> Void) throws {
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.tick += 1
            if let end = self.failsAfter, self.tick > end { deliver(nil); return }
            // Three seconds of sound, then a pause long enough to end the phrase.
            let loud = self.tick % 40 < 30
            let samples = (0..<2400).map { i in Int16(loud ? 9000 * sin(Double(i) * 0.05) : 0) }
            deliver(samples.withUnsafeBufferPointer { Data(buffer: $0) })
        }
    }
    func stop() { timer?.invalidate(); timer = nil }
}

/// Answers like the realtime gateway: words while sound arrives, the final phrase after a commit.
final class FixtureCaptionSocket: CaptionSocket {
    static let phrases = ["Good morning, everyone. Let’s go through the release plan.",
                          "The new capture tools are ready, and trimming works on every recording we tried.",
                          "Anna will check the translations before Thursday.",
                          "One open question is how we explain the longer first launch.",
                          "I suggest a short note in Settings, not another dialog.",
                          "Fine with me. Next point, the support inbox."]
    private let stream: AsyncStream<String>
    private let push: AsyncStream<String>.Continuation
    private var iterator: AsyncStream<String>.Iterator
    private var phrase = 0
    private var chunks = 0
    init() {
        (stream, push) = AsyncStream<String>.makeStream()
        iterator = stream.makeAsyncIterator()
    }
    func send(_ text: String) async throws {
        let words = Self.phrases[phrase % Self.phrases.count]
        if text.contains("session.update") || text.contains("transcription_session.update") {
            emit(["type": "session.updated"])
        } else if text.contains("input_audio_buffer.append") {
            chunks += 1
            let parts = words.split(separator: " ")
            if chunks % 3 == 0, chunks / 3 <= parts.count {
                emit(["type": "conversation.item.input_audio_transcription.delta", "item_id": "item\(phrase)", "delta": (chunks == 3 ? "" : " ") + parts[chunks / 3 - 1]])
            }
        } else if text.contains("input_audio_buffer.commit") {
            emit(["type": "input_audio_buffer.committed", "item_id": "item\(phrase)"])
            emit(["type": "conversation.item.input_audio_transcription.completed", "item_id": "item\(phrase)", "transcript": words])
            phrase += 1
            chunks = 0
        }
    }
    private func emit(_ event: [String: String]) {
        if let data = try? JSONEncoder().encode(event) { push.yield(String(decoding: data, as: UTF8.self)) }
    }
    func next() async throws -> String {
        guard let text = await iterator.next() else { throw CaptionFailure.connection }
        return text
    }
    func close() { push.finish() }
}

extension SelectionOverlayController {
    /// BELLOBOX_E2E_TRANSCRIBE=1|fast opens Live Transcribe; BELLOBOX_E2E_DICTATION=hold|fail holds the key.
    func runTranscriptionFixture(_ env: [String: String]) -> Bool {
        let hold = env["BELLOBOX_E2E_DICTATION"]
        guard env["BELLOBOX_E2E_TRANSCRIBE"] != nil || hold != nil else { return false }
        let name = "BelloBox.DesignPreview"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let preview = AppSettings(defaults: defaults)
        preview.openAIBaseURL = "http://127.0.0.1:9/v1"
        preview.appearance = settings.appearance
        guard let hold else {
            let interval = env["BELLOBOX_E2E_TRANSCRIBE"] == "fast" ? 0.02 : 0.1
            transcription.makeSession = {
                let microphone = FixtureMicrophone()
                microphone.interval = interval
                return TranscriptionSession(replay: $0, delay: $1, microphone: microphone, makeSocket: { _ in FixtureCaptionSocket() })
            }
            transcription.show(settings: preview, replay: nil, onSettings: {})
            return true
        }
        preview.dictationKey = .fn
        dictation = HoldDictation(settings: preview, accessibility: accessibility, trusted: { true }, modifiers: { .function },
                                  board: NSPasteboard(name: NSPasteboard.Name("BelloBox.DictationFixture")), makeSession: { delay in
            let microphone = FixtureMicrophone()
            if hold == "fail" { microphone.failsAfter = 22 }
            return TranscriptionSession(replay: false, delay: delay, microphone: microphone, makeSocket: { _ in FixtureCaptionSocket() })
        })
        dictation.handle(code: DictationKey.fn.code, flags: .function)
        // The HUD hides from screen captures; a review has to see it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            NSApp.windows.filter { $0 is FloatingButtonPanel }.forEach { $0.sharingType = .readOnly }
        }
        if let seconds = env["BELLOBOX_E2E_DICTATION_RELEASE"].flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.dictation.handle(code: DictationKey.fn.code, flags: []) }
        }
        return true
    }
}
#endif
