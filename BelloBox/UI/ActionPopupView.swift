import AppKit
import SwiftUI

/// The popup shown when the user clicks the floating button: a selected-text
/// preview, one-click actions, a custom prompt, and the streamed result.
struct ActionPopupView: View {
    static let preferredSize = CGSize(width: 720, height: 600)

    /// A long passage starts folded, so the actions stay in view.
    private static func startsExpanded(_ text: String) -> Bool { text.count <= 800 }

    /// Before anything has run there is no result to show, so the popup opens
    /// only as tall as its prompt and actions. It grows when a request starts.
    static func idleSize(text: String, actionCount: Int, isConfigured: Bool) -> CGSize {
        let width = preferredSize.width
        var height: CGFloat = isConfigured ? 196 : 242
        if !text.isEmpty {
            let columns = 3
            let rows = (actionCount + columns - 1) / columns
            height += 64 + CGFloat(rows) * 40
            if startsExpanded(text) { height += selectionPreviewHeight(text: text, width: width - 24) }
        }
        return CGSize(width: width, height: min(preferredSize.height, height))
    }

    @ObservedObject var viewModel: ActionPopupViewModel
    @ObservedObject var settings: AppSettings
    var onMinimize: () -> Void = {}
    /// The first request started, so the popup needs room for a result.
    var onFirstRun: () -> Void = {}
    /// The question grew to more lines before anything ran.
    var onPromptGrowth: (CGFloat) -> Void = { _ in }

    @State private var showsSelection = true
    @State private var promptExtraHeight: CGFloat = 0
    /// The choice holds for the next answers too, until Bello Box quits.
    private static var lastShowsFormatted = false
    @State private var showsFormatted = Self.lastShowsFormatted
    @State private var formatted: (text: String, visual: UtilityVisual)?
    /// Only for the answer on screen, never the one before it.
    private var formattedAnswer: UtilityVisual? { formatted?.text == viewModel.resultText ? formatted?.visual : nil }

    private let columns = [GridItem(.adaptive(minimum: 180), spacing: 10)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !viewModel.sourceText.isEmpty { selectionPreview(width: geometry.size.width) }
                        else { Text("Ask a question below, or open AI with selected text to use the writing actions.").font(.callout).foregroundStyle(BoxTheme.secondaryText) }
                        if !viewModel.isConfigured { setupBanner }
                        customPromptRow
                        if !viewModel.sourceText.isEmpty {
                            ToolSectionHeading(title: "Writing actions")
                            actionsGrid
                        }
                        if viewModel.didRun {
                            resultSection.frame(height: max(200, geometry.size.height - 252 - promptExtraHeight))
                        } else {
                            Spacer(minLength: 0)
                            footerHint
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .topLeading)
                    .clearScrollerTrack()
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .popupCard()
        .appearPop()
        .onExitCommand { viewModel.handleEscape() }
        .onAppear {
            showsSelection = Self.startsExpanded(viewModel.selection.text)
        }
        .onChange(of: viewModel.didRun) { didRun in
            guard didRun else { return }
            showsSelection = false
            onFirstRun()
        }
    }

    // MARK: - Sections

    private var header: some View {
        PopupHeader(icon: "wand.and.stars", title: "Ask AI", subtitle: viewModel.providerSummary, onMinimize: onMinimize) {
            viewModel.close()
        }
    }

    private func selectionPreview(width: CGFloat) -> some View {
        DisclosureGroup(isExpanded: $showsSelection) {
            ScrollView {
                Text(viewModel.sourceText)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(height: Self.selectionPreviewHeight(text: viewModel.sourceText, width: width))
        } label: {
            Text("\(viewModel.answerInUse == nil ? "Selected text" : "Answer in use") · \(viewModel.sourceText.count.formatted()) character\(viewModel.sourceText.count == 1 ? "" : "s")")
                .font(.system(size: 12, weight: .semibold))
        }
        // Beside the disclosure, not in its label, where VoiceOver would not find it.
        .overlay(alignment: .topTrailing) {
            if viewModel.answerInUse != nil {
                Button(viewModel.selection.text.isEmpty ? "Stop Using" : "Use Original Text", action: viewModel.useOriginalText)
                    .buttonStyle(ToolLinkButtonStyle()).font(.system(size: 12)).padding(.top, 3)
            }
        }
        .padding(8)
        .toolSurface(.input, cornerRadius: 9)
    }

    /// Measure only enough text to fill the bounded preview. A short selection
    /// should not reserve the same space as a full passage; long text still scrolls.
    static func selectionPreviewHeight(text: String, width: CGFloat) -> CGFloat {
        let sample = String(text.prefix(4_096))
        let bounds = (sample as NSString).boundingRect(
            with: CGSize(width: max(1, width - 40), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: NSFont.preferredFont(forTextStyle: .callout)])
        return min(120, max(32, ceil(bounds.height) + 4))
    }

    private var setupBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(BoxTheme.warning)
            Text("No AI provider configured.")
                .font(.caption)
            Spacer()
            Button("Open Settings") { viewModel.openSettings() }
                .font(.caption)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(BoxTheme.warning.opacity(0.12)))
    }

    private var actionsGrid: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
            ForEach(Array(viewModel.quickActions.enumerated()), id: \.element.id) { index, action in
                Button {
                    viewModel.run(action)
                } label: {
                    Label(action.title, systemImage: action.symbol)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ToolCardButtonStyle())
                .modifier(ToolNumberShortcut(index: index))
                .disabled(viewModel.isStreaming || !viewModel.isConfigured || viewModel.sourceText.isEmpty)
            }
        }
    }

    /// What was sent stays, selected: typing starts the next instruction, an arrow key edits this one.
    private func sendInstruction() {
        guard viewModel.runCustom() else { return }
        (NSApp.keyWindow?.firstResponder as? LiteralTextView)?.selectAll(nil)
    }

    private var customPromptRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            PromptField(text: $viewModel.instruction, placeholder: "Ask Bello Box to…", onSubmit: sendInstruction) { extra in
                promptExtraHeight = extra
                if !viewModel.didRun { onPromptGrowth(extra) }
            }
            Button {
                sendInstruction()
            } label: {
                Label("Run", systemImage: "arrow.up")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(viewModel.isStreaming || !viewModel.isConfigured || viewModel.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .help("Run (return). ⇧Return starts a new line.")
        }
    }

    private var resultSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if viewModel.isStreaming {
                    ProgressView().controlSize(.small)
                    Text(viewModel.resultText.isEmpty ? "Thinking…" : "Writing…")
                        .font(.caption).foregroundStyle(BoxTheme.secondaryText)
                } else {
                    Text("Result").font(.system(size: 12, weight: .semibold))
                    if viewModel.wasStopped { Text("Stopped").font(.caption).foregroundStyle(BoxTheme.secondaryText) }
                    if viewModel.answers.count > 1 { answerSwitcher }
                }
                Spacer()
                if formattedAnswer != nil, !viewModel.isStreaming {
                    ToolChoiceBar(selection: $showsFormatted, choices: [(false, "Text"), (true, "Formatted")], label: "Show answer as", compact: true)
                        .fixedSize().help("Copy and Replace always use the text as it was written")
                }
                if viewModel.isStreaming {
                    Button("Stop") { viewModel.cancel() }.buttonStyle(SecondaryButtonStyle()).help("Stop writing (esc)")
                } else if viewModel.canRetry {
                    Button(action: viewModel.retry) {
                        Label(viewModel.errorMessage == nil ? "Run Again" : "Retry", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut("r", modifiers: .command)
                    .help("Repeat the last instruction on the same text (⌘R)")
                }
            }

                VStack(alignment: .leading, spacing: 10) {
                    if let error = viewModel.errorMessage {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Label(error, systemImage: "exclamationmark.circle")
                                .font(.callout)
                                .foregroundStyle(BoxTheme.danger)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                            if viewModel.errorNeedsSettings {
                                Button("Open Settings", action: viewModel.openSettings).buttonStyle(SecondaryButtonStyle())
                            }
                        }
                    }
                    // What arrived before an error stays readable.
                    if viewModel.errorMessage == nil || !viewModel.resultText.isEmpty {
                        if viewModel.resultText.isEmpty, viewModel.wasStopped {
                            Text("Stopped before anything was written.").font(.callout).foregroundStyle(BoxTheme.secondaryText)
                        } else if showsFormatted, !viewModel.isStreaming, let formattedAnswer {
                            AdditionalUtilityVisualView(visual: formattedAnswer, compact: false)
                        } else {
                            LauncherOutputText(text: viewModel.resultText, label: "Result", monospaced: false, fontSize: 13, growsInPlace: viewModel.isStreaming)
                        }
                    }
                }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(showsFormatted && formattedAnswer != nil && !viewModel.isStreaming ? 0 : 6)
            .toolSurface(.input, cornerRadius: 10)
            .onChange(of: showsFormatted) { Self.lastShowsFormatted = $0 }
            .task(id: viewModel.isStreaming ? "" : viewModel.resultText) {
                guard !viewModel.isStreaming, !viewModel.resultText.isEmpty else { return }
                let answer = viewModel.resultText
                let worker = Task.detached(priority: .userInitiated) { MarkdownTool.isFormatted(answer) ? (try? MarkdownTool.render(answer))?.visual : nil }
                let visual = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                if !Task.isCancelled { formatted = visual.map { (answer, $0) } }
            }

            HStack(spacing: 8) {
                if let message = viewModel.copyMessage {
                    Text(message).font(.caption).foregroundStyle(BoxTheme.secondaryText)
                }
                Spacer()
                Button("Use as Input", action: viewModel.useAnswer)
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(!viewModel.canUseAnswer)
                    .help("Run the next action on this answer instead of the original text")

                Button {
                    viewModel.copyResult()
                } label: {
                    Label(viewModel.copiesError ? "Copy Error" : "Copy", systemImage: "doc.on.doc")
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(!viewModel.canCopy)
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .help("Copy result or error details (⇧⌘C)")

                Button {
                    viewModel.replaceSelection()
                } label: {
                    Label("Replace", systemImage: "arrow.left.arrow.right")
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(!viewModel.canReplace)
                .help("Replace the original selection with this result (⌘Return)")
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var answerSwitcher: some View {
        HStack(spacing: 2) {
            Button { viewModel.showAnswer(viewModel.answerIndex - 1) } label: { Image(systemName: "chevron.left") }
                .disabled(viewModel.answerIndex == 0)
                .accessibilityLabel("Previous answer").help("Previous answer (⌘[)")
                .keyboardShortcut("[", modifiers: .command)
            Text("\(viewModel.answerIndex + 1) of \(viewModel.answers.count)").font(.caption).monospacedDigit()
            Button { viewModel.showAnswer(viewModel.answerIndex + 1) } label: { Image(systemName: "chevron.right") }
                .disabled(viewModel.answerIndex >= viewModel.answers.count - 1)
                .accessibilityLabel("Next answer").help("Next answer (⌘])")
                .keyboardShortcut("]", modifiers: .command)
        }
        .buttonStyle(ToolIconButtonStyle())
        .foregroundStyle(BoxTheme.secondaryText)
    }

    private var footerHint: some View {
        Text(footerHintText)
            .font(.caption2)
            .foregroundStyle(BoxTheme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var footerHintText: String {
        switch (settings.floatingButtonEnabled, settings.globalHotkeyEnabled) {
        case (true, true):
            return "Tip: select text anywhere, then click Ask AI in the toolbar, or press \(settings.globalHotkey.displayString) to search every tool."
        case (true, false):
            return "Tip: select text anywhere, then click Ask AI in the toolbar beside it."
        case (false, true):
            return "Tip: select text anywhere, then press \(settings.globalHotkey.displayString) to search every tool."
        case (false, false):
            return "Tip: turn on the selection toolbar or the global shortcut in Settings to open Bello Box faster."
        }
    }
}
