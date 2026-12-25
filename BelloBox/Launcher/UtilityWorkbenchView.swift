import SwiftUI

struct UtilityWorkbenchView: View {
    @ObservedObject var model: UtilityWorkbenchModel
    var onSearchTools: () -> Void
    var onNewWindow: () -> Void
    @State private var showDeleteSnippet = false
    /// Stays on screen while the next one is worked out, so typing never
    /// makes the result blink. Copy and Replace wait for the new one.
    @State private var lastResult: WorkbenchResult?
    private var shownResult: WorkbenchResult? {
        model.result ?? (model.busy && !model.sending && model.command != .http ? lastResult : nil)
    }
    /// The parameter just added: its name gets the cursor.
    @State private var addedParameter: UUID?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ToolBadge(symbol: model.command.symbol)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.command.title).font(.system(size: 16, weight: .semibold))
                    Text(model.command == .http ? "Requests run when you choose Send" : model.command.subtitle)
                        .font(.caption).foregroundStyle(BoxTheme.secondaryText)
                }
                Spacer()
                Button(action: onNewWindow) { Label("New Window", systemImage: "plus.square.on.square") }
                    .buttonStyle(SecondaryButtonStyle()).help("Open another \(model.command.title) window with a fresh input (⌘N)")
                Button(action: onSearchTools) { Image(systemName: "magnifyingglass") }
                    .buttonStyle(ToolIconButtonStyle()).help("Search apps and tools (⌘K)").accessibilityLabel("Search apps and tools")
            }.padding(14)
            Divider()
            GeometryReader { geometry in ScrollView {
                // One layout that changes keeps the editors, their cursor and undo.
                let isWide = usesColumns(at: geometry.size.width)
                let layout = isWide ? AnyLayout(HStackLayout(alignment: .top, spacing: 16)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                layout {
                    VStack(alignment: .leading, spacing: 14) {
                        if model.command.additionalTool != nil {
                            AdditionalUtilityEditor(model: model, compact: false, fillsHeight: isWide, onEscape: {})
                        } else {
                            controls
                            inputArea(fillsHeight: isWide)
                        }
                        // A long list of parameters must not push the rebuilt URL out of sight.
                        if model.command == .url { resultArea() }
                        extraControls
                    }.frame(maxWidth: .infinity, maxHeight: isWide ? .infinity : nil, alignment: .topLeading)
                    if model.command != .url {
                        VStack(alignment: .leading, spacing: 14) { resultArea(isWide: isWide) }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }.padding(16)
                    // The result takes the height that is left; more scrolls.
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .topLeading)
                    .clearScrollerTrack()
            } }
            Divider()
            footer
                .background(ChromeSurface())
        }.tint(BoxTheme.accent).accentColor(BoxTheme.accentFill)
            .onChange(of: model.result?.id) { _ in
                if let result = model.result { lastResult = result }
            }
    }

    /// In a wide window the result stands beside a long input instead of under it.
    private func usesColumns(at width: CGFloat) -> Bool {
        guard width >= 960 else { return false }
        if let tool = model.command.additionalTool { return tool.multiline && tool.secondInputLabel == nil }
        return [.json, .convert, .jwt, .snippets, .http].contains(model.command)
    }

    @ViewBuilder private var controls: some View {
        switch model.command {
        case .json:
            HStack {
                ToolChoiceBar(selection: $model.jsonMode, choices: [("Pretty-print", "Pretty"), ("Minify", "Minify"), ("Validate", "Validate")], label: "JSON action", numberedShortcuts: true)
                Toggle("Sort keys", isOn: $model.jsonSortsKeys).disabled(model.jsonMode == "Validate")
            }
        case .compare:
            HStack {
                ToolChoiceBar(selection: $model.comparisonMode, choices: ComparisonMode.allCases.map { ($0, $0.rawValue) }, label: "Compare", numberedShortcuts: true)
                Toggle("Ignore whitespace", isOn: $model.ignoreWhitespace).disabled(model.comparisonMode != .lines)
                Button(action: model.swapTexts) { Label("Swap", systemImage: "arrow.left.arrow.right") }.buttonStyle(SecondaryButtonStyle())
                    .disabled(model.input.isEmpty && model.secondInput.isEmpty).help("Exchange the first and second text")
            }
        case .regex:
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    ToolField("Pattern, for example [A-Z]+-\\d+", text: $model.regexPattern, label: "Regular expression", monospaced: true, takesFocus: true)
                    CommonPatternMenu(pattern: Binding(get: { model.regexPattern }, set: { pattern in model.edit("Pattern") { model.regexPattern = pattern } })).toolMenuButton()
                }
                HStack {
                    Toggle("Ignore case", isOn: $model.regexIgnoreCase)
                    Toggle("Multiline anchors", isOn: $model.regexMultiline)
                    Spacer()
                    Text("ICU engine").font(.caption).foregroundStyle(BoxTheme.secondaryText)
                }
                ToolChoiceBar(selection: $model.regexOutput, choices: ["Matches", "Extract", "Replace"].map { ($0, $0) }, label: "Regex output", numberedShortcuts: true)
                if model.regexOutput == "Replace" {
                    ToolField("Replacement ($1, $2… for groups)", text: $model.replacement)
                }
            }
        case .time:
            HStack {
                ToolMenuPicker("Numeric input", value: model.epochUnit.rawValue, selection: $model.epochUnit) { ForEach(EpochUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                zonePicker
                Button("Now", action: model.useCurrentTime).buttonStyle(SecondaryButtonStyle())
            }
        case .cron: zonePicker
        case .convert:
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    ToolMenuPicker("From", value: model.fromFormat.rawValue, selection: $model.fromFormat) { ForEach(DataFormat.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    Image(systemName: "arrow.right").foregroundStyle(BoxTheme.secondaryText)
                    ToolMenuPicker("To", value: model.toFormat.rawValue, selection: $model.toFormat) { ForEach(DataFormat.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                }
                if model.fromFormat == .csv || model.toFormat == .csv {
                    HStack {
                        ToolMenuPicker("Separator", value: CSVCodec.separators.first { $0.symbol == model.delimiter }?.name ?? "Auto", selection: $model.delimiter) { ForEach(CSVCodec.separators, id: \.symbol) { Text($0.name).tag($0.symbol) } }
                        if model.fromFormat == .csv { Toggle("Infer numbers, booleans, and null", isOn: $model.inferTypes) }
                    }
                    Text("The first CSV row contains column names. Values remain strings unless inference is enabled.").font(.caption).foregroundStyle(BoxTheme.secondaryText)
                }
            }
        case .snippets: snippetControls
        case .generate:
            VStack(alignment: .leading, spacing: 12) {
                ToolChoiceBar(selection: $model.generatorKind, choices: GeneratorKind.allCases.map { ($0, $0.shortName) }, label: "Generate", numberedShortcuts: true)
                HStack {
                    Stepper("\(model.generatorCount) items", value: $model.generatorCount, in: 1...1_000)
                    if model.generatorKind.hasLength { Stepper("Length \(model.generatorKind == .password ? min(128, max(8, model.generatorLength)) : model.generatorLength)", value: $model.generatorLength, in: model.generatorKind == .password ? 8...128 : 1...256) }
                    ToolMenuPicker("Output", value: model.generatorFormat.rawValue, selection: $model.generatorFormat) { ForEach(GeneratorFormat.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    Button("Regenerate", action: model.schedule).buttonStyle(SecondaryButtonStyle())
                        .keyboardShortcut("r", modifiers: .command).help("Make new values (⌘R)")
                }
                if model.generatorKind == .uuid7 || model.generatorKind == .ulid { Text("Starts with the time, so new ones sort after older ones.").font(.caption).foregroundStyle(BoxTheme.secondaryText) }
                if model.generatorKind == .password { Text("Lowercase, capitals, digits and symbols, without look-alikes such as l and 1. Never saved.").font(.caption).foregroundStyle(BoxTheme.secondaryText) }
                if model.generatorKind == .timestamps { Text("Unix seconds, starting now, one second apart.").font(.caption).foregroundStyle(BoxTheme.secondaryText) }
            }
        default: EmptyView()
        }
    }

    private var zonePicker: some View {
        HStack {
            Text("Time zone").font(.caption).foregroundStyle(BoxTheme.secondaryText)
            ToolField("Asia/Singapore", text: $model.zoneID, label: "Time zone")
            Menu("Choose") {
                Button("My time zone") { model.edit("Time Zone") { model.zoneID = TimeZone.current.identifier } }
                ForEach(["UTC", "Asia/Singapore", "Asia/Tokyo", "Europe/London", "America/New_York", "America/Los_Angeles"], id: \.self) { zone in Button(zone) { model.edit("Time Zone") { model.zoneID = zone } } }
            }.toolMenuButton()
        }
    }
    @ViewBuilder private func inputArea(fillsHeight: Bool) -> some View {
        if model.command != .generate {
            if let notice = model.inputNotice, model.input.isEmpty {
                Label(notice, systemImage: "text.badge.minus").font(.caption).foregroundStyle(BoxTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.command == .compare {
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        inputLabel("First text", second: false)
                        editor("First text", text: $model.input, height: 190)
                        Button("Pin this text", action: model.pin).buttonStyle(ToolLinkButtonStyle())
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        inputLabel("Second text", second: true)
                        editor("Second text", text: $model.secondInput, height: 190)
                        Button("Use pinned text", action: model.usePinned).buttonStyle(ToolLinkButtonStyle())
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    inputLabel(model.command == .snippets ? "Template" : model.command == .http ? "Import cURL or URL" : "Input", second: false)
                    editor(model.command == .snippets ? "Snippet template" : "\(model.command.title) input", text: $model.input, height: inputHeight, fillsHeight: fillsHeight && model.command != .http)
                    if model.command == .jwt { signatureKey }
                    if model.command == .time { ToolField("Optional second timestamp to compare", text: $model.secondInput) }
                }
            }
        }
    }
    private var signatureKey: some View {
        HStack(spacing: 8) {
            Image(systemName: "key.horizontal").foregroundStyle(BoxTheme.accent)
            SecureField("Secret or public key (PEM, JWK) to check the signature · never saved", text: $model.secondInput)
                .textFieldStyle(ToolTextFieldStyle()).font(.system(size: 13, design: .monospaced))
                .accessibilityLabel("Key to check the signature with").disableAutocorrection(true)
            Button("Paste") { model.pasteInput(second: true) }.buttonStyle(LauncherChipButtonStyle()).accessibilityLabel("Paste key")
            Button("Clear") { model.clearInput(second: true) }.buttonStyle(LauncherChipButtonStyle()).accessibilityLabel("Clear key").disabled(model.secondInput.isEmpty)
        }
    }
    private func signatureBanner(_ outcome: JWTSignature.Outcome) -> some View {
        let (text, symbol, tint): (String, String, Color) = {
            switch outcome {
            case .valid(let detail): return ("Signature valid · \(detail). The token was made with this key and has not been changed.", "checkmark.seal.fill", BoxTheme.success)
            case .mismatch(let reason): return ("Signature does not match. \(reason)", "xmark.seal.fill", BoxTheme.danger)
            case .unusable(let reason): return ("Signature not checked. \(reason)", "seal", BoxTheme.warning)
            }
        }()
        return Label { Text(text).foregroundStyle(BoxTheme.primaryText) } icon: { Image(systemName: symbol).foregroundStyle(tint) }
            .font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(tint.opacity(0.09)))
    }
    private var inputHeight: CGFloat {
        switch model.command {
        case .time, .cron, .url: return 70
        case .http: return 80
        default: return 150
        }
    }
    private func inputLabel(_ title: String, second: Bool) -> some View {
        HStack {
            Text(title).font(.system(size: 12, weight: .semibold))
            Spacer()
            if !second && ![LauncherCommand.snippets, .compare].contains(model.command) {
                Button("Example") { model.edit("Example") { model.input = example } }.buttonStyle(LauncherChipButtonStyle())
            }
            Button("Paste") { model.pasteInput(second: second) }.buttonStyle(LauncherChipButtonStyle())
            Button("Clear") { model.clearInput(second: second) }.buttonStyle(LauncherChipButtonStyle())
        }
    }
    /// Compare opens with one text filled in; the cursor belongs in the empty one.
    private var firstEditor: String? {
        guard model.command == .compare else { return nil }
        return !model.input.isEmpty && model.secondInput.isEmpty ? "Second text" : "First text"
    }
    private func editor(_ title: String, text: Binding<String>, height: CGFloat, fillsHeight: Bool = false) -> some View {
        LiteralTextEditor(text: text, label: title, monospaced: true,
                          focusesWhenAttached: model.command != .regex && !model.startsInFields && (firstEditor.map { $0 == title } ?? !title.hasPrefix("Request ")),
                          // A form, or a value on one line: Tab is for moving on.
                          tabMovesFocus: [.http, .time, .cron].contains(model.command))
            .font(.system(size: 12, design: .monospaced))
            .scrollContentBackground(.hidden)
            .padding(9).frame(minHeight: height, maxHeight: fillsHeight ? .infinity : height)
            .toolSurface(.input, cornerRadius: 10)
            .accessibilityLabel(title)
    }
    @ViewBuilder private var extraControls: some View {
        if model.command == .url { urlFields }
        if model.command == .http { requestFields }
        if model.command == .snippets && !model.customFields.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Fill template fields").font(.caption.weight(.semibold)).foregroundStyle(BoxTheme.secondaryText)
                ForEach(model.customFields, id: \.self) { field in
                    HStack {
                        Text(field).frame(width: 130, alignment: .leading)
                        ToolField("Value", text: Binding(get: { model.snippetValues[field] ?? "" }, set: { model.snippetValues[field] = $0 }), label: field,
                                  takesFocus: model.startsInFields && field == model.customFields.first)
                    }
                }
            }
        }
        if model.command == .regex, let regex = shownResult?.regex {
            VStack(alignment: .leading, spacing: 8) {
                Text("Matches in your text").font(.caption.weight(.semibold)).foregroundStyle(BoxTheme.secondaryText)
                ScrollView { Text(highlighted(model.result == nil ? [] : regex.ranges)).font(.system(.body, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12) }
                    .frame(height: 120).background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.035)))
            }
        }
    }
    private var visualHeight: CGFloat { [.markdown, .csvExplore].contains(model.command) ? 300 : model.command == .bezier ? 220 : 140 }
    @ViewBuilder private func resultArea(isWide: Bool = false) -> some View {
        if let error = model.error {
            Label(error, systemImage: model.isIncomplete ? "arrow.turn.left.up" : "exclamationmark.circle").font(.callout)
                .foregroundStyle(model.isIncomplete ? BoxTheme.secondaryText : BoxTheme.danger).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(model.isIncomplete ? Color.primary.opacity(0.035) : BoxTheme.danger.opacity(0.07)))
        }
        if let result = shownResult {
            if let visual = result.visual { AdditionalUtilityVisualView(visual: visual, compact: false, onBezierChange: { model.input = $0.map(MathTool.display).joined(separator: ", ") }).frame(minHeight: visualHeight, maxHeight: isWide && [.markdown, .csvExplore].contains(model.command) ? .infinity : visualHeight) }
            if let table = result.table { tablePreview(table) }
            if let response = result.http {
                HStack {
                    ToolChoiceBar(selection: $model.responsePart, choices: HTTPResponsePart.allCases.map { ($0, $0.rawValue) }, label: "Response", numberedShortcuts: true).frame(width: 200)
                    Spacer()
                    Text(response.status).font(.system(size: 12, weight: .medium)).monospacedDigit()
                        .foregroundStyle(response.code >= 400 ? BoxTheme.danger : response.code >= 300 ? BoxTheme.warning : BoxTheme.success)
                }
                if result.text.isEmpty { Text("The response has no \(model.responsePart.rawValue.lowercased()).").font(.callout).foregroundStyle(BoxTheme.secondaryText) }
            }
            if let signature = result.signature { signatureBanner(signature) }
            if let notice = result.notice {
                Label(notice, systemImage: "wand.and.stars").font(.callout).foregroundStyle(BoxTheme.primaryText)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(BoxTheme.warning.opacity(0.1)))
            }
            if !result.text.isEmpty {
                if result.http == nil { ToolSectionHeading(title: model.command == .markdown ? "HTML" : "Result", detail: result.status, isWarning: result.warning && model.command == .jwt) }
                if model.command.additionalTool != nil {
                    LauncherOutputText(text: result.text, label: model.command.title + " result", fontSize: model.command == .calculator ? 28 : 12)
                        .frame(minHeight: 150, maxHeight: .infinity).padding(6).toolSurface(.input, cornerRadius: 10)
                } else if let comparison = result.comparison {
                    if model.comparisonMode == .words {
                        Text(wordDiff(comparison)).font(.system(.body, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(comparison.rows) { row in
                                HStack(alignment: .top, spacing: 10) {
                                    Text(row.kind == .added ? "+" : row.kind == .removed ? "−" : " ").frame(width: 14)
                                    Text(highlighted(row)).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                                }.font(.system(size: 12, design: .monospaced)).padding(.horizontal, 10).padding(.vertical, 4)
                                    .background(diffColor(row.kind).opacity(0.1))
                            }
                        }.background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.025)))
                    }
                } else {
                    // A native text view lays out only what is on screen. One SwiftUI
                    // Text laid out the whole result on the main thread: 100 KB of
                    // pretty JSON took 25 s to appear and 296 KB never drew.
                    LauncherOutputText(text: result.text, label: model.command.title + " result", fontSize: 12, wraps: model.command == .url)
                        .padding(6).frame(minHeight: model.command == .url ? 64 : 160, maxHeight: model.command == .url ? 64 : .infinity).toolSurface(.input, cornerRadius: 10)
                }
            } else if !result.status.isEmpty, result.http == nil {
                Text(result.status).font(.callout).foregroundStyle(BoxTheme.secondaryText)
            }
        } else if !model.busy && model.error == nil {
            VStack(spacing: 8) {
                Image(systemName: model.command.symbol).font(.title).foregroundStyle(BoxTheme.accent)
                Text(model.command == .http ? "Import a cURL command or edit a request above." : "Paste text or use an example to begin.").foregroundStyle(BoxTheme.secondaryText)
            }.frame(maxWidth: .infinity).padding(28)
        }
    }
    private var footer: some View {
        HStack(spacing: 10) {
            if model.busy {
                ProgressView().controlSize(.small)
                Text(model.sending ? "Sending…" : "Working…").font(.caption).foregroundStyle(BoxTheme.secondaryText)
                Button("Cancel", action: model.cancel).buttonStyle(SecondaryButtonStyle())
            } else if let message = model.message { Text(message).font(.caption).foregroundStyle(BoxTheme.secondaryText).lineLimit(2) }
            Spacer()
            if !model.busy && model.result == nil && model.error == nil && !model.input.isEmpty && model.command != .http && model.command != .url {
                Button("Refresh", action: model.schedule).buttonStyle(SecondaryButtonStyle())
            }
            if model.canChain {
                Button("Use as Input", action: model.useOutputAsInput).buttonStyle(SecondaryButtonStyle())
            }
            if model.command == .markdown {
                Button("Copy Formatted", action: model.copyFormatted).buttonStyle(SecondaryButtonStyle())
                    .help("Copy the page as it looks, to paste into mail, notes or a document")
                    .disabled(model.output.isEmpty || model.busy || model.error != nil)
            }
            Button(action: model.copyOutput) { Label(model.command == .markdown ? "Copy HTML" : "Copy Result", systemImage: "doc.on.doc") }
                .buttonStyle(SecondaryButtonStyle()).help("Copy result (⌘⇧C)")
                .disabled(model.output.isEmpty || model.busy || model.error != nil)
            if model.selection.pid != nil {
                Button("Replace Selection") { model.onReplace(model.fittedOutput) }.buttonStyle(PrimaryButtonStyle()).disabled(!model.canReplace)
                    // In HTTP, ⌘Return sends.
                    .keyboardShortcut(model.command == .http ? nil : KeyboardShortcut(.return, modifiers: .command))
                    .help("Replace the original selection with this result" + (model.command == .http ? "" : " (⌘Return)"))
            }
        }.padding(16)
    }
    @ViewBuilder private var urlFields: some View {
        if model.urlDraft != nil {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    ToolMenuPicker("Scheme", value: model.urlDraft?.scheme ?? "https", selection: Binding(get: { model.urlDraft?.scheme ?? "https" }, set: { model.urlDraft?.scheme = $0 })) { Text("https").tag("https"); Text("http").tag("http") }.frame(width: 135)
                    Text("Host").font(.caption).foregroundStyle(BoxTheme.secondaryText)
                    ToolField("example.com", text: Binding(get: { model.urlDraft?.host ?? "" }, set: { model.urlDraft?.host = $0 }), label: "Host")
                    Text("Port").font(.caption).foregroundStyle(BoxTheme.secondaryText)
                    ToolField("Default", text: Binding(get: { model.urlDraft?.port ?? "" }, set: { model.urlDraft?.port = $0 }), label: "Port").frame(width: 80)
                }
                HStack {
                    Text("Path").font(.caption).foregroundStyle(BoxTheme.secondaryText).frame(width: 55, alignment: .leading)
                    ToolField("/", text: Binding(get: { model.urlDraft?.path ?? "" }, set: { model.urlDraft?.path = $0 }), label: "Path")
                }
                HStack {
                    Text("Fragment").font(.caption).foregroundStyle(BoxTheme.secondaryText).frame(width: 55, alignment: .leading)
                    ToolField("Optional", text: Binding(get: { model.urlDraft?.fragment ?? "" }, set: { model.urlDraft?.fragment = $0 }), label: "Fragment")
                }
                HStack {
                    Text("Query parameters · \((model.urlDraft?.parameters.count ?? 0).formatted())").font(.caption.weight(.semibold)).foregroundStyle(BoxTheme.secondaryText)
                    Spacer()
                    if let count = model.urlDraft?.trackingCount, count > 0 {
                        Button("Remove Tracking (\(count))") { model.edit("Remove Tracking") { model.urlDraft?.removeTracking() } }.buttonStyle(LauncherChipButtonStyle())
                            .help("Remove utm_…, fbclid, gclid and similar parameters")
                    }
                }
                // Lazy: a URL may carry thousands of parameters within the input limit.
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(model.urlDraft?.parameters ?? []) { parameter in
                        HStack {
                            ToolField("Name", text: parameterBinding(parameter.id, name: true), label: "Parameter name", takesFocus: addedParameter == parameter.id)
                            ToolField("Value", text: parameterBinding(parameter.id, name: false), label: "Parameter value")
                            Toggle("=", isOn: Binding(get: { model.urlDraft?.parameters.first(where: { $0.id == parameter.id })?.hasValue ?? true }, set: { value in
                                if let i = model.urlDraft?.parameters.firstIndex(where: { $0.id == parameter.id }) { model.urlDraft?.parameters[i].hasValue = value }
                            })).help("Include an equals sign; turn off for a flag parameter")
                            Button { model.edit("Remove Parameter") { model.urlDraft?.parameters.removeAll(where: { $0.id == parameter.id }) } } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain).accessibilityLabel("Remove parameter")
                        }
                    }
                }
                HStack {
                    Button("Add Parameter", action: addParameter).buttonStyle(SecondaryButtonStyle())
                    Spacer()
                }
            }
        }
    }
    private func addParameter() {
        let parameter = URLParameter(name: "", value: "")
        addedParameter = parameter.id
        model.edit("Add Parameter") { model.urlDraft?.parameters.append(parameter) }
    }
    private func parameterBinding(_ id: UUID, name: Bool) -> Binding<String> {
        Binding(get: {
            guard let value = model.urlDraft?.parameters.first(where: { $0.id == id }) else { return "" }
            return name ? value.name : value.value
        }, set: { value in
            guard let i = model.urlDraft?.parameters.firstIndex(where: { $0.id == id }) else { return }
            if name { model.urlDraft?.parameters[i].name = value } else { model.urlDraft?.parameters[i].value = value }
        })
    }
    /// Both boxes follow the longer text, so a short request leaves room for the response.
    private var requestHeight: CGFloat {
        let lines = [model.request.headers, model.request.body].map { text in text.prefix(2_000).reduce(1) { $1 == "\n" ? $0 + 1 : $0 } + text.prefix(2_000).count / 60 }.max() ?? 1
        return min(140, max(64, CGFloat(lines) * 15 + 34))
    }
    private var requestFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ToolMenuPicker("Method", value: model.request.method, selection: $model.request.method) {
                    ForEach(Array(Set(["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS", model.request.method])).sorted(), id: \.self) { Text($0) }
                }.frame(width: 140)
                ToolField("https://example.com", text: $model.request.url, label: "Request URL", onSubmit: { if model.canSend { model.sendRequest() } })
                Button("Send", action: model.sendRequest).buttonStyle(PrimaryButtonStyle()).disabled(!model.canSend).help("Send request (Return in the address, or ⌘Return)")
            }
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) { Text("Headers · one per line").font(.caption).foregroundStyle(BoxTheme.secondaryText); editor("Request headers", text: $model.request.headers, height: requestHeight) }
                VStack(alignment: .leading, spacing: 6) { Text("Body").font(.caption).foregroundStyle(BoxTheme.secondaryText); editor("Request body", text: $model.request.body, height: requestHeight) }
            }
            HStack {
                Text("Redirects are shown for inspection. Requests and responses are not saved to history.").font(.caption).foregroundStyle(BoxTheme.secondaryText)
                Spacer()
                Menu("Copy as") { ForEach(HTTPCode.allCases, id: \.self) { code in Button(code.rawValue) { model.copyRequest(as: code) } } }
                    .toolMenuButton().disabled(model.request.url.isEmpty).help("Copy this request as a cURL command or as code")
            }
        }
    }
    private var snippetControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            SnippetLibraryMenu(store: model.snippets, onSelect: model.loadSnippet)
            HStack {
                ToolField("Snippet name", text: $model.snippetName, onSubmit: { if model.canSaveSnippet { model.saveSnippet() } })
                Button("New", action: model.newSnippet).buttonStyle(SecondaryButtonStyle())
                Button("Save Snippet", action: model.saveSnippet).buttonStyle(PrimaryButtonStyle()).disabled(!model.canSaveSnippet).keyboardShortcut("s", modifiers: .command).help("Save this snippet (⌘S)")
                if model.snippetID != nil { Button("Delete…") { showDeleteSnippet = true }.buttonStyle(SecondaryButtonStyle()) }
            }
            Text("Use {{name}} for a field, or {{selection}}, {{date}}, {{timestamp}}, and {{uuid}}. Fill fields below and copy or replace with the preview.").font(.caption).foregroundStyle(BoxTheme.secondaryText)
        }.windowConfirmation("Delete this snippet?", isPresented: $showDeleteSnippet,
                             confirmTitle: "Delete", onConfirm: model.deleteSnippet)
    }
    private func tablePreview(_ table: DataTable) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Table preview · \(table.totalRows) rows · showing up to 30 rows and columns").font(.caption).foregroundStyle(BoxTheme.secondaryText)
            GeometryReader { geometry in
              ScrollView([.horizontal, .vertical]) {
                HStack(alignment: .top, spacing: 1) {
                    ForEach(Array(table.columns.enumerated()), id: \.offset) { column, name in
                        VStack(alignment: .leading, spacing: 0) {
                            Text(name).fontWeight(.semibold).padding(8).frame(width: 170, alignment: .leading).background(BoxTheme.accentSoft)
                            ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
                                Text(String(row[column].prefix(200))).lineLimit(2).padding(8).frame(width: 170, height: 46, alignment: .leading).background(.primary.opacity(index % 2 == 0 ? 0.025 : 0.06))
                            }
                        }
                    }
                }.font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    .frame(minWidth: geometry.size.width, minHeight: geometry.size.height, alignment: .topLeading)
              }
            }.frame(height: min(180, CGFloat(table.rows.count * 46 + 36)))
        }
    }
    private func highlighted(_ ranges: [NSRange]) -> AttributedString {
        var text = AttributedString(model.input)
        for range in ranges {
            if let swiftRange = Range(range, in: model.input), let start = AttributedString.Index(swiftRange.lowerBound, within: text), let end = AttributedString.Index(swiftRange.upperBound, within: text) {
                text[start..<end].backgroundColor = BoxTheme.accentSoft
            }
        }
        return text
    }
    private func diffColor(_ kind: ComparisonRow.Kind) -> Color { kind == .added ? BoxTheme.success : kind == .removed ? BoxTheme.danger : .clear }
    private func highlighted(_ row: ComparisonRow) -> AttributedString {
        var line = AttributedString(row.text.isEmpty ? " " : row.text)
        for range in row.highlights {
            guard let bounds = Range(range, in: row.text), let part = Range(bounds, in: line) else { continue }
            line[part].backgroundColor = diffColor(row.kind).opacity(0.28)
        }
        return line
    }
    private func wordDiff(_ result: ComparisonResult) -> AttributedString {
        var output = AttributedString()
        for row in result.rows {
            var word = AttributedString(row.text + " ")
            if row.kind != .same { word.backgroundColor = diffColor(row.kind).opacity(0.2) }
            if row.kind == .removed { word.strikethroughStyle = .single }
            output += word
        }
        return output
    }
    private var example: String {
        switch model.command {
        case .json, .convert: return model.command == .convert && model.fromFormat == .yaml ? "name: Bello Box\nactive: true\nitems:\n  - clock\n  - screenshot" : model.command == .convert && model.fromFormat == .csv ? "name,active\nBello Box,true\nExample,false" : "{\"name\":\"Bello Box\",\"id\":9007199254740993,\"tools\":[\"clock\",\"screenshot\"]}"
        case .jwt:
            func base64(_ text: String) -> String { Data(text.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
            return base64("{\"alg\":\"HS256\",\"typ\":\"JWT\"}") + "." + base64("{\"sub\":\"example-user\",\"exp\":1893456000}") + ".example"
        case .regex: model.regexPattern = "[A-Z]+-\\d+"; return "Fixed BOX-123 and API-456. Next: UI-789."
        case .url: return "https://example.com/search?q=Bello%20Box&tag=swift&tag=macOS#results"
        case .time: return "2026-09-06T09:30:00Z"
        case .cron: return "*/15 9-17 * * MON-FRI"
        case .http: return "curl 'https://example.com' -H 'Accept: text/html'"
        default: return ""
        }
    }
}

struct CommonPatternMenu: View {
    @Binding var pattern: String
    var fontSize: CGFloat = 13
    var body: some View {
        Menu {
            ForEach(RegexTester.commonPatterns, id: \.name) { item in Button(item.name) { pattern = item.pattern } }
        } label: { Text("Patterns").font(.system(size: fontSize)) }.help("Start from a common pattern")
    }
}

private struct SnippetLibraryMenu: View {
    @ObservedObject var store: SnippetStore
    var onSelect: (DeveloperSnippet) -> Void
    @State private var query = ""
    var body: some View {
        HStack {
            ToolField("Find a saved snippet…", text: $query)
            Menu("Saved Snippets (\(store.snippets.count))") {
                ForEach(store.snippets.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }) { snippet in
                    Button(snippet.name) { onSelect(snippet) }
                }
                if store.snippets.isEmpty { Text("Save your first snippet below") }
            }.toolMenuButton()
        }
    }
}
