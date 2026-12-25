import AppKit
import SwiftUI

@MainActor
final class CaptureOverlayController {
    private enum Purpose {
        case screenshot(CaptureSelectionPolicy)
        case recording(RecordingOptions, (CaptureSelection, RecordingOptions) -> Void)

        var diagnosticsName: String {
            switch self {
            case let .screenshot(policy): return "screenshot(\(policy))"
            case .recording: return "recording"
            }
        }
    }

    let screenCaptureService: ScreenCaptureService
    let settings: AppSettings
    let macOCRService: MacVisionOCRService

    private var windows: [CaptureOverlayWindow] = []
    private var overlayViews: [CaptureOverlayView] = []
    private var snapshots: [DisplaySnapshot] = []
    private var purpose: Purpose?
    private var captureTask: Task<Void, Never>?
    private var captureToken = 0
    private var refreshTask: Task<Void, Never>?
    private var keyMonitor: Any?
    private var localMouseMoveMonitor: Any?
    private var globalMouseMoveMonitor: Any?
    private var activeScreenshotViewModel: ScreenshotPopupViewModel?
    private var onError: ((String) -> Void)?
    private var onCancel: (() -> Void)?
    private var resignActiveObserver: NSObjectProtocol?
    private var overlayTiming: CaptureTiming?
    private var snapshotDelay: TimeInterval = CaptureOverlayController.defaultSnapshotDelay
    private var scrollCapture: ScrollCaptureState?
    private var scrollFinishTask: Task<Void, Never>?
    private var scrollCaptureOnSelection = false
    /// Called with the stitched document after a scroll-to-capture session finishes. The
    /// overlay has already been torn down by then.
    var onScrollCaptureFinished: ((ScreenshotDocument) -> Void)?
    /// Set to take the selected pixels instead of opening the editor. The overlay has
    /// already been torn down when it is called.
    var onPick: ((ScreenshotDocument, CGRect) -> Void)?
    /// Something was drawn and not discarded: it can be opened again in the full editor.
    var onDrawingClosed: ((ScreenshotDocument) -> Void)?
    /// Keeps the picture on screen, where it was taken (Cocoa coordinates).
    var onPin: ((ScreenshotDocument, CGImage, CGRect?) -> Void)?

    private struct ScrollCaptureState {
        let engine: ScrollCaptureEngine
        let panel: ScrollCaptureHUDPanel
        let view: CaptureOverlayView
        var isFinishing = false
    }

    /// Time between hiding Bello Box's own panels and freezing the displays. Panels are
    /// hidden without animation, so this only needs to cover one window-server update.
    nonisolated static let defaultSnapshotDelay: TimeInterval = 0.06

    init(
        screenCaptureService: ScreenCaptureService,
        settings: AppSettings,
        macOCRService: MacVisionOCRService
    ) {
        self.screenCaptureService = screenCaptureService
        self.settings = settings
        self.macOCRService = macOCRService
    }

#if DEBUG
    var debugOverlayWindowCount: Int { windows.count }
    var debugOverlayOrderOutCount: Int { windows.reduce(0) { $0 + $1.debugOrderOutCount } }
    var debugOverlayWindows: [NSWindow] { windows.map { $0 as NSWindow } }
    /// Dim band frames per overlay view, in each view's unflipped coordinates.
    var debugDimBandFrames: [[CGRect]] { overlayViews.map(\.dimBandFrames) }
    /// The visible selection cut-out per overlay view, in flipped local coordinates.
    var debugSelectionFrames: [CGRect?] { overlayViews.map(\.visibleSelectionFrame) }
    var debugActiveScreenshotViewModel: ScreenshotPopupViewModel? { activeScreenshotViewModel }
    var debugOverlayViewsWithSnapshotCount: Int { overlayViews.filter { $0.snapshot != nil }.count }
    var debugSnapshots: [DisplaySnapshot] { snapshots }
    var debugScrollCaptureEngine: ScrollCaptureEngine? { scrollCapture?.engine }
    var debugScrollCaptureHUDVisible: Bool { scrollCapture?.panel.isVisible == true }
    /// Called with (overlay window count, snapshot count) the moment the snapshots are
    /// complete and before any overlay window is created.
    var debugSnapshotPhaseObserver: ((Int, Int) -> Void)?
#endif

    deinit {
        // SelectionOverlayController owns and releases this UI controller on the main actor.
        // Deinit cannot call an actor-isolated method directly, but teardown must still
        // order out screen-level panels if a controller is replaced unexpectedly.
        MainActor.assumeIsolated {
            cancel()
        }
    }

    /// `scrollCaptureOnSelection` enters scroll-to-capture right after the first area or
    /// window is selected (the Scrolling capture mode).
    func beginScreenshot(
        policy: CaptureSelectionPolicy = .any,
        snapshotDelay: TimeInterval = CaptureOverlayController.defaultSnapshotDelay,
        scrollCaptureOnSelection: Bool = false,
        onError: @escaping (String) -> Void,
        onCancel: @escaping () -> Void = {}
    ) {
        self.snapshotDelay = max(0, snapshotDelay)
        begin(
            purpose: .screenshot(policy),
            onError: onError,
            onCancel: onCancel
        )
        self.scrollCaptureOnSelection = scrollCaptureOnSelection
    }

    func beginRecording(
        initialOptions: RecordingOptions,
        onRecord: @escaping (CaptureSelection, RecordingOptions) -> Void,
        onError: @escaping (String) -> Void,
        onCancel: @escaping () -> Void = {}
    ) {
        begin(
            purpose: .recording(initialOptions, onRecord),
            onError: onError,
            onCancel: onCancel
        )
    }

#if DEBUG
    func beginScreenshotForTesting(
        snapshots: [DisplaySnapshot],
        initialSelection: CaptureSelection? = nil,
        policy: CaptureSelectionPolicy = .any,
        scrollCaptureOnSelection: Bool = false,
        onError: @escaping (String) -> Void,
        onCancel: @escaping () -> Void = {}
    ) {
        cancel()
        self.purpose = .screenshot(policy)
        self.onError = onError
        self.onCancel = onCancel
        self.snapshots = snapshots
        self.scrollCaptureOnSelection = scrollCaptureOnSelection
        showOverlayWindows(snapshots: snapshots)
        if let initialSelection,
           let selectedView = overlayViews.first(where: { $0.snapshot?.displayID == snapshot(for: initialSelection)?.displayID }) ?? overlayViews.first {
            handle(selection: initialSelection, in: selectedView)
        }
    }
#endif

    func cancel() {
        captureToken += 1
        captureTask?.cancel()
        captureTask = nil
        scrollFinishTask?.cancel()
        scrollFinishTask = nil
        if let state = scrollCapture {
            state.engine.stop()
            state.panel.orderOut(nil)
            scrollCapture = nil
        }
        scrollCaptureOnSelection = false
        OverlayTooltipPresenter.shared.hide()
        OverlayTooltipPresenter.shared.exclusionRect = nil
        refreshTask?.cancel()
        refreshTask = nil
        let closingScreenshotViewModel = activeScreenshotViewModel
        activeScreenshotViewModel = nil
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let localMouseMoveMonitor {
            NSEvent.removeMonitor(localMouseMoveMonitor)
            self.localMouseMoveMonitor = nil
        }
        if let globalMouseMoveMonitor {
            NSEvent.removeMonitor(globalMouseMoveMonitor)
            self.globalMouseMoveMonitor = nil
        }
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
            self.resignActiveObserver = nil
        }
        for window in windows {
            WindowDialogPresenter.cancelDialogs(for: window)
            window.orderOut(nil)
        }
        windows.removeAll()
        overlayViews.removeAll()
        snapshots.removeAll()
        purpose = nil
        onError = nil
        onCancel = nil
        overlayTiming = nil
        NSCursor.arrow.set()
        closingScreenshotViewModel?.close()
    }

    private func begin(
        purpose: Purpose,
        onError: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        guard WindowDialogPresenter.canStartCapture(onBlocked: onCancel) else { return }
        cancel()
        self.purpose = purpose
        self.onError = onError
        self.onCancel = onCancel
        logDiagnostics(
            "overlay.begin",
            [
                "purpose=\(purpose.diagnosticsName)",
                "mouse=\(Self.serialize(NSEvent.mouseLocation))",
                "screens=\(Self.screenSummary())",
            ]
        )

        captureToken += 1
        overlayTiming = CaptureTiming("overlay.ready")
        snapshots = []

        guard case .screenshot = purpose else {
            // Recording needs the live screen behind the overlay.
            showOverlayWindows(snapshots: [])
            return
        }

        // Freeze every display before any overlay window exists: a window under the
        // pointer ends hover states in the app below, and capturing after the selection
        // would need the overlay hidden again (the grey flash). The frozen images are
        // what the overlay shows and what the selection is cut from.
        let token = captureToken
        let snapshotTiming = CaptureTiming("overlay.snapshots")
        captureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard WindowDialogPresenter.canStartCapture(onBlocked: { self.cancelFromUser() }) else { return }
            var captured: [DisplaySnapshot] = []
            do {
                captured = try await self.screenCaptureService.captureDisplaySnapshots(
                    options: CaptureOptions(
                        includeCursor: self.onPick == nil && self.settings.screenshotIncludeCursor,
                        hideBelloBoxWindows: true,
                        delayAfterHidingOverlays: self.snapshotDelay
                    )
                )
            } catch {
                guard !Task.isCancelled, self.captureToken == token else { return }
                guard WindowDialogPresenter.canStartCapture(onBlocked: { self.cancelFromUser() }) else { return }
                self.logDiagnostics("overlay.snapshots.error", ["error=\(error.localizedDescription)"])
                let reportError = self.onError
                self.cancel()
                reportError?(error.localizedDescription)
                return
            }
            guard !Task.isCancelled, self.captureToken == token else { return }
            self.captureTask = nil
#if DEBUG
            self.debugSnapshotPhaseObserver?(self.windows.count, captured.count)
#endif
            snapshotTiming.finish(
                [
                    "count=\(captured.count)",
                    "snapshots=\(Self.snapshotSummary(captured))",
                ],
                enabled: self.settings.captureDiagnosticsEnabled
            )
            self.snapshots = captured
            self.showOverlayWindows(snapshots: captured)
        }
    }

    private func showOverlayWindows(snapshots: [DisplaySnapshot]) {
        // A sheet can open while display snapshots are being prepared.
        guard WindowDialogPresenter.canStartCapture(onBlocked: { self.cancelFromUser() }) else { return }
        let capturableWindows = CaptureWindowCatalog.currentWindows()
        let policy = selectionPolicy(for: purpose)
        var snapshotsByDisplayID: [CGDirectDisplayID: DisplaySnapshot] = [:]
        for snapshot in snapshots {
            snapshotsByDisplayID[snapshot.displayID] = snapshot
        }

        logDiagnostics(
            "overlay.createWindows",
            [
                "screenCount=\(NSScreen.screens.count)",
                "capturableWindowCount=\(capturableWindows.count)",
            ]
        )

        for screen in NSScreen.screens {
            let displayID = ScreenCoordinateSpace.displayID(for: screen)
            let snapshot = displayID.flatMap { snapshotsByDisplayID[$0] }
            let windowsForScreen = capturableWindows.filter { window in
                guard let frame = window.frame else { return false }
                return frame.intersects(screen.frame)
            }
            if snapshot == nil {
                logDiagnostics(
                    "overlay.missingSnapshot",
                    [
                        "displayID=\(displayID.map { String($0) } ?? "nil")",
                        "frame=\(Self.serialize(screen.frame))",
                    ]
                )
            }

            let window = CaptureOverlayWindow(screen: screen)
            window.setFrame(screen.frame, display: true)
            window.onEscape = { [weak self] in self?.handleEscape() }
            window.onCopy = { [weak self] in self?.activeScreenshotViewModel?.copyRenderedImage() }
            window.onEditKey = { [weak self] in self?.activeScreenshotViewModel?.handleEditKey($0) ?? false }
            let overlayView = CaptureOverlayView(
                screen: screen,
                snapshot: snapshot,
                windows: windowsForScreen,
                policy: policy
            )
            overlayView.onSelection = { [weak self, weak overlayView] selection in
                guard let overlayView else { return }
                self?.handle(selection: selection, in: overlayView)
            }
            overlayView.onCancel = { [weak self] in
                self?.handleEscape()
            }
            if policy != .windowOnly, policy != .displayOnly, let last = settings.lastCaptureArea, last.displayID == displayID {
                overlayView.lastArea = last.rect(in: overlayView.bounds)
            }
            window.contentView = overlayView
            window.orderFrontRegardless()
            windows.append(window)
            overlayViews.append(overlayView)
        }

        guard !windows.isEmpty else {
            let reportError = onError
            cancel()
            reportError?(ScreenCaptureService.CaptureError.noDisplayFound.localizedDescription)
            return
        }

        installKeyMonitor()
        installMouseMoveMonitors()
        installResignActiveObserver()
        orderOverlayWindowsFront(keyWindow: window(containing: NSEvent.mouseLocation) ?? windows.first)
        updateHoverForCurrentMouseLocation()
        logDiagnostics(
            "overlay.windowsReady",
            [
                "appActive=\(NSApp.isActive)",
                "activationPolicy=\(NSApp.activationPolicy().rawValue)",
                "separateSpaces=\(NSScreen.screensHaveSeparateSpaces)",
                "windows=\(Self.overlayWindowSummary(windows))",
            ]
        )
        overlayTiming?.finish(
            [
                "windowCount=\(windows.count)",
                "screenCount=\(NSScreen.screens.count)",
            ],
            enabled: settings.captureDiagnosticsEnabled
        )
        overlayTiming = nil
        NSCursor.crosshair.set()
    }

    private func selectionPolicy(for purpose: Purpose?) -> CaptureSelectionPolicy {
        switch purpose {
        case let .screenshot(policy):
            return policy
        case .recording, nil:
            return .any
        }
    }

    private func installKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            self?.handleKeyEvent(event) == true ? nil : event
        }
    }

    func handleKeyEvent(_ event: NSEvent) -> Bool {
        // Return that picked the last area must not go on to press the editor's main button.
        if event.keyCode == 36 || event.keyCode == 76, event.type == .keyDown, event.isARepeat, !hasOwnDialog,
           windows.contains(where: { $0 === event.window }) { return true }
        if handlePickingKey(event) { return true }
        guard event.type == .keyDown, event.keyCode == 53, !hasOwnDialog, !event.belongsToInputMethod else { return false }
        if let window = event.window ?? NSApp.keyWindow,
           !windows.contains(where: { $0 === window }), scrollCapture?.panel !== window { return false }
        handleEscape()
        return true
    }

    /// Return, Space, ⇧ and ⌥ while an area is still being chosen.
    private func handlePickingKey(_ event: NSEvent) -> Bool {
        guard purpose != nil, !overlayViews.isEmpty, !hasOwnDialog, overlayViews.allSatisfy({ !$0.hasLockedSelection }) else { return false }
        if event.type == .flagsChanged {
            for view in overlayViews { view.updateModifiers(event.modifierFlags) }
            return false
        }
        let dragging = overlayViews.first(where: \.isDragging)
        switch event.keyCode {
        case 49:
            dragging?.setMovesArea(event.type == .keyDown)
            return true
        case 36, 76:
            guard event.type == .keyDown, !event.isARepeat, dragging == nil,
                  let view = overlayViews.first(where: { $0.lastArea != nil }), let area = view.lastArea else { return false }
            view.pick(area: area)
            return true
        default:
            return false
        }
    }

    private var hasOwnDialog: Bool {
        windows.contains { WindowDialogPresenter.hasDialog(for: $0) }
            || WindowDialogPresenter.hasDialog(for: scrollCapture?.panel)
    }

    /// Escape leaves scroll-to-capture first (back to the editor) and only then closes
    /// the overlay.
    private func handleEscape() {
        guard !hasOwnDialog else { return }
        if scrollCapture != nil {
            cancelScrollCapture()
        } else if let activeScreenshotViewModel {
            // Leaves a label first, and asks before drawings are lost.
            activeScreenshotViewModel.handleEscape()
        } else {
            cancelFromUser()
        }
    }

    private func installMouseMoveMonitors() {
        if let localMouseMoveMonitor {
            NSEvent.removeMonitor(localMouseMoveMonitor)
        }
        if let globalMouseMoveMonitor {
            NSEvent.removeMonitor(globalMouseMoveMonitor)
        }
        localMouseMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
            self?.updateHoverForCurrentMouseLocation()
            return event
        }
        globalMouseMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            Task { @MainActor in
                self?.updateHoverForCurrentMouseLocation()
            }
        }
    }

    private func updateHoverForCurrentMouseLocation() {
        let point = NSEvent.mouseLocation
        for overlayView in overlayViews {
            overlayView.updateHoverFromGlobalMouseLocation(point)
            if !overlayView.hasLockedSelection { overlayView.showsHint = NSMouseInRect(point, overlayView.screen.frame, false) }
        }
        // Cursor rects only apply to the key window, so keep the crosshair on every
        // display while the user is still choosing a selection.
        if activeScreenshotViewModel == nil,
           overlayViews.allSatisfy({ !$0.hasLockedSelection }),
           window(containing: point) != nil {
            NSCursor.crosshair.set()
        }
    }

    private func installResignActiveObserver() {
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
        }
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.cancelSelectionPhaseAfterFocusLoss()
            }
        }
    }

    private func cancelSelectionPhaseAfterFocusLoss() {
        guard !hasOwnDialog else { return }
        guard purpose != nil else { return }
        guard activeScreenshotViewModel == nil else { return }
        guard overlayViews.allSatisfy({ !$0.hasLockedSelection }) else { return }
        cancelFromUser()
    }

    private func cancelFromUser() {
        guard captureTask != nil || purpose != nil || !windows.isEmpty else { return }
        onCancel?()
        cancel()
    }

    /// Whether anything was picked; Escape before that means the capture never happened.
    private(set) var didSelect = false

    private func handle(selection: CaptureSelection, in selectedView: CaptureOverlayView) {
        guard let purpose else { return }
        didSelect = true
        selectedView.window?.makeKeyAndOrderFront(nil)
        logDiagnostics("selection.lock", ["selection=\(Self.describe(selection))"])

        for overlayView in overlayViews {
            overlayView.lock(selection: overlayView === selectedView ? selection : nil)
        }
        NSCursor.arrow.set()
        if case .area = selection { rememberArea(in: selectedView) }

        switch purpose {
        case .screenshot:
            if let onPick {
                deliver(selection, to: onPick)
            } else {
                showScreenshotEditor(for: selection, in: selectedView)
            }
        case let .recording(initialOptions, onRecord):
            selectedView.showRecordingOptions(
                settings: settings,
                initialOptions: initialOptions,
                targetLabel: label(for: selection),
                selection: selection,
                onStart: { [weak self] options in
                    self?.cancel()
                    onRecord(selection, options)
                },
                onCancel: { [weak self] in
                    self?.cancelFromUser()
                }
            )
        }
    }

    private func rememberArea(in view: CaptureOverlayView) {
        guard let rect = view.visibleSelectionFrame, let displayID = ScreenCoordinateSpace.displayID(for: view.screen) else { return }
        settings.lastCaptureArea = LastCaptureArea(rect: rect, displayID: displayID)
    }

    /// Cuts the selection from the frozen displays, closes the overlay, and hands it on.
    private func deliver(_ selection: CaptureSelection, to receive: (ScreenshotDocument, CGRect) -> Void) {
        let result = Result {
            try screenCaptureService.document(fromSnapshots: snapshots, cocoaRect: selection.cocoaRect, source: screenshotSource(for: selection))
        }
        let reportError = onError
        cancel()
        switch result {
        case .success(let document): receive(document, selection.cocoaRect)
        case .failure(let error): reportError?(error.localizedDescription)
        }
    }

    func showScreenshotEditor(for selection: CaptureSelection, in selectedView: CaptureOverlayView) {
        do {
            let document: ScreenshotDocument
            switch selection {
            case .area, .display:
                guard let snapshot = snapshot(for: selection) else {
                    throw ScreenCaptureService.CaptureError.captureFailed("This display could not be frozen. Please start a new capture.")
                }
                // Keep the whole display so the selection can be resized in the editor.
                document = try screenCaptureService.displayDocument(
                    fromSnapshot: snapshot,
                    selectionCocoaRect: selection.cocoaRect,
                    source: screenshotSource(for: selection)
                )
            case .window:
                // Composite the frozen displays for windows spanning more than one
                // screen. Never hide the dimming overlay to recapture after mouse-up.
                document = try screenCaptureService.document(
                    fromSnapshots: snapshots,
                    cocoaRect: selection.cocoaRect,
                    source: screenshotSource(for: selection)
                )
            }
            let viewModel = installScreenshotEditor(document: document, selection: selection, in: selectedView)
            refreshWindowScreenshotIfNeeded(selection: selection, viewModel: viewModel, cutFromFrozenSnapshot: true)
        } catch {
            let message = error.localizedDescription
            let reportError = onError
            cancel()
            reportError?(message)
        }
    }

    @discardableResult
    private func installScreenshotEditor(
        document: ScreenshotDocument,
        selection: CaptureSelection,
        in selectedView: CaptureOverlayView
    ) -> ScreenshotPopupViewModel {
        let viewModel = ScreenshotPopupViewModel(
            document: document,
            settings: settings,
            macOCRService: macOCRService,
            allowsSelectionAdjustment: Self.selectionIsAdjustable(selection)
        )
        activeScreenshotViewModel = viewModel
        let isArea: Bool
        if case .area = selection { isArea = true } else { isArea = false }
        viewModel.onClose = { [weak self, weak viewModel, weak selectedView] in
            // As it was adjusted, not as it was first dragged.
            if isArea, let selectedView { self?.rememberArea(in: selectedView) }
            if self?.activeScreenshotViewModel === viewModel {
                self?.activeScreenshotViewModel = nil
            }
            if let viewModel, viewModel.isWorthReopening { self?.onDrawingClosed?(viewModel.document) }
            self?.cancelFromUser()
        }
        if let onPin {
            viewModel.onPin = { [weak selectedView] document, image in
                onPin(document, image, selectedView?.pictureScreenFrame)
            }
        }
        let supportsScrollCapture = Self.selectionSupportsScrollCapture(selection)
        selectedView.showScreenshotEditor(
            viewModel: viewModel,
            settings: settings,
            selection: selection,
            onScrollCapture: supportsScrollCapture ? { [weak self] in self?.beginScrollCapture() } : nil
        )
#if DEBUG
        writeE2EOverlayExportIfNeeded(viewModel: viewModel, selection: selection)
#endif
        if scrollCaptureOnSelection {
            scrollCaptureOnSelection = false
            if supportsScrollCapture {
                beginScrollCapture()
            }
        }
        logDiagnostics(
            "editor.inline",
            [
                "selection=\(Self.describe(selection))",
                "image=\(document.baseImage.width)x\(document.baseImage.height)",
            ]
        )
        return viewModel
    }

    private func refreshWindowScreenshotIfNeeded(
        selection: CaptureSelection,
        viewModel: ScreenshotPopupViewModel,
        cutFromFrozenSnapshot: Bool
    ) {
        guard case let .window(window) = selection else { return }
        // Visible-frame surfaces (menu bar, desktop) are cropped from the display and
        // would include this overlay; the frozen snapshot crop is already correct.
        guard window.captureMode == .independentWindow else { return }
        // Scroll-to-capture already took its first frame from the current image.
        guard scrollCapture == nil else { return }
        // A crop from the frozen snapshot is exactly what the user saw, hover state
        // included. The live window image replaces it only when another window was
        // covering part of this one; otherwise it just lends its shape (rounded corners,
        // transparent regions) to the frozen pixels.
        let occluded = cutFromFrozenSnapshot
            ? window.frame.map { CaptureWindowCatalog.isOccluded(windowID: window.windowID, frame: $0) } ?? true
            : true
        logDiagnostics(
            "window.refresh.begin",
            ["windowID=\(window.windowID)", "mode=\(cutFromFrozenSnapshot ? (occluded ? "replaceOccluded" : "maskShape") : "replaceLive")"]
        )
        let originalID = viewModel.document.id
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self, weak viewModel] in
            guard let self, let viewModel else { return }
            do {
                let refreshed = try await screenCaptureService.capture(
                    .window(window),
                    options: CaptureOptions(
                        includeCursor: settings.screenshotIncludeCursor,
                        hideBelloBoxWindows: false,
                        delayAfterHidingOverlays: 0
                    )
                )
                guard !Task.isCancelled else { return }
                let replacement: ScreenshotDocument
                if occluded {
                    replacement = refreshed
                } else {
                    guard let masked = ImageAlphaMask.apply(shapeOf: refreshed.baseImage, to: viewModel.document.baseImage) else {
                        logDiagnostics("window.refresh.maskSkipped", ["windowID=\(window.windowID)"])
                        return
                    }
                    replacement = ScreenshotDocument(
                        baseImage: masked,
                        scale: viewModel.document.scale,
                        source: viewModel.document.source
                    )
                }
                if viewModel.refreshBaseCapture(from: replacement, expectedDocumentID: originalID),
                   settings.screenshotAutoCopy {
                    // Auto-copy already ran with the frozen crop; keep the clipboard in
                    // step with what the editor now shows.
                    viewModel.copyRenderedImage()
                }
            } catch {
                guard !Task.isCancelled else { return }
                // The frozen crop is already usable; a failed fidelity refresh
                // should not interrupt editing.
            }
        }
    }

    private func snapshot(for selection: CaptureSelection) -> DisplaySnapshot? {
        switch selection {
        case let .area(area):
            if let displayID = area.displayID,
               let snapshot = snapshots.first(where: { $0.displayID == displayID }) {
                return snapshot
            }
            return snapshot(containing: area.cocoaRect)
        case let .display(display):
            return snapshots.first(where: { $0.displayID == display.displayID })
        case let .window(window):
            // Require the snapshot of the display that hosts the window, and only if it
            // holds the whole window; otherwise the live window capture takes over.
            guard let frame = window.frame,
                  let screen = ScreenCoordinateSpace.strictDisplayForCocoaRect(frame),
                  let displayID = ScreenCoordinateSpace.displayID(for: screen),
                  let snapshot = snapshots.first(where: { $0.displayID == displayID }),
                  snapshot.screenFrame.contains(frame.insetBy(dx: 0.5, dy: 0.5))
            else { return nil }
            return snapshot
        }
    }

    private func snapshot(containing rect: CGRect) -> DisplaySnapshot? {
        snapshots
            .map { ($0, $0.screenFrame.intersection(rect).area) }
            .filter { $0.1 > 0 }
            .sorted { $0.1 > $1.1 }
            .first?.0
    }

    private func screenshotSource(for selection: CaptureSelection) -> ScreenshotSource {
        switch selection {
        case let .area(area):
            return .area(rect: area.cocoaRect, displayID: area.displayID)
        case let .display(display):
            return .display(displayID: display.displayID)
        case let .window(window):
            return .window(title: window.title, ownerName: window.ownerName, windowID: window.windowID)
        }
    }

    /// Scroll-to-capture needs a region that is part of a display and small enough to
    /// leave room for the HUD; whole-display captures are excluded.
    private static func selectionSupportsScrollCapture(_ selection: CaptureSelection) -> Bool {
        switch selection {
        case .area, .window:
            return true
        case .display:
            return false
        }
    }

    // MARK: - Scroll to capture more

    /// Turns the locked selection into a live region, shows the HUD, and starts sampling.
    /// The editor stays alive (hidden) so Cancel returns to it untouched.
    func beginScrollCapture() {
        guard scrollCapture == nil,
              case .screenshot = purpose,
              let viewModel = activeScreenshotViewModel,
              let selectedView = overlayViews.first(where: { $0.hasLockedSelection }),
              let localRect = selectedView.visibleSelectionFrame,
              localRect.width >= RegionCaptureGeometry.minimumAreaSize,
              localRect.height >= RegionCaptureGeometry.minimumAreaSize,
              let displayID = ScreenCoordinateSpace.displayID(for: selectedView.screen)
        else { return }
        // The toolbar is about to be hidden; its tooltip must not outlive it.
        OverlayTooltipPresenter.shared.hide()

        let screenFrame = selectedView.screen.frame
        let scale = max(viewModel.document.scale, 0.01)
        let requestedRect: CGRect
        if viewModel.supportsSelectionAdjustment {
            // The base image covers the display, so the crop rect maps straight to it.
            requestedRect = ScreenCoordinateSpace.displayPixelRectToCocoaRect(
                viewModel.selectionCropRect,
                screenFrame: screenFrame,
                scale: scale
            )
        } else if case let .window(window)? = selectedView.currentLockedSelection, let frame = window.frame {
            // Window images map onto the window frame; honour a crop-tool crop.
            if let crop = viewModel.document.cropRect {
                requestedRect = CGRect(
                    x: frame.minX + crop.minX / scale,
                    y: frame.maxY - crop.maxY / scale,
                    width: crop.width / scale,
                    height: crop.height / scale
                )
            } else {
                requestedRect = frame
            }
        } else {
            requestedRect = RegionCaptureGeometry.localFlippedRectToGlobalCocoa(localRect, screenFrame: screenFrame)
        }
        var cocoaRect = requestedRect.intersection(screenFrame).standardized
        guard cocoaRect.width >= RegionCaptureGeometry.minimumAreaSize,
              cocoaRect.height >= RegionCaptureGeometry.minimumAreaSize
        else { return }

        // Place the HUD first: it must never be inside the sampled region. The full card
        // is preferred; when it cannot sit outside the selection the compact card is
        // tried, and only when that fails too is the region trimmed above the card.
        let panel = ScrollCaptureHUDPanel()
        let hudPadding = ScrollCaptureHUDView.outerPadding
        let hudLayouts = ScrollCaptureHUDView.Layout.allCases
        var localSelection = RegionCaptureGeometry.globalCocoaRectToLocalFlipped(cocoaRect, screenFrame: screenFrame)
        let placement = ScrollCaptureHUDLayout.placement(
            selection: localSelection,
            bounds: selectedView.bounds,
            sizes: hudLayouts.map { ScrollCaptureHUDView.preferredSize(for: $0).applying(padding: hudPadding) },
            padding: hudPadding,
            gap: 12 // keeps the card's shadow out of the sampled region
        )
        let hudLayout = hudLayouts[placement.sizeIndex]
        let localHUD = placement.frame
        if let trimmed = ScrollCaptureHUDLayout.selectionAvoiding(
            hud: localHUD.insetBy(dx: ScrollCaptureHUDView.outerPadding, dy: ScrollCaptureHUDView.outerPadding),
            selection: localSelection,
            gap: 12,
            minimumHeight: RegionCaptureGeometry.minimumAreaSize
        ), trimmed != localSelection {
            localSelection = trimmed
            cocoaRect = RegionCaptureGeometry.localFlippedRectToGlobalCocoa(trimmed, screenFrame: screenFrame)
        }
        // The frozen crop can only seed the sequence when it covers exactly the region
        // that will be sampled; a trimmed or clamped region starts from a live frame.
        let fullyVisible = abs(cocoaRect.width - requestedRect.width) < 0.5 && abs(cocoaRect.height - requestedRect.height) < 0.5
        let initialFrame: CGImage? = fullyVisible ? viewModel.basePreviewImage() : nil
        let pixelSize = initialFrame.map { CGSize(width: $0.width, height: $0.height) }
            ?? CGSize(width: (cocoaRect.width * scale).rounded(), height: (cocoaRect.height * scale).rounded())
        let area = CaptureArea(cocoaRect: cocoaRect, displayID: displayID)
        let engine = ScrollCaptureEngine(
            area: area,
            summary: ScrollCaptureTargetSummary(title: "Area", ownerName: nil, frame: CGRectCodable(cocoaRect)),
            initialFrame: initialFrame,
            pixelSize: pixelSize,
            service: screenCaptureService,
            settings: settings
        )

        // A pending live window refresh must not swap the base image mid-session.
        refreshTask?.cancel()
        refreshTask = nil

        selectedView.enterScrollCaptureMode(localRect: localSelection)
        for window in windows {
            window.ignoresMouseEvents = true
        }
        // HUD tooltips must keep clear of the sampled region, or they end up in frames.
        OverlayTooltipPresenter.shared.exclusionRect = cocoaRect

        let hosting = NSHostingView(
            rootView: ScrollCaptureHUDView(
                engine: engine,
                layout: hudLayout,
                onDone: { [weak self] in self?.finishScrollCapture() },
                onCancel: { [weak self] in self?.cancelScrollCapture() }
            ).windowSurfacePreferences(settings)
        )
        panel.contentView = hosting
        panel.onEscape = { [weak self] in self?.cancelScrollCapture() }
        panel.setFrame(RegionCaptureGeometry.localFlippedRectToGlobalCocoa(localHUD, screenFrame: screenFrame), display: true)
        panel.orderFrontRegardless()
        panel.makeKey()

        scrollCapture = ScrollCaptureState(engine: engine, panel: panel, view: selectedView)
        engine.start()
        NSCursor.arrow.set()
        logDiagnostics(
            "scrollCapture.begin",
            [
                "area=\(Self.serialize(cocoaRect))",
                "pixels=\(Int(pixelSize.width))x\(Int(pixelSize.height))",
                "seededFromFrozenCrop=\(initialFrame != nil)",
                "hud=\(hudLayout.rawValue)",
            ]
        )
    }

    /// Stitches the frames, tears the overlay down and hands the document to the owner.
    func finishScrollCapture() {
        guard let state = scrollCapture, !state.isFinishing, state.engine.canFinish else { return }
        scrollCapture?.isFinishing = true
        OverlayTooltipPresenter.shared.hide()
        let engine = state.engine
        let finished = onScrollCaptureFinished
        scrollFinishTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let document = try await engine.finish()
                guard self.scrollCapture?.engine === engine else { return }
                self.logDiagnostics(
                    "scrollCapture.finished",
                    ["frames=\(engine.frames.count)", "image=\(document.baseImage.width)x\(document.baseImage.height)"]
                )
                self.scrollFinishTask = nil
                self.cancel()
                finished?(document)
            } catch {
                guard self.scrollCapture?.engine === engine else { return }
                self.scrollFinishTask = nil
                self.logDiagnostics("scrollCapture.error", ["error=\(error.localizedDescription)"])
                self.scrollCapture?.isFinishing = false
                engine.resumeWatching()
            }
        }
    }

    /// Leaves scroll-to-capture and returns to the editor with the original capture.
    func cancelScrollCapture() {
        guard let state = scrollCapture else { return }
        scrollFinishTask?.cancel()
        scrollFinishTask = nil
        OverlayTooltipPresenter.shared.hide()
        OverlayTooltipPresenter.shared.exclusionRect = nil
        state.engine.stop()
        state.panel.orderOut(nil)
        scrollCapture = nil
        for window in windows {
            window.ignoresMouseEvents = false
        }
        state.view.exitScrollCaptureMode()
        state.view.window?.makeKeyAndOrderFront(nil)
        logDiagnostics("scrollCapture.cancelled", ["frames=\(state.engine.frames.count)"])
    }

    /// Area and screen captures keep the entire display image, so their selection can be
    /// resized or moved afterwards. Window captures are occlusion-free window images that
    /// cannot grow beyond the window.
    private static func selectionIsAdjustable(_ selection: CaptureSelection) -> Bool {
        switch selection {
        case .area, .display:
            return true
        case .window:
            return false
        }
    }

    /// Hides overlay windows. With `rect`, only windows whose display intersects the
    /// selection are hidden; the remaining displays keep their dim.
    private func orderOverlayWindowsFront(keyWindow: NSWindow?) {
        for window in windows {
            window.orderFrontRegardless()
        }
        keyWindow?.makeKeyAndOrderFront(nil)
    }

    private func window(containing point: CGPoint) -> CaptureOverlayWindow? {
        windows.first { $0.frame.contains(point) }
    }

    private func logDiagnostics(_ event: String, _ details: [String] = []) {
        CaptureDiagnostics.log(event, enabled: settings.captureDiagnosticsEnabled, details: details)
    }

    private static func screenSummary() -> String {
        NSScreen.screens.map { screen in
            let displayID = ScreenCoordinateSpace.displayID(for: screen).map { String($0) } ?? "nil"
            return "id=\(displayID),frame=\(serialize(screen.frame)),scale=\(ScreenCoordinateSpace.backingScale(for: screen))"
        }
        .joined(separator: ";")
    }

    private static func snapshotSummary(_ snapshots: [DisplaySnapshot]) -> String {
        snapshots.map { snapshot in
            "id=\(snapshot.displayID),frame=\(serialize(snapshot.screenFrame)),scale=\(snapshot.scale),image=\(snapshot.image.width)x\(snapshot.image.height)"
        }
        .joined(separator: ";")
    }

    private static func overlayWindowSummary(_ windows: [CaptureOverlayWindow]) -> String {
        windows.map { window in
            let displayID = window.screen.flatMap(ScreenCoordinateSpace.displayID(for:)).map(String.init) ?? "nil"
            return [
                "displayID=\(displayID)",
                "frame=\(serialize(window.frame))",
                "visible=\(window.isVisible)",
                "key=\(window.isKeyWindow)",
                "activeSpace=\(window.isOnActiveSpace)",
                "level=\(window.level.rawValue)",
                "style=\(window.styleMask.rawValue)",
                "collection=\(window.collectionBehavior.rawValue)",
            ].joined(separator: ",")
        }
        .joined(separator: ";")
    }

    private static func describe(_ selection: CaptureSelection) -> String {
        switch selection {
        case let .area(area):
            return "area(displayID=\(area.displayID.map { String($0) } ?? "nil"),rect=\(serialize(area.cocoaRect)))"
        case let .display(display):
            return "display(id=\(display.displayID),frame=\(serialize(display.frame)))"
        case let .window(window):
            return "window(id=\(window.windowID),owner=\(window.ownerName ?? ""),title=\(window.title ?? ""),mode=\(window.captureMode),layer=\(window.layer.map { String($0) } ?? "nil"),frame=\(window.frame.map { serialize($0) } ?? "nil"))"
        }
    }

    static func serialize(_ point: CGPoint) -> String {
        "\(Int(point.x.rounded())),\(Int(point.y.rounded()))"
    }

    static func serialize(_ rect: CGRect) -> String {
        "\(Int(rect.origin.x.rounded())),\(Int(rect.origin.y.rounded())),\(Int(rect.size.width.rounded())),\(Int(rect.size.height.rounded()))"
    }

    private func label(for selection: CaptureSelection) -> String {
        switch selection {
        case .area:
            return "Record Area"
        case let .display(display):
            let width = Int(display.frame.width)
            let height = Int(display.frame.height)
            return "Record Screen \(width)x\(height)"
        case let .window(window):
            let title = [window.ownerName, window.title].compactMap { $0 }.joined(separator: " - ")
            return title.isEmpty ? "Record Window" : title
        }
    }

}

private extension CGRect {
    var area: CGFloat {
        guard !isNull, !isEmpty else { return 0 }
        return width * height
    }
}
