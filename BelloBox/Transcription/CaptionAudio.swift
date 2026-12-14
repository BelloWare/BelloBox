import AVFoundation

@MainActor
protocol CaptionInput: AnyObject {
    func authorize() async -> Bool
    func start(deliver: @escaping (Data?) -> Void) throws
    func stop()
}

final class CaptionMicrophone: CaptionInput {
    private static weak var owner: CaptionMicrophone?
    private var engine: AVAudioEngine?
    func authorize() async -> Bool {
        if MicrophonePermission.status() == .notDetermined { return await MicrophonePermission.request().isGranted }
        return MicrophonePermission.status().isGranted
    }
    func start(deliver: @escaping (Data?) -> Void) throws {
        guard Self.owner == nil else { throw CaptionFailure.busy }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let source = input.outputFormat(forBus: 0)
        let encoder = try CaptionEncoder(source)
        input.installTap(onBus: 0, bufferSize: 2048, format: nil) { buffer, _ in
            deliver(encoder.encode(buffer))
        }
        Self.owner = self
        self.engine = engine
        do { try engine.start() } catch { stop(); throw CaptionFailure.microphone }
    }
    func stop() {
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        if Self.owner === self { Self.owner = nil }
    }
    deinit { MainActor.assumeIsolated { stop() } }
}

final class CaptionEncoder {
    let converter: AVAudioConverter
    init(_ source: AVAudioFormat) throws {
        guard source.channelCount > 0, source.sampleRate > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: source, to: format) else { throw CaptionFailure.microphone }
        converter.primeMethod = .none
        self.converter = converter
    }

    func encode(_ buffer: AVAudioPCMBuffer) -> Data? {
        guard buffer.format == converter.inputFormat else { return nil }
        let frames = ceil(Double(buffer.frameLength) * 24000 / buffer.format.sampleRate)
        guard let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, state in
            if supplied { state.pointee = .noDataNow; return nil }
            supplied = true
            state.pointee = .haveData
            return buffer
        }
        guard status != .error, let samples = out.int16ChannelData?[0] else { return nil }
        return Data(bytes: samples, count: Int(out.frameLength) * 2)
    }
}

enum CaptionAudio {
    static let bytesPerSecond = 48000
    static let maxBytes = 30 * 60 * bytesPerSecond
    static func level(_ data: Data) -> Double {
        data.withUnsafeBytes { bytes in
            let samples = bytes.bindMemory(to: Int16.self)
            var sum = 0.0
            for value in samples { sum += Double(value) * Double(value) }
            return min(1, sqrt(sum / Double(max(1, samples.count))) / 6000)
        }
    }
    static func wave(_ pcm: Data) -> Data {
        var file = Data("RIFF".utf8)
        func write<T: FixedWidthInteger>(_ number: T) {
            withUnsafeBytes(of: number.littleEndian) { file.append(contentsOf: $0) }
        }
        write(UInt32(36 + pcm.count))
        file.append(Data("WAVEfmt ".utf8))
        write(UInt32(16))
        write(UInt16(1))
        write(UInt16(1))
        write(UInt32(24000))
        write(UInt32(bytesPerSecond))
        write(UInt16(2))
        write(UInt16(16))
        file.append(Data("data".utf8))
        write(UInt32(pcm.count))
        file.append(pcm)
        return file
    }
}
