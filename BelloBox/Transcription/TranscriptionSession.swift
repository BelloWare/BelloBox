import AppKit
import AVFoundation

@MainActor
final class TranscriptionSession: ObservableObject {
    enum Phase: String {
        case idle = "Ready", preparing = "Connecting", live = "Listening", paused = "Paused"
        case finishing = "Finishing", complete = "Finished", failed = "Interrupted"
    }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var reconnecting = false
    @Published private(set) var failure: CaptionFailure?
    @Published private(set) var segments: [CaptionBuffer.Segment] = []
    @Published private(set) var elapsed = 0.0
    @Published private(set) var level = 0.0
    @Published var position = 0.0
    @Published var playing = false
    @Published var notice: String?
    @Published var replay: Bool
    @Published var delay: CaptionDelay
    private var maximumBytes = CaptionAudio.maxBytes
    private var buffer = CaptionBuffer()
    private var pcm = Data()
    private var player: AVAudioPlayer?
    private var playbackTask: Task<Void, Never>?
    private let microphone: CaptionInput
    private let makeSocket: (URLRequest) -> CaptionSocket
    private var retryURL: URL?
    private var gateway: TranscriptionGateway?
    private var socket: CaptionSocket?
    private var reader: Task<Void, Never>?
    private var sender: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    @Published private(set) var ready = false
    private var retries = 0
    private var run = UUID()
    private var connection = UUID()
    private var tap = UUID()
    private var lastAudio: TimeInterval = 0
    private var deadlines = CaptionDeadlines()
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private(set) var destination = ""
    private(set) var model = ""
    var active: Bool { [.preparing, .live, .paused, .finishing].contains(phase) }
    var hasAudio: Bool { !active && !pcm.isEmpty }
    var canRetry: Bool { phase == .failed && replay && !buffer.turns.isEmpty }
    /// Closing or quitting now would lose words or a replay that only exist here.
    var hasUnsavedWork: Bool {
        (active && elapsed > 0) || (!segments.isEmpty && savedWords != transcript) || (hasAudio && !audioIsSaved)
    }
    var savedWords: String?
    private var audioIsSaved = false
    func savedAudio() { audioIsSaved = hasAudio }
    private(set) var startedAt = Date()
    var transcript: String { segments.map(\.text).joined(separator: "\n") }

    init(replay: Bool, delay: CaptionDelay, microphone: CaptionInput? = nil,
         makeSocket: @escaping (URLRequest) -> CaptionSocket = { GatewaySocket($0) }) {
        self.replay = replay
        self.delay = delay
        self.microphone = microphone ?? CaptionMicrophone()
        self.makeSocket = makeSocket
    }

    func start(settings: AppSettings, bufferWhileConnecting: Bool = false, maximumSeconds: Int = 1800) {
        guard phase == .idle || (phase == .failed && (canRetry || elapsed == 0)) else { return }
        stopPlayback()
        notice = nil
        failure = nil
        maximumBytes = min(1800, max(1, maximumSeconds)) * CaptionAudio.bytesPerSecond
        let retry = canRetry
        do {
            let config = try TranscriptionGateway(base: settings.openAIBaseURL, key: settings.transcriptionKey(),
                                                  model: settings.transcriptionModel, delay: delay)
            guard !retry || retryURL == config.request.url else { throw CaptionFailure.changedGateway }
            retryURL = config.request.url
            destination = config.request.url?.host ?? ""
            model = settings.transcriptionModel
            gateway = config
        } catch { fail(error as? CaptionFailure ?? .endpoint); return }
        retries = 0
        phase = retry ? .finishing : .preparing
        if !retry { startedAt = Date() }
        let token = UUID()
        run = token
        if retry {
            buffer.rewind()
            connect()
            return
        }
        Task { [weak self, microphone] in
            let granted = await microphone.authorize()
            guard let self, self.run == token else { return }
            if !granted { self.fail(.permission); return }
            // A short dictation may finish before the gateway handshake.
            // Capture into the same bounded turn queue, but send nothing
            // until the gateway acknowledges the configuration.
            if bufferWhileConnecting {
                do { try self.listen() } catch { self.fail(error as? CaptionFailure ?? .microphone); return }
            }
            self.connect()
        }
    }

    private func connect() {
        guard let gateway else { return }
        let channel = makeSocket(gateway.request)
        socket = channel
        let id = UUID()
        connection = id
        deadlines.connect(at: now)
        reader = Task { [weak self] in
            do {
                try await channel.send(gateway.update)
                while !Task.isCancelled {
                    let raw = try await channel.next()
                    guard let self, self.connection == id else { return }
                    let event = try JSONDecoder().decode(CaptionEvent.self, from: Data(raw.utf8))
                    try self.receive(event)
                }
            } catch {
                guard let self, self.connection == id else { return }
                self.interrupted(error as? CaptionFailure ?? .connection)
            }
        }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, self.connection == id else { return }
                if self.phase == .live && self.now - self.lastAudio > 4 {
                    self.fail(.microphone)
                } else if self.deadlines.expired(at: self.now) {
                    self.interrupted(.timeout)
                }
            }
        }
    }

    private func receive(_ event: CaptionEvent) throws {
        if event.type == "session.updated" || event.type == "transcription_session.updated" {
            guard !ready else { return }
            deadlines.ready()
            ready = true
            reconnecting = false
            if phase == .preparing { try listen() }
            pump()
            return
        }
        let previousStart = buffer.turns.first?.start
        try buffer.receive(event)
        let head = buffer.pendingHead
        if previousStart != buffer.turns.first?.start { retries = 0 }
        deadlines.update(head, at: now)
        segments = buffer.finished + buffer.live
        finishIfReady()
    }

    private func listen() throws {
        let id = UUID()
        tap = id
        lastAudio = now
        phase = .live
        try microphone.start { [weak self] chunk in
            DispatchQueue.main.async {
                guard let self, self.tap == id, self.phase == .live else { return }
                guard let chunk else { self.fail(.microphone); return }
                if !chunk.isEmpty { self.capture(chunk) }
            }
        }
    }

    private func capture(_ chunk: Data) {
        lastAudio = now
        level = CaptionAudio.level(chunk)
        let chunk = chunk.prefix(maximumBytes - buffer.bytes)
        if replay { pcm.append(chunk) }
        buffer.append(chunk, loud: level > 0.035)
        elapsed = Double(buffer.bytes) / Double(CaptionAudio.bytesPerSecond)
        if buffer.pendingBytes > CaptionDeadlines.pendingLimit { fail(.overflow); return }
        if buffer.bytes >= maximumBytes {
            if maximumBytes == CaptionAudio.maxBytes { notice = "Reached the 30-minute session limit." }
            stop()
            return
        }
        pump()
    }

    private func pump() {
        guard ready, let socket else { return }
        deadlines.update(buffer.pendingHead, at: now)
        guard sender == nil else { return }
        let id = connection
        sender = Task { [weak self] in
            while let self, self.connection == id {
                guard let message = self.buffer.nextMessage() else { self.sender = nil; return }
                do { try await socket.send(message) }
                catch {
                    if self.connection == id { self.interrupted(.connection) }
                    return
                }
            }
        }
    }

    private func interrupted(_ error: CaptionFailure) {
        guard error != .rejected && error != .microphone && error != .busy, retries < 2 else { fail(error); return }
        disconnect()
        buffer.rewind()
        retries += 1
        reconnecting = true
        let token = run
        let wait = retries
        reader = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait) * 700_000_000)
            guard let self, token == self.run, !Task.isCancelled else { return }
            self.connect()
        }
    }

    func pauseOrResume() {
        if phase == .live {
            stopInput()
            phase = .paused
            buffer.commit()
            pump()
        } else if phase == .paused {
            do { try listen() } catch { fail(error as? CaptionFailure ?? .microphone) }
        }
    }

    func stop() {
        guard active else { return }
        if phase == .preparing { clear(); return }
        if phase == .finishing { fail(.connection); return }
        stopInput()
        phase = .finishing
        buffer.commit()
        pump()
        finishIfReady()
    }

    private func finishIfReady() {
        guard phase == .finishing, buffer.turns.isEmpty else { return }
        shutdown()
        phase = .complete
    }

    private func fail(_ error: CaptionFailure) {
        shutdown()
        failure = error
        phase = .failed
        buffer.commit()
        if !replay { buffer = CaptionBuffer() }
    }

    private func stopInput() {
        tap = UUID()
        microphone.stop()
        level = 0
    }
    private func disconnect() {
        connection = UUID()
        ready = false
        sender?.cancel()
        sender = nil
        reader?.cancel()
        reader = nil
        watchdog?.cancel()
        watchdog = nil
        socket?.close()
        socket = nil
    }
    private func shutdown() {
        run = UUID()
        stopInput()
        disconnect()
        reconnecting = false
        gateway = nil
    }
    func clear() {
        shutdown()
        stopPlayback()
        buffer = CaptionBuffer()
        pcm = Data()
        retryURL = nil
        segments = []
        elapsed = 0
        savedWords = nil
        audioIsSaved = false
        position = 0
        notice = nil
        failure = nil
        phase = .idle
    }

    func exportAudio() -> Data? { hasAudio ? CaptionAudio.wave(pcm) : nil }
    func seek(_ time: Double) {
        position = min(elapsed, max(0, time))
        player?.currentTime = position
    }
    func play(from time: Double? = nil) {
        guard hasAudio else { return }
        if playing && time == nil { stopPlayback(); return }
        do {
            if player == nil { player = try AVAudioPlayer(data: CaptionAudio.wave(pcm)) }
            guard let player else { return }
            seek(time ?? (position >= elapsed ? 0 : position))
            guard player.play() else { throw CaptionFailure.microphone }
            playing = true
            playbackTask?.cancel()
            playbackTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    guard !Task.isCancelled, let self else { return }
                    self.position = player.currentTime
                    if !player.isPlaying { self.position = 0; self.stopPlayback(); return }
                }
            }
        } catch { notice = "Couldn’t play audio. Check your Mac’s audio output." }
    }
    private func stopPlayback() {
        playbackTask?.cancel()
        playbackTask = nil
        player?.stop()
        player = nil
        playing = false
    }
}
