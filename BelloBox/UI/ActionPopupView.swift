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

    @State private var showsSelection = true
    @FocusState private var instructionFocused: Bool

    private let columns = [GridItem(.adaptive(minimum: 180), spacing: 10)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !viewModel.selection.text.isEmpty { selectionPreview(width: geometry.size.width) }
                        else { Text("Ask a question below, or open AI with selected text to use the writing actions.").font(.callout).foregroundStyle(BoxTheme.secondaryText) }
                        if !viewModel.isConfigured { setupBanner }
                        customPromptRow
                        if !viewModel.selection.text.isEmpty {
                            ToolSectionHeading(title: "Writing actions")
                            actionsGrid
                        }
                        if viewModel.didRun {
                            resultSection.frame(height: max(240, geometry.size.height - 250))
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
        .onExitCommand { viewModel.close() }
        .onAppear {
            showsSelection = Self.startsExpanded(viewModel.selection.text)
            instructionFocused = true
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
                Text(viewModel.selection.text)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(height: Self.selectionPreviewHeight(text: viewModel.selection.text, width: width))
        } label: {
            Text("Selected text · \(viewModel.selection.text.count.formatted()) character\(viewModel.selection.text.count == 1 ? "" : "s")")
                .font(.system(size: 12, weight: .semibold))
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
            ForEach(viewModel.quickActions) { action in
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
                .disabled(viewModel.isStreaming || !viewModel.isConfigured || viewModel.selection.text.isEmpty)
            }
        }
    }

    private var customPromptRow: some View {
        HStack(spacing: 8) {
            TextField("Ask Bello Box to…", text: $viewModel.instruction)
                .focused($instructionFocused)
                .textFieldStyle(ToolTextFieldStyle())
                .font(.callout)
                .onSubmit { viewModel.runCustom() }
            Button {
                viewModel.runCustom()
            } label: {
                Label("Run", systemImage: "arrow.up")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(viewModel.isStreaming || !viewModel.isConfigured || viewModel.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .help("Run custom instruction")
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
                }
                Spacer()
                if viewModel.isStreaming {
                    Button("Stop") { viewModel.cancel() }.font(.caption)
                } else if viewModel.canRetry {
                    Button(action: viewModel.retry) {
                        Label(viewModel.errorMessage == nil ? "Run Again" : "Retry", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .help("Repeat the last instruction using the original selected text")
                }
            }

            ScrollView {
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
                        Text(viewModel.resultText.isEmpty ? " " : viewModel.resultText)
                            .font(.callout)
                            .foregroundStyle(viewModel.errorMessage == nil ? BoxTheme.primaryText : BoxTheme.secondaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(8)
            .toolSurface(.input, cornerRadius: 10)

            HStack(spacing: 8) {
                if let message = viewModel.copyMessage {
                    Text(message).font(.caption).foregroundStyle(BoxTheme.secondaryText)
                }
                Spacer()
                Button {
                    viewModel.copyResult()
                } label: {
                    Label(viewModel.errorMessage == nil ? "Copy" : "Copy Error", systemImage: "doc.on.doc")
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
                .help("Replace the original selection with this result")
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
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
            return "Tip: select text anywhere, then click the Bello Box button — or press \(settings.globalHotkey.displayString)."
        case (true, false):
            return "Tip: select text anywhere, then click the Bello Box button."
        case (false, true):
            return "Tip: select text anywhere, then press \(settings.globalHotkey.displayString) to open the Bello Box board."
        case (false, false):
            return "Tip: turn on the selection toolbar or the global shortcut in Settings to open Bello Box faster."
        }
    }
}
