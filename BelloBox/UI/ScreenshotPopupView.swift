import SwiftUI

struct ScreenshotPopupView: View {
    static let preferredSize = CGSize(width: 1040, height: 760)
    static let minimumSize = CGSize(width: 640, height: 440)

    @ObservedObject var viewModel: ScreenshotPopupViewModel
    var onMinimize: () -> Void
    @State private var showsOCR = false

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 760
            ZStack {
                VStack(alignment: .leading, spacing: 8) {
                    PopupHeader(
                        icon: "camera.viewfinder",
                        title: "Screenshot",
                        subtitle: "\(sourceSummary) · \(Int(viewModel.visibleImageSize.width)) × \(Int(viewModel.visibleImageSize.height)) px",
                        onMinimize: onMinimize,
                        onClose: viewModel.requestClose
                    )

                    AnnotationToolbarView(viewModel: viewModel, compact: compact)

                    if viewModel.showsCaptureNotes, !viewModel.document.captureNotes.isEmpty {
                        captureNotes
                    }

                    HStack(alignment: .top, spacing: 12) {
                        ZoomableAnnotationCanvas(viewModel: viewModel)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(BoxTheme.separator, lineWidth: 1))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                        if showsOCR {
                            OCRPanelView(viewModel: viewModel.ocrPanel)
                                .frame(width: 285)
                                .toolPanel()
                        }
                    }

                    footer(compact: compact)
                }
                .padding(10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .popupCard()
                .onExitCommand(perform: viewModel.handleEscape)
                .background(DialogWindowReader { viewModel.hostWindow = $0 })
                .windowConfirmation("Discard screenshot edits?", isPresented: $viewModel.showDiscardCloseConfirmation,
                    message: "Your screenshot annotations and crop changes will be lost.",
                    confirmTitle: "Discard", cancelTitle: "Keep Editing",
                    onConfirm: viewModel.confirmDiscardAndClose, onCancel: viewModel.cancelDiscardClose)

                if let confirmation = viewModel.llmConfirmation {
                    LLMOCRConfirmationView(
                        confirmation: confirmation,
                        onConfirm: viewModel.confirmLLMOCR,
                        onCancel: viewModel.cancelLLMOCR
                    )
                    .padding(16)
                }
            }
        }
    }

    /// Notes from the capture itself (a scrolling frame without overlap, frames
    /// left out), where the user reviews the result rather than in the text reader.
    /// Every note stays reachable: two are shown inline, the rest behind "Show all",
    /// which lists them in a bounded scrolling area. The engine puts notes about an
    /// incomplete capture first, so they are always among the visible two.
    private var captureNotes: some View {
        CaptureNotesBanner(
            title: viewModel.document.source.scrollingFrameCount > 0
                ? "Scrolling capture · \(viewModel.document.source.scrollingFrameCount) frames"
                : "About this capture",
            notes: viewModel.document.captureNotes,
            showsAll: $viewModel.showsAllCaptureNotes,
            onDismiss: viewModel.dismissCaptureNotes
        )
    }

    private var zoomControls: some View {
        HStack(spacing: 4) {
            Button { viewModel.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }
                .buttonStyle(ToolIconButtonStyle())
                .keyboardShortcut("-", modifiers: .command)
                .accessibilityLabel("Zoom out")
                .help("Zoom out (⌘−)")
            Menu {
                Button("Fit", action: viewModel.zoomToFit).keyboardShortcut("9", modifiers: .command)
                Button("Fit Width", action: viewModel.zoomToFitWidth)
                Button("Actual Size", action: viewModel.zoomToActualSize).keyboardShortcut("0", modifiers: .command)
                Divider()
                ForEach(CanvasZoom.steps, id: \.self) { step in
                    Button("\(Int(step * 100))%") { viewModel.zoom = .scale(step) }
                }
            } label: {
                Text(viewModel.zoomLabel).font(.caption.monospacedDigit()).frame(minWidth: 88)
            }
            .toolMenuStyle().fixedSize()
            .accessibilityLabel("Zoom")
            .accessibilityValue(viewModel.zoomLabel)
            .help("Fit (⌘9), Actual Size (⌘0), or a magnification. Scroll to pan.")
            Button { viewModel.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }
                .buttonStyle(ToolIconButtonStyle())
                .keyboardShortcut("=", modifiers: .command)
                .accessibilityLabel("Zoom in")
                .help("Zoom in (⌘+)")
        }
    }

    @ViewBuilder private func footer(compact: Bool) -> some View {
        if compact {
            VStack(spacing: 6) {
                HStack(spacing: 8) { navigationControls; Spacer(minLength: 0) }
                HStack(spacing: 8) { status; Spacer(minLength: 0); exportControls }
            }
        } else {
            HStack(spacing: 10) { navigationControls; status; Spacer(minLength: 0); exportControls }
        }
    }

    @ViewBuilder private var navigationControls: some View {
        Button {
            showsOCR.toggle()
        } label: {
            Label("Text Reader", systemImage: "sidebar.right")
        }
        .buttonStyle(SecondaryButtonStyle())
        .accessibilityValue(showsOCR ? "Shown" : "Hidden")
        .keyboardShortcut("o", modifiers: [.command, .option])
        .help("Show or hide the text reader (⌥⌘O)")
        zoomControls
    }

    @ViewBuilder private var status: some View {
        if let message = viewModel.errorMessage ?? viewModel.statusMessage {
            Label(message, systemImage: viewModel.errorMessage == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(viewModel.errorMessage == nil ? BoxTheme.secondaryText : BoxTheme.warning)
                .lineLimit(2)
        }
    }

    @ViewBuilder private var exportControls: some View {
        FileDragHandle(label: "Drag the picture into another app", prepare: viewModel.prepareDrag, file: viewModel.draggedFile,
                       preview: viewModel.dragPreview, onDropped: viewModel.draggedOut)
        if viewModel.onPin != nil {
            Button { viewModel.pin() } label: { Image(systemName: "pin") }
                .buttonStyle(ToolIconButtonStyle())
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .accessibilityLabel("Pin to Screen")
                .help("Keep the picture in front of other windows (⇧⌘P)")
        }
        Button("Copy Image") { viewModel.copyRenderedImage() }
            .buttonStyle(SecondaryButtonStyle())
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .help("Copy image (⌘C)")
        Button("Save PNG…") { viewModel.saveRenderedImage() }
            .buttonStyle(SecondaryButtonStyle())
            .keyboardShortcut("s", modifiers: .command)
        Button("Copy & Finish") { viewModel.finish() }
            .buttonStyle(PrimaryButtonStyle())
            // Return ends a label first; only then does it finish the screenshot.
            .keyboardShortcut(viewModel.isEditingText || viewModel.llmConfirmation != nil ? nil : .defaultAction)
    }

    private var sourceSummary: String {
        switch viewModel.document.source {
        case .area:
            return "Area capture"
        case let .window(title, owner, _):
            return [owner, title].compactMap { $0 }.joined(separator: " · ")
        case .display:
            return "Screen capture"
        case let .scrolling(_, frameCount):
            return "Scrolling capture · \(frameCount) frame\(frameCount == 1 ? "" : "s")"
        case .importedClipboard:
            return "Clipboard image"
        }
    }
}

private struct LLMOCRConfirmationView: View {
    let confirmation: LLMOCRConfirmation
    var onConfirm: () -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PopupHeader(
                icon: "sparkles",
                title: "Confirm LLM OCR Upload",
                subtitle: "\(confirmation.provider.displayName) · \(confirmation.model)",
                onClose: onCancel
            )

            Image(nsImage: NSImage(cgImage: confirmation.image, size: confirmation.dimensions))
                .resizable()
                .scaledToFit()
                .frame(minHeight: 60, maxHeight: 190)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.08), lineWidth: 1))

            VStack(alignment: .leading, spacing: 4) {
                Text("Image: \(Int(confirmation.dimensions.width)) × \(Int(confirmation.dimensions.height)) px")
                Text("Upload size: \(ByteCountFormatter.string(fromByteCount: Int64(confirmation.byteCount), countStyle: .file))")
                Text(confirmation.includesLocalHint ? "Mac OCR text will be included as a hint." : "No Mac OCR hint will be included.")
            }
            .font(.caption)
            .foregroundStyle(BoxTheme.secondaryText)

            Text("Only the redaction-aware OCR image shown above will be sent. Decorative annotations are excluded.")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel") { onCancel() }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction).help("Send nothing (esc)")
                // Return never uploads by itself: this one takes a deliberate click or Space.
                Button("Upload and Improve") { onConfirm() }
                    .buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(18)
        .frame(width: 460)
        .overlayCard()
        .onExitCommand(perform: onCancel)
    }
}
