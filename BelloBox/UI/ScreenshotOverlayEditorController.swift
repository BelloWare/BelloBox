import AppKit
import SwiftUI

@MainActor
final class ScreenshotOverlayEditorController {
    private var windows: [ScreenshotOverlayEditorWindow] = []
    private var keyMonitor: Any?
    private var viewModel: ScreenshotPopupViewModel?
    private var isClosing = false

    deinit {
        MainActor.assumeIsolated {
            close()
        }
    }

    @discardableResult
    func show(viewModel: ScreenshotPopupViewModel, captureFrame: CGRect, settings: AppSettings) -> Bool {
        guard WindowDialogPresenter.canStartCapture() else { return false }
        close()
        self.viewModel = viewModel
        installKeyMonitor()
        AppActivation.bringAppForward()
        let targetScreen = ScreenCoordinateSpace.displayForCocoaRect(captureFrame)
            ?? ScreenPlacement.screen(containing: CGPoint(x: captureFrame.midX, y: captureFrame.midY))

        var targetWindow: ScreenshotOverlayEditorWindow?
        for screen in NSScreen.screens {
            let window = ScreenshotOverlayEditorWindow(screen: screen)
            window.onCopy = { [weak viewModel] in viewModel?.copyRenderedImage() }
            window.onEditKey = { [weak viewModel] in viewModel?.handleEditKey($0) ?? false }
            if screen == targetScreen {
                let view = ScreenshotOverlayEditorView(
                    viewModel: viewModel,
                    screenFrame: screen.frame,
                    captureFrame: captureFrame
                )
                window.contentView = NSHostingView(rootView: view.windowSurfacePreferences(settings))
                targetWindow = window
            } else {
                window.contentView = NSHostingView(rootView: ScreenshotOverlayDimView())
            }
            window.orderFrontRegardless()
            windows.append(window)
        }

        targetWindow?.makeKeyAndOrderFront(nil)
        return true
    }

    func close() {
        close(notifyViewModel: true)
    }

    func closeFromViewModel() {
        close(notifyViewModel: false)
    }

    private func close(notifyViewModel: Bool) {
        guard !isClosing else { return }
        isClosing = true
        OverlayTooltipPresenter.shared.hide()
        let closingViewModel = viewModel
        viewModel = nil
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        for window in windows {
            WindowDialogPresenter.cancelDialogs(for: window)
            window.orderOut(nil)
        }
        windows.removeAll()
        if notifyViewModel {
            closingViewModel?.close()
        }
        isClosing = false
    }

    private func installKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            self?.handleKeyEvent(event) == true ? nil : event
        }
    }

    /// A sheet (including a remote file panel) must receive Escape itself.
    func handleKeyEvent(_ event: NSEvent) -> Bool {
        guard event.keyCode == 53, !event.belongsToInputMethod,
              !windows.contains(where: { WindowDialogPresenter.hasDialog(for: $0) })
        else { return false }
        if let window = event.window ?? NSApp.keyWindow,
           !windows.contains(where: { $0 === window }) { return false }
        viewModel?.handleEscape()
        return true
    }
}

private final class ScreenshotOverlayEditorWindow: CopyingPanel {
    init(screen: NSScreen) {
        // This editor must activate so local Esc handling and inline text fields
        // receive keyboard events while the full-screen overlay is open.
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private struct ScreenshotOverlayDimView: View {
    var body: some View {
        Color.black.opacity(0.34)
            .ignoresSafeArea()
    }
}

private struct ScreenshotOverlayEditorView: View {
    private static let toolbarHeight: CGFloat = 44
    private static let toolbarMinimumWidth: CGFloat = 700
    private static let toolbarMaximumWidth: CGFloat = AnnotationToolbarView.overlayToolbarWidth
    private static let gap: CGFloat = 10
    private static let inset: CGFloat = 12

    @ObservedObject var viewModel: ScreenshotPopupViewModel
    var screenFrame: CGRect
    var captureFrame: CGRect
    @State private var toolbarOriginOverride: CGPoint?
    @State private var toolbarDragStartOrigin: CGPoint?

    var body: some View {
        GeometryReader { geometry in
            let bounds = CGRect(origin: .zero, size: geometry.size)
            let selected = localSelectionFrame(in: bounds)
            let defaultToolbar = toolbarFrame(selection: selected, bounds: bounds)
            let toolbar = clampedToolbarFrame(
                origin: toolbarOriginOverride ?? defaultToolbar.origin,
                size: defaultToolbar.size,
                bounds: bounds
            )
            let error = errorFrame(toolbar: toolbar, bounds: bounds)

            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.34)
                    .ignoresSafeArea()

                AnnotationCanvasView(viewModel: viewModel)
                    .frame(width: max(selected.width, 1), height: max(selected.height, 1))
                    .clipShape(Rectangle())
                    .overlay(Rectangle().strokeBorder(BoxTheme.accent, lineWidth: 2))
                    .position(x: selected.midX, y: selected.midY)

                editorToolbar(narrow: toolbar.width < 1000)
                    .frame(width: toolbar.width, height: toolbar.height)
                    .position(x: toolbar.midX, y: toolbar.midY)
                    .gesture(toolbarDragGesture(current: toolbar, bounds: bounds))

                if let message = viewModel.errorMessage ?? viewModel.statusMessage {
                    Label(message, systemImage: viewModel.errorMessage == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(viewModel.errorMessage == nil ? BoxTheme.secondaryText : BoxTheme.warning)
                        .lineLimit(2)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .toolSurface(.card, cornerRadius: 10)
                        .frame(width: error.width, alignment: .leading)
                        .position(x: error.midX, y: error.midY)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .onExitCommand(perform: viewModel.handleEscape)
            .background(DialogWindowReader { viewModel.hostWindow = $0 })
            .windowConfirmation("Discard screenshot edits?", isPresented: $viewModel.showDiscardCloseConfirmation,
                message: "Your screenshot annotations and crop changes will be lost.",
                confirmTitle: "Discard", cancelTitle: "Keep Editing",
                onConfirm: viewModel.confirmDiscardAndClose, onCancel: viewModel.cancelDiscardClose)
        }
    }

    private func editorToolbar(narrow: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "camera.viewfinder")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(BoxTheme.accentFill))

            AnnotationToolbarView(viewModel: viewModel, showExportActions: true, narrow: narrow, onClose: viewModel.requestClose)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .workspaceBackground(role: .popup)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(BoxTheme.border, lineWidth: 1))
        .shadow(color: .black.opacity(0.28), radius: 16, y: 8)
    }

    private func localSelectionFrame(in bounds: CGRect) -> CGRect {
        RegionCaptureGeometry
            .globalCocoaRectToLocalFlipped(captureFrame, screenFrame: screenFrame)
            .intersection(bounds)
            .standardized
    }

    private func toolbarFrame(selection: CGRect, bounds: CGRect) -> CGRect {
        let availableWidth = max(280, bounds.width - Self.inset * 2)
        let width = min(max(Self.toolbarMinimumWidth, min(Self.toolbarMaximumWidth, availableWidth)), availableWidth)
        let x = min(max(selection.minX, Self.inset), bounds.maxX - width - Self.inset)
        var y = selection.minY - Self.toolbarHeight - Self.gap
        if y < bounds.minY + Self.inset {
            y = selection.maxY + Self.gap
        }
        y = min(max(y, bounds.minY + Self.inset), bounds.maxY - Self.toolbarHeight - Self.inset)
        return CGRect(x: x, y: y, width: width, height: Self.toolbarHeight)
    }

    private func clampedToolbarFrame(origin: CGPoint, size: CGSize, bounds: CGRect) -> CGRect {
        let width = min(size.width, max(1, bounds.width - Self.inset * 2))
        let height = min(size.height, max(1, bounds.height - Self.inset * 2))
        let minX = bounds.minX + Self.inset
        let minY = bounds.minY + Self.inset
        let maxX = max(minX, bounds.maxX - width - Self.inset)
        let maxY = max(minY, bounds.maxY - height - Self.inset)
        let x = min(max(origin.x, minX), maxX)
        let y = min(max(origin.y, minY), maxY)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func toolbarDragGesture(current: CGRect, bounds: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if toolbarDragStartOrigin == nil {
                    toolbarDragStartOrigin = current.origin
                }
                let start = toolbarDragStartOrigin ?? current.origin
                toolbarOriginOverride = clampedToolbarFrame(
                    origin: CGPoint(
                        x: start.x + value.translation.width,
                        y: start.y + value.translation.height
                    ),
                    size: current.size,
                    bounds: bounds
                ).origin
            }
            .onEnded { _ in
                toolbarDragStartOrigin = nil
                toolbarOriginOverride = clampedToolbarFrame(
                    origin: toolbarOriginOverride ?? current.origin,
                    size: current.size,
                    bounds: bounds
                ).origin
            }
    }

    private func errorFrame(toolbar: CGRect, bounds: CGRect) -> CGRect {
        let width = min(toolbar.width, bounds.width - Self.inset * 2)
        let height: CGFloat = 38
        var y = toolbar.maxY + 8
        if y + height > bounds.maxY - Self.inset {
            y = toolbar.minY - height - 8
        }
        return CGRect(x: toolbar.minX, y: y, width: width, height: height)
    }
}
