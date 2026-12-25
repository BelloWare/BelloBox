import AppKit

/// What quitting would lose. Quitting, and the restart after an update, ask first.
struct UnfinishedWork: Equatable {
    enum Kind: Equatable { case recording, movie, transcript }
    enum Answer: Equatable { case quit, stopRecording, goBack }
    let kinds: [Kind]

    init?(_ kinds: [Kind]) {
        guard !kinds.isEmpty else { return nil }
        self.kinds = kinds
    }

    var isRecording: Bool { kinds.contains(.recording) }
    var title: String { isRecording ? "A recording is still running" : "Quit without saving?" }
    var message: String {
        let lost = kinds.map { kind -> String in
            switch kind {
            case .recording: return "the recording"
            case .movie: return "the movie you haven’t saved"
            case .transcript: return "the transcript you haven’t saved"
            }
        }
        return "Quitting now loses \(lost.formatted(.list(type: .and)))."
    }

    @MainActor func ask() -> Answer {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        if isRecording { alert.addButton(withTitle: "Stop and Review") }
        alert.addButton(withTitle: isRecording ? "Keep Recording" : "Go Back").keyEquivalent = isRecording ? "\u{1b}" : "\r"
        let quit = alert.addButton(withTitle: "Quit Without Saving")
        quit.hasDestructiveAction = true
        quit.keyEquivalent = ""
        AppActivation.bringAppForward()
        // Recording controls and popups float above ordinary alerts.
        let raise = DispatchWorkItem { alert.window.level = .popUpMenu }
        RunLoop.main.perform(inModes: [.modalPanel]) { raise.perform() }
        switch alert.runModal() {
        case .alertFirstButtonReturn: return isRecording ? .stopRecording : .goBack
        case .alertSecondButtonReturn: return isRecording ? .goBack : .quit
        default: return .quit
        }
    }
}

extension SelectionOverlayController {
    var unfinishedWork: UnfinishedWork? {
        var kinds: [UnfinishedWork.Kind] = []
        if recordingCoordinator.wouldLoseRecording { kinds.append(.recording) }
        if popupPanel != nil, recordingReview?.isUnsaved == true { kinds.append(.movie) }
        if transcription.hasUnsavedWork { kinds.append(.transcript) }
        return UnfinishedWork(kinds)
    }

    /// Whether the app may quit now. Anything unsaved is the person's to give up.
    func mayQuit(ask: @MainActor (UnfinishedWork) -> UnfinishedWork.Answer = { $0.ask() }) -> Bool {
        guard let work = unfinishedWork else { return true }
        switch ask(work) {
        case .quit: return true
        case .stopRecording: recordingCoordinator.stop(); return false
        case .goBack:
            if work.kinds == [.transcript] { transcription.bringForward() }
            return false
        }
    }
}
