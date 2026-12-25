import AppKit
import Combine
import SwiftUI

/// The palette expands exactly one row: the focused command. Moving focus
/// with the arrows collapses the previous row and shows the new command's
/// preview, so what is expanded is always what Enter opens. Each focused row
/// gets an interactive session (`LauncherInteractivePreview`) that keeps its
/// draft for the palette session; a static summary (`LauncherPreview`) is
/// computed off the main actor once per selection and command. Stale work is
/// discarded, and a new selection drops every session.
@MainActor
final class LauncherModel: ObservableObject {
    @Published private(set) var selection: TextSelection
    @Published private(set) var context: LauncherSelectionContext
    let snippets: SnippetStore
    private let defaults: UserDefaults
    private let settings: AppSettings
    private let worldClockPreferences: WorldClockPreferencesStore
    private var workbenches: [LauncherCommand: UtilityWorkbenchModel] = [:]
    typealias PreviewBuilder = @Sendable (String, LauncherCommand, LauncherPreviewContext) throws -> LauncherPreview
    private let previewBuilder: PreviewBuilder
    private var previewTask: Task<Void, Never>?
    private var previewTaskCommand: LauncherCommand?
    /// Changes with the selection; results from an earlier generation are dropped.
    private var previewGeneration = UUID()
    private var sessionObservers: [LauncherCommand: AnyCancellable] = [:]
    private var lastReportedHeight: CGFloat = 0
    private var isHandlingQueryChange = false
    /// Previews built for the current selection, one per command that was focused.
    @Published private(set) var previews: [LauncherCommand: LauncherPreview] = [:]
    /// Interactive sessions for the current selection, one per command that was focused.
    @Published private(set) var sessions: [LauncherCommand: LauncherInteractivePreview] = [:]
    private var appIndex = LauncherAppIndex()
    private var navigated = false
    @Published private(set) var results: [LauncherResult] = []
    var onOpenApp: (AppShortcut) -> Void = { _ in }
    /// Test seam: tests never write to the person's clipboard.
    var pasteboard = NSPasteboard.general
    func isRunning(_ app: AppShortcut) -> Bool { appIndex.runningIDs.contains(app.id) }

    func setApps(_ index: LauncherAppIndex, keepFocus: Bool = false) {
        appIndex = index
        guard !query.isEmpty else { return }
        isHandlingQueryChange = true
        rebuildResults()
        // A background refresh must not change what Return opens once the
        // user has moved off the automatic selection or is editing a tool.
        if !((navigated || keepFocus) && results.contains(where: { $0.id == selectedID })) {
            selectedID = results.first?.id
        }
        isHandlingQueryChange = false
        reconcilePaletteHeight()
    }

    private func rebuildResults() {
        var tools = LauncherCommand.ranked(query, favorites: favorites, recents: recents,
                                           suggested: suggestions, learnedScores: learnedScores)
        let apps = appIndex.matches(query, hasSelection: context.hasText)
        let answer = LauncherQuickAnswer.make(query).map { [LauncherResult.answer($0)] } ?? []
        let saved = LauncherSnippetSearch.matches(query, in: snippets.snippets) + actions()
        // Nothing at all: look again with room for a spelling mistake.
        if tools.isEmpty, apps.isEmpty, saved.isEmpty, answer.isEmpty {
            tools = LauncherCommand.ranked(query, favorites: favorites, recents: recents, suggested: suggestions,
                                           learnedScores: learnedScores, forgiving: true)
        }
        guard !apps.isEmpty || !saved.isEmpty else {
            results = answer + tools.map { .tool($0.command) }
            return
        }
        let title = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let ranked = tools.map { tool in
            // An exact tool name always beats a partial app name.
            let exact = tool.command.title.localizedCaseInsensitiveCompare(title) == .orderedSame
            return (result: LauncherResult.tool(tool.command), score: exact ? 13_000 : tool.score)
        }
        results = answer + (ranked + apps + saved).sorted { $0.score > $1.score }.map(\.result)
    }

    /// Steps named by the search. A name typed in full, with something to show for
    /// it, comes before the tool that would do the same after a few more clicks.
    private func actions() -> [(result: LauncherResult, score: Int)] {
        LauncherActionSearch.matches(query).enumerated().map { index, match in
            let result = LauncherActionSearch.result(match, selection: selection.text, previews: context.fitsPreviewLimit) { key, make in
                if let known = generated[key] { return known }
                let value = make()
                generated[key] = value
                return value
            }
            let score = match.isWhole ? (result.canCopy ? 10_150 : 7_000) : (result.canCopy ? 6_300 : 5_500)
            return (.action(result), score - index)
        }
    }
    /// A new password must not change while the list is redrawn around it.
    private var generated: [String: String] = [:]

    /// What an action copies; a large selection is only worked out now.
    private func output(of result: LauncherActionResult) -> String? {
        if result.isDeferred, case .transform(let change) = result.action.work { return change(selection.text) }
        return result.output
    }
    func perform(_ result: LauncherActionResult) {
        guard result.canCopy else {
            if result.source == .nothing {
                open(result.action.tool) { if let handoff = result.action.handoff { $0.textTools = handoff } }
            }
            return
        }
        guard let text = output(of: result) else { contextMessage = "\(result.action.title) is not possible with this text."; presentationChanged(); return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        onClose()
    }
    /// The app the palette was opened over, for a result typed at its cursor.
    /// Set by the host: only the process and its name, nothing from its windows.
    var insertionTarget: (pid: pid_t, name: String)?
    enum PasteAction: Equatable { case replaceSelection(pid_t), insert(pid_t, app: String) }
    /// ⌘Return puts the result where the text was selected, or at the cursor
    /// of the app underneath when nothing was selected there.
    var pasteAction: PasteAction? {
        switch selectedResult {
        case .action(let result)?: guard result.canCopy else { return nil }
        case .answer?: break
        case .snippet(let snippet)?: guard isReady(snippet) else { return nil }
        default: return nil
        }
        if context.hasText, let pid = selection.pid { return .replaceSelection(pid) }
        return insertionTarget.map { .insert($0.pid, app: $0.name) }
    }
    func pasteSelected() {
        guard let action = pasteAction else { return }
        let text: String
        switch selectedResult {
        case .action(let result)?:
            guard let output = output(of: result) else { return }
            text = result.action.tool == .json && context.hasText ? selection.fitted(output) : output
        case .answer(let answer)?: text = answer.text
        case .snippet(let snippet)?: text = SnippetTemplate.render(snippet.template, selection: selection.text, values: [:])
        default: return
        }
        onClose()
        switch action { case .replaceSelection(let pid), .insert(let pid, _): pasteBack(text, pid) }
    }
    /// Test seam: pastes into the app the selection came from.
    var pasteBack: (String, pid_t) -> Void = { text, pid in
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { AccessibilityService().replaceSelection(with: text, pid: pid) }
    }
    private func replaceSelection(with text: String) {
        guard let pid = selection.pid else { return }
        onClose()
        pasteBack(text, pid)
    }

    @Published var query = "" {
        didSet {
            isHandlingQueryChange = true
            navigated = false
            rebuildResults()
            selectedID = results.first?.id
            isHandlingQueryChange = false
            presentationChanged()
        }
    }
    @Published var selectedID: String? {
        didSet { if selectedID != oldValue { selectionDidChange() } }
    }
    @Published var contextMessage: String?
    @Published private(set) var favorites: Set<String>
    @Published private(set) var recents: [String]
    /// Snapshot for this selection: opening a tool teaches the next palette,
    /// without moving the rows while someone is navigating the current one.
    private var learnedScores: [String: Int] = [:]
    var onCommand: (LauncherCommand, TextSelection, LauncherCommandContext) -> Void = { _, _, _ in }
    /// Transfers the preview's exact draft to an independently owned window.
    /// The palette must no longer cancel or edit this session after handoff.
    var onOpenWorkbench: (UtilityWorkbenchModel) -> Void = { _ in }
    var onClose: () -> Void = {}
    var onReopenClosed: () -> Void = {}
    var onPresentationChange: () -> Void = {}
    /// The expanded row changed height (another command was focused, or the
    /// copilot transcript was shown or cleared). Hosts resize without touching
    /// keyboard focus; `paletteSize` already reflects the new height when this fires.
    var onPreviewResize: () -> Void = {}
    /// Asks the host to return keyboard focus to the search field.
    var onFocusSearch: () -> Void = {}
    /// The panel hosting the palette, for sheets (Save…) that must stay attached.
    var hostWindow: () -> NSWindow? = { nil }
    var pinnedText: () -> String? = { nil }
    var pinText: (String) -> Void = { _ in }

    /// Test seam: answers copilot questions without a provider or network.
    private let clockResponder: WorldClockCopilotSession.Responder?

    init(selection: TextSelection, snippets: SnippetStore, defaults: UserDefaults = .standard,
         settings: AppSettings = .shared, worldClockPreferences: WorldClockPreferencesStore? = nil,
         clockResponder: WorldClockCopilotSession.Responder? = nil,
         previewBuilder: @escaping PreviewBuilder = { try LauncherPreview.make(text: $0, command: $1, context: $2) }) {
        let context = LauncherSelectionContext(text: selection.text)
        self.context = context
        self.selection = context.usableSelection(selection)
        self.snippets = snippets; self.defaults = defaults
        self.settings = settings
        self.worldClockPreferences = worldClockPreferences ?? WorldClockPreferencesStore(defaults: defaults)
        self.clockResponder = clockResponder
        self.previewBuilder = previewBuilder
        favorites = LauncherStoredLists.favorites(in: defaults)
        recents = LauncherStoredLists.recents(in: defaults)
        learnedScores = LauncherUsageStore(defaults: defaults).scores(for: context.contentKind)
        rebuildResults()
        selectedID = results.first?.id
        // The first row's session exists before the initial height is read.
        ensurePreviewForSelection()
        lastReportedHeight = paletteSize.height
    }
    deinit { previewTask?.cancel() }
    var suggestions: [LauncherCommand] { context.suggestions }
    var commands: [LauncherCommand] { results.compactMap(\.command) }
    var selectedResult: LauncherResult? { results.first { $0.id == selectedID } }
    var selectedCommand: LauncherCommand? { selectedResult?.command }
    /// The top interpretation of the selection, labelled "Best match" while the
    /// search is empty. It does not move with the focus.
    var bestMatch: LauncherCommand? {
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, context.hasText, !context.exceedsLimit else { return nil }
        return results.first?.command
    }
    /// The row that shows its preview: the focused command.
    var expandedCommand: LauncherCommand? { selectedCommand }
    var expandedPreview: LauncherPreview? { expandedCommand.flatMap { previews[$0] } }
    /// The focused row's interactive session, once it exists.
    var expandedSession: LauncherInteractivePreview? { expandedCommand.flatMap { sessions[$0] } }
    func preview(for command: LauncherCommand) -> LauncherPreview? { previews[command] }
    func session(for command: LauncherCommand) -> LauncherInteractivePreview? { sessions[command] }
    /// The World Clock planner, when it has been installed for this selection.
    var clockPreview: WorldClockViewModel? { sessions[.worldClock]?.clock }
    /// The selection is a timestamp, so World Clock ranks first and its planner
    /// opens at that instant instead of following the current time.
    var isTimestampSelection: Bool { context.hasText && !context.exceedsLimit && suggestions.first == .worldClock }
    /// The World Clock row is focused; its planner height is reserved
    /// synchronously so the palette never jumps when the planner arrives.
    var expandsClock: Bool { expandedCommand == .worldClock }
    /// Whether the expanded row is the interactive clock, so arrow keys nudge time.
    var featuresClock: Bool { expandsClock && clockPreview != nil }
    /// Whether the selection is small enough for a preview to process it. Larger
    /// selections show a notice and open the complete text in the full tool.
    var fitsPreviewLimit: Bool { context.fitsPreviewLimit }
    /// Height of the static (summary-only) preview, used for notices and while a
    /// session is being prepared.
    static let previewHeight: CGFloat = 150
    /// Measured natural height of `LauncherClockPreviewView` at the palette
    /// width; `testClockPreviewLayoutFitsTheHeightThePaletteReserves` keeps it honest.
    static let clockPreviewHeight: CGFloat = 261
    static let copilotTranscriptHeight: CGFloat = WorldClockCopilotView.compactTranscriptHeight + 6
    /// The height each interactive preview reserves. Measured by
    /// `LauncherInteractivePreviewTests.testEveryInteractivePreviewFitsItsReservedHeight`.
    static func previewHeight(for command: LauncherCommand) -> CGFloat {
        switch command {
        case .jsonSchema, .jsonMerge, .jsonRedact, .jsonLines, .csvExplore, .envFile, .plist, .sqlFormat, .httpHeaders, .cookies, .certificate, .sshKey, .uuidInspect, .bitwise, .statistics, .dateMath, .aspectRatio, .bezier, .boxShadow, .textTable: return command.additionalTool!.extendedDefinition!.height
        case .calculator, .subnet: return 232
        case .units, .numberBase, .color, .contrast, .gradient: return 256
        case .chmod, .listSet: return 280
        case .markdown, .jsonPointer, .jsonFlatten, .jsonCode, .sqlInsert, .xmlJSON, .unicode, .stringEscape, .extract, .semver, .hmac: return 304
        case .worldClock: return clockPreviewHeight
        case .json, .compare, .jwt, .regex, .url, .time, .cron, .convert, .snippets, .http, .generate: return 224
        case .qr, .textTools: return 224
        case .ai: return 152
        case .recording: return 136
        case .screenshot, .screenText, .scrollCapture: return 116
        case .settings, .home: return 104
        case .transcribe: return 90
        case .videoToGIF: return 92
        }
    }
    var expandedPreviewHeight: CGFloat {
        guard let command = expandedCommand else { return Self.previewHeight }
        if command == .worldClock {
            let transcript = clockPreview?.copilot.isTranscriptVisible ?? false
            return Self.clockPreviewHeight + (transcript ? Self.copilotTranscriptHeight : 0)
        }
        // A text tool without a session (rejected or oversized selection) only gets the compact notice.
        if Self.consumesText(command), sessions[command] == nil { return Self.previewHeight }
        if command == .qr { return Self.previewHeight(for: command) + (sessions[.qr]?.qr?.extraHeight ?? 0) }
        return Self.previewHeight(for: command)
    }
    /// Commands whose preview works on the selection, so an oversized one is
    /// shown as a notice instead of being handed to editors and parsers.
    static func consumesText(_ command: LauncherCommand) -> Bool {
        switch command {
        case .calculator, .units, .numberBase, .color, .contrast, .gradient, .markdown, .jsonPointer, .jsonFlatten, .jsonCode, .sqlInsert, .xmlJSON, .unicode, .stringEscape, .extract, .listSet, .semver, .subnet, .chmod, .hmac, .jsonSchema, .jsonMerge, .jsonRedact, .jsonLines, .csvExplore, .envFile, .plist, .sqlFormat, .httpHeaders, .cookies, .certificate, .sshKey, .uuidInspect, .bitwise, .statistics, .dateMath, .aspectRatio, .bezier, .boxShadow, .textTable: return true
        case .json, .compare, .jwt, .regex, .url, .time, .cron, .convert, .snippets, .http, .qr, .textTools: return true
        case .generate, .ai, .screenshot, .screenText, .scrollCapture, .recording, .videoToGIF, .transcribe, .worldClock, .settings, .home: return false
        }
    }
    var paletteSize: NSSize {
        let contextHeight: CGFloat = context.hasText || contextMessage != nil ? 48 : 0
        let expanded = expandedCommand != nil
        let listHeight: CGFloat = results.isEmpty ? 130 : CGFloat(min(5, results.count)) * 42 + 12 + (expanded ? expandedPreviewHeight : 0)
        return NSSize(width: 680, height: 64 + contextHeight + 26 + listHeight + 42)
    }
    func useClipboard(_ text: String? = NSPasteboard.general.string(forType: .string)) {
        guard let text, !text.isEmpty else {
            contextMessage = "The clipboard has no text."; presentationChanged(); return
        }
        replaceContext(TextSelection(text: text, anchorRect: nil, appName: "Clipboard", bundleID: nil, pid: nil))
    }
    func clearSelection() {
        replaceContext(TextSelection(text: "", anchorRect: nil, appName: nil, bundleID: nil, pid: nil))
    }
    private func replaceContext(_ selection: TextSelection) {
        cancelAll()
        workbenches = [:]
        context = LauncherSelectionContext(text: selection.text)
        learnedScores = LauncherUsageStore(defaults: defaults).scores(for: context.contentKind)
        self.selection = context.usableSelection(selection)
        contextMessage = nil
        // "sha256", then Use Clipboard: the search goes on with the new text.
        let kept = query
        query = kept
        ensurePreviewForSelection()
    }
    private func presentationChanged() {
        lastReportedHeight = paletteSize.height
        onPresentationChange()
    }
    private func selectionDidChange() {
        ensurePreviewForSelection()
        if !isHandlingQueryChange { reconcilePaletteHeight() }
    }
    /// Reports a height change through the no-refocus path, once per change.
    private func reconcilePaletteHeight() {
        let height = paletteSize.height
        guard height != lastReportedHeight else { return }
        lastReportedHeight = height
        onPreviewResize()
    }
    /// Starts the focused command's summary unless it is cached or already
    /// running, and installs its interactive session. Work for a command that
    /// lost focus is cancelled and discarded; sessions stay.
    private func ensurePreviewForSelection() {
        guard let command = expandedCommand else { cancelPreviewTask(); return }
        ensureSession(for: command)
        if previews[command] != nil { cancelPreviewTask(); return }
        if previewTask != nil, previewTaskCommand == command { return }
        cancelPreviewTask()
        let generation = previewGeneration, text = selection.text, builder = previewBuilder
        let previewContext = LauncherPreviewContext(
            zoneIDs: worldClockPreferences.loadZoneIDs(),
            snippetCount: snippets.snippets.count,
            aiProviderName: settings.isConfigured ? settings.providerKind.displayName : nil)
        previewTaskCommand = command
        previewTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { try builder(text, command, previewContext) }
            do {
                let value = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard let self, self.previewGeneration == generation, !Task.isCancelled else { return }
                self.store(value, for: command, savedZones: previewContext.zoneIDs)
            } catch {
                guard let self, self.previewGeneration == generation, !Task.isCancelled else { return }
                self.store(LauncherPreview.failure(error, command: command), for: command, savedZones: previewContext.zoneIDs)
            }
        }
    }
    private func cancelPreviewTask() {
        previewTask?.cancel()
        previewTask = nil
        previewTaskCommand = nil
    }
    private func store(_ value: LauncherPreview, for command: LauncherCommand, savedZones: [String]) {
        previews[command] = value
        if previewTaskCommand == command { previewTask = nil; previewTaskCommand = nil }
        if command == .worldClock, clockPreview == nil, case let .clocks(_, instant) = value.content {
            installClockPreview(at: instant, savedZones: savedZones)
        }
    }

    // MARK: - Interactive sessions

    /// Creates the focused command's session on first focus. Creating one has
    /// no side effects beyond a bounded, cancellable preview calculation:
    /// nothing is recorded as a use, saved, copied, or sent.
    private func ensureSession(for command: LauncherCommand) {
        guard sessions[command] == nil else { return }
        // Rejected and oversized selections only get the compact notice; the
        // full tool opens with the complete text on Enter, never a truncation.
        if Self.consumesText(command), workbenches[command] == nil, !fitsPreviewLimit { return }
        let session: LauncherInteractivePreview
        switch command {
        case .json, .compare, .jwt, .regex, .url, .time, .cron, .convert, .snippets, .http, .generate, .calculator, .units, .numberBase, .color, .contrast, .gradient, .markdown, .jsonPointer, .jsonFlatten, .jsonCode, .sqlInsert, .xmlJSON, .unicode, .stringEscape, .extract, .listSet, .semver, .subnet, .chmod, .hmac, .jsonSchema, .jsonMerge, .jsonRedact, .jsonLines, .csvExplore, .envFile, .plist, .sqlFormat, .httpHeaders, .cookies, .certificate, .sshKey, .uuidInspect, .bitwise, .statistics, .dateMath, .aspectRatio, .bezier, .boxShadow, .textTable:
            let tool = workbenchModel(for: command)
            tool.previewsOnly = true
            if tool.result == nil, tool.error == nil, !tool.busy { tool.schedule() }
            session = .workbench(tool)
        case .worldClock:
            return // Installed with the parsed instant by `store`.
        case .qr:
            let qr = LauncherQRPreview(text: selection.text)
            // Enlarging the code grows the row; the host resizes once, without refocusing.
            qr.onStateChange = { [weak self] in self?.reconcilePaletteHeight() }
            session = .qr(qr)
        case .textTools:
            session = .textTools(TextToolsPopupViewModel(selection: selection, settings: settings, accessibility: AccessibilityService()))
        case .ai:
            session = .ai(LauncherAIPreview(text: selection.text, settings: settings))
        case .screenshot, .screenText, .scrollCapture:
            session = .capture(LauncherCapturePreview(command: command, settings: settings))
        case .recording:
            session = .recording(LauncherRecordingPreview(options: settings.recordingOptions))
        case .videoToGIF:
            session = .videoToGIF(LauncherGIFPreview(options: settings.gifExportOptions))
        case .transcribe:
            session = .transcribe(TranscriptionOptions(settings))
        case .settings, .home:
            session = .appStatus(LauncherAppStatusPreview(settings: settings))
        }
        install(session, for: command)
    }
    private func install(_ session: LauncherInteractivePreview, for command: LauncherCommand) {
        sessions[command] = session
        sessionObservers[command] = session.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }
    /// The developer tool's model for this selection: the preview edits it and
    /// Enter opens the same instance.
    private func workbenchModel(for command: LauncherCommand) -> UtilityWorkbenchModel {
        if let existing = workbenches[command] { return existing }
        let tool = UtilityWorkbenchModel(command: command, selection: selection, snippets: snippets,
            inputNotice: context.exceedsLimit ? LauncherSelectionContext.limitNotice : nil)
        // Forwarded, not copied: the host installs the pin storage after the
        // first row (which may be Compare) already has its session.
        tool.pinnedText = { [weak self] in self?.pinnedText() }
        tool.hostWindow = { [weak self] in self?.hostWindow() }
        tool.pinText = { [weak self] in self?.pinText($0) }
        tool.onReplace = { [weak self] text in
            self?.replaceSelection(with: text)
        }
        workbenches[command] = tool
        return tool
    }
    private func installClockPreview(at instant: Date, savedZones: [String]) {
        let zoneIDs = WorldClockViewModel.previewZoneIDs(saved: savedZones, localZone: .current)
        let anchor = worldClockPreferences.loadAnchorZoneID(validZoneIDs: zoneIDs)
        // Without a timestamp the planner follows the current time, like the
        // dedicated window does when it opens live.
        let clock = WorldClockViewModel(settings: settings, seedDate: isTimestampSelection ? instant : nil, preferences: worldClockPreferences,
                                        mode: .preview, zoneIDs: zoneIDs, anchorZoneID: anchor, askCopilot: clockResponder)
        // The palette grows when the transcript appears and shrinks when it is
        // cleared. The session reports after its state settled, so the size
        // read inside the callback is the new one.
        clock.copilot.onStateChange = { [weak self] in self?.reconcilePaletteHeight() }
        install(.clock(clock), for: .worldClock)
    }
    /// What Enter hands to the dedicated World Clock: exactly what the row
    /// shows. A planned instant or explicit live intent, the reference, and
    /// the copilot conversation (empty or not), all in memory only, so an
    /// already open window adopts the preview instead of keeping an older plan.
    var worldClockHandoff: WorldClockHandoff? {
        if let clockPreview {
            return WorldClockHandoff(instant: clockPreview.isFollowingNow ? nil : clockPreview.selectedInstant,
                                     anchorZoneID: clockPreview.anchorZoneID, copilot: clockPreview.copilot.snapshot(),
                                     followsNow: clockPreview.isFollowingNow)
        }
        if isTimestampSelection, case let .clocks(_, instant)? = previews[.worldClock]?.content { return WorldClockHandoff(instant: instant) }
        return nil
    }
    /// Arrow keys nudge the previewed time while the search field is empty.
    func nudgeClock(by steps: Int, step: TimeInterval) {
        guard featuresClock, let clockPreview else { return }
        clockPreview.nudge(by: steps, step: step)
    }
    func toggleFavorite(_ command: LauncherCommand) {
        if favorites.contains(command.id) { favorites.remove(command.id) } else { favorites.insert(command.id) }
        LauncherStoredLists.save(favorites: favorites, in: defaults)
        rebuildResults()
    }
    func move(_ direction: Int) {
        guard !results.isEmpty else { return }
        navigated = true
        let index = results.firstIndex(where: { $0.id == selectedID }) ?? 0
        selectedID = results[((index + direction) % results.count + results.count) % results.count].id
    }
    func openSelected() {
        guard let result = selectedResult ?? results.first else { return }
        switch result {
        case .tool(let command): open(command)
        case .application(let app): onOpenApp(app)
        case .answer(let answer): copy(answer)
        case .action(let result): perform(result)
        case .snippet(let snippet): use(snippet)
        }
    }
    /// Answers copy to the clipboard, then the palette gets out of the way.
    func copy(_ answer: LauncherQuickAnswer) {
        pasteboard.clearContents()
        pasteboard.setString(answer.text, forType: .string)
        onClose()
    }
    /// A finished snippet goes to the clipboard; one with fields opens to be filled in.
    func use(_ snippet: DeveloperSnippet) {
        guard SnippetTemplate.isReady(snippet.template, selection: selection.text) else {
            let tool = workbenchModel(for: .snippets)
            tool.loadSnippet(snippet)
            tool.startsInFields = !tool.customFields.isEmpty
            return open(.snippets)
        }
        pasteboard.clearContents()
        pasteboard.setString(SnippetTemplate.render(snippet.template, selection: selection.text, values: [:]), forType: .string)
        onClose()
    }
    func isReady(_ snippet: DeveloperSnippet) -> Bool { SnippetTemplate.isReady(snippet.template, selection: selection.text) }
    /// Opens a command with what its preview was showing. `customize` lets a
    /// preview button choose a specific action (a capture mode, a quick action).
    func open(_ command: LauncherCommand, customize: (inout LauncherCommandContext) -> Void = { _ in }) {
        selectedID = command.id
        LauncherUsageStore(defaults: defaults).record(command, kind: context.contentKind)
        recents = [command.id] + recents.filter { $0 != command.id }.prefix(7)
        LauncherStoredLists.save(recents: recents, in: defaults)
        if command.isDeveloperTool {
            let tool = workbenchModel(for: command)
            // Remove every palette owner before the host closes the palette.
            // Closing it cancels its other previews, never the transferred job.
            sessionObservers.removeValue(forKey: command)
            sessions.removeValue(forKey: command)
            workbenches.removeValue(forKey: command)
            tool.pinnedText = pinnedText
            tool.pinText = pinText
            tool.previewsOnly = false
            if tool.result == nil && tool.error == nil && !tool.busy && command != .http { tool.schedule() }
            onOpenWorkbench(tool)
        } else {
            var handoff = context(for: command)
            customize(&handoff)
            onCommand(command, launchSelection(for: command, context: handoff), handoff)
        }
    }
    /// The draft the focused preview hands to the full tool.
    func context(for command: LauncherCommand) -> LauncherCommandContext {
        var context = LauncherCommandContext()
        switch command {
        case .worldClock: context.worldClock = worldClockHandoff
        case .qr:
            if let qr = sessions[.qr]?.qr, qr.text != selection.text { context.qrText = qr.text }
        case .textTools:
            if let tools = sessions[.textTools]?.textTools {
                context.textTools = TextToolsHandoff(category: tools.category, caseStyle: tools.caseStyle, encodeMethod: tools.encodeMethod,
                                                     decodeFormat: tools.decodeFormat, lineOp: tools.lineOp)
            }
        // Enter is Open: the prompt travels, nothing is sent.
        case .transcribe:
            if case .transcribe(let options)? = sessions[command] { context.captionReplay = options.replay }
        case .ai: context.ai = sessions[.ai]?.ai?.openHandoff
        case .recording: context.recording = sessions[.recording]?.recording?.options
        case .videoToGIF:
            if let gif = sessions[.videoToGIF]?.videoToGIF { context.videoToGIF = VideoToGIFHandoff(options: gif.options, chooseFile: false) }
        default: break
        }
        return context
    }
    /// The QR popup opens with the edited text; every other tool gets the selection.
    private func launchSelection(for command: LauncherCommand, context: LauncherCommandContext) -> TextSelection {
        guard command == .qr, let text = context.qrText else { return selection }
        return TextSelection(text: text, anchorRect: selection.anchorRect, appName: selection.appName, bundleID: selection.bundleID, pid: selection.pid)
    }
    /// The instant World Clock should open at: the previewed time if the user
    /// scrubbed it, otherwise the recognized timestamp.
    var previewedInstant: Date? {
        if let clockPreview { return isTimestampSelection || !clockPreview.isFollowingNow ? clockPreview.selectedInstant : nil }
        if isTimestampSelection, case let .clocks(_, instant)? = previews[.worldClock]?.content { return instant }
        return nil
    }
    func cancelAll() {
        cancelPreviewTask()
        previewGeneration = UUID()
        previews = [:]
        for session in sessions.values { session.cancel() }
        if let clock = clockPreview { clock.copilot.onStateChange = {} }
        sessionObservers = [:]
        sessions = [:]
        workbenches.values.forEach { $0.cancel() }
        workbenches = [:]
    }
}
