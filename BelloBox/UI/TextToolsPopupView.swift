import AppKit
import SwiftUI

@MainActor
final class TextToolsPopupViewModel: ObservableObject {
    enum Category: String, CaseIterable, Identifiable {
        case caseConvert = "Case"
        case encode = "Encode"
        case decode = "Decode"
        case pretty = "Pretty"
        case hash = "Hash"
        case lines = "Lines"
        case count = "Count"

        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .caseConvert: return "textformat"
            case .encode: return "lock"
            case .decode: return "lock.open"
            case .pretty: return "chevron.left.forward.slash.chevron.right"
            case .hash: return "number"
            case .lines: return "list.bullet"
            case .count: return "sum"
            }
        }
    }

    @Published var input: String { didSet { statusMessage = nil; results = [:] } }
    @Published private(set) var statusMessage: String?
    @Published var category: Category = .caseConvert { didSet { statusMessage = nil } }
    @Published var caseStyle: CaseConverter.Style = .upper { didSet { statusMessage = nil } }
    @Published var encodeMethod: TextEncoder.Method = .base64 { didSet { statusMessage = nil } }
    @Published var decodeFormat: TextDecoder.Format = .auto { didSet { statusMessage = nil } }
    @Published var lineOp: LineTool.Operation = .sortAscending { didSet { statusMessage = nil } }
    @Published var tokenProvider: ProviderKind {
        didSet {
            guard tokenProvider != oldValue else { return }
            tokenModel = Self.tokenModel(for: tokenProvider, settings: settings)
        }
    }
    @Published var tokenModel: String

    private let selection: TextSelection
    /// Pastes into the app the selection came from.
    var pasteBack: (String, pid_t?) -> Void
    private let settings: AppSettings

    var onClose: () -> Void = {}

    init(selection: TextSelection, settings: AppSettings, accessibility: AccessibilityService) {
        self.selection = selection
        self.input = selection.text
        pasteBack = { accessibility.replaceSelection(with: $0, pid: $1) }
        self.settings = settings
        self.tokenProvider = settings.providerKind
        self.tokenModel = Self.tokenModel(for: settings.providerKind, settings: settings)
    }

    var model: String { tokenModel }
    var provider: ProviderKind { tokenProvider }

    // Outputs
    var caseOutput: String { once(caseStyle) { CaseConverter.convert(input, to: caseStyle) } }
    var encodeOutput: String { once(encodeMethod) { TextEncoder.encode(input, encodeMethod) } }
    var decodeResult: TextDecoder.Decoded? { once(decodeFormat) { TextDecoder.decode(input, as: decodeFormat) } }
    var prettyResult: PrettyPrinter.Result? { once("pretty") { PrettyPrinter.prettyPrint(input) } }
    var lineOutput: String { once(lineOp) { LineTool.apply(input, lineOp) } }
    var hashes: [(HashTool.Algorithm, String)] {
        once("hashes") { HashTool.Algorithm.allCases.map { ($0, HashTool.hash(input, $0)) } }
    }
    var stats: [(String, String)] {
        once("stats") {
            [
                ("Characters", "\(TextStats.characters(input))"),
                ("Characters (no spaces)", "\(TextStats.charactersNoSpaces(input))"),
                ("Words", "\(TextStats.words(input))"),
                ("Lines", "\(TextStats.lines(input))"),
            ]
        }
    }
    var tokenEstimate: Int {
        once("\(provider.rawValue) \(model)") { TokenEstimator.estimate(input, model: model, provider: provider) }
    }

    /// One render asks for a result several times (result, Copy, Use as Input,
    /// Replace), and a 490 KB text takes up to 0.2 s each time. Results last
    /// until the next edit; comparing texts instead would match é with e + U+0301.
    private func once<Value>(_ key: AnyHashable, _ make: () -> Value) -> Value {
        if let known = results[key] { return known as! Value }
        let value = make()
        // Not `results[key] = value`: a missing result is worth remembering too.
        results.updateValue(value, forKey: key)
        return value
    }
    private var results: [AnyHashable: Any] = [:]
    var tokenFamily: String { TokenEstimator.familyLabel(model: model, provider: provider) }
    var modelLabel: String { model.isEmpty ? "no model set" : model }

    var decodeNotice: String {
        input.isEmpty ? "Paste or type encoded text above to get started."
            : TextDecoder.explanation(input, as: decodeFormat) ?? "Couldn't decode this text. Try choosing a format above."
    }

    var primaryOutput: String? {
        switch category {
        case .caseConvert: return caseOutput
        case .encode: return encodeOutput
        case .decode: return decodeResult?.output
        case .pretty: return prettyResult?.output
        case .lines: return lineOutput
        case .hash, .count: return nil
        }
    }

    /// The category and option chosen in the palette preview.
    func apply(_ handoff: TextToolsHandoff) {
        caseStyle = handoff.caseStyle
        encodeMethod = handoff.encodeMethod
        decodeFormat = handoff.decodeFormat
        lineOp = handoff.lineOp
        category = handoff.category
    }

    var canReplaceSelection: Bool { selection.pid != nil }
    var canResetInput: Bool { input != selection.text }
    func resetInput() { input = selection.text }
    var copyableOutput: String {
        if let primaryOutput { return primaryOutput }
        switch category {
        case .hash: return hashes.map { "\($0.0.rawValue): \($0.1)" }.joined(separator: "\n")
        case .count: return (stats.map { "\($0.0): \($0.1)" } + ["Estimated tokens: \(tokenEstimate) (\(modelLabel))"]).joined(separator: "\n")
        default: return ""
        }
    }

    func copy(_ text: String, label: String = "Result") {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        statusMessage = pasteboard.setString(text, forType: .string) ? "\(label) copied." : "Could not copy."
    }

    func replacement(for output: String) -> String { category == .pretty ? selection.fitted(output) : output }

    func replaceWithResult() { if let primaryOutput { replace(primaryOutput) } }

    func replace(_ text: String) {
        guard canReplaceSelection, !text.isEmpty else { return }
        let text = replacement(for: text)
        let pid = selection.pid
        onClose()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [pasteBack] in
            pasteBack(text, pid)
        }
    }

    func close() { onClose() }

    private static func tokenModel(for provider: ProviderKind, settings: AppSettings) -> String {
        switch provider {
        case .openAI:
            return settings.openAIModel
        case .anthropic:
            return settings.anthropicModel
        case .codexCLI:
            return settings.codexModel
        }
    }
}

struct TextToolsPopupView: View {
    static let preferredSize = CGSize(width: 720, height: 660)

    @ObservedObject var viewModel: TextToolsPopupViewModel
    var onMinimize: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            categoryBar
            inputField
            Divider()
            // The result fills whatever height is left; only a small window scrolls.
            GeometryReader { geometry in
                ScrollView {
                    content.frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .topLeading)
                        .clearScrollerTrack()
                }
            }
            footer
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .popupCard()
        .appearPop()
        .onExitCommand { viewModel.close() }
    }

    private var header: some View {
        PopupHeader(icon: "wrench.and.screwdriver", title: "Text Tools", onMinimize: onMinimize) { viewModel.close() }
    }

    private var categoryBar: some View {
        ToolChoiceBar(selection: $viewModel.category,
            choices: TextToolsPopupViewModel.Category.allCases.map { ($0, $0.rawValue) },
            label: "Text tool", numberedShortcuts: true)
    }

    private var inputField: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("Input · \(viewModel.input.count.formatted()) character\(viewModel.input.count == 1 ? "" : "s")").font(.system(size: 12, weight: .semibold))
                Spacer()
                Button("Paste") { if let text = NSPasteboard.general.string(forType: .string) { viewModel.input = text } }
                    .buttonStyle(LauncherChipButtonStyle()).help("Paste clipboard text as input")
                Button("Clear") { viewModel.input = "" }
                    .buttonStyle(LauncherChipButtonStyle()).disabled(viewModel.input.isEmpty)
                Button("Reset", action: viewModel.resetInput)
                    .buttonStyle(LauncherChipButtonStyle())
                    .disabled(!viewModel.canResetInput)
                    .help("Restore the text this tool opened with")
            }
            LiteralTextEditor(text: $viewModel.input, label: "Text Tools input", placeholder: "Type or paste text to begin…", focusesWhenAttached: true)
                .font(.callout)
                .accessibilityLabel("Text Tools input")
                .scrollContentBackground(.hidden)
                .frame(height: 120)
                .padding(6)
                .toolSurface(.input, cornerRadius: 10)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.category {
        case .caseConvert:
            VStack(alignment: .leading, spacing: 10) {
                optionGrid(CaseConverter.Style.allCases, isSelected: { $0 == viewModel.caseStyle }, label: { $0.rawValue }) {
                    viewModel.caseStyle = $0
                }
                outputBlock(viewModel.caseOutput)
            }
        case .encode:
            VStack(alignment: .leading, spacing: 10) {
                optionGrid(TextEncoder.Method.allCases, isSelected: { $0 == viewModel.encodeMethod }, label: { $0.rawValue }) {
                    viewModel.encodeMethod = $0
                }
                outputBlock(viewModel.encodeOutput)
            }
        case .decode:
            decodeControls
        case .pretty:
            prettyContent
        case .hash:
            hashContent
        case .lines:
            VStack(alignment: .leading, spacing: 10) {
                optionGrid(LineTool.Operation.allCases, isSelected: { $0 == viewModel.lineOp }, label: { $0.rawValue }) {
                    viewModel.lineOp = $0
                }
                outputBlock(viewModel.lineOutput)
            }
        case .count:
            countContent
        }
    }

    // MARK: - Category content

    private var decodeControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            ToolMenuPicker("Format", value: viewModel.decodeFormat.rawValue, selection: $viewModel.decodeFormat) {
                ForEach(TextDecoder.Format.allCases) { Text($0.rawValue).tag($0) }
            }

            .fixedSize()

            if let result = viewModel.decodeResult {
                Text("Detected: \(result.format)").font(.caption).foregroundStyle(BoxTheme.accent)
                outputBlock(result.output)
            } else {
                notice(viewModel.decodeNotice)
            }
        }
    }

    private var prettyContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let result = viewModel.prettyResult {
                Text("Detected: \(result.language)").font(.caption).foregroundStyle(BoxTheme.accent)
                outputBlock(result.output)
            } else {
                notice(viewModel.input.isEmpty ? "Paste JSON, XML, HTML, SQL, CSS, or JavaScript above to format it." : "This does not look like JSON, XML, HTML, SQL, CSS, or JavaScript.")
            }
        }
    }

    private var hashContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(viewModel.hashes, id: \.0) { algorithm, value in
                HStack(spacing: 8) {
                    Text(algorithm.rawValue).font(.caption.bold()).frame(width: 80, alignment: .leading)
                    Text(value)
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { viewModel.copy(value, label: algorithm.rawValue) } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.plain)
                        .foregroundStyle(BoxTheme.secondaryText)
                        .help("Copy \(algorithm.rawValue)")
                        .accessibilityLabel("Copy \(algorithm.rawValue)")
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 8)
                .toolSurface(.input, cornerRadius: 10)
            }
        }
    }

    private var countContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(viewModel.stats, id: \.0) { label, value in
                statRow(label, value)
            }
            statRow("≈ Tokens", "\(viewModel.tokenEstimate)", accent: true)

            modelControl

            Text("Token estimate for \(viewModel.modelLabel) · \(viewModel.tokenFamily).")
                .font(.caption2)
                .foregroundStyle(BoxTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var modelControl: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Token model").font(.system(size: 12, weight: .semibold))
            ToolChoiceBar(selection: $viewModel.tokenProvider, choices: ProviderKind.allCases.map { ($0, $0.shortName) }, label: "Token provider")

            HStack(spacing: 6) {
                ToolField("model", text: modelBinding, label: "Token model")
                Menu {
                    ForEach(presetModels, id: \.self) { name in
                        Button(name) { setModel(name) }
                    }
                } label: {
                    Image(systemName: "list.bullet")
                }
                .toolMenuStyle()
                .fixedSize()
                .help("Pick a common model")
            }
        }
        .toolPanel()
    }

    private var modelBinding: Binding<String> {
        $viewModel.tokenModel
    }

    private var presetModels: [String] {
        switch viewModel.tokenProvider {
        case .openAI: return ["gpt-4o-mini", "gpt-4o", "gpt-4.1-mini", "gpt-4.1", "o3-mini", "gpt-3.5-turbo"]
        case .anthropic: return ["claude-3-5-haiku-latest", "claude-3-5-sonnet-latest", "claude-3-7-sonnet-latest", "claude-3-opus-latest"]
        case .codexCLI: return CodexCLI.presetModels
        }
    }

    private func setModel(_ name: String) {
        viewModel.tokenModel = name
    }

    // MARK: - Reusable pieces

    private func optionGrid<T: Identifiable>(
        _ options: [T],
        isSelected: @escaping (T) -> Bool,
        label: @escaping (T) -> String,
        action: @escaping (T) -> Void
    ) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], alignment: .leading, spacing: 8) {
            ForEach(options) { option in
                let selected = isSelected(option)
                Button { action(option) } label: {
                    Text(label(option))
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? BoxTheme.accent : BoxTheme.secondaryText)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 8)
                        .toolSurface(selected ? .control : .input, cornerRadius: 7)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? BoxTheme.accent.opacity(0.35) : BoxTheme.separator, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func outputBlock(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ToolSectionHeading(title: "Result")
            // A native text view lays out only what is on screen. One selectable
            // SwiftUI Text laid out the whole result on the main thread: 30 KB of
            // sorted lines took 2.6 s to appear and 490 KB stalled for minutes.
            // The insets put the text 8 pt in from the surface, as before.
            LauncherOutputText(text: text, label: "Text Tools result", fontSize: 12)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("Your result appears here.")
                            .font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 5)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .frame(minHeight: 120, maxHeight: .infinity)
                .padding(.horizontal, 2).padding(.vertical, 3)
                .toolSurface(.input, cornerRadius: 10)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let message = viewModel.statusMessage {
                Text(message).font(.caption).foregroundStyle(BoxTheme.secondaryText)
            }
            Spacer()
            if let output = viewModel.primaryOutput {
                Button("Use as Input") { viewModel.input = output }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(output.isEmpty || output == viewModel.input)
                    .help("Apply another transformation to this result")
            }
            Button { viewModel.copy(viewModel.copyableOutput) } label: { Label("Copy", systemImage: "doc.on.doc") }
                .buttonStyle(SecondaryButtonStyle())
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(viewModel.copyableOutput.isEmpty)
                .help("Copy result (⇧⌘C)")
            if viewModel.canReplaceSelection, let output = viewModel.primaryOutput {
                // Reads the result when pressed: SwiftUI can keep a shortcut's first action,
                // with whatever that captured, after the tool or the text has changed.
                Button { viewModel.replaceWithResult() } label: { Label("Replace", systemImage: "arrow.left.arrow.right") }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(output.isEmpty)
                    .help("Replace the original selection (⌘Return)")
            }
        }
    }

    private func statRow(_ label: String, _ value: String, accent: Bool = false) -> some View {
        HStack {
            Text(label).font(.callout)
            Spacer()
            Text(value)
                .font(.system(.callout, design: .monospaced).weight(.semibold))
                .foregroundStyle(accent ? BoxTheme.accent : .primary)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .toolSurface(.input, cornerRadius: 10)
    }

    private func notice(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(BoxTheme.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.04)))
    }
}
