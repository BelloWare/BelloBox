import AppKit
import AVFoundation
import Network
import SwiftUI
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

    func testGestureRequiresTheConfiguredPhysicalKeyAndReleasesOnce() {
        for key in [DictationKey.fn, .rightOption, .rightControl] {
            var gesture = DictationGesture(key)
            XCTAssertNil(gesture.flagsChanged(code: 123, flags: key.flag))
            XCTAssertNil(gesture.flagsChanged(code: key.code, flags: [key.flag, .shift]))
            XCTAssertEqual(gesture.flagsChanged(code: key.code, flags: key.flag), .arm)
            XCTAssertNil(gesture.flagsChanged(code: key.code, flags: key.flag))
            XCTAssertEqual(gesture.flagsChanged(code: key.code, flags: []), .release)
            XCTAssertNil(gesture.flagsChanged(code: key.code, flags: []))
            XCTAssertEqual(gesture.flagsChanged(code: key.code, flags: key.flag), .arm)
            XCTAssertEqual(gesture.flagsChanged(code: 56, flags: [key.flag, .shift]), .cancel)
            XCTAssertNil(gesture.flagsChanged(code: key.code, flags: []))
        }
        var disabled = DictationGesture(.off)
        XCTAssertNil(disabled.flagsChanged(code: 63, flags: .function))
    }

    func testDictationDeliveryRequiresTextAndMatchingFocus() {
        var events = [String]()
        func deliver(_ text: String, enabled: Bool = true, sameField: Bool = true, writable: Bool = true) -> DictationDelivery.Result {
            events.removeAll()
            return DictationDelivery.deliver(text, paste: enabled, copy: { events.append($0); return writable },
                focused: { events.append("checked"); return sameField }, send: { events.append("paste") })
        }
        XCTAssertEqual(deliver(" \n"), .empty)
        XCTAssertEqual(events, [])
        XCTAssertEqual(deliver(" word ", enabled: false), .copied)
        XCTAssertEqual(events, ["word"])
        XCTAssertEqual(deliver("word", writable: false), .failed)
        XCTAssertEqual(events, ["word"])
        XCTAssertEqual(deliver("word", sameField: false), .moved)
        XCTAssertEqual(events, ["word", "checked"])
        XCTAssertEqual(deliver("  A sentence.  "), .requested)
        XCTAssertEqual(events, ["A sentence.", "checked", "paste"])
    }

    func testHoldPreferencesAreOptInAndPersist() {
        let name = "Dictation.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let keys = SampleKeyStore()
        let initial = AppSettings(defaults: defaults, apiKeyStore: keys)
        XCTAssertEqual(initial.dictationKey, .off)
        XCTAssertTrue(initial.pasteDictation)
        initial.dictationKey = .fn
        initial.pasteDictation = false
        let restored = AppSettings(defaults: defaults, apiKeyStore: keys)
        XCTAssertEqual(restored.dictationKey, .fn)
        XCTAssertFalse(restored.pasteDictation)
        XCTAssertTrue(keys.reads.isEmpty)
    }

    func testChatProbeRejectsBlankReplies() {
        guard case .failure = ProviderConfigView.testResult(reply: " \n ", model: "example") else { return XCTFail() }
        XCTAssertEqual(ProviderConfigView.testResult(reply: " Hello ", model: "example"), .success("example replied · Hello"))
    }

    func testHoldControllerIgnoresTapsAndCopiesOnceOnRelease() async throws {
        let server = try LoopbackGateway(dropFirst: false)
        defer { server.stop() }
        try await waitUntil { (server.port ?? 0) > 0 }
        let settings = preferences()
        settings.openAIBaseURL = "http://127.0.0.1:\(try XCTUnwrap(server.port))/test/v1"
        settings.dictationKey = .fn
        settings.pasteDictation = false
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("untouched", forType: .string)
        let mic = SampleMic()
        var flags: NSEvent.ModifierFlags = []
        let controller = HoldDictation(settings: settings, accessibility: AccessibilityService(),
            trusted: { true }, modifiers: { flags }, board: board,
            makeSession: { TranscriptionSession(replay: false, delay: $0, microphone: mic) })
        defer { controller.reset() }
        func hold(_ down: Bool) {
            flags = down ? .function : []
            controller.handle(code: DictationKey.fn.code, flags: flags)
        }
        hold(true)
        hold(false)
        try await Task.sleep(nanoseconds: 220_000_000)
        XCTAssertFalse(controller.busy)
        XCTAssertNil(mic.emit)
        let key = NSApp.keyWindow
        hold(true)
        try await waitUntil { mic.emit != nil }
        XCTAssertTrue(NSApp.keyWindow === key)
        mic.emit?(Data(repeating: 1, count: 9600))
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(board.string(forType: .string), "untouched")
        hold(false)
        XCTAssertNil(mic.emit)
        try await waitUntil { !controller.busy }
        XCTAssertEqual(board.string(forType: .string), "Hello")
        let revision = board.changeCount
        hold(false)
        XCTAssertEqual(board.changeCount, revision)
    }

    func testShortHoldCanFinishBeforeHandshakeAndRetry() async throws {
        let server = try LoopbackGateway(ackDelay: 0.25)
        defer { server.stop() }
        try await waitUntil { (server.port ?? 0) > 0 }
        let settings = preferences()
        settings.openAIBaseURL = "http://127.0.0.1:\(try XCTUnwrap(server.port))/test/v1"
        let mic = SampleMic()
        let session = TranscriptionSession(replay: false, delay: .low, microphone: mic)
        defer { session.clear() }
        session.start(settings: settings, bufferWhileConnecting: true)
        try await waitUntil { mic.emit != nil }
        XCTAssertFalse(session.ready)
        mic.emit?(Data(repeating: 1, count: 9600))
        try await waitUntil { session.elapsed > 0 }
        session.stop()
        XCTAssertNil(mic.emit)
        XCTAssertEqual(session.phase, .finishing)
        XCTAssertFalse(session.ready)
        try await waitUntil { session.phase == .complete }
        XCTAssertNil(mic.emit)
        XCTAssertEqual(session.transcript, "Hello")
        XCTAssertNil(session.exportAudio())
    }

    func testMicrophoneProbeCapsAudioAndCanCancelBeforeHandshake() async throws {
        let server = try LoopbackGateway(ackDelay: 0.08, expectedBytes: 288000, dropFirst: false)
        defer { server.stop() }
        try await waitUntil { (server.port ?? 0) > 0 }
        let settings = preferences()
        settings.openAIBaseURL = "http://127.0.0.1:\(try XCTUnwrap(server.port))/test/v1"
        let mic = SampleMic()
        let session = TranscriptionSession(replay: false, delay: .low, microphone: mic)
        defer { session.clear() }
        session.start(settings: settings, maximumSeconds: 6)
        session.clear()
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertNil(mic.emit)
        XCTAssertEqual(session.phase, .idle)
        session.start(settings: settings, maximumSeconds: 6)
        try await waitUntil { mic.emit != nil }
        mic.emit?(Data(repeating: 1, count: 300000))
        try await waitUntil { session.phase == .complete }
        XCTAssertNil(mic.emit)
        XCTAssertEqual(session.elapsed, 6)
        XCTAssertEqual(session.transcript, "Hello")
        XCTAssertNil(session.exportAudio())
    }

    func testHandshakeAndFinalWaitHaveIndependentBudgets() {
        var timer = CaptionDeadlines()
        timer.connect(at: 0)
        XCTAssertFalse(timer.expired(at: 44))
        XCTAssertTrue(timer.expired(at: 45))
        timer.connect(at: 50)
        timer.ready()
        XCTAssertFalse(timer.expired(at: 200), "An idle, connected session has no pending phrase")
        let head = CaptionBuffer.Head(start: 0, item: nil, textBytes: 0)
        timer.update(head, at: 201)
        timer.update(head, at: 250)
        XCTAssertFalse(timer.expired(at: 260))
        XCTAssertTrue(timer.expired(at: 261), "Audio uploads alone cannot postpone a stalled response")
        timer.connect(at: 262)
        timer.ready()
        timer.update(head, at: 265)
        XCTAssertFalse(timer.expired(at: 300), "Replaying a pending turn gets a fresh deadline")
        timer.update(nil, at: 301)
        XCTAssertFalse(timer.expired(at: 600))
    }

    func testNextPhraseGetsFullWaitAndAudioFitsDuringAStall() {
        var buffer = CaptionBuffer()
        var timer = CaptionDeadlines()
        let turn = Data(count: CaptionBuffer.turnLimit)
        buffer.append(turn, loud: true)
        XCTAssertNotNil(buffer.pendingHead)
        timer.update(buffer.pendingHead, at: 0)
        for _ in 0..<Int(CaptionDeadlines.maximumWait) {
            buffer.append(Data(count: CaptionAudio.bytesPerSecond), loud: true)
        }
        XCTAssertLessThanOrEqual(buffer.pendingBytes, CaptionDeadlines.pendingLimit)
        timer.update(.init(start: turn.count, item: nil, textBytes: 0), at: 55)
        XCTAssertFalse(timer.expired(at: 114))
        XCTAssertTrue(timer.expired(at: 115))
    }

    func testOnlyOldestPhraseProgressExtendsIdleTimeAndWaitStaysBounded() throws {
        var buffer = CaptionBuffer()
        for _ in 0..<2 {
            buffer.append(Data(count: 9600), loud: true)
            buffer.commit()
        }
        while buffer.nextMessage() != nil {}
        var timer = CaptionDeadlines()
        timer.update(buffer.pendingHead, at: 0)
        func event(_ type: String, id: String, at time: TimeInterval, text: String = "") throws {
            try buffer.receive(CaptionEvent(type: type, item_id: id, delta: text, transcript: text))
            timer.update(buffer.pendingHead, at: time)
        }
        let delta = "conversation.item.input_audio_transcription.delta"
        try event(delta, id: "empty", at: 30)
        try event(delta, id: "a", at: 35, text: "one")
        XCTAssertFalse(timer.expired(at: 61))
        try event("input_audio_buffer.committed", id: "a", at: 65)
        try event("input_audio_buffer.committed", id: "b", at: 66)
        try event(delta, id: "a", at: 100, text: " two")
        XCTAssertFalse(timer.expired(at: 119))
        XCTAssertTrue(timer.expired(at: 120), "An endless stream must still time out")

        timer.connect(at: 130)
        timer.ready()
        timer.update(buffer.pendingHead, at: 131)
        try event(delta, id: "b", at: 170, text: "later")
        try event(delta, id: "a", at: 180)
        try event("conversation.item.input_audio_transcription.completed", id: "b", at: 190, text: "later")
        XCTAssertTrue(timer.expired(at: 191), "Empty deltas and other turns cannot hide a stalled first phrase")
    }

    func testGatewayAndSessionConfiguration() throws {
        let settings = preferences()
        let config = try TranscriptionGateway(base: settings.openAIBaseURL, key: "test-key",
                                              model: settings.transcriptionModel, delay: .low)
        XCTAssertGreaterThanOrEqual(config.request.timeoutInterval, CaptionDeadlines.maximumWait)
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

    /// The window's own keys on a session that really runs, over the loopback gateway.
    func testTheWindowsKeysPauseResumeStopAndFind() async throws {
        let server = try LoopbackGateway(dropFirst: false)
        defer { server.stop() }
        let settings = preferences()
        try await waitUntil { (server.port ?? 0) > 0 }
        settings.openAIBaseURL = "http://127.0.0.1:\(try XCTUnwrap(server.port))/test/v1"
        let mic = SampleMic()
        let session = TranscriptionSession(replay: false, delay: .medium, microphone: mic)
        defer { session.clear() }
        let host = NSHostingController(rootView: TranscriptionView(session: session, settings: settings, onSettings: {}, onNew: {}, onSave: { _ in }))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 700, height: 520))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func press(_ key: String, _ modifiers: NSEvent.ModifierFlags = .command) async throws {
            // SwiftUI installs a button's key when it draws it.
            try await Task.sleep(nanoseconds: 120_000_000)
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0))
            XCTAssertTrue(window.performKeyEquivalent(with: event), "Nothing took \(key)")
        }
        try await press("\r")
        try await waitUntil { session.phase == .live }
        mic.emit?(Data(repeating: 1, count: 9600))
        try await waitUntil { session.transcript == "Working" }
        try await press("p")
        XCTAssertEqual(session.phase, .paused)
        XCTAssertNil(mic.emit, "A paused session listens to nothing")
        try await press("p")
        try await waitUntil { session.phase == .live }
        try await press("f")
        try await waitUntil { ((window.firstResponder as? NSTextView)?.delegate as? NSTextField)?.placeholderString == "Find in the transcript" }
        window.firstResponder?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try await waitUntil { !(window.firstResponder is NSTextView) }
        XCTAssertEqual(session.phase, .live, "Escape closes the search, never the session")
        try await press(".")
        try await waitUntil { session.phase == .complete }
        XCTAssertNil(mic.emit)
    }

    func testAFailedDictationKeepsTheWordsAlreadyHeard() async throws {
        let server = try LoopbackGateway(dropFirst: false)
        defer { server.stop() }
        try await waitUntil { (server.port ?? 0) > 0 }
        let settings = preferences()
        settings.openAIBaseURL = "http://127.0.0.1:\(try XCTUnwrap(server.port))/test/v1"
        settings.dictationKey = .fn
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("untouched", forType: .string)
        let mic = SampleMic()
        var session: TranscriptionSession?
        let controller = HoldDictation(settings: settings, accessibility: AccessibilityService(),
            trusted: { true }, modifiers: { .function }, board: board,
            makeSession: { delay in
                let made = TranscriptionSession(replay: false, delay: delay, microphone: mic)
                session = made
                return made
            })
        defer { controller.reset() }
        controller.handle(code: DictationKey.fn.code, flags: .function)
        try await waitUntil { mic.emit != nil }
        mic.emit?(Data(repeating: 1, count: 9600))
        try await waitUntil { session?.transcript == "Working" }
        mic.emit?(nil)
        try await waitUntil { !controller.busy }
        XCTAssertEqual(session?.failure, .microphone)
        XCTAssertEqual(board.string(forType: .string), "Working")
    }

    func testOnlyUnsavedWordsOrAudioAreAskedAbout() async throws {
        let server = try LoopbackGateway(dropFirst: false)
        defer { server.stop() }
        try await waitUntil { (server.port ?? 0) > 0 }
        let settings = preferences()
        settings.openAIBaseURL = "http://127.0.0.1:\(try XCTUnwrap(server.port))/test/v1"
        let mic = SampleMic()
        let session = TranscriptionSession(replay: true, delay: .medium, microphone: mic)
        defer { session.clear() }
        XCTAssertFalse(session.hasUnsavedWork)
        session.start(settings: settings)
        try await waitUntil { session.phase == .live }
        mic.emit?(Data(repeating: 1, count: 9600))
        try await waitUntil { session.transcript == "Working" }
        XCTAssertTrue(session.hasUnsavedWork)
        session.stop()
        try await waitUntil { session.phase == .complete }
        session.savedWords = session.transcript
        XCTAssertTrue(session.hasUnsavedWork, "The replay audio only exists here")
        session.savedAudio()
        XCTAssertFalse(session.hasUnsavedWork)
        session.clear()
        XCTAssertNil(session.savedWords)
    }

    func testOnlyScrollingByHandStopsAndResumesFollowing() throws {
        var reports: [Bool] = []
        let view = ScrollView { Color.clear.frame(width: 200, height: 1000).background(ScrolledByHand { reports.append($0) }) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        func scrollView(_ view: NSView?) -> NSScrollView? {
            (view as? NSScrollView) ?? view?.subviews.lazy.compactMap(scrollView).first
        }
        let scroll = try XCTUnwrap(scrollView(window.contentView))
        func move(to y: CGFloat, byHand: Bool) {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            if byHand { NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll) }
        }
        move(to: 700, byHand: false)
        XCTAssertEqual(reports, [])
        move(to: 200, byHand: true)
        move(to: 700, byHand: true)
        XCTAssertEqual(reports, [false, true])
    }

    func testFindInTheTranscriptStepsThroughMatches() {
        let segments = ["Good morning", "The budget is fixed", "Nothing here", "Budgét again"].enumerated()
            .map { CaptionBuffer.Segment(id: $0.offset * 48_000, text: $0.element, final: true) }
        var find = TranscriptFind()
        find.query = "budget"
        XCTAssertTrue(find.matches(segments).isEmpty, "Closed, it finds nothing")
        find.isOpen = true
        XCTAssertEqual(find.matches(segments), [48_000, 144_000])
        XCTAssertEqual(find.position(segments), "1 of 2")
        find.step(1, in: segments)
        XCTAssertEqual(find.current(segments), 144_000)
        find.step(1, in: segments)
        XCTAssertEqual(find.current(segments), 48_000, "It goes round")
        find.step(-1, in: segments)
        XCTAssertEqual(find.position(segments), "2 of 2")
        find.query = "  "
        XCTAssertTrue(find.matches(segments).isEmpty)
        find.query = "absent"
        XCTAssertNil(find.current(segments))
        XCTAssertEqual(find.position(segments), "No matches")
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
    private let ackDelay: TimeInterval
    private let expectedBytes: Int
    private let dropFirst: Bool
    init(ackDelay: TimeInterval = 0, expectedBytes: Int = 9600, dropFirst: Bool = true) throws {
        self.ackDelay = ackDelay
        self.expectedBytes = expectedBytes
        self.dropFirst = dropFirst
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
                DispatchQueue.main.asyncAfter(deadline: .now() + self.ackDelay) {
                    reply(#"{"type":"session.updated"}"#)
                }
            case "input_audio_buffer.append":
                guard let raw = event["audio"] as? String, let chunk = Data(base64Encoded: raw) else { return }
                pcm.append(chunk)
                if pcm.count == 9600 {
                    let id = pcm.first == 1 ? "a" : "b"
                    reply(#"{"type":"conversation.item.input_audio_transcription.delta","item_id":"\#(id)","delta":"Working"}"#)
                }
            case "input_audio_buffer.commit":
                if self.dropFirst && self.connections.count == 1 { connection.cancel(); return }
                XCTAssertEqual(pcm.count, self.expectedBytes)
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
