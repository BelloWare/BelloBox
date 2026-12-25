import AppKit
import AVFoundation
import CoreImage
import CoreMedia
import Foundation
import ScreenCaptureKit

enum RecordingEngineError: LocalizedError, Equatable {
    case permissionDenied
    case noDisplayFound
    case noWindowFound
    case cannotCreateOutput
    case writerFailed(String)
    case stoppedInSystemMenu
    case streamFailed(String)
    case noFramesWritten
    case recoverableExportFailure(URL, String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Screen Recording permission is required to record video."
        case .noDisplayFound:
            return "No display could be found for this recording."
        case .noWindowFound:
            return "No capturable window could be found for this recording."
        case .cannotCreateOutput:
            return "Could not create the recording file."
        case let .writerFailed(message):
            return "The recording couldn't be saved. \(message)"
        case let .streamFailed(message):
            return "The recording stopped. \(message)"
        case .stoppedInSystemMenu:
            return "The recording was stopped from the menu bar."
        case .noFramesWritten:
            return "The recording did not receive any video frames."
        case let .recoverableExportFailure(_, message):
            return "Your recording is safe, but the finished movie couldn't be made from it. \(message)"
        }
    }
}

struct RecordingTargetDescriptor {
    let filter: SCContentFilter
    let configuration: SCStreamConfiguration
    let outputSettings: RecordingOutputSettings
    let sourceScreenRect: CGRect
    let targetDescription: String
}

final class RecordingEngine: NSObject, SCStreamOutput, SCStreamDelegate {
    private let target: RecordingTarget
    private let options: RecordingOptions
    private let output: RecordingOutputTransaction
    private var captureURL: URL { output.captureURL }
    private let mixAudio: (URL, URL) async throws -> URL
    private let sessionID = RecordingSessionID()
    private let writerQueue = DispatchQueue(label: "BelloBox.Recording.Writer")
    private let renderer = RecordingFrameRenderer()
    private let lifecycleLock = NSLock()

    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var systemAudioInput: AVAssetWriterInput?
    private var microphoneAudioInput: AVAssetWriterInput?
    private var microphoneCapture: MicrophoneSampleCapture?
    private var inputMonitor: RecordingInputMonitor?
    private var privacyGuard: PrivacyGuard?
    private var renderContext: RecordingFrameRenderContext?

    private var startedWriting = false
    private var startTime: CMTime?
    private var wroteVideoFrame = false
    private var finishInitiated = false
    private var discardOutputWhenFinished = false
    private var finishCompleted = false
    private var finishing = false
    private var pauseTimeline = RecordingPauseTimeline()
    private var lastSecureFieldHidden = false
    // ScreenCaptureKit can stop supplying image buffers while a screen is static.
    // Keep one source frame so input overlays and the movie timeline still advance.
    private var latestSourcePixelBuffer: CVPixelBuffer?
    private var lastVideoSourceTime: CMTime?
    private var frameRefreshTimer: DispatchSourceTimer?
#if DEBUG
    private var debugScreenSampleCount = 0
    private var debugImageBufferFrameCount = 0
    private var debugWriterReadyFrameCount = 0
    private var debugAppendedFrameCount = 0
    private var debugScreenStatusCounts: [String: Int] = [:]
    private var debugLastScreenFrameStatus = "none"
    private var debugLastVideoDropReason = "none"
#endif

    var fragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)
    var onFailure: ((Error) -> Void)?
    var onSecureFieldHiddenChange: ((Bool) -> Void)?

    init(target: RecordingTarget, options: RecordingOptions, outputURL: URL = RecordingEngine.defaultOutputURL(),
         mixAudio: @escaping (URL, URL) async throws -> URL = RecordingAudioMixer.mixIfNeeded) {
        self.target = target
        self.options = options
        self.output = RecordingOutputTransaction(destinationURL: outputURL)
        self.mixAudio = mixAudio
        super.init()
    }

    func start() async throws -> RecordingRuntimeState {
        guard ScreenCapturePermission.isTrusted else { throw RecordingEngineError.permissionDenied }
        try output.checkActive()
        let descriptor = try await Self.resolve(target: target, options: options)
        try output.checkActive()
        try prepareWriter(output: descriptor.outputSettings)

        var createdStream: SCStream?
        do {
            self.privacyGuard = PrivacyGuard(detector: PasswordFieldDetector(), options: options)
            let inputMonitor = RecordingInputMonitor(options: options, privacyGuard: privacyGuard)
            inputMonitor.start()
            self.inputMonitor = inputMonitor
            self.renderContext = RecordingFrameRenderContext(
                sourceScreenRect: descriptor.sourceScreenRect,
                outputSize: CGSize(width: descriptor.outputSettings.width, height: descriptor.outputSettings.height),
                clickOverlayMode: options.clickOverlayMode,
                keystrokeMode: options.keystrokeMode,
                secureFieldRedactionMode: options.secureFieldRedactionMode
            )

            let stream = SCStream(filter: descriptor.filter, configuration: descriptor.configuration, delegate: self)
            createdStream = stream
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: writerQueue)
            if options.audioSource.includesSystemAudio {
                try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: writerQueue)
            }
            if options.audioSource.includesMicrophone {
                if #available(macOS 15.0, *) {
                    try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: writerQueue)
                } else {
                    microphoneCapture = try MicrophoneSampleCapture(deviceID: options.microphoneDeviceID, queue: writerQueue) { [weak self] sampleBuffer in
                        self?.appendAudio(sampleBuffer, to: self?.microphoneAudioInput)
                    }
                    microphoneCapture?.start()
                }
            }
            self.stream = stream
            try await stream.startCapture()
            try output.checkActive()
        } catch {
            if let createdStream {
                try? await createdStream.stopCapture()
            }
            cleanupAfterFailedStart()
            throw error
        }

        let runtime = RecordingRuntimeState(
            sessionID: sessionID,
            startedAt: Date(),
            targetDescription: descriptor.targetDescription,
            elapsed: 0,
            isMicEnabled: options.audioSource.includesMicrophone,
            isSystemAudioEnabled: options.audioSource.includesSystemAudio,
            isInputOverlayEnabled: inputMonitor?.isRunning == true,
            isSecureFieldHidden: false,
            clickOverlayMode: inputMonitor?.isRunning == true ? options.clickOverlayMode : .off,
            keystrokeMode: inputMonitor?.isRunning == true ? options.keystrokeMode : .off,
            inputOverlayWarning: (options.clickOverlayMode.isEnabled || options.keystrokeMode != .off) && inputMonitor?.isRunning != true
                ? "Input tracking could not start. Check Input Monitoring permission in System Settings." : nil
        )
        return runtime
    }

    func setPaused(_ paused: Bool) {
        inputMonitor?.setPaused(paused)
        writerQueue.async { [weak self] in
            self?.pauseTimeline.setPaused(paused, at: CMClockGetTime(CMClockGetHostTimeClock()))
        }
    }

    @discardableResult
    func updateInputOverlays(clicks: ClickOverlayMode, keys: KeystrokeCaptureMode) -> Bool {
        guard let inputMonitor else { return false }
        let available = inputMonitor.updateOverlays(clicks: clicks, keys: keys)
        writerQueue.async { [weak self] in
            guard let self, let context = self.renderContext else { return }
            self.renderContext = RecordingFrameRenderContext(
                sourceScreenRect: context.sourceScreenRect,
                outputSize: context.outputSize,
                clickOverlayMode: available ? clicks : .off,
                keystrokeMode: available ? keys : .off,
                secureFieldRedactionMode: context.secureFieldRedactionMode
            )
        }
        return available
    }

    private func cleanupAfterFailedStart() {
        markFinishing()
        inputMonitor?.stop()
        inputMonitor = nil
        microphoneCapture?.stop()
        microphoneCapture = nil
        stream = nil
        privacyGuard = nil
        renderContext = nil
        writerQueue.sync {
            cancelOrDiscardWriter()
            writer = nil
            videoInput = nil
            pixelBufferAdaptor = nil
            systemAudioInput = nil
            microphoneAudioInput = nil
        }
    }

    func stop() async throws -> URL {
        markFinishing()
        inputMonitor?.stop()
        microphoneCapture?.stop()
        if let stream {
            try? await stream.stopCapture()
        }
        return try await finishWriting()
    }

    func cancel() {
        output.cancelPublication()
        markFinishing()
        inputMonitor?.stop()
        microphoneCapture?.stop()
        Task { try? await stream?.stopCapture() }
        writerQueue.async { [weak self] in
            self?.cancelOrDiscardWriter()
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        guard !isFinishing else { return }
        let stopped = (error as? SCStreamError)?.code == .userStopped
        onFailure?(stopped ? RecordingEngineError.stoppedInSystemMenu : .streamFailed(error.localizedDescription))
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of outputType: SCStreamOutputType) {
        guard !isFinishing, sampleBuffer.isValid else { return }
        switch outputType {
        case .screen:
            appendVideo(sampleBuffer)
        case .audio:
            appendAudio(sampleBuffer, to: systemAudioInput)
        default:
            if #available(macOS 15.0, *), outputType == .microphone {
                appendAudio(sampleBuffer, to: microphoneAudioInput)
            }
        }
    }

#if DEBUG
    /// Exercises the real renderer, refresh timer and movie writer using a synthetic
    /// source frame, without requiring Screen Recording permission in the test runner.
    func debugStartWithFrame(_ buffer: CVPixelBuffer, output: RecordingOutputSettings) throws {
        try writerQueue.sync {
            try prepareWriter(output: output)
            inputMonitor = RecordingInputMonitor(options: options)
            renderContext = RecordingFrameRenderContext(
                sourceScreenRect: CGRect(x: 0, y: 0, width: output.width, height: output.height),
                outputSize: CGSize(width: output.width, height: output.height),
                clickOverlayMode: options.clickOverlayMode, keystrokeMode: options.keystrokeMode,
                secureFieldRedactionMode: options.secureFieldRedactionMode
            )
            latestSourcePixelBuffer = buffer
            writeVideoFrame(buffer, at: CMClockGetTime(CMClockGetHostTimeClock()))
        }
    }

    func debugAddOverlayEvent(_ event: TimedOverlayEvent) {
        inputMonitor?.eventStore.add(event)
    }

    var diagnosticsSummary: String {
        writerQueue.sync {
            let statuses = debugScreenStatusCounts
                .sorted { $0.key < $1.key }
                .map { "\($0.key):\($0.value)" }
                .joined(separator: "|")
            return [
                "inputEvents=\(inputMonitor?.eventStore.diagnosticsSummary ?? "none")",
                "screenSamples=\(debugScreenSampleCount)",
                "imageBufferFrames=\(debugImageBufferFrameCount)",
                "writerReadyFrames=\(debugWriterReadyFrameCount)",
                "appendedFrames=\(debugAppendedFrameCount)",
                "lastStatus=\(debugLastScreenFrameStatus)",
                "statuses=\(statuses.isEmpty ? "none" : statuses)",
                "lastDrop=\(debugLastVideoDropReason)",
                "startedWriting=\(startedWriting)",
                "wroteVideoFrame=\(wroteVideoFrame)"
            ].joined(separator: ",")
        }
    }
#endif

    private func prepareWriter(output: RecordingOutputSettings) throws {
        try self.output.checkActive()
        try FileManager.default.createDirectory(at: captureURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let writer = try AVAssetWriter(outputURL: captureURL, fileType: .mov)
        // Keeps the file readable up to a few seconds ago if the app or the Mac goes down.
        writer.movieFragmentInterval = fragmentInterval
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: output.width,
            AVVideoHeightKey: output.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: output.videoBitrate,
                AVVideoExpectedSourceFrameRateKey: output.framesPerSecond,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput) else { throw RecordingEngineError.writerFailed("Video input was rejected.") }
        writer.add(videoInput)

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: output.width,
                kCVPixelBufferHeightKey as String: output.height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
        )

        self.systemAudioInput = options.audioSource.includesSystemAudio
            ? addAudioInput(to: writer, output: output)
            : nil
        self.microphoneAudioInput = options.audioSource.includesMicrophone
            ? addAudioInput(to: writer, output: output)
            : nil
        self.writer = writer
        self.videoInput = videoInput
        self.pixelBufferAdaptor = adaptor
        self.pauseTimeline = RecordingPauseTimeline()
        self.latestSourcePixelBuffer = nil
        self.lastVideoSourceTime = nil
        let timer = DispatchSource.makeTimerSource(queue: writerQueue)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1, leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in
            guard let self, !self.isFinishing, let buffer = self.latestSourcePixelBuffer else { return }
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            if let last = self.lastVideoSourceTime, CMTimeGetSeconds(CMTimeSubtract(now, last)) < 0.08 { return }
            self.writeVideoFrame(buffer, at: now)
        }
        self.frameRefreshTimer = timer
        timer.resume()
        self.finishInitiated = false
        lifecycleLock.lock()
        self.discardOutputWhenFinished = false
        self.finishCompleted = false
        lifecycleLock.unlock()
    }

    private func markFinishing() {
        lifecycleLock.lock()
        finishing = true
        lifecycleLock.unlock()
        writerQueue.async { [weak self] in
            self?.frameRefreshTimer?.cancel()
            self?.frameRefreshTimer = nil
            self?.latestSourcePixelBuffer = nil
        }
    }

    private var isFinishing: Bool {
        lifecycleLock.lock()
        let value = finishing
        lifecycleLock.unlock()
        return value
    }

    private func addAudioInput(to writer: AVAssetWriter, output: RecordingOutputSettings) -> AVAssetWriterInput? {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: output.audioSampleRate,
            AVNumberOfChannelsKey: output.audioChannelCount,
            AVEncoderBitRateKey: 128_000
        ]
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        return input
    }

    private func appendVideo(_ sampleBuffer: CMSampleBuffer) {
        let status = Self.frameStatus(sampleBuffer)
        let sourcePixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
#if DEBUG
        let statusDescription = Self.frameStatusDescription(status)
        debugScreenSampleCount += 1
        debugLastScreenFrameStatus = statusDescription
        debugScreenStatusCounts[statusDescription, default: 0] += 1
        if sourcePixelBuffer != nil {
            debugImageBufferFrameCount += 1
        }
#endif
        guard Self.isRenderableFrame(status: status, hasImageBuffer: sourcePixelBuffer != nil) else {
            if status != .idle { latestSourcePixelBuffer = nil }
#if DEBUG
            debugLastVideoDropReason = "non-renderable status \(statusDescription)"
#endif
            return
        }
        // Do not reuse stale content after the stream reports blank/suspended/stopped.
        guard let sourcePixelBuffer else { return }
        latestSourcePixelBuffer = sourcePixelBuffer
        writeVideoFrame(sourcePixelBuffer, at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
    }

    private func writeVideoFrame(_ sourcePixelBuffer: CVPixelBuffer, at pts: CMTime) {
        guard !isFinishing, pts.isValid,
              lastVideoSourceTime.map({ CMTimeCompare(pts, $0) > 0 }) ?? true,
              let videoInput, let adaptor = pixelBufferAdaptor else { return }
        // A writer that gave up (a full disk) takes no more frames; say so instead of filming nothing.
        if startedWriting, let writer, writer.status == .failed {
            onFailure?(RecordingEngineError.writerFailed(writer.error?.localizedDescription ?? "Unknown writer error."))
            return
        }
#if DEBUG
        debugWriterReadyFrameCount += 1
#endif
        guard !pauseTimeline.isPaused else {
#if DEBUG
            debugLastVideoDropReason = "recording paused"
#endif
            return
        }
        let writePTS = pauseTimeline.outputTimeForWriting(sourceTime: pts)
        startWriterIfNeeded(at: writePTS)
        guard startedWriting else {
#if DEBUG
            debugLastVideoDropReason = "writer did not start"
#endif
            return
        }
        guard videoInput.isReadyForMoreMediaData else {
#if DEBUG
            debugLastVideoDropReason = "video input not ready"
#endif
            return
        }

        var renderedPixelBuffer: CVPixelBuffer?
        guard let pool = adaptor.pixelBufferPool else {
#if DEBUG
            debugLastVideoDropReason = "pixel buffer pool not ready"
#endif
            return
        }
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &renderedPixelBuffer) == kCVReturnSuccess,
              let renderedPixelBuffer,
              let renderContext
        else {
#if DEBUG
            debugLastVideoDropReason = "could not allocate rendered pixel buffer"
#endif
            return
        }

        let sensitiveState = privacyGuard?.redactionState(now: pts) ?? .notSensitive
        updateSecureFieldHiddenIfNeeded(sensitiveState.isSensitive)
        let events = inputMonitor?.eventStore.activeEvents(at: pts) ?? []
        renderer.render(
            sourcePixelBuffer: sourcePixelBuffer,
            into: renderedPixelBuffer,
            context: renderContext,
            overlayEvents: events,
            sensitiveState: sensitiveState
        )

        if adaptor.append(renderedPixelBuffer, withPresentationTime: writePTS) {
            lastVideoSourceTime = pts
            wroteVideoFrame = true
#if DEBUG
            debugAppendedFrameCount += 1
            debugLastVideoDropReason = "none"
#endif
        } else {
#if DEBUG
            debugLastVideoDropReason = "asset writer rejected rendered frame"
#endif
        }
    }

    private func appendAudio(_ sampleBuffer: CMSampleBuffer, to input: AVAssetWriterInput?) {
        guard startedWriting, !pauseTimeline.isPaused, let input, input.isReadyForMoreMediaData else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let writePTS = pauseTimeline.outputTimeForWriting(sourceTime: pts)
        if let startTime, CMTimeCompare(writePTS, startTime) < 0 { return }
        guard let adjustedSampleBuffer = Self.sampleBuffer(sampleBuffer, subtractingPresentationOffset: pauseTimeline.accumulatedDuration) else {
            onFailure?(RecordingEngineError.writerFailed("Could not retime audio after pause."))
            return
        }
        input.append(adjustedSampleBuffer)
    }

    private func startWriterIfNeeded(at time: CMTime) {
        guard !startedWriting, let writer else { return }
        if writer.startWriting() {
            writer.startSession(atSourceTime: time)
            startedWriting = true
            startTime = time
        } else {
            onFailure?(RecordingEngineError.writerFailed(writer.error?.localizedDescription ?? "Unknown writer error."))
        }
    }

    private static func sampleBuffer(_ sampleBuffer: CMSampleBuffer, subtractingPresentationOffset offset: CMTime) -> CMSampleBuffer? {
        guard CMTimeCompare(offset, .zero) != 0 else { return sampleBuffer }

        var entryCount = 0
        let countStatus = CMSampleBufferGetSampleTimingInfoArray(
            sampleBuffer,
            entryCount: 0,
            arrayToFill: nil,
            entriesNeededOut: &entryCount
        )
        guard countStatus == noErr, entryCount > 0 else { return nil }

        var timing = Array(
            repeating: CMSampleTimingInfo(
                duration: .invalid,
                presentationTimeStamp: .invalid,
                decodeTimeStamp: .invalid
            ),
            count: entryCount
        )
        let timingStatus = timing.withUnsafeMutableBufferPointer { pointer in
            CMSampleBufferGetSampleTimingInfoArray(
                sampleBuffer,
                entryCount: entryCount,
                arrayToFill: pointer.baseAddress,
                entriesNeededOut: &entryCount
            )
        }
        guard timingStatus == noErr else { return nil }

        for index in timing.indices {
            if timing[index].presentationTimeStamp.isValid {
                timing[index].presentationTimeStamp = CMTimeSubtract(timing[index].presentationTimeStamp, offset)
            }
            if timing[index].decodeTimeStamp.isValid {
                timing[index].decodeTimeStamp = CMTimeSubtract(timing[index].decodeTimeStamp, offset)
            }
        }

        var adjustedSampleBuffer: CMSampleBuffer?
        let copyStatus = timing.withUnsafeBufferPointer { pointer in
            CMSampleBufferCreateCopyWithNewTiming(
                allocator: kCFAllocatorDefault,
                sampleBuffer: sampleBuffer,
                sampleTimingEntryCount: timing.count,
                sampleTimingArray: pointer.baseAddress,
                sampleBufferOut: &adjustedSampleBuffer
            )
        }
        guard copyStatus == noErr else { return nil }
        return adjustedSampleBuffer
    }

    private func finishWriting() async throws -> URL {
        let capturedURL: URL
        do {
            capturedURL = try await finishWriter()
        } catch let RecordingEngineError.writerFailed(message) {
            // A full disk, for example. What was written before is still a movie.
            if !output.isCancelled, await RecordingRecovery.isPlayable(captureURL) {
                throw RecordingEngineError.recoverableExportFailure(captureURL, message)
            }
            output.discard()
            throw RecordingEngineError.writerFailed(message)
        }
        var completedURL = capturedURL
        do {
            try output.checkActive()
            if options.audioSource == .microphoneAndSystemAudio {
                completedURL = try await mixAudio(capturedURL, output.mixedURL)
            }
            return try output.publish(completedURL)
        } catch {
            if error is CancellationError || Task.isCancelled || output.isCancelled {
                // A mixer can finish after cancel() already removed its intermediate
                // files. Clean up again after it has returned, before leaving this task.
                output.discard()
                throw CancellationError()
            }
            // The writer completed successfully. Keep that usable movie when mixing,
            // copying or the final rename fails, and offer it in the review window.
            throw RecordingEngineError.recoverableExportFailure(completedURL, error.localizedDescription)
        }
    }

    private func finishWriter() async throws -> URL {
        // AVAssetWriter cannot be cancelled once finishWriting has been issued.
        // Cancellation before the completion marks the result for discard; cancellation
        // after the completion removes the finished file. Exactly one side owns cleanup.
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                writerQueue.async { [weak self] in
                    guard let self, let writer = self.writer else {
                        continuation.resume(throwing: RecordingEngineError.cannotCreateOutput)
                        return
                    }

                    switch writer.status {
                    case .cancelled:
                        self.removeOutputFiles()
                        continuation.resume(throwing: CancellationError())
                        return
                    case .failed:
                        continuation.resume(
                            throwing: RecordingEngineError.writerFailed(writer.error?.localizedDescription ?? "Unknown writer error.")
                        )
                        return
                    default:
                        break
                    }

                    guard self.startedWriting, self.wroteVideoFrame else {
                        if writer.status == .writing, !self.finishInitiated {
                            writer.cancelWriting()
                        }
                        self.removeOutputFiles()
                        continuation.resume(throwing: RecordingEngineError.noFramesWritten)
                        return
                    }
                    self.videoInput?.markAsFinished()
                    self.systemAudioInput?.markAsFinished()
                    self.microphoneAudioInput?.markAsFinished()
                    self.finishInitiated = true
                    writer.finishWriting {
                        self.writerQueue.async {
                            let shouldDiscard = self.markFinishCompleted()
                            switch writer.status {
                            case .completed:
                                if shouldDiscard {
                                    self.removeOutputFiles()
                                    continuation.resume(throwing: CancellationError())
                                } else {
                                    continuation.resume(returning: self.captureURL)
                                }
                            case .cancelled:
                                self.removeOutputFiles()
                                continuation.resume(throwing: CancellationError())
                            default:
                                if shouldDiscard { self.removeOutputFiles() }
                                continuation.resume(
                                    throwing: RecordingEngineError.writerFailed(writer.error?.localizedDescription ?? "Unknown writer error.")
                                )
                            }
                        }
                    }
                }
            }
        } onCancel: {
            writerQueue.async { [weak self] in
                self?.cancelOrDiscardWriter()
            }
        }
    }

    private static func isRenderableFrame(status: SCFrameStatus?, hasImageBuffer: Bool) -> Bool {
        guard let status else { return true }
        switch status {
        case .complete, .started:
            return true
        case .idle:
            return hasImageBuffer
        default:
            return false
        }
    }

    private static func frameStatus(_ sampleBuffer: CMSampleBuffer) -> SCFrameStatus? {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[SCStreamFrameInfo.status]
        else { return nil }
        if let value = rawStatus as? Int {
            return SCFrameStatus(rawValue: value)
        }
        if let number = rawStatus as? NSNumber {
            return SCFrameStatus(rawValue: number.intValue)
        }
        return nil
    }

#if DEBUG
    private static func frameStatusDescription(_ status: SCFrameStatus?) -> String {
        guard let status else { return "missing" }
        switch status {
        case .complete: return "complete"
        case .idle: return "idle"
        case .blank: return "blank"
        case .suspended: return "suspended"
        case .started: return "started"
        case .stopped: return "stopped"
        default: return "\(status)"
        }
    }
#endif

    private func updateSecureFieldHiddenIfNeeded(_ isHidden: Bool) {
        guard lastSecureFieldHidden != isHidden else { return }
        lastSecureFieldHidden = isHidden
        onSecureFieldHiddenChange?(isHidden)
    }

    private static func resolve(target: RecordingTarget, options: RecordingOptions) async throws -> RecordingTargetDescriptor {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        switch target {
        case let .display(displayID):
            guard let display = content.displays.first(where: { $0.displayID == displayID }),
                  let screen = screen(for: displayID)
            else { throw RecordingEngineError.noDisplayFound }
            let targetPixelSize = ScreenCoordinateSpace.displayPixelSize(for: displayID, fallbackScreen: screen)
            return descriptor(
                display: display,
                screen: screen,
                sourceRect: nil,
                targetPixelSize: targetPixelSize,
                sourceScreenRect: screen.frame,
                targetDescription: "Screen",
                content: content,
                options: options
            )
        case let .area(displayID, rect):
            guard let display = content.displays.first(where: { $0.displayID == displayID }),
                  let screen = screen(for: displayID)
            else { throw RecordingEngineError.noDisplayFound }
            let boundedRect = rect.intersection(screen.frame).standardized
            guard boundedRect.width >= 1, boundedRect.height >= 1 else {
                throw RecordingEngineError.streamFailed("The selected recording area was outside the display bounds.")
            }
            let localRect = RegionCaptureGeometry.globalCocoaRectToLocalFlipped(boundedRect, screenFrame: screen.frame)
            let targetPixelSize = ScreenCoordinateSpace.pixelSize(
                forCocoaSize: boundedRect.size,
                screenFrame: screen.frame,
                displayPixelSize: ScreenCoordinateSpace.displayPixelSize(for: displayID, fallbackScreen: screen)
            )
            return descriptor(
                display: display,
                screen: screen,
                sourceRect: localRect,
                targetPixelSize: targetPixelSize,
                sourceScreenRect: boundedRect,
                targetDescription: "Area",
                content: content,
                options: options
            )
        case let .window(windowID, _, frame):
            guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
                throw RecordingEngineError.noWindowFound
            }
            let sourceFrame = frame ?? ScreenCoordinateSpace.cgWindowBoundsToCocoaRect(window.frame)
            let targetSize = windowTargetPixelSize(for: sourceFrame)
            let output = RecordingOutputSettings.make(for: targetSize, quality: options.quality)
            let configuration = configuration(output: output, options: options)
            let filter = SCContentFilter(desktopIndependentWindow: window)
            return RecordingTargetDescriptor(
                filter: filter,
                configuration: configuration,
                outputSettings: output,
                sourceScreenRect: sourceFrame,
                targetDescription: "Window"
            )
        }
    }

    private static func windowTargetPixelSize(for frame: CGRect) -> CGSize {
        guard let screen = ScreenCoordinateSpace.displayForCocoaRect(frame),
              let displayID = ScreenCoordinateSpace.displayID(for: screen)
        else {
            return CGSize(width: max(2, frame.width * 2), height: max(2, frame.height * 2))
        }
        return ScreenCoordinateSpace.pixelSize(
            forCocoaSize: frame.size,
            screenFrame: screen.frame,
            displayPixelSize: ScreenCoordinateSpace.displayPixelSize(for: displayID, fallbackScreen: screen)
        )
    }

    private static func descriptor(
        display: SCDisplay,
        screen: NSScreen,
        sourceRect: CGRect?,
        targetPixelSize: CGSize,
        sourceScreenRect: CGRect,
        targetDescription: String,
        content: SCShareableContent,
        options: RecordingOptions
    ) -> RecordingTargetDescriptor {
        let output = RecordingOutputSettings.make(for: targetPixelSize, quality: options.quality)
        let configuration = configuration(output: output, options: options)
        if let sourceRect {
            configuration.sourceRect = sourceRect
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let excludedApplications = options.excludeBelloBoxWindows
            ? content.applications.filter { $0.processID == ownPID }
            : []
        let filter = SCContentFilter(
            display: display,
            excludingApplications: excludedApplications,
            exceptingWindows: []
        )
        return RecordingTargetDescriptor(
            filter: filter,
            configuration: configuration,
            outputSettings: output,
            sourceScreenRect: sourceScreenRect,
            targetDescription: targetDescription
        )
    }

    private static func configuration(output: RecordingOutputSettings, options: RecordingOptions) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = output.width
        configuration.height = output.height
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(output.framesPerSecond))
        configuration.queueDepth = 6
        configuration.showsCursor = options.includeCursor
        configuration.capturesAudio = options.audioSource.includesSystemAudio
        configuration.sampleRate = Int(output.audioSampleRate)
        configuration.channelCount = output.audioChannelCount
        configuration.excludesCurrentProcessAudio = options.excludesCurrentProcessAudio
        if #available(macOS 14.0, *) {
            configuration.preservesAspectRatio = true
            configuration.captureResolution = .nominal
        }
        if #available(macOS 15.0, *) {
            configuration.captureMicrophone = options.audioSource.includesMicrophone
            configuration.microphoneCaptureDeviceID = options.microphoneDeviceID
        }
        return configuration
    }

    private static func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { ScreenCoordinateSpace.displayID(for: $0) == displayID }
    }

    static let recordingsFolder: URL = {
#if DEBUG
        if let folder = ProcessInfo.processInfo.environment["BELLOBOX_RECORDINGS_DIR"] { return URL(fileURLWithPath: folder, isDirectory: true) }
#endif
        return FileManager.default.temporaryDirectory.appendingPathComponent("BelloBoxRecordings", isDirectory: true)
    }()

    private static func defaultOutputURL() -> URL {
        let name = "Recording \(ImageExportService.stamp(Date()))"
        let url = recordingsFolder.appendingPathComponent("\(name).mov")
        // Two recordings in one second would otherwise replace each other.
        return FileManager.default.fileExists(atPath: url.path) ? recordingsFolder.appendingPathComponent("\(name) 2.mov") : url
    }

    private func removeOutputFiles() {
        output.discard()
    }

    private func markFinishCompleted() -> Bool {
        lifecycleLock.lock()
        finishCompleted = true
        let shouldDiscard = discardOutputWhenFinished
        lifecycleLock.unlock()
        return shouldDiscard
    }

    private func requestDiscardAfterFinish() -> Bool {
        lifecycleLock.lock()
        if finishCompleted {
            lifecycleLock.unlock()
            return true
        }
        discardOutputWhenFinished = true
        lifecycleLock.unlock()
        return false
    }

    private func cancelOrDiscardWriter() {
        guard let writer else {
            removeOutputFiles()
            return
        }
        if finishInitiated {
            if requestDiscardAfterFinish() {
                removeOutputFiles()
            }
            return
        }
        if writer.status == .writing {
            writer.cancelWriting()
        }
        removeOutputFiles()
    }
}

struct RecordingPauseTimeline {
    private(set) var accumulatedDuration: CMTime = .zero
    private var pauseBeganAt: CMTime?
    private var pendingPauseBeganAt: CMTime?
    private(set) var isPaused = false

    mutating func setPaused(_ shouldPause: Bool, at sourceTime: CMTime) {
        guard isPaused != shouldPause else { return }
        if shouldPause {
            pauseBeganAt = pendingPauseBeganAt ?? sourceTime
            pendingPauseBeganAt = nil
        } else if let pauseBeganAt {
            pendingPauseBeganAt = pauseBeganAt
            self.pauseBeganAt = nil
        }
        isPaused = shouldPause
    }

    mutating func outputTimeForWriting(sourceTime: CMTime) -> CMTime {
        if let pendingPauseBeganAt {
            if CMTimeCompare(sourceTime, pendingPauseBeganAt) > 0 {
                accumulatedDuration = CMTimeAdd(accumulatedDuration, CMTimeSubtract(sourceTime, pendingPauseBeganAt))
            }
            self.pendingPauseBeganAt = nil
        }
        return CMTimeSubtract(sourceTime, accumulatedDuration)
    }
}

private final class MicrophoneSampleCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let onSampleBuffer: (CMSampleBuffer) -> Void

    init(deviceID: String?, queue: DispatchQueue, onSampleBuffer: @escaping (CMSampleBuffer) -> Void) throws {
        self.onSampleBuffer = onSampleBuffer
        super.init()

        guard let device = Self.device(matching: deviceID) else {
            throw RecordingEngineError.streamFailed("No microphone device is available.")
        }
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else {
            throw RecordingEngineError.streamFailed("Could not add microphone input.")
        }
        session.addInput(input)

        let output = AVCaptureAudioDataOutput()
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else {
            throw RecordingEngineError.streamFailed("Could not add microphone output.")
        }
        session.addOutput(output)
    }

    func start() {
        session.startRunning()
    }

    func stop() {
        session.stopRunning()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        onSampleBuffer(sampleBuffer)
    }

    private static func device(matching deviceID: String?) -> AVCaptureDevice? {
        RecordingMicrophoneDevices.device(matching: deviceID)
    }
}
