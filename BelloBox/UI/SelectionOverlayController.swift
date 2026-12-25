import AppKit
import Combine
import SwiftUI

/// Coordinates the whole selection → toolbar → popup flow: listens for
/// selections, shows the floating tool toolbar, and presents the AI or QR popup.
@MainActor
final class SelectionOverlayController: NSObject {
    let settings: AppSettings
    let accessibility = AccessibilityService()
    private let selectionRequest = SelectionRequest()
    private let client = AIClient()
    let transcription = TranscriptionWindowController()
    /// The review on screen, if any: quitting asks about a movie nobody saved.
    weak var recordingReview: RecordingReviewViewModel?
    lazy var dictation = HoldDictation(settings: settings, accessibility: accessibility)
    func updateDictationShortcut() { dictation.configure() }
    private let monitor: SelectionMonitor
    let screenCaptureService = ScreenCaptureService()
    let macOCRService = MacVisionOCRService()
    lazy var recordingCoordinator = RecordingCoordinator(settings: settings)

    private lazy var launcher: LauncherWindowController = {
        let controller = LauncherWindowController()
        controller.settings = settings
        controller.onSearchTools = { [weak self] in self?.openLauncher() }
        controller.onReopenClosed = { [weak self] in self?.reopenLastTool() }
        controller.onCommand = { [weak self] command, selection, context in
            self?.runLauncherCommand(command, selection: selection, context: context)
        }
        return controller
    }()

    private var toolbarPanel: FloatingButtonPanel?
    private var toolbarTooltipPanel: FloatingTooltipPanel?
    var popupPanel: PopupPanel?
    private var popupFullContentView: NSView?
    private weak var popupSavedFirstResponder: NSResponder?
    private var popupFullSize: CGSize = .zero
    private var popupIsMinimized = false
    var returnAfterCapture: (() -> Void)?
    private var popupReopen: (() -> (() -> Void)?)?
    private var popupCloseAction: () -> Void = {}
    private var popupCanMinimize = false
    private var popupMinimizedIcon = ""
    private var popupMinimizedTitle = ""
    private var popupMinimizedSubtitle: (() -> String?)?
    private var popupOnDismiss: (() -> Void)?
    var screenshotOverlayEditorController: ScreenshotOverlayEditorController?
    var captureOverlayController: CaptureOverlayController?
    var screenTextHUD: (panel: ScreenTextHUDPanel, model: ScreenTextHUDModel, resizing: AnyCancellable)?
    private var toolbarDismissMonitor: Any?
    var conversionProgress: RecordingConversionProgress?
    let recordingOutline = RecordingAreaOutline()

    private var pendingSelection: TextSelection?
    private var trustWatcher: Timer?
    private var lastTrusted = false
#if DEBUG
    var e2eScreenshotPulseWindow: NSWindow?
    var e2eRecordingPulseWindow: NSWindow?
    var e2eScrollDemo: (fixture: E2EScrollFixtureWindow, panel: ScrollCaptureHUDPanel, engine: ScrollCaptureEngine)?
    /// Observe accepted hotkeys without capturing displays, checking permissions,
    /// or reading another app's selection in native integration tests.
    var debugCaptureRequest: ((String) -> Void)?
#endif

    /// Set by the app to open the Settings window.
    var openSettings: () -> Void = {}
    var openHome: () -> Void = {}
    /// Set by the app: a Settings page or Home destination chosen in the palette.
    var openSettingsCategory: (SettingsCategory) -> Void = { _ in }
    var openHomeDestination: (HomeHandoff) -> Void = { _ in }
    /// Set by the app to open the persistent world clock with a selection's
    /// instant, and from the palette also the previewed reference and copilot.
    var openWorldClock: (WorldClockHandoff?) -> Void = { _ in }

    init(settings: AppSettings) {
        self.settings = settings
        self.monitor = SelectionMonitor(accessibility: accessibility)
        super.init()
        monitor.onMouseDown = { [weak self] in self?.selectionRequest.cancel() }
        monitor.onSelection = { [weak self] selection in
            self?.handleSelection(selection)
        }
        monitor.onHotkey = { [weak self] in
            self?.triggerBoardOnCurrentSelection()
        }
        monitor.onScreenshotHotkey = { [weak self] in
            self?.triggerScreenshotShortcut()
        }
        monitor.onScreenTextHotkey = { [weak self] in
            self?.triggerScreenText()
        }
        monitor.onRecordingHotkey = { [weak self] in
            self?.triggerRecording()
        }
        monitor.onAppShortcut = { [weak self] app in
            guard let self, !self.isCaptureSurfaceActive,
                  self.settings.activeShortcutRecorderID == nil,
                  self.settings.appShortcuts.contains(app) else { return }
            self.selectionRequest.cancel()
            self.hideToolbar(animated: false)
            self.launcher.close()
            app.open()
        }
        monitor.onUnavailableApps = { [weak settings] ids in
            if settings?.unavailableAppShortcuts != ids { settings?.unavailableAppShortcuts = ids }
        }
        screenCaptureService.beforeCapture = { [weak self] in
            self?.selectionRequest.cancel()
            self?.hideToolbar(animated: false)
            self?.launcher.close()
            // Skip the utility-window fade: a panel still fading out would be frozen
            // into the display snapshot taken a few milliseconds later.
            self?.popupPanel?.animationBehavior = .none
            if let panel = self?.popupPanel { WindowDialogPresenter.cancelDialogs(for: panel) }
            self?.popupPanel?.orderOut(nil)
            self?.screenshotOverlayEditorController?.close()
        }
        screenCaptureService.afterCapture = { [weak self] in
            self?.popupPanel?.orderFrontRegardless()
            self?.popupPanel?.animationBehavior = .utilityWindow
        }
        recordingCoordinator.onStateChange = { [weak self] state in
            self?.handleRecordingState(state)
        }
    }

    func start() {
        lastTrusted = AccessibilityService.isTrusted
        applyMonitorSettings()
        monitor.start()
        _ = launcher.appCatalog.refreshIfNeeded()
        dictation.allowed = { [weak self] in
            guard let self else { return false }
            return !self.isCaptureSurfaceActive && !self.transcription.canStop && !self.launcher.isVisible
        }
        updateDictationShortcut()
        // Keyboard monitoring only takes effect once the process is trusted, so
        // re-establish the monitors when Accessibility is granted while running.
        if !lastTrusted { startTrustWatcher() }
#if DEBUG
        runE2EHooksIfNeeded()
#endif
    }

    /// Tears down and re-installs the event monitors. Needed after Accessibility
    /// is granted so the global keyboard monitor actually receives events.
    func restartMonitors() {
        monitor.stop()
        updateDictationShortcut()
        applyMonitorSettings()
        monitor.start()
    }

    func setFloatingButtonEnabled(_ enabled: Bool) {
        monitor.selectionMonitoringEnabled = enabled
        if !enabled { hideToolbar() }
    }

    func setGlobalHotkeyEnabled(_ enabled: Bool) {
        monitor.hotkeyEnabled = enabled
    }

    func setGlobalHotkey(_ hotkey: GlobalHotkey) {
        monitor.hotkey = hotkey
    }

    func setScreenshotHotkeyEnabled(_ enabled: Bool) {
        monitor.screenshotHotkeyEnabled = enabled
    }

    func setScreenshotHotkey(_ hotkey: GlobalHotkey) {
        monitor.screenshotHotkey = hotkey
    }

    func setScreenTextHotkeyEnabled(_ enabled: Bool) {
        monitor.screenTextHotkeyEnabled = enabled
    }

    func setScreenTextHotkey(_ hotkey: GlobalHotkey) {
        monitor.screenTextHotkey = hotkey
    }

    func setRecordingHotkeyEnabled(_ enabled: Bool) {
        monitor.recordingHotkeyEnabled = enabled
    }

    func setRecordingHotkey(_ hotkey: GlobalHotkey) {
        monitor.recordingHotkey = hotkey
    }

    func setAppShortcuts(_ apps: [AppShortcut]) {
        monitor.appShortcuts = apps
    }

    func setShortcutRecordingActive(_ active: Bool) {
        monitor.hotkeysSuspended = active
        if active { dictation.reset() }
    }

    var canStopTranscription: Bool { transcription.canStop || dictation.busy }
    func stopTranscription() {
        if dictation.busy { dictation.reset() } else { transcription.stop() }
    }

    var isRecording: Bool { recordingCoordinator.isRecording }

    private func applyMonitorSettings() {
        monitor.selectionMonitoringEnabled = settings.floatingButtonEnabled
        monitor.hotkeyEnabled = settings.globalHotkeyEnabled
        monitor.hotkey = settings.globalHotkey
        monitor.screenshotHotkeyEnabled = settings.screenshotHotkeyEnabled
        monitor.screenshotHotkey = settings.screenshotHotkey
        monitor.screenTextHotkeyEnabled = settings.screenTextHotkeyEnabled
        monitor.screenTextHotkey = settings.screenTextHotkey
        monitor.recordingHotkeyEnabled = settings.recordingHotkeyEnabled
        monitor.recordingHotkey = settings.recordingHotkey
        monitor.appShortcuts = settings.appShortcuts
        monitor.hotkeysSuspended = settings.activeShortcutRecorderID != nil
    }

    private func startTrustWatcher() {
        trustWatcher?.invalidate()
        trustWatcher = Timer.scheduledTimer(
            timeInterval: 2,
            target: self,
            selector: #selector(checkTrust),
            userInfo: nil,
            repeats: true
        )
    }

    @objc private func checkTrust() {
        guard !lastTrusted else { return }
        if AccessibilityService.isTrusted {
            lastTrusted = true
            restartMonitors()
            trustWatcher?.invalidate()
            trustWatcher = nil
        }
    }

    // MARK: - Selection handling

    private func handleSelection(_ selection: TextSelection) {
        guard !selectionRequest.isPending else { return }
        guard settings.floatingButtonEnabled else { return }
        guard popupPanel == nil, !launcher.isVisible else { return } // do not interrupt an open tool
        guard !isCaptureSurfaceActive else { return }
        pendingSelection = selection
        showToolbar(for: selection)
    }

    /// Reads the current selection (AX first, synthesized copy as a fallback).
    private func currentSelection(allowCopyFallback: Bool = true) -> TextSelection? {
#if DEBUG
        if let injected = e2eInjectedSelection() { return injected }
#endif
        if let selection = accessibility.readSelection() { return selection }
        if allowCopyFallback, let copied = accessibility.copySelectionViaPasteboard() {
            let front = NSWorkspace.shared.frontmostApplication
            return TextSelection(
                text: copied,
                anchorRect: nil,
                appName: front?.localizedName,
                bundleID: front?.bundleIdentifier,
                pid: front?.processIdentifier
            )
        }
        return nil
    }

#if DEBUG
    private func e2eInjectedSelection() -> TextSelection? {
        guard
            let text = ProcessInfo.processInfo.environment["BELLOBOX_E2E_SELECTION_TEXT"],
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }

        return TextSelection(
            text: text,
            anchorRect: nil,
            appName: "E2E",
            bundleID: nil,
            pid: nil
        )
    }
#endif

    private func nonEmpty(_ selection: TextSelection?) -> TextSelection? {
        guard let selection, selection.text.unicodeScalars.contains(where: { !CharacterSet.whitespacesAndNewlines.contains($0) }) else { return nil }
        return selection
    }

    /// Used by the hotkey / menu: read the selection now and open the AI popup.
    func triggerOnCurrentSelection() {
        guard !isCaptureSurfaceActive else { NSSound.beep(); return }
        guard let selection = nonEmpty(currentSelection()) else { NSSound.beep(); return }
        rememberToolbarChoice(.ai, selection: selection)
        hideToolbar()
        showAIPopup(for: selection)
    }

    /// The global shortcut opens a searchable launcher even when no text is selected.
    func triggerBoardOnCurrentSelection() {
#if DEBUG
        if writeE2EHotkeyMarkerIfNeeded(kind: "board") { return }
#endif
        guard !isCaptureSurfaceActive else { NSSound.beep(); return }
        if launcher.isVisible { launcher.close(); return }
        if selectionRequest.isPending { selectionRequest.cancel(); return }
#if DEBUG
        if let injected = e2eInjectedSelection() { openLauncher(selection: injected); return }
#endif
        guard let source = accessibility.selectionSource() else { openLauncher(); return }
        selectionRequest.start(read: { [weak self] in self?.accessibility.readSelection(from: source) },
            isCurrent: { [weak self] in self?.accessibility.isCurrent(source) == true },
            completion: { [weak self] selection in
                guard let self, !self.isCaptureSurfaceActive else { return }
                self.openLauncher(selection: selection)
            })
    }

    func openLauncher(selection: TextSelection? = nil, command: LauncherCommand? = nil, focus: LauncherCommand? = nil) {
        selectionRequest.cancel()
        guard !isCaptureSurfaceActive else { NSSound.beep(); return }
        hideToolbar(animated: false)
        hidePopup()
        launcher.show(selection: selection ?? TextSelection(text: "", anchorRect: nil, appName: nil, bundleID: nil, pid: nil),
                      initialCommand: command, focus: focus)
    }

    /// Runs a palette command with what its preview was showing: the QR text,
    /// a Text Tools category, an explicit AI instruction, a capture mode,
    /// recording or GIF options, or a Settings/Home page.
    private func runLauncherCommand(_ command: LauncherCommand, selection: TextSelection, context: LauncherCommandContext = LauncherCommandContext()) {
        switch command {
        case .transcribe:
            transcription.show(settings: settings, replay: context.captionReplay,
                               onSettings: { [weak self] in self?.openSettingsCategory(.ai) })
        case .ai: showAIPopup(for: selection, handoff: context.ai)
        case .qr: showQRPopup(for: selection)
        case .textTools: showTextToolsPopup(for: selection, handoff: context.textTools)
        case .screenshot, .scrollCapture:
            switch context.capture?.mode {
            case .area?: beginAreaCapture(anchorRect: nil)
            case .window?: beginWindowCapture(anchorRect: nil)
            case .screen?: beginScreenCapture(anchorRect: nil)
            case .scrolling?: beginScrollingAreaCapture(anchorRect: nil)
            case nil: command == .scrollCapture ? triggerScrollingScreenshotCapture() : triggerScreenshotCapture()
            }
        case .screenText: triggerScreenText(snapshotDelay: 0.2)
        case .recording: triggerRecording(options: context.recording)
        case .videoToGIF: openVideoToGIF(options: context.videoToGIF?.options, chooseFile: context.videoToGIF?.chooseFile ?? false)
        // Open with what the palette was previewing (instant, reference, and
        // copilot conversation), which may differ from the selected text.
        case .worldClock:
            openWorldClock(context.worldClock ?? TimestampSummary.make(from: selection.text).map { WorldClockHandoff(instant: $0.date) })
        case .settings:
            if let category = context.settings { openSettingsCategory(category) } else { openSettings() }
        case .home:
            if let destination = context.home { openHomeDestination(destination) } else { openHome() }
        default: break
        }
    }

    /// Open editable tools from the home window without reading another app.
    func openBlankQR() {
        guard !isCaptureSurfaceActive else { return }
        hideToolbar()
        showQRPopup(for: TextSelection(text: "", anchorRect: nil, appName: nil, bundleID: nil, pid: nil))
    }

    func openBlankTextTools() {
        guard !isCaptureSurfaceActive else { return }
        hideToolbar()
        showTextToolsPopup(for: TextSelection(text: "", anchorRect: nil, appName: nil, bundleID: nil, pid: nil))
    }

    /// Used by the menu: read the selection now and open the QR popup.
    func triggerQROnCurrentSelection() {
        guard !isCaptureSurfaceActive else { NSSound.beep(); return }
        guard let selection = nonEmpty(currentSelection()) else { NSSound.beep(); return }
        hideToolbar()
        showQRPopup(for: selection)
    }

    /// Used by the menu: read the selection now and open the text-tools popup.
    func triggerTextToolsOnCurrentSelection() {
        guard !isCaptureSurfaceActive else { NSSound.beep(); return }
        guard let selection = nonEmpty(currentSelection()) else { NSSound.beep(); return }
        hideToolbar()
        showTextToolsPopup(for: selection)
    }

    var isCaptureSurfaceActive: Bool {
        captureOverlayController != nil
            || screenshotOverlayEditorController != nil
    }

    // MARK: - Floating toolbar

    private func showToolbar(for selection: TextSelection, timestampSummary: TimestampSummary? = nil) {
        hideToolbar()

        let view = FloatingToolbarView(
            onAI: { [weak self] in self?.activateAI() },
            onScreenshot: { [weak self] in self?.activateScreenshot() },
            onRecord: { [weak self] in self?.activateRecording() },
            onQR: { [weak self] in self?.activateQR() },
            onTools: { [weak self] in self?.activateTools() },
            onAllTools: { [weak self] in self?.openLauncher(selection: self?.pendingSelection) },
            onOpenWorldClock: { [weak self] date in self?.activateWorldClock(at: date) },
            onHoverHelp: { [weak self] text in self?.updateToolbarTooltip(text) },
            timestampSummary: timestampSummary
        )
        let hosting = NSHostingView(rootView: view.windowSurfacePreferences(settings))
        var size = hosting.fittingSize
        if size.width < 1 || size.height < 1 {
            size = timestampSummary == nil
                ? FloatingToolbarView.preferredSize
                : FloatingToolbarView.timestampPreferredSize
        }

        let origin = ScreenPlacement.buttonOrigin(
            anchorRect: selection.anchorRect,
            mouse: NSEvent.mouseLocation,
            size: size
        )
        let panel = FloatingButtonPanel(contentRect: CGRect(origin: origin, size: size))
        panel.contentView = hosting
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
        toolbarPanel = panel
#if DEBUG
        writeE2EToolbarMarker(selection: selection, timestampSummary: timestampSummary)
#endif

        installToolbarDismissMonitor()
    }

#if DEBUG
    private func writeE2EToolbarMarker(selection: TextSelection, timestampSummary: TimestampSummary?) {
        guard
            let path = ProcessInfo.processInfo.environment["BELLOBOX_E2E_TOOLBAR_MARKER"],
            !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }

        let url = URL(fileURLWithPath: path)
        var payload = [
            "shownAt=\(Date().timeIntervalSince1970)",
            "appName=\(selection.appName ?? "")",
            "text=\(selection.text)",
            "timestampDetected=\(timestampSummary != nil)",
        ]
        if let timestampSummary {
            payload.append("timestamp.relative=\(timestampSummary.relativeTime)")
            payload.append("timestamp.local=\(timestampSummary.localDateTime)")
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? payload.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
#endif

    private func activateAI() {
        guard let selection = pendingSelection else { return }
        rememberToolbarChoice(.ai, selection: selection)
        hideToolbar()
        showAIPopup(for: selection)
    }

    private func activateScreenshot() {
        guard WindowDialogPresenter.canStartCapture() else { return }
        if let selection = pendingSelection { rememberToolbarChoice(.screenshot, selection: selection) }
        let anchor = pendingSelection?.anchorRect
        hideToolbar(animated: false)
        beginUnifiedScreenshotCapture(anchorRect: anchor)
    }

    private func activateRecording() {
        guard WindowDialogPresenter.canStartCapture() else { return }
        if let selection = pendingSelection { rememberToolbarChoice(.recording, selection: selection) }
        let anchor = pendingSelection?.anchorRect
        hideToolbar(animated: false)
        beginUnifiedRecordingCapture(anchorRect: anchor)
    }

    private func activateQR() {
        guard let selection = pendingSelection else { return }
        rememberToolbarChoice(.qr, selection: selection)
        hideToolbar()
        showQRPopup(for: selection)
    }

    private func activateTools() {
        guard let selection = pendingSelection else { return }
        rememberToolbarChoice(.textTools, selection: selection)
        hideToolbar()
        showTextToolsPopup(for: selection)
    }

    private func activateWorldClock(at date: Date) {
        if let selection = pendingSelection { rememberToolbarChoice(.worldClock, selection: selection) }
        hideToolbar()
        openWorldClock(WorldClockHandoff(instant: date))
    }

    private func rememberToolbarChoice(_ command: LauncherCommand, selection: TextSelection) {
        LauncherUsageStore().record(command, kind: LauncherSelectionContext(text: selection.text).contentKind)
    }

    private func updateToolbarTooltip(_ text: String?) {
        guard let text, !text.isEmpty, let toolbarPanel else {
            toolbarTooltipPanel?.orderOut(nil)
            return
        }

        let tooltip = toolbarTooltipPanel ?? FloatingTooltipPanel()
        toolbarTooltipPanel = tooltip
        tooltip.update(text: text)

        let mouse = NSEvent.mouseLocation
        let screen = ScreenPlacement.screen(containing: mouse)
        let size = tooltip.frame.size
        var origin = CGPoint(
            x: mouse.x - size.width / 2,
            y: toolbarPanel.frame.maxY + 7
        )
        if origin.y + size.height > screen.visibleFrame.maxY - 6 {
            origin.y = toolbarPanel.frame.minY - size.height - 7
        }
        origin = ScreenPlacement.clamp(origin: origin, size: size, into: screen)
        tooltip.setFrameOrigin(origin)
        tooltip.orderFrontRegardless()
    }

    /// `animated: false` drops the utility-window fade so a capture that starts right
    /// after this call never freezes a half-transparent toolbar ghost into the snapshot.
    var hasPanelsInTheWay: Bool {
        popupPanel?.isVisible == true || toolbarPanel?.isVisible == true || toolbarTooltipPanel?.isVisible == true
            || screenTextHUD?.panel.isVisible == true || launcher.isVisible
    }

    func hideToolbar(animated: Bool = true) {
        if let monitor = toolbarDismissMonitor {
            NSEvent.removeMonitor(monitor)
            toolbarDismissMonitor = nil
        }
        if !animated {
            toolbarTooltipPanel?.animationBehavior = .none
            toolbarPanel?.animationBehavior = .none
        }
        toolbarTooltipPanel?.orderOut(nil)
        toolbarPanel?.orderOut(nil)
        toolbarPanel = nil
        if !animated {
            // The tooltip panel is reused; give it its fade back for normal dismissals.
            toolbarTooltipPanel?.animationBehavior = .utilityWindow
        }
    }

    private func installToolbarDismissMonitor() {
        toolbarDismissMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.hideToolbar()
        }
    }

    // MARK: - Popups

    /// `handoff` is an instruction the user explicitly chose in the palette;
    /// it starts once the popup is on screen.
    func showAIPopup(for selection: TextSelection, handoff: AIHandoff? = nil) {
        let viewModel = ActionPopupViewModel(
            selection: selection,
            settings: settings,
            client: client,
            accessibility: accessibility
        )
        showAIPopup(viewModel, size: handoff?.run == true ? ActionPopupView.preferredSize : nil)
        if let handoff { viewModel.apply(handoff) }
    }

    func showAIPopup(_ viewModel: ActionPopupViewModel, size: CGSize? = nil) {
        let selection = viewModel.selection
        viewModel.onClose = { [weak self] in self?.hidePopup() }
        viewModel.onOpenSettings = { [weak self] in
            // Out of the way, but the question is still there to retry.
            self?.minimizePopup()
            self?.openSettingsCategory(.ai)
        }
        let idle = ActionPopupView.idleSize(text: selection.text, actionCount: viewModel.quickActions.count, isConfigured: viewModel.isConfigured)
        let view = ActionPopupView(
            viewModel: viewModel,
            settings: settings,
            onMinimize: { [weak self] in self?.minimizePopup() },
            onFirstRun: { [weak self] in
                // An animated resize runs its own event loop; let SwiftUI finish first.
                DispatchQueue.main.async { self?.growPopup(to: ActionPopupView.preferredSize) }
            },
            onPromptGrowth: { [weak self] extra in self?.growPopup(to: CGSize(width: idle.width, height: idle.height + extra)) }
        )
        present(
            view,
            size: size ?? idle,
            minimumSize: CGSize(width: 480, height: min(360, idle.height)),
            anchorRect: selection.anchorRect,
            centered: true,
            minimizedIcon: "wand.and.stars",
            minimizedTitle: "Ask AI",
            onDismiss: { viewModel.cancel() },
            minimizedSubtitle: { viewModel.providerSummary },
            minimizable: true,
            onEscape: { viewModel.handleEscape() },
            reopen: { [weak self] in
                viewModel.hasWork ? { self?.showAIPopup(viewModel, size: viewModel.didRun ? ActionPopupView.preferredSize : nil) } : nil
            }
        )
    }

    func showQRPopup(for selection: TextSelection) {
        showQRPopup(QRCodePopupViewModel(text: selection.text), for: selection)
    }

    func showQRPopup(_ viewModel: QRCodePopupViewModel, for selection: TextSelection) {
        viewModel.onClose = { [weak self] in self?.hidePopup() }
        let view = QRCodePopupView(
            viewModel: viewModel,
            onMinimize: { [weak self] in self?.minimizePopup() }
        )
        present(
            view,
            size: QRCodePopupView.preferredSize,
            minimumSize: CGSize(width: 480, height: 500),
            anchorRect: selection.anchorRect,
            minimizedIcon: "qrcode",
            minimizedTitle: "QR Code",
            minimizable: true,
            reopen: { [weak self] in
                viewModel.isEmpty || viewModel.text == selection.text ? nil : { self?.showQRPopup(viewModel, for: selection) }
            }
        )
    }

    func showTextToolsPopup(for selection: TextSelection, handoff: TextToolsHandoff? = nil) {
        let viewModel = TextToolsPopupViewModel(selection: selection, settings: settings, accessibility: accessibility)
        if let handoff { viewModel.apply(handoff) }
        showTextToolsPopup(viewModel, for: selection)
    }

    func showTextToolsPopup(_ viewModel: TextToolsPopupViewModel, for selection: TextSelection) {
        viewModel.onClose = { [weak self] in self?.hidePopup() }
        let view = TextToolsPopupView(
            viewModel: viewModel,
            onMinimize: { [weak self] in self?.minimizePopup() }
        )
        present(
            view,
            size: TextToolsPopupView.preferredSize,
            minimumSize: CGSize(width: 720, height: 520),
            anchorRect: selection.anchorRect,
            minimizedIcon: "wrench.and.screwdriver",
            minimizedTitle: "Text Tools",
            minimizable: true,
            reopen: { [weak self] in
                viewModel.input.isEmpty || !viewModel.canResetInput ? nil : { self?.showTextToolsPopup(viewModel, for: selection) }
            }
        )
    }

    // MARK: - Video to GIF

    /// The standalone converter. The movie comes only from the file chooser (or a
    /// review fixture); nothing is executed or uploaded. `options` are the
    /// palette preview's draft; `chooseFile` opens the chooser at once.
    func openVideoToGIF(preloading url: URL? = nil, options: GIFExportOptions? = nil, chooseFile: Bool = false, keepsClip: Bool = false) {
        guard !isCaptureSurfaceActive else { NSSound.beep(); return }
        hideToolbar()
        let viewModel = VideoToGIFViewModel(options: options ?? settings.gifExportOptions)
        viewModel.onClose = { [weak self] in self?.hidePopup() }
        if let url { viewModel.load(url, clip: keepsClip ? options : nil) }
        let view = VideoToGIFView(viewModel: viewModel, onMinimize: { [weak self] in self?.minimizePopup() })
        present(
            view,
            size: VideoToGIFView.preferredSize,
            anchorRect: nil,
            minimizedIcon: "film.stack",
            minimizedTitle: "Video to GIF",
            onDismiss: { viewModel.close() },
            minimizable: true,
            onSpace: { viewModel.player?.togglePlayback() },
            reopen: { [weak self] in
                // Only a movie still waiting to be converted is work to come back to.
                guard let source = viewModel.sourceURL, viewModel.result == nil else { return nil }
                let options = viewModel.options
                return { self?.openVideoToGIF(preloading: source, options: options, keepsClip: true) }
            }
        )
        if chooseFile, url == nil {
            // The chooser runs modally; let the popup finish presenting first.
            DispatchQueue.main.async { [weak self, weak viewModel] in
                guard let self, let viewModel, self.popupPanel != nil else { return }
                viewModel.chooseVideo()
            }
        }
    }

    /// Brings back the last tool that was closed with something in it.
    func reopenLastTool() {
        guard !isCaptureSurfaceActive, ClosedTools.shared.latest != nil else { NSSound.beep(); return }
        launcher.close()
        hideToolbar()
        ClosedTools.shared.reopenLatest()
    }

    func present<V: View>(
        _ view: V,
        size: CGSize,
        minimumSize: CGSize? = nil,
        anchorRect: CGRect?,
        centered: Bool = false,
        minimizedIcon: String,
        minimizedTitle: String,
        onDismiss: (() -> Void)? = nil,
        runExistingDismissAction: Bool = true,
        minimizedSubtitle: @escaping () -> String? = { nil },
        minimizable: Bool = false,
        onClose: (() -> Void)? = nil,
        onEscape: (() -> Void)? = nil,
        onSpace: (() -> Void)? = nil,
        onCopy: (() -> Void)? = nil,
        onEditKey: ((NSEvent) -> Bool)? = nil,
        reopen: @escaping () -> (() -> Void)? = { nil }
    ) {
        hidePopup(runDismissAction: runExistingDismissAction)
        let mouse = NSEvent.mouseLocation
        let reference = anchorRect.map { CGPoint(x: $0.midX, y: $0.midY) } ?? mouse
        let visible = ScreenPlacement.screen(containing: reference).visibleFrame
        var frame = centered
            ? ScreenPlacement.centeredFrame(size: size, visibleFrame: visible)
            : ScreenPlacement.popupFrame(size: size, anchorRect: anchorRect, visibleFrame: visible)
#if DEBUG
        if let raw = ProcessInfo.processInfo.environment["BELLOBOX_E2E_POPUP_VIEWPORT"] {
            let dimensions = raw.split(separator: ",").compactMap { Double($0) }
            if dimensions.count == 2, dimensions.allSatisfy({ $0.isFinite && $0 >= 240 }) {
                frame = ScreenPlacement.centeredFrame(size: CGSize(width: dimensions[0], height: dimensions[1]), visibleFrame: visible)
            }
        }
#endif
        let panel = PopupPanel(contentRect: frame)
        panel.title = minimizedTitle
        let hosting = NSHostingView(rootView: ToolViewport(minimumSize: minimumSize ?? size) { view }.popupCard().windowSurfacePreferences(settings))
        panel.contentView = hosting
        panel.setFrame(frame, display: false)
        panel.makeKeyAndOrderFront(nil)
        panel.onClose = { [weak self] in self?.popupCloseAction() }
        panel.onToggleMinimized = { [weak self] in self?.togglePopupMinimized() }
        panel.onEscape = { [weak self] in if let onEscape { onEscape() } else { self?.popupCloseAction() } }
        panel.onSpace = onSpace
        panel.onCopy = onCopy
        panel.onEditKey = onEditKey
        popupPanel = panel
        popupReopen = reopen
        popupCanMinimize = minimizable
        popupCloseAction = onClose ?? { [weak self] in self?.hidePopup() }
        popupFullContentView = hosting
        popupFullSize = frame.size
        popupIsMinimized = false
        popupMinimizedIcon = minimizedIcon
        popupMinimizedTitle = minimizedTitle
        popupMinimizedSubtitle = minimizedSubtitle
        popupOnDismiss = onDismiss
        // Note: the popup intentionally does NOT dismiss on an outside click, so
        // it stays put while you work (copy/paste, switch apps). Close it with
        // the × button or Esc.
    }

    /// Resizes the presented popup in place, keeping its top-left corner on screen.
    func resizePopup(to requestedSize: CGSize) {
        guard let panel = popupPanel, !popupIsMinimized else { return }
        let old = panel.frame
        let size = ScreenPlacement.fittedSize(requestedSize, visibleFrame: ScreenPlacement.screen(containing: CGPoint(x: old.midX, y: old.midY)).visibleFrame)
        guard panel.frame.size != size else { return }
        let origin = ScreenPlacement.clamp(
            origin: CGPoint(x: old.minX, y: old.maxY - size.height),
            size: size,
            into: ScreenPlacement.screen(containing: CGPoint(x: old.midX, y: old.midY))
        )
        panel.setFrame(NSRect(origin: origin, size: size), display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        popupFullSize = size
    }

    /// Makes room without shrinking a popup that is already larger.
    private func growPopup(to size: CGSize) {
        guard let current = popupPanel?.frame.size else { return }
        resizePopup(to: CGSize(width: max(current.width, size.width), height: max(current.height, size.height)))
    }

    private func togglePopupMinimized() {
        if popupIsMinimized { restorePopup() } else if popupCanMinimize { minimizePopup() } else { NSSound.beep() }
    }

    func minimizePopup() {
        guard let panel = popupPanel, !popupIsMinimized else { return }
        OverlayTooltipPresenter.shared.hide()
        popupFullContentView = panel.contentView
        popupSavedFirstResponder = panel.firstResponder
        popupIsMinimized = true

        let size = minimizedPopupSize()
        let oldFrame = panel.frame
        let origin = ScreenPlacement.clamp(
            origin: CGPoint(x: oldFrame.minX, y: oldFrame.maxY - size.height),
            size: size,
            into: ScreenPlacement.screen(containing: CGPoint(x: oldFrame.midX, y: oldFrame.midY))
        )

        let bar = MinimizedPopupBar(
            icon: popupMinimizedIcon,
            title: popupMinimizedTitle,
            subtitle: popupMinimizedSubtitle?(),
            onRestore: { [weak self] in self?.restorePopup() },
            onClose: { [weak self] in self?.popupCloseAction() }
        )
        panel.contentView = NSHostingView(rootView: bar.frame(width: size.width, height: size.height).windowSurfacePreferences(settings))
        panel.setFrame(NSRect(origin: origin, size: size), display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        panel.orderFrontRegardless()
    }

    func restorePopup() {
        guard let panel = popupPanel, popupIsMinimized, let contentView = popupFullContentView else { return }
        let oldFrame = panel.frame
        let size = ScreenPlacement.fittedSize(popupFullSize, visibleFrame: ScreenPlacement.screen(containing: CGPoint(x: oldFrame.midX, y: oldFrame.midY)).visibleFrame)
        let origin = ScreenPlacement.clamp(
            origin: CGPoint(x: oldFrame.minX, y: oldFrame.maxY - size.height),
            size: size,
            into: ScreenPlacement.screen(containing: CGPoint(x: oldFrame.midX, y: oldFrame.midY))
        )

        panel.setFrame(NSRect(origin: origin, size: size), display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        panel.contentView = contentView
        // A movie player's constraints were settled at the minimized size, and putting
        // it back shrinks the window to that again.
        if panel.frame.size != size { panel.setFrame(NSRect(origin: origin, size: size), display: true) }
        panel.makeKeyAndOrderFront(nil)
        if let responder = popupSavedFirstResponder { panel.makeFirstResponder(responder) }
        popupSavedFirstResponder = nil
        popupIsMinimized = false
    }

    private func minimizedPopupSize() -> CGSize {
        let width = min(max(popupFullSize.width * 0.52, 340), 430)
        return CGSize(width: width, height: 66)
    }

    func hidePopup(runDismissAction: Bool = true, animated: Bool = true) {
        if let reopen = popupReopen?() {
            let isScreenshot = popupMinimizedTitle == "Screenshot"
            ClosedTools.shared.add(popupMinimizedTitle, replacesSame: isScreenshot, keepFor: isScreenshot ? ClosedTools.screenshotLifetime : nil, reopen: reopen)
        }
        popupReopen = nil
        popupCloseAction = {}
        popupCanMinimize = false
        let onDismiss = runDismissAction ? popupOnDismiss : nil
        popupOnDismiss = nil
        OverlayTooltipPresenter.shared.hide()
        if !animated {
            // Vanish immediately so a capture started right after cannot see the fade.
            popupPanel?.animationBehavior = .none
        }
        if let popupPanel {
            WindowDialogPresenter.cancelDialogs(for: popupPanel)
            popupPanel.orderOut(nil)
        }
        popupPanel = nil
        conversionProgress = nil
        hideScreenshotOverlayEditor()
        popupFullContentView = nil
        popupSavedFirstResponder = nil
        popupFullSize = .zero
        popupIsMinimized = false
        popupMinimizedIcon = ""
        popupMinimizedTitle = ""
        popupMinimizedSubtitle = nil
        pendingSelection = nil
        onDismiss?()
    }
}
