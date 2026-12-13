import AVFoundation
import Network
import XCTest
@testable import BelloBox

private final class SampleMic: CaptionInput {
    var allowed = true
    var emit: ((Data?) -> Void)?
    func authorize() async -> Bool { allowed }
    func start(deliver: @escaping (Data?) -> Void) throws { emit = deliver }
    func stop() { emit = nil }
}

private final class SampleKeyStore: APIKeyStore {
    var reads = [String]()
    func get(account: String) -> String? { reads.append(account); return "test-token" }
    func contains(account: String) -> Bool { true }
    func set(_ value: String, account: String) -> Bool { false }
}

@MainActor
final class TranscriptionTests: XCTestCase {
    private func preferences(_ keys: SampleKeyStore = SampleKeyStore()) -> AppSettings {
        let name = "TranscriptionTests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults, apiKeyStore: keys)
        settings.openAIBaseURL = "https://gateway.example/team/v1/"
        return settings
    }

    func testGatewayAndSessionConfiguration() throws {
        let settings = preferences()
        let config = try TranscriptionGateway(base: settings.openAIBaseURL, key: "test-key",
                                              model: settings.transcriptionModel, delay: .low)
        XCTAssertEqual(config.request.url?.absoluteString, "wss://gateway.example/team/v1/realtime?intent=transcription")
        XCTAssertEqual(config.request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
        let update = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(config.update.utf8)) as? NSDictionary)
        XCTAssertEqual(update["type"] as? String, "session.update")
        XCTAssertEqual(update.value(forKeyPath: "session.type") as? String, "transcription")
        XCTAssertEqual(update.value(forKeyPath: "session.audio.input.format.rate") as? Int, 24000)
        XCTAssertTrue(update.value(forKeyPath: "session.audio.input.turn_detection") is NSNull)
        XCTAssertEqual(update.value(forKeyPath: "session.audio.input.transcription.delay") as? String, "low")
        let other = try TranscriptionGateway(base: settings.openAIBaseURL, key: "", model: "custom", delay: .low)
        XCTAssertFalse(other.update.contains("delay"))
        for base in ["http://external.test", "https://user:pw@host", "https://host?key=secret", "file:///tmp"] {
            XCTAssertThrowsError(try TranscriptionGateway(base: base, key: "test", model: "custom", delay: .low))
        }
    }

    func testPCMResamplingAndPlayableWave() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let frame = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
        frame.frameLength = 4800
        for c in 0..<2 {
            for i in 0..<4800 { frame.floatChannelData![c][i] = 0.2 * sin(Float(i) / 8) }
        }
        let encoder = try CaptionEncoder(format)
        var data = Data()
        for _ in 0..<10 { data.append(try XCTUnwrap(encoder.encode(frame))) }
        XCTAssertEqual(Double(data.count), 48000, accuracy: 200)
        XCTAssertGreaterThan(CaptionAudio.level(data), 0.1)
        let player = try AVAudioPlayer(data: CaptionAudio.wave(data))
        XCTAssertEqual(player.duration, 1, accuracy: 0.01)
        XCTAssertEqual(player.numberOfChannels, 1)
        XCTAssertEqual(player.format.sampleRate, 24000)
    }

    func testPartialAndReorderedFinalsAndRewind() throws {
        var buffer = CaptionBuffer()
        for _ in 1...2 {
            buffer.append(Data(count: 14400), loud: true)
            buffer.append(Data(count: 33600), loud: false)
        }
        while buffer.nextMessage() != nil {}
        func event(_ type: String, _ id: String, text: String = "") throws {
            try buffer.receive(CaptionEvent(type: type, item_id: id, delta: text, transcript: text))
        }
        let prefix = "conversation.item.input_audio_transcription."
        try event(prefix + "delta", "a", text: "par")
        try event(prefix + "delta", "a", text: "tial")
        XCTAssertEqual(buffer.live.first?.text, "partial")
        try event("input_audio_buffer.committed", "a")
        try event("input_audio_buffer.committed", "b")
        try event(prefix + "completed", "b", text: "second")
        XCTAssertEqual(buffer.pendingBytes, 48000)
        buffer.rewind()
        var messages = [String]()
        while let next = buffer.nextMessage() { messages.append(next) }
        XCTAssertEqual(messages.count, 11)
        try event("input_audio_buffer.committed", "new")
        try event(prefix + "completed", "new", text: "first")
        XCTAssertEqual(buffer.finished.map(\.text), ["first", "second"])
        XCTAssertEqual(buffer.finished.map(\.id), [0, 48000])
        XCTAssertTrue(buffer.turns.isEmpty)
    }

    private func waitUntil(_ ready: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if ready() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for session state", line: line)
        throw CaptionFailure.timeout
    }

    func testPermissionAndPreviewHaveNoNetworkSideEffects() async throws {
        let store = SampleKeyStore()
        let settings = preferences(store)
        settings.providerKind = .anthropic
        let preview = TranscriptionOptions(settings)
        preview.replay = false
        XCTAssertTrue(settings.captionReplay)
        XCTAssertTrue(store.reads.isEmpty)
        let mic = SampleMic()
        mic.allowed = false
        let session = TranscriptionSession(replay: preview.replay, delay: .medium, microphone: mic,
            makeSocket: { _ in fatalError("Permission denial must never reach transport") })
        session.start(settings: settings)
        try await waitUntil { session.phase == .failed }
        XCTAssertEqual(session.failure, .permission)
        XCTAssertEqual(store.reads, [KeychainStore.account(for: .openAI)])
        XCTAssertNil(mic.emit)
    }

    func testInterruptionRetainsOnlyOptedInAudioForSameGateway() async throws {
        let server = try LoopbackGateway()
        defer { server.stop() }
        try await waitUntil { (server.port ?? 0) > 0 }
        let settings = preferences()
        let original = "http://127.0.0.1:\(try XCTUnwrap(server.port))/test/v1"
        for replay in [true, false] {
            settings.openAIBaseURL = original
            let mic = SampleMic()
            let session = TranscriptionSession(replay: replay, delay: .low, microphone: mic)
            defer { session.clear() }
            session.start(settings: settings)
            try await waitUntil { session.phase == .live }
            mic.emit?(Data(repeating: 1, count: 9600))
            try await waitUntil { session.transcript == "Working" }
            mic.emit?(nil)
            try await waitUntil { session.phase == .failed }
            XCTAssertEqual(session.canRetry, replay)
            XCTAssertEqual(session.hasAudio, replay)
            if replay {
                settings.openAIBaseURL = original + "/other"
                session.start(settings: settings)
                XCTAssertEqual(session.failure, .changedGateway)
                settings.openAIBaseURL = original
                session.start(settings: settings)
                try await waitUntil { session.phase == .complete }
                XCTAssertEqual(session.transcript, "Hello")
                XCTAssertNil(mic.emit)
            } else {
                session.start(settings: settings)
                XCTAssertEqual(session.phase, .failed)
                XCTAssertNil(session.exportAudio())
            }
        }
    }

    func testLoopbackReconnectPauseStopAndRetention() async throws {
        let server = try LoopbackGateway()
        defer { server.stop() }
        let settings = preferences()
        try await waitUntil { (server.port ?? 0) > 0 }
        settings.openAIBaseURL = "http://127.0.0.1:\(try XCTUnwrap(server.port))/test/v1"
        for replay in [false, true] {
            let mic = SampleMic()
            let session = TranscriptionSession(replay: replay, delay: .medium, microphone: mic)
            defer { session.clear() }
            session.start(settings: settings)
            XCTAssertNil(mic.emit)
            try await waitUntil { session.phase == .live }
            mic.emit?(Data(repeating: 1, count: 9600))
            try await waitUntil { session.transcript == "Working" }
            let oldTap = mic.emit
            session.pauseOrResume()
            XCTAssertNil(mic.emit)
            oldTap?(Data(count: 4800))
            try await waitUntil { session.transcript == "Hello" }
            XCTAssertEqual(session.elapsed, 0.2)
            session.pauseOrResume()
            mic.emit?(Data(repeating: 2, count: 9600))
            try await waitUntil { session.transcript == "Hello\nWorking" }
            session.stop()
            XCTAssertNil(mic.emit)
            try await waitUntil { session.phase == .complete }
            XCTAssertEqual(session.transcript, "Hello\nWorld")
            XCTAssertEqual(session.hasAudio, replay)
            if replay {
                let wav = try XCTUnwrap(session.exportAudio())
                XCTAssertEqual(wav.count, 44 + 19200)
                XCTAssertEqual(try AVAudioPlayer(data: wav).duration, 0.4, accuracy: 0.01)
                session.seek(0.1)
                XCTAssertEqual(session.position, 0.1)
            } else { XCTAssertNil(session.exportAudio()) }
            session.clear()
            XCTAssertEqual(session.transcript, "")
            XCTAssertNil(session.exportAudio())
        }
    }
}

/// Exercise URLSession's actual WebSocket transport with synthetic PCM only.
/// Drop the first connection before its commit is acknowledged.
private final class LoopbackGateway {
    private let listener: NWListener
    private var connections = [NWConnection]()
    var port: UInt16? { listener.port?.rawValue }
    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        parameters.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.connections.append(connection)
            connection.start(queue: .main)
            self.read(connection, audio: Data())
        }
        listener.start(queue: .main)
    }
    func stop() { listener.cancel(); connections.forEach { $0.cancel() } }

    private func read(_ connection: NWConnection, audio: Data) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, error == nil, let data,
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            func reply(_ json: String) {
                let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
                let context = NWConnection.ContentContext(identifier: "reply", metadata: [metadata])
                connection.send(content: Data(json.utf8), contentContext: context, isComplete: true,
                                completion: .contentProcessed { _ in })
            }
            var pcm = audio
            switch event["type"] as? String {
            case "session.update":
                reply(#"{"type":"session.updated"}"#)
            case "input_audio_buffer.append":
                guard let raw = event["audio"] as? String, let chunk = Data(base64Encoded: raw) else { return }
                pcm.append(chunk)
                if pcm.count == 9600 {
                    let id = pcm.first == 1 ? "a" : "b"
                    reply(#"{"type":"conversation.item.input_audio_transcription.delta","item_id":"\#(id)","delta":"Working"}"#)
                }
            case "input_audio_buffer.commit":
                if self.connections.count == 1 { connection.cancel(); return }
                XCTAssertEqual(pcm.count, 9600)
                let id = pcm.first == 1 ? "a" : "b"
                let text = id == "a" ? "Hello" : "World"
                reply(#"{"type":"input_audio_buffer.committed","item_id":"\#(id)"}"#)
                reply(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"\#(id)","transcript":"\#(text)"}"#)
                pcm.removeAll()
            default: XCTFail("Unexpected client event")
            }
            self.read(connection, audio: pcm)
        }
    }
}
