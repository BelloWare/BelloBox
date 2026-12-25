import AppKit
import SwiftUI

struct WorkbenchResult {
    /// Identifies one calculation, so views can cache what they derive from it.
    let id = UUID()
    var text: String
    var status: String = "Ready"
    var comparison: ComparisonResult?
    var regex: RegexInspection?
    var table: DataTable?
    var url: URLInspection?
    var request: HTTPRequestDraft?
    var visual: UtilityVisual?
    var http: HTTPInspectionResult?
    var warning = false
    /// Something about the input the result depends on, shown above it.
    var notice: String?
    var signature: JWTSignature.Outcome?
}

@MainActor
final class UtilityWorkbenchModel: ObservableObject {
    let command: LauncherCommand
    let selection: TextSelection
    let inputNotice: String?
    let snippets: SnippetStore
    @Published var input: String {
        didSet {
            adoptWrittenUnit()
            schedule()
        }
    }
    @Published var utilityOptions: [String: String] = [:] { didSet { schedule() } }
    @Published var secondInput = "" { didSet { schedule() } }
    @Published var jsonMode = "Pretty-print" { didSet { schedule() } }
    @Published var jsonSortsKeys = false { didSet { schedule() } }
    @Published var comparisonMode = ComparisonMode.lines { didSet { schedule() } }
    @Published var ignoreWhitespace = false { didSet { schedule() } }
    /// Shows and copies the changed places with a few lines around them.
    @Published var onlyChanges = false { didSet { schedule() } }
    @Published var regexPattern = "" { didSet { schedule() } }
    @Published var replacement = "" { didSet { schedule() } }
    @Published var regexIgnoreCase = false { didSet { schedule() } }
    @Published var regexMultiline = true { didSet { schedule() } }
    @Published var regexOutput = "Matches" { didSet { schedule() } }
    @Published var epochUnit = EpochUnit.automatic { didSet { schedule() } }
    @Published var zoneID = TimeZone.current.identifier { didSet { schedule() } }
    @Published var fromFormat = DataFormat.json { didSet { schedule() } }
    @Published var toFormat = DataFormat.yaml { didSet { schedule() } }
    @Published var inferTypes = false { didSet { schedule() } }
    /// Empty reads it from the first line.
    @Published var delimiter = "" { didSet { schedule() } }
    @Published var generatorKind = GeneratorKind.uuid { didSet { schedule() } }
    @Published var generatorFormat = GeneratorFormat.lines { didSet { schedule() } }
    @Published var generatorCount = 5 { didSet { schedule() } }
    @Published var generatorLength = 24 { didSet { schedule() } }
    @Published var snippetName = ""
    @Published var snippetID: UUID?
    /// Opened from the palette to be filled in: the cursor starts in the first field.
    var startsInFields = false
    @Published var snippetValues: [String: String] = [:] { didSet { schedule() } }
    @Published var urlDraft: URLInspection? {
        didSet { if !busy, urlDraft != nil { buildURL() } }
    }
    @Published var request = HTTPRequestDraft() {
        didSet { if !busy { result = nil; message = nil; error = nil } }
    }
    /// Which half of the last response is shown, and copied.
    @Published var responsePart = HTTPResponsePart.body {
        didSet { if let response = result?.http { show(response) } }
    }
    @Published private(set) var result: WorkbenchResult?
    @Published private(set) var error: String? {
        didSet { if error == nil { isIncomplete = false } }
    }
    /// `error` asks for a missing part, such as a key; nothing entered is wrong.
    private(set) var isIncomplete = false
    @Published private(set) var message: String?
    @Published private(set) var busy = false
    @Published private(set) var sending = false
    private var task: Task<Void, Never>?
    private var patchTask: Task<Void, Never>?
    private var runID = UUID()
    private var startingInput = ""
    private let snippetUUID = UUID().uuidString.lowercased()
    /// Edited URL or request fields to put back once the input has been read again.
    private var fieldsToRestore: (url: URLInspection?, request: HTTPRequestDraft)?
    /// The window showing this draft; it owns the undo history.
    var hostWindow: () -> NSWindow? = { nil }
    var onReplace: (String) -> Void = { _ in }
    var pinnedText: () -> String? = { nil }
    var pinText: (String) -> Void = { _ in }

    init(command: LauncherCommand, selection: TextSelection, snippets: SnippetStore, inputNotice: String? = nil) {
        self.command = command; self.selection = selection; self.snippets = snippets
        self.inputNotice = inputNotice
        input = selection.text
        utilityOptions = command.additionalTool?.defaults ?? [:]
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if command == .cookies && trimmed.lowercased().hasPrefix("cookie:") { utilityOptions["mode"] = "Cookie" }
        if command == .jsonLines && trimmed.hasPrefix("[") { utilityOptions["mode"] = "Array → Lines" }
        if command == .envFile && trimmed.hasPrefix("{") { utilityOptions["mode"] = "JSON → Env" }
        if command == .plist && trimmed.hasPrefix("{") { utilityOptions["mode"] = "JSON → Plist" }
        adoptWrittenUnit()
        if command == .snippets && input.isEmpty { input = "Hello {{name}},\n\n{{selection}}" }
        startingInput = input
        adoptFormat()
    }
    /// What arrives says what to convert from.
    private func adoptFormat() {
        guard command == .convert, !input.isEmpty else { return }
        let format = DataConversion.detectFormat(input)
        if format != fromFormat { fromFormat = format }
        if toFormat == format { toFormat = format == .json ? .yaml : .json }
    }
    /// "5 km" already says what to convert from.
    private func adoptWrittenUnit() {
        guard command == .units, let unit = UnitTool.reading(input)?.unit, unit != utilityOptions["from"] else { return }
        utilityOptions["from"] = unit
        let dimension = { (name: String?) in UnitTool.units.first { $0.name == name }?.dimension }
        if utilityOptions["to"] == unit || dimension(utilityOptions["to"]) != dimension(unit) {
            utilityOptions["to"] = UnitTool.counterpart(of: unit)
        }
    }
    /// Choosing a unit in the menu replaces the one written in the text.
    func dropWrittenUnit() {
        guard command == .units, let written = UnitTool.reading(input), written.unit != nil else { return }
        input = MathTool.display(written.value)
    }
    var canReplace: Bool { selection.pid != nil && !output.isEmpty && !busy && error == nil }
    var output: String { result?.text ?? "" }
    /// Formatting drops the space around JSON; the document it came from still has it.
    var fittedOutput: String { command == .json ? selection.fitted(output) : output }
    /// Whether the current draft (either text) has grown past what a palette
    /// row previews (64 KB); the complete draft still belongs to the full tool.
    var draftExceedsPreviewLimit: Bool {
        draftByteCount > LauncherPreview.parsingByteLimit
    }
    var draftByteCount: Int { max(input.utf8.count, secondInput.utf8.count, utilityOptions.values.map { $0.utf8.count }.max() ?? 0) }
    func loadUtilityExample() {
        guard let kind = command.additionalTool else { return }
        edit("Example") {
            utilityOptions = kind.defaults
            if kind == .jsonPointer { utilityOptions["pointer"] = "$.users[?(@.active)].name" }
            secondInput = kind.secondExample
            input = kind.example
        }
    }
    func clearInput(second: Bool = false) { edit("Clear") { if second { secondInput = "" } else { input = "" } } }
    func useCurrentTime() { edit("Now") { input = String(Int64(Date().timeIntervalSince1970)); epochUnit = .seconds } }
    /// The model is only a palette row session (not the open tool): a draft
    /// past the row limit is not calculated until the tool opens.
    var previewsOnly = false
    var customFields: [String] { SnippetTemplate.customFields(input) }
    var canChain: Bool {
        [.json, .regex, .convert, .url, .jsonFlatten, .jsonLines, .envFile, .plist].contains(command) && !output.isEmpty && output != input && !busy && error == nil
            && output.utf8.count <= UtilityLimits.inputBytes
            && !(command == .json && jsonMode == "Validate") && !(command == .regex && regexOutput == "Matches")
    }
    func useOutputAsInput() {
        let text = output
        guard canChain else { return }
        edit("Use as Input") { chain(text) }
    }
    private func chain(_ text: String) {
        if command == .convert { let previous = fromFormat; fromFormat = toFormat; toFormat = previous }
        if command == .jsonFlatten { utilityOptions["mode"] = utilityOptions["mode"] == "Flatten" ? "Unflatten" : "Flatten" }
        if [.jsonLines, .envFile, .plist].contains(command), let choices = command.additionalTool?.options.first?.choices {
            utilityOptions["mode"] = utilityOptions["mode"] == choices[0] ? choices[1] : choices[0]
        }
        input = text
    }

    func schedule() {
        task?.cancel()
        fieldsToRestore = nil
        busy = true
        if command == .url { urlDraft = nil }
        if command == .http { request = HTTPRequestDraft() }
        runID = UUID()
        let id = runID
        result = nil; error = nil; message = nil; sending = false
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || command == .generate || ([LauncherCommand.compare, .listSet, .hmac].contains(command) && !secondInput.isEmpty) else { busy = false; return }
        // A row shows a notice for an oversized draft; the full tool calculates it when opened.
        if previewsOnly && draftExceedsPreviewLimit { busy = false; return }
        let operation = makeOperation()
        busy = true
        task = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 220_000_000)
                let worker = Task.detached(priority: .userInitiated) { try operation() }
                let value = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard let self, self.runID == id, !Task.isCancelled else { return }
                self.result = value
                let kept = self.fieldsToRestore
                self.fieldsToRestore = nil
                if let url = value.url { self.urlDraft = url }
                if let request = value.request { self.request = request }
                self.busy = false
                if let kept { self.restoreFields(url: kept.url, request: kept.request) }
            } catch {
                guard let self, self.runID == id, !Task.isCancelled else { return }
                self.isIncomplete = (error as? UtilityError)?.isIncomplete == true
                self.error = error.localizedDescription; self.busy = false
            }
        }
    }
    /// Puts back edited URL or request fields. Reading the input again would
    /// replace them, so while that runs they wait for it.
    func restoreFields(url: URLInspection?, request: HTTPRequestDraft) {
        guard [.url, .http].contains(command) else { return }
        if busy, !sending { fieldsToRestore = (url, request); return }
        if command == .url, let url, urlDraft != url { urlDraft = url }
        if command == .http, self.request != request { self.request = request }
    }
    func cancel() {
        task?.cancel(); patchTask?.cancel(); runID = UUID(); busy = false; sending = false
        message = "Cancelled."
    }

    /// Closing the window would lose something typed, pasted or imported.
    var hasTypedWork: Bool {
        if !secondInput.isEmpty || !regexPattern.isEmpty || !request.url.isEmpty || !request.body.isEmpty { return true }
        if let urlDraft, let rebuilt = try? urlDraft.rebuilt(), rebuilt != input { return true }
        return !input.isEmpty && !input.utf8.elementsEqual(startingInput.utf8)
    }

    /// A closed tool shown again. The key of an HMAC or a token is never kept.
    func prepareToKeep() {
        if command.additionalTool == .hmac || command == .jwt { secondInput = ""; task?.cancel(); busy = false }
        message = nil
    }
    func copyOutput() {
        guard !output.isEmpty, !busy, error == nil else { return }
        NSPasteboard.general.clearContents()
        message = NSPasteboard.general.setString(output, forType: .string) ? "Copied." : "Could not copy."
    }
    func copyPatch() {
        guard command == .compare else { return }
        let (first, second) = (input, secondInput)
        patchTask?.cancel()
        patchTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { try TextComparison.patch(first, second) }
            do {
                let patch = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard let self, !Task.isCancelled else { return }
                guard !patch.isEmpty else { self.message = "The two texts are the same, so there is no patch."; return }
                NSPasteboard.general.clearContents()
                self.message = NSPasteboard.general.setString(patch, forType: .string) ? "Copied as a patch." : "Could not copy."
            } catch { if !Task.isCancelled { self?.message = error.localizedDescription } }
        }
    }
    /// The preview as it looks, for mail, notes and documents.
    func copyFormatted() {
        guard command == .markdown, !output.isEmpty, !busy, error == nil else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("<meta charset=\"utf-8\">" + output, forType: .html)
        message = NSPasteboard.general.setString(input, forType: .string) ? "Copied with its formatting. Plain-text apps get the Markdown." : "Could not copy."
    }
    func pasteInput(second: Bool = false) {
        guard let text = NSPasteboard.general.string(forType: .string) else { message = "The clipboard has no text."; return }
        edit("Paste") {
            if second { secondInput = text } else { input = text; adoptFormat() }
        }
    }
    func swapTexts() { edit("Swap Texts") { (input, secondInput) = (secondInput, input) } }
    func usePinned() {
        if let text = pinnedText() { edit("Use Pinned Text") { secondInput = text } } else { message = "Pin a selection first, then open Compare with another selection." }
    }
    func pin() { pinText(input); message = "Pinned for comparison until Bello Box quits." }
    func buildURL() {
        guard let draft = urlDraft else { return }
        do { result = WorkbenchResult(text: try draft.rebuilt(), status: "Updates as you edit"); error = nil; message = nil }
        catch { result = nil; self.error = error.localizedDescription }
    }
    func loadSnippet(_ snippet: DeveloperSnippet) {
        edit("Load Snippet") { snippetID = snippet.id; snippetName = snippet.name; snippetValues = [:]; input = snippet.template }
    }
    func newSnippet() { edit("New Snippet") { snippetID = nil; snippetName = ""; snippetValues = [:]; input = "" } }
    func saveSnippet() {
        do {
            let snippet = DeveloperSnippet(id: snippetID ?? UUID(), name: snippetName, template: input)
            try snippets.save(snippet)
            snippetID = snippet.id; message = "Snippet saved on this Mac."; error = nil
        } catch { self.error = error.localizedDescription }
    }
    func deleteSnippet() {
        guard let snippetID else { return }
        do { try snippets.remove(snippetID); newSnippet(); message = "Snippet deleted." }
        catch { self.error = error.localizedDescription }
    }
    private func show(_ response: HTTPInspectionResult) {
        result = WorkbenchResult(text: response.text(responsePart), status: response.status, http: response, warning: response.code >= 400)
    }
    func copyRequest(as code: HTTPCode) {
        NSPasteboard.general.clearContents()
        message = NSPasteboard.general.setString(code.source(request), forType: .string) ? "Copied as \(code.rawValue)." : "Could not copy."
    }
    var canSend: Bool { !busy && !request.url.isEmpty }
    var canSaveSnippet: Bool { !snippetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !input.isEmpty }
    func sendRequest() {
        task?.cancel(); runID = UUID()
        let id = runID, draft = request
        result = nil; error = nil; message = nil; busy = true; sending = true
        task = Task { [weak self] in
            do {
                let response = try await HTTPRequestTool.send(draft)
                guard let self, self.runID == id, !Task.isCancelled else { return }
                self.show(response)
                self.busy = false; self.sending = false
                if self.request != draft { self.message = "This answers the request as you sent it, before your latest changes." }
            } catch {
                guard let self, self.runID == id, !Task.isCancelled else { return }
                self.error = error.localizedDescription; self.busy = false; self.sending = false
            }
        }
    }
    private func makeOperation() -> @Sendable () throws -> WorkbenchResult {
        let command = command, input = input, second = secondInput, jsonMode = jsonMode, sortsKeys = jsonSortsKeys, mode = comparisonMode, ignore = ignoreWhitespace, onlyChanges = onlyChanges && comparisonMode != .words
        let pattern = regexPattern, replacement = replacement, insensitive = regexIgnoreCase, multiline = regexMultiline, regexOutput = regexOutput
        let unit = epochUnit, zoneID = zoneID, from = fromFormat, to = toFormat, infer = inferTypes, delimiter = delimiter
        let kind = generatorKind, count = generatorCount, length = generatorLength, format = generatorFormat
        let utilityOptions = utilityOptions
        let fields = snippetValues, selectionText = selection.text, uuid = snippetUUID
        return {
            try UtilityLimits.check(input)
            if let kind = command.additionalTool { return try AdditionalUtilityEngine.run(kind, input: input, second: second, options: utilityOptions) }
            switch command {
            case .json:
                return try JSONFormatTool.run(input, mode: jsonMode, sortsKeys: sortsKeys)
            case .compare:
                guard !input.isEmpty, !second.isEmpty else {
                    return WorkbenchResult(text: "", status: "Paste or type the \(input.isEmpty ? "first" : "second") text to see what changed.")
                }
                let result = try TextComparison.compare(input, second, mode: mode, ignoreWhitespace: ignore)
                return WorkbenchResult(text: onlyChanges ? result.changedText : result.text, status: result.added + result.removed == 0 ? (result.notice == nil ? "The two are the same" : "No visible difference") : "\(result.added) added · \(result.removed) removed", comparison: result, notice: result.notice)
            case .jwt:
                let token = try JWTInspector.read(input, key: second)
                var verdict = "signature not verified", isWrong = false
                if case .valid? = token.signature { verdict = "signature valid" } else if case .mismatch? = token.signature { verdict = "signature does not match"; isWrong = true }
                return WorkbenchResult(text: token.text, status: (token.expiry ?? "No expiry set") + " · " + verdict, warning: token.isExpired || isWrong, signature: token.signature)
            case .regex:
                guard !pattern.isEmpty else { return WorkbenchResult(text: "", status: "Enter a regular expression to see live matches.") }
                let match = try RegexTester.inspect(text: input, pattern: pattern, replacement: replacement, caseInsensitive: insensitive, multiline: multiline)
                let output = regexOutput == "Extract" ? match.extracted : regexOutput == "Replace" ? match.replaced : match.details
                return WorkbenchResult(text: output, status: "\(counted(match.ranges.count, "match", "matches")) · ICU regular expressions", regex: match)
            case .url:
                let url = try URLInspection(input)
                return WorkbenchResult(text: try url.rebuilt(), status: "URL parsed · + stays a literal plus", url: url)
            case .time:
                guard let zone = TimeZone(identifier: zoneID) else { throw UtilityError("Choose a valid IANA time zone, for example Asia/Singapore.") }
                return WorkbenchResult(text: try DeveloperTime.summary(input, unit: unit, zone: zone, comparedWith: second),
                                       status: DeveloperTime.spoken(try DeveloperTime.date(input, unit: unit, zone: zone), zone: zone))
            case .cron:
                guard let zone = TimeZone(identifier: zoneID) else { throw UtilityError("Choose a valid IANA time zone.") }
                let cron = try CronSchedule(input), dates = try cron.next(after: Date(), zone: zone)
                let formatter = DateFormatter(); formatter.dateFormat = "EEE, yyyy-MM-dd HH:mm:ss XXX"; formatter.timeZone = zone
                let runs = dates.isEmpty ? "No matching run in the next 8 years." : dates.map { formatter.string(from: $0) }.joined(separator: "\n")
                return WorkbenchResult(text: cron.explanation + "\n\nNEXT RUNS · \(zone.identifier)\n" + runs, status: "Clock changes are taken into account")
            case .convert:
                return try DataConversion.run(input, from: from, to: to, delimiter: delimiter.first ?? (from == .csv ? CSVCodec.delimiter(of: input) : nil) ?? ",", inferTypes: infer)
            case .snippets:
                return WorkbenchResult(text: SnippetTemplate.render(input, selection: selectionText, values: fields, uuid: uuid), status: "Template preview · date and timestamp use UTC")
            case .generate:
                return WorkbenchResult(text: try DeveloperGenerator.generate(kind: kind, count: count, length: length, format: format), status: "Generated \(counted(count, "item"))")
            case .http:
                var request = HTTPRequestDraft(), notes: [String] = []
                if CurlImporter.recognizes(input) { let reading = try CurlImporter.read(input); (request, notes) = (reading.draft, reading.notes) }
                else { request.url = input.trimmingCharacters(in: .whitespacesAndNewlines); _ = try request.request() }
                return WorkbenchResult(text: "", status: "Request imported. Review the fields and choose Send.", request: request, notice: notes.isEmpty ? nil : notes.joined(separator: " "))
            default: return WorkbenchResult(text: "")
            }
        }
    }
}
