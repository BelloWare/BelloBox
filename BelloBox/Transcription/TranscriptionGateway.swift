import Foundation

enum CaptionDelay: String, CaseIterable {
    case minimal, low, medium, high, xhigh
    var label: String {
        switch self {
        case .minimal: return "Fastest"
        case .low: return "Fast"
        case .medium: return "Balanced"
        case .high: return "Accurate"
        case .xhigh: return "Most context"
        }
    }
}

enum CaptionFailure: Error, Equatable {
    case busy, endpoint, changedGateway, permission, microphone, connection, rejected, timeout, overflow
    var message: String {
        switch self {
        case .busy: return "Another transcription is listening. Stop it and try again."
        case .endpoint: return "Set an HTTPS OpenAI-compatible base URL in AI Provider. Local gateways can use HTTP."
        case .changedGateway: return "Restore the original gateway URL to retry this audio."
        case .permission: return "Allow microphone access in System Settings, then try again."
        case .microphone: return "The microphone stopped delivering audio. Check your input device and try again."
        case .connection: return "Connection interrupted. Check your network and gateway’s Realtime WebSocket support."
        case .rejected: return "The gateway declined transcription. Check the API key, model access and Realtime route."
        case .timeout: return "The gateway took too long to respond. Check its Realtime support."
        case .overflow: return "Stopped because the gateway fell behind. Some speech may be missing."
        }
    }
}

/// One monotonic clock per connection. Only progress on the oldest
/// outstanding phrase extends its idle deadline, never the hard deadline.
struct CaptionDeadlines {
    static let handshake: TimeInterval = 45
    static let idle: TimeInterval = 60
    static let maximumWait: TimeInterval = 120
    // The first turn is already buffered when its response timer starts.
    static let pendingLimit = CaptionBuffer.turnLimit + Int(maximumWait) * CaptionAudio.bytesPerSecond

    private var connectingSince: TimeInterval?
    private var waitingSince: TimeInterval?
    private var lastProgress: TimeInterval = 0
    private var previous: CaptionBuffer.Head?

    mutating func connect(at now: TimeInterval) {
        self = CaptionDeadlines()
        connectingSince = now
    }

    mutating func ready() { connectingSince = nil }

    mutating func update(_ head: CaptionBuffer.Head?, at now: TimeInterval) {
        guard connectingSince == nil, head != previous else { return }
        defer { previous = head }
        guard let head else { waitingSince = nil; return }
        if waitingSince == nil || head.start != previous?.start {
            waitingSince = now
        }
        lastProgress = now
    }

    func expired(at now: TimeInterval) -> Bool {
        if let connectingSince { return now - connectingSince >= Self.handshake }
        guard let waitingSince else { return false }
        return now - lastProgress >= Self.idle || now - waitingSince >= Self.maximumWait
    }
}

struct TranscriptionGateway {
    let request: URLRequest
    let update: String

    init(base: String, key: String, model: String, delay: CaptionDelay) throws {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, model.utf8.count <= 200,
              var parts = URLComponents(string: base.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil else { throw CaptionFailure.endpoint }
        switch parts.scheme?.lowercased() {
        case "https": parts.scheme = "wss"
        case "http" where ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host.lowercased()):
            parts.scheme = "ws"
        default: throw CaptionFailure.endpoint
        }
        while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        parts.percentEncodedPath += "/realtime"
        parts.queryItems = [URLQueryItem(name: "intent", value: "transcription")]
        guard let url = parts.url else { throw CaptionFailure.endpoint }
        var request = URLRequest(url: url, timeoutInterval: CaptionDeadlines.maximumWait)
        let token = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        else if host.lowercased() == "api.openai.com" { throw CaptionFailure.rejected }
        self.request = request
        var transcription = ["model": model]
        if model.contains("gpt-live-transcribe") { transcription["delay"] = delay.rawValue }
        let input: [String: Any] = [
            "format": ["type": "audio/pcm", "rate": 24000],
            "transcription": transcription, "turn_detection": NSNull()
        ]
        let payload: [String: Any] = ["type": "session.update",
                                      "session": ["type": "transcription", "audio": ["input": input]]]
        update = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
    }
}

protocol CaptionSocket: AnyObject {
    func send(_ text: String) async throws
    func next() async throws -> String
    func close()
}

private final class NoGatewayRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class GatewaySocket: CaptionSocket {
    private let session: URLSession
    private let task: URLSessionWebSocketTask
    init(_ request: URLRequest) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = CaptionDeadlines.maximumWait
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        session = URLSession(configuration: config, delegate: NoGatewayRedirect(), delegateQueue: nil)
        task = session.webSocketTask(with: request)
        task.maximumMessageSize = 1_048_576
        task.resume()
    }
    func send(_ text: String) async throws { try await task.send(.string(text)) }
    func next() async throws -> String {
        switch try await task.receive() {
        case .string(let text): return text
        case .data(let data): return String(decoding: data, as: UTF8.self)
        @unknown default: throw CaptionFailure.connection
        }
    }
    func close() {
        task.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
    }
}

struct CaptionEvent: Decodable {
    let type: String
    let item_id: String?
    let delta: String?
    let transcript: String?
}

/// Hold only unconfirmed turns for retry. Completion order can differ from
/// commit order, and partial text may arrive before the commit acknowledgment.
struct CaptionBuffer {
    static let turnLimit = 15 * CaptionAudio.bytesPerSecond

    struct Turn {
        let start: Int
        var audio = Data()
        var committed = false
        var item: String?
        var final: String?
        var sent = 0
        var commitSent = false
    }
    struct Segment: Identifiable {
        let id: Int
        let text: String
        let final: Bool
    }
    private(set) var turns: [Turn] = []
    private(set) var finished: [Segment] = []
    private var deltas: [String: String] = [:]
    private var partialIDs: [String] = []
    private var silence = 0
    private var voiced = false
    private(set) var bytes = 0
    var pendingBytes: Int { turns.reduce(0) { $0 + $1.audio.count } }

    struct Head: Equatable {
        let start: Int
        let item: String?
        let textBytes: Int
    }

    var pendingHead: Head? {
        guard let first = turns.first, first.committed else { return nil }
        // Before the commit acknowledgment the first partial ID is provisional.
        let id = first.item ?? partialIDs.first
        return Head(start: first.start, item: first.item, textBytes: id.flatMap { deltas[$0]?.utf8.count } ?? 0)
    }

    var live: [Segment] {
        var unassigned = partialIDs.makeIterator()
        return turns.compactMap { turn -> Segment? in
            let id = turn.item ?? unassigned.next()
            guard let text = turn.final ?? id.flatMap({ deltas[$0] }), !text.isEmpty else { return nil }
            return Segment(id: turn.start, text: text, final: turn.final != nil)
        }
    }
    mutating func append(_ data: Data, loud: Bool) {
        if turns.last?.committed != false { turns.append(Turn(start: bytes)) }
        bytes += data.count
        let i = turns.count - 1
        turns[i].audio.append(data)
        voiced = voiced || loud
        silence = loud ? 0 : silence + data.count
        if turns[i].audio.count >= Self.turnLimit || (voiced && silence >= 33600 && turns[i].audio.count >= CaptionAudio.bytesPerSecond) {
            commit()
        }
    }
    mutating func commit() {
        guard let i = turns.indices.last, !turns[i].committed else { return }
        if turns[i].audio.count < 9600 { turns[i].audio.append(Data(count: 9600 - turns[i].audio.count)) }
        turns[i].committed = true
        silence = 0
        voiced = false
    }
    mutating func nextMessage() -> String? {
        for i in turns.indices where !turns[i].commitSent && turns[i].final == nil {
            let start = turns[i].sent
            let end = min(start + 4800, turns[i].audio.count)
            if end > start {
                turns[i].sent = end
                let audio = turns[i].audio[start..<end].base64EncodedString()
                return #"{"type":"input_audio_buffer.append","audio":"\#(audio)"}"#
            }
            if turns[i].committed {
                turns[i].commitSent = true
                return #"{"type":"input_audio_buffer.commit"}"#
            }
        }
        return nil
    }
    mutating func receive(_ event: CaptionEvent) throws {
        if event.type == "error" || event.type == "conversation.item.input_audio_transcription.failed" {
            throw CaptionFailure.rejected
        }
        guard let id = event.item_id else { return }
        switch event.type {
        case "input_audio_buffer.committed":
            guard !turns.contains(where: { $0.item == id }),
                  let i = turns.firstIndex(where: { $0.commitSent && $0.item == nil }) else { return }
            turns[i].item = id
            partialIDs.removeAll { $0 == id }
        case "conversation.item.input_audio_transcription.delta":
            guard let delta = event.delta, !delta.isEmpty, !turns.isEmpty, deltas.count <= 64,
                  (deltas[id]?.utf8.count ?? 0) + delta.utf8.count < 100_000 else { return }
            if deltas[id] == nil && !turns.contains(where: { $0.item == id }) { partialIDs.append(id) }
            deltas[id, default: ""] += delta
        case "conversation.item.input_audio_transcription.completed":
            guard let i = turns.firstIndex(where: { $0.item == id && $0.final == nil }),
                  let text = event.transcript else { return }
            turns[i].final = text.trimmingCharacters(in: .whitespacesAndNewlines)
            turns[i].audio = Data()
            deltas.removeValue(forKey: id)
            while let turn = turns.first, let text = turn.final {
                if !text.isEmpty { finished.append(Segment(id: turn.start, text: text, final: true)) }
                turns.removeFirst()
            }
        default: break
        }
    }
    mutating func rewind() {
        partialIDs.removeAll()
        deltas.removeAll()
        for i in turns.indices where turns[i].final == nil {
            turns[i].sent = 0
            turns[i].commitSent = false
            turns[i].item = nil
        }
    }
}
