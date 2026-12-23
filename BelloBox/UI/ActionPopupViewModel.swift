import AppKit
import Combine

/// Drives one popup session: holds the captured selection, runs AI actions, and
/// streams the result for display.
@MainActor
final class ActionPopupViewModel: ObservableObject {
    @Published var instruction: String = ""
    @Published var resultText: String = ""
    @Published var isStreaming: Bool = false
    @Published var errorMessage: String?
    /// The last error is fixed in Settings, so the popup offers the way there.
    @Published private(set) var errorNeedsSettings = false
    @Published private(set) var copyMessage: String?
    @Published private(set) var lastActionReplaces: Bool = true
    @Published private(set) var didRun: Bool = false

    let selection: TextSelection
    let quickActions: [QuickAction] = QuickAction.library

    private let settings: AppSettings
    private let client: AIClient
    private let accessibility: AccessibilityService
    private var task: Task<Void, Never>?
    private var runToken: UUID?
    private var lastInstruction: (text: String, replaces: Bool, source: String)?
    /// An answer the next action works on, in place of the original text.
    @Published private(set) var answerInUse: String?
    /// What an action or a question is about.
    var sourceText: String { answerInUse ?? selection.text }
    /// Stopped by hand: whatever had arrived is still shown.
    @Published private(set) var wasStopped = false

    /// Every finished answer of this popup, so trying another action never
    /// costs the one before. In memory only, like the popup itself.
    struct Answer { let text: String; let instruction: String; let replaces: Bool; let source: String }
    @Published private(set) var answers: [Answer] = []
    @Published private(set) var answerIndex = 0
    static let answerLimit = 20

    /// Invoked when the popup wants to dismiss itself.
    var onClose: () -> Void = {}
    /// Invoked to open the settings window.
    var onOpenSettings: () -> Void = {}

    init(
        selection: TextSelection,
        settings: AppSettings,
        client: AIClient,
        accessibility: AccessibilityService
    ) {
        self.selection = selection
        self.settings = settings
        self.client = client
        self.accessibility = accessibility
    }

    var isConfigured: Bool { settings.isConfigured }
    var providerSummary: String {
        "\(settings.providerKind.displayName) · \(settings.generationModelName)"
    }
    var canReplace: Bool {
        selection.pid != nil && lastActionReplaces && errorMessage == nil && !isStreaming
            && !resultText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var copyableText: String {
        // Part of an answer that arrived before an error is what someone wants to keep.
        resultText.isEmpty ? errorMessage ?? "" : resultText
    }
    var copiesError: Bool { resultText.isEmpty && errorMessage != nil }
    var canCopy: Bool { !copyableText.isEmpty && !isStreaming }
    /// Something would be lost by closing: an answer or a typed instruction.
    var hasWork: Bool { !resultText.isEmpty || !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var canRetry: Bool { lastInstruction != nil && !isStreaming && isConfigured }

    func showAnswer(_ index: Int) {
        guard !isStreaming, answers.indices.contains(index) else { return }
        answerIndex = index
        let answer = answers[index]
        resultText = answer.text
        lastInstruction = (answer.instruction, answer.replaces, answer.source)
        lastActionReplaces = answer.replaces
        errorMessage = nil
        errorNeedsSettings = false
        wasStopped = false
        copyMessage = nil
    }

    private func keepAnswer() {
        guard !resultText.isEmpty, let lastInstruction else { return }
        answers = (answers + [Answer(text: resultText, instruction: lastInstruction.text, replaces: lastInstruction.replaces, source: lastInstruction.source)]).suffix(Self.answerLimit)
        answerIndex = answers.count - 1
    }

    func retry() {
        guard canRetry, let lastInstruction else { return }
        runInstruction(lastInstruction.text, replaces: lastInstruction.replaces, source: lastInstruction.source)
    }

    func run(_ action: QuickAction) {
        runInstruction(action.instruction, replaces: action.replacesSelection)
    }

    /// False when nothing was sent.
    @discardableResult
    func runCustom() -> Bool {
        guard !isStreaming else { return false }
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        runInstruction(trimmed, replaces: true)
        return true
    }

    /// An instruction the palette's Ask AI preview handed over. The request
    /// starts only because the user chose an action or Send there.
    func apply(_ handoff: AIHandoff) {
        let trimmed = handoff.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !handoff.run || !quickActions.contains(where: { $0.instruction == trimmed }) { instruction = trimmed }
        guard handoff.run else { return }
        runInstruction(trimmed, replaces: handoff.replacesSelection)
    }

    var canUseAnswer: Bool {
        !isStreaming && !resultText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && resultText != sourceText
    }
    /// The next action builds on this answer. Replace still replaces the original selection.
    func useAnswer() {
        guard canUseAnswer else { return }
        answerInUse = resultText
    }
    func useOriginalText() { answerInUse = nil }

    private func runInstruction(_ instruction: String, replaces: Bool, source: String? = nil) {
        let source = source ?? sourceText
        copyMessage = nil
        lastInstruction = (instruction, replaces, source)
        task?.cancel()
        guard settings.isConfigured else {
            runToken = nil
            task = nil
            resultText = ""
            isStreaming = false
            didRun = true
            lastActionReplaces = replaces
            errorMessage = "Add an API key for your provider in Bello Box settings first."
            return
        }
        let token = UUID()
        runToken = token
        resultText = ""
        errorMessage = nil
        errorNeedsSettings = false
        wasStopped = false
        isStreaming = true
        didRun = true
        lastActionReplaces = replaces

        let config = settings.currentConfig
        let payload = QuickAction.userMessage(instruction: instruction, selectedText: source)

        task = Task { [weak self] in
            guard let self else { return }
            do {
                for try await delta in self.deltaStream(config: config, userText: payload) {
                    try Task.checkCancellation()
                    guard self.runToken == token else { return }
                    self.resultText += delta
                }
            } catch is CancellationError {
            } catch {
                guard self.runToken == token else { return }
                self.errorNeedsSettings = (error as? AIError)?.needsSettings == true
                self.errorMessage = (error as? AIError)?.errorDescription ?? error.localizedDescription
            }
            if self.runToken == token {
                self.runToken = nil
                self.task = nil
                self.isStreaming = false
                self.keepAnswer()
            }
        }
    }

    private func deltaStream(config: AIConfig, userText: String) -> AsyncThrowingStream<String, Error> {
        let client = client
        return AsyncThrowingStream { continuation in
            let producer = Task {
                do {
                    try await client.stream(config: config, userText: userText) { delta in
                        guard !delta.isEmpty else { return }
                        continuation.yield(delta)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in
                producer.cancel()
            }
        }
    }

    func copyResult() {
        guard canCopy else { return }
        let text = copyableText
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        copyMessage = pasteboard.setString(text, forType: .string) ? (copiesError ? "Error details copied." : "Result copied.") : "Could not copy."
    }

    func replaceSelection() {
        guard canReplace else { return }
        let pid = selection.pid
        let text = Self.fitted(resultText, to: selection.text)
        onClose()
        // Paste after the popup has dismissed so focus returns to the target app.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [accessibility] in
            accessibility.replaceSelection(with: text, pid: pid)
        }
    }

    /// The spaces and line breaks around the selection stay as they were: a paragraph picked with
    /// a triple-click ends in a line break that no answer repeats, and the next one must not join it.
    static func fitted(_ answer: String, to original: String) -> String {
        let core = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !core.isEmpty, original.contains(where: { !$0.isWhitespace }) else { return answer }
        return String(original.prefix(while: \.isWhitespace)) + core + String(original.reversed().prefix(while: \.isWhitespace).reversed())
    }

    func openSettings() {
        onOpenSettings()
    }

#if DEBUG
    /// An answer in the middle of being written, without a provider.
    func debugStart(instruction: String, partial: String) {
        lastInstruction = (instruction, true, sourceText)
        isStreaming = true
        resultText = partial
    }
#endif

    /// Escape stops an answer that is being written first, and closes after that.
    func handleEscape() {
        if isStreaming { cancel() } else { close() }
    }

    func cancel() {
        if isStreaming {
            wasStopped = true
            keepAnswer()
        }
        runToken = nil
        task?.cancel()
        task = nil
        isStreaming = false
    }

    func close() {
        cancel()
        onClose()
    }
}
