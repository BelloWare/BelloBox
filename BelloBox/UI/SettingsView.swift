import AppKit
import SwiftUI

/// The Settings window: configure the AI provider, prompt, appearance, behavior,
/// capture tools, and permissions.
struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    /// Pages requested from outside (the palette's Settings preview).
    @ObservedObject var navigation: WindowNavigation<SettingsCategory>

    init(settings: AppSettings, navigation: WindowNavigation<SettingsCategory> = WindowNavigation()) {
        self.settings = settings
        self.navigation = navigation
        _selectedCategory = State(initialValue: navigation.requested ?? .general)
    }

    @State private var selectedCategory: SettingsCategory = .general
    @Environment(\.undoManager) private var undoManager
    @State private var accessibilityTrusted = AccessibilityService.isTrusted
    @State private var screenRecordingTrusted = ScreenCapturePermission.isTrusted
    @State private var microphonePermission = MicrophonePermission.status()
    @State private var inputMonitoringPermission = InputMonitoringPermission.status()
    @State private var diagnosticsExportMessage: String?
    @State private var dialogHost = DialogWindowReference()
    @State private var learnedOrderReset = false
    private let permissionTimer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            if selectedCategory == .appShortcuts {
                // Keep filtering and keyboard guidance visible while the table scrolls.
                pageContent
            } else {
                ScrollView { pageContent.clearScrollerTrack() }.id(selectedCategory)
            }
        }
        .frame(minWidth: 900, minHeight: 680)
        .settingsRows().textFieldStyle(ToolTextFieldStyle())
        .workspaceBackground().buttonStyle(SecondaryButtonStyle()).tint(BoxTheme.accent).accentColor(BoxTheme.accentFill)
        .windowSurfacePreferences(settings)
        .background(DialogWindowReader { dialogHost.window = $0 })
        .onReceive(navigation.$requested) { requested in
            if let requested { selectedCategory = requested }
        }
        .onReceive(permissionTimer) { _ in
            accessibilityTrusted = AccessibilityService.isTrusted
            screenRecordingTrusted = ScreenCapturePermission.isTrusted
            microphonePermission = MicrophonePermission.status()
            inputMonitoringPermission = InputMonitoringPermission.status()
        }
    }

    private var pageContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            selectedContent
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                AppBrandIcon(size: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Bello Box").font(.system(size: 15, weight: .semibold))
                    Text("Settings").font(.caption).foregroundStyle(BoxTheme.secondaryText)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 22)

            ForEach(Array(SettingsCategory.allCases.enumerated()), id: \.element) { index, category in
                sidebarButton(category)
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                    .help("\(category.explanation) (⌘\(index + 1))")
            }

            Spacer()
        }
        .frame(width: BoxTheme.sidebarWidth)
        .background(ChromeSurface())
    }

    private func sidebarButton(_ category: SettingsCategory) -> some View {
        Button { selectedCategory = category } label: {
            HStack(spacing: 11) {
                Image(systemName: category.symbol).font(.system(size: 13)).frame(width: 20)
                Text(category.title).font(.system(size: 13, weight: selectedCategory == category ? .semibold : .medium))
                Spacer()
            }
        }.buttonStyle(SidebarItemStyle(selected: selectedCategory == category))
            .accessibilityValue(selectedCategory == category ? "Selected" : "Not selected")
            .padding(.horizontal, 10)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(selectedCategory.title)
                .font(.system(size: 28, weight: .semibold)).tracking(-0.6)
            Text(selectedCategory.explanation).font(.system(size: 12))
                .foregroundStyle(BoxTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var selectedContent: some View {
        switch selectedCategory {
        case .general:
            generalPage
        case .appShortcuts:
            AppShortcutsView(settings: settings, host: dialogHost)
        case .ai:
            aiPage
        case .capture:
            capturePage
        case .recording:
            recordingPage
        case .ocr:
            ocrPage
        case .permissions:
            permissionsPage
        case .prompt:
            promptPage
        }
    }

    private var generalPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsSection("Startup", subtitle: "Choose whether Bello Box is ready as soon as you sign in.", systemImage: "power") {
                Toggle("Open Bello Box when I start my Mac", isOn: $settings.launchAtLoginEnabled)
            }

            settingsSection("Selection & Shortcuts", subtitle: "Control how the small selection toolbar appears.", systemImage: "cursorarrow.rays") {
                Toggle("Show the toolbar when I select text", isOn: $settings.floatingButtonEnabled)
                Toggle("Open the palette from any app", isOn: $settings.globalHotkeyEnabled)
                LabeledContent("Shortcut") {
                    HotkeyRecorderView(settings: settings)
                        .disabled(!settings.globalHotkeyEnabled)
                }
                hotkeyConflictWarnings()
                helpText("The toolbar appears after you select text with the mouse. The palette searches apps and tools, and suggests tools that fit your selection.")
            }

            settingsSection("Live Transcribe", subtitle: "Uses the OpenAI gateway configured under AI Provider.", systemImage: "waveform") {
                DictationPreferences(settings: settings, trusted: accessibilityTrusted)
                Button("Test or change models") { selectedCategory = .ai }.buttonStyle(ToolLinkButtonStyle())
            }

            settingsSection("Appearance", subtitle: "Match the system or keep Bello Box fixed in one theme.", systemImage: "circle.lefthalf.filled") {
                HStack(spacing: 10) {
                    ForEach(AppearancePreference.allCases) { preference in
                        AppearanceChoice(preference: preference, isSelected: settings.appearance == preference) {
                            settings.appearance = preference
                        }
                    }
                }
                WindowSurfaceChoices(selection: $settings.windowSurfaceStyle)
                    .padding(.top, 6)
                helpText("Theme and background changes apply immediately to every open window.")
            }

            settingsSection("Tool Suggestions", subtitle: "Your frequent choices rise to the top for similar text.", systemImage: "sparkles") {
                helpText("Bello Box learns from the tools you open for JSON, dates, links, and other text. Only tool choices, text categories, and usage times are stored on this Mac.")
                HStack {
                    Button("Reset learned tool order") {
                        settings.resetLearnedToolOrder()
                        learnedOrderReset = true
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    if learnedOrderReset { Text("Reset. Applies next time you open the palette.").font(.caption).foregroundStyle(BoxTheme.secondaryText) }
                }
            }
        }
    }

    private var aiPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsSection("Provider", subtitle: "Bring your own endpoint, API key, model, or local Codex app-server.", systemImage: "antenna.radiowaves.left.and.right") {
                ProviderConfigView(settings: settings)
            }
            settingsSection("Live Transcribe", subtitle: "Uses the OpenAI-compatible base URL and key, even when chat uses another provider. The gateway must accept Realtime WebSockets.", systemImage: "waveform") {
                LabeledContent("Speech model") {
                    ToolField("gpt-live-transcribe", text: $settings.transcriptionModel, label: "Speech model")
                    Button("Reset") { settings.replace(\.transcriptionModel, with: "gpt-live-transcribe", name: "Reset Speech Model", undo: undoManager) }.buttonStyle(SecondaryButtonStyle())
                }
                CaptionDelayPicker(delay: $settings.captionDelay).disabled(!settings.transcriptionModel.contains("gpt-live-transcribe"))
                TranscriptionProbe(settings: settings)
                Divider()
                DictationPreferences(settings: settings, trusted: accessibilityTrusted)
                Divider()
                Toggle("Keep audio in memory for replay by default", isOn: $settings.captionReplay)
                Text("Applies to new sessions. With replay off, confirmed audio is discarded. Files are only created when you export.").font(.caption).foregroundStyle(BoxTheme.secondaryText)
            }
        }
    }

    private var capturePage: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsSection("Screenshot Shortcut", subtitle: "Open the unified selector: hover a window, click blank space for the screen, or drag a rectangle.", systemImage: "camera.viewfinder") {
                Toggle("Take a screenshot from any app", isOn: $settings.screenshotHotkeyEnabled)
                LabeledContent("Shortcut") {
                    ScreenshotHotkeyRecorderView(settings: settings)
                        .disabled(!settings.screenshotHotkeyEnabled)
                }
                hotkeyConflictWarnings()
                Toggle("Include cursor in screenshots", isOn: $settings.screenshotIncludeCursor)
                Toggle("Auto-copy captured screenshot", isOn: $settings.screenshotAutoCopy)
            }

            settingsSection("Copy Text from Screen", subtitle: "Drag over text or a QR code anywhere; it goes straight to your clipboard.", systemImage: "text.viewfinder") {
                Toggle("Copy text from any app", isOn: $settings.screenTextHotkeyEnabled)
                LabeledContent("Shortcut") {
                    ScreenTextHotkeyRecorderView(settings: settings)
                        .disabled(!settings.screenTextHotkeyEnabled)
                }
                helpText("Read on this Mac with Apple Vision. Reading quality and languages follow the OCR page.")
            }

            settingsSection("Capture Behavior", subtitle: "These controls affect screenshot capture and scrolling screenshots.", systemImage: "rectangle.dashed") {
                VStack(alignment: .leading, spacing: 8) {
                    captureHint("Hover", "Highlights the window under the pointer.")
                    captureHint("Click", "Captures the highlighted window, or the whole screen on blank space.")
                    captureHint("Drag", "Captures the rectangle you draw and keeps editing inline.")
                }
                Divider()
                stepper("Most frames in a scrolling capture", value: $settings.scrollingScreenshotMaxFrames, in: 2...60)
                Toggle("Remove repeated sticky headers/footers", isOn: $settings.scrollingScreenshotAutoCompact)
                Divider()
                ToolMenuPicker("Advanced capture engine", value: settings.screenshotCaptureEngine.label, selection: $settings.screenshotCaptureEngine) {
                    ForEach(ScreenshotCaptureEngine.allCases) { engine in
                        Text(engine.label).tag(engine)
                    }
                }

                helpText("Scrolling capture stays available from the menu. OCR only runs from the screenshot editor when you ask for it.")
            }

            settingsSection("Diagnostics", subtitle: "Capture display metadata when screenshot behavior needs debugging.", systemImage: "stethoscope") {
                Toggle("Enable screenshot diagnostics logging", isOn: $settings.captureDiagnosticsEnabled)
                HStack(spacing: 10) {
                    Button {
                        exportCaptureDiagnostics(in: dialogHost.window)
                    } label: {
                        Label("Export Diagnostics Log…", systemImage: "square.and.arrow.up")
                    }
                    if let diagnosticsExportMessage {
                        Text(diagnosticsExportMessage)
                            .font(.system(size: 11))
                            .foregroundStyle(BoxTheme.secondaryText)
                    }
                }
                helpText("Logs include display IDs, screen frames, overlay decisions, and capture errors only. Bello Box does not log screenshot pixels, OCR text, image payloads, or API keys.")
            }
        }
    }

    private var recordingPage: some View {
        settingsSection("Recording Defaults", subtitle: "Set the options used when a recording target is selected.", systemImage: "record.circle") {
            Toggle("Include cursor in recordings", isOn: $settings.recordingIncludeCursor)
            VStack(alignment: .leading, spacing: 6) {
                Text("Audio")
                AudioSourcePickerView(
                    audioSource: Binding(
                        get: { settings.recordingAudioSource },
                        set: { settings.recordingAudioSource = $0 }
                    ),
                    microphoneDeviceID: $settings.recordingLastMicrophoneDeviceID
                )
            }
            ToolMenuPicker("Click overlays", value: settings.recordingClickOverlayMode.label, selection: Binding(
                get: { settings.recordingClickOverlayMode },
                set: { settings.recordingClickOverlayMode = $0 }
            )) {
                ForEach(ClickOverlayMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            ToolMenuPicker("Keystroke overlays", value: settings.recordingKeystrokeMode.label, selection: Binding(
                get: { settings.recordingKeystrokeMode },
                set: { settings.recordingKeystrokeMode = $0 }
            )) {
                ForEach(KeystrokeCaptureMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            ToolMenuPicker("Secure-field protection", value: settings.recordingSecureFieldRedactionMode.label, selection: Binding(
                get: { settings.recordingSecureFieldRedactionMode },
                set: { settings.recordingSecureFieldRedactionMode = $0 }
            )) {
                ForEach(SecureFieldRedactionMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            if let warning = RecordingPrivacyNotice.secureFieldRedactionWarning(accessibilityTrusted: accessibilityTrusted) {
                permissionWarning(warning) {
                    AccessibilityService.requestPermissionPrompt()
                    AccessibilityService.openAccessibilitySettings()
                }
            }
            ToolMenuPicker("Quality", value: settings.recordingQualityPreset.label, selection: Binding(
                get: { settings.recordingQualityPreset },
                set: { settings.recordingQualityPreset = $0 }
            )) {
                ForEach(RecordingQualityPreset.allCases) { preset in
                    Text(preset.label).tag(preset)
                }
            }
            stepper("Countdown", value: $settings.recordingCountdownSeconds, in: 0...10, unit: " s")
            ToolMenuPicker("Output", value: settings.recordingOutputFormat.label, selection: Binding(
                get: { settings.recordingOutputFormat },
                set: { settings.recordingOutputFormat = $0 }
            )) {
                ForEach(RecordingOutputFormat.allCases) { format in
                    Text(format.label).tag(format)
                }
            }
            if settings.recordingOutputFormat == .gif {
                ToolMenuPicker("GIF frame rate", value: "\(settings.recordingGIFFrameRate) fps", selection: $settings.recordingGIFFrameRate) {
                    ForEach(GIFExportOptions.frameRateChoices, id: \.self) { rate in Text("\(rate) fps").tag(rate) }
                }
                ToolMenuPicker("GIF longest edge", value: "\(settings.recordingGIFMaxWidth) px", selection: $settings.recordingGIFMaxWidth) {
                    ForEach(GIFExportOptions.widthChoices, id: \.self) { width in Text("\(width) px").tag(width) }
                }
                Toggle("Loop GIFs", isOn: $settings.recordingGIFLoops)
                helpText("GIFs are silent. The movie is recorded first and kept; the GIF is written from it when you stop.")
            }
            Divider()
            Toggle("Start a recording from any app", isOn: $settings.recordingHotkeyEnabled)
            LabeledContent("Shortcut") {
                RecordingHotkeyRecorderView(settings: settings)
                    .disabled(!settings.recordingHotkeyEnabled)
            }
            hotkeyConflictWarnings()
            helpText("Default keystroke capture is shortcuts-only. Bello Box suppresses printable key overlays while typing into secure fields.")
        }
    }

    private var ocrPage: some View {
        settingsSection("Screenshot OCR", subtitle: "OCR is never automatic. These defaults apply only after you request OCR in the screenshot editor.", systemImage: "text.viewfinder") {
            ToolMenuPicker("OCR recognition", value: settings.ocrRecognitionLevel.label, selection: $settings.ocrRecognitionLevel) {
                ForEach(OCRRecognitionLevel.allCases) { level in
                    Text(level.label).tag(level)
                }
            }
            Toggle("Use OCR language correction", isOn: $settings.ocrUseLanguageCorrection)
            Toggle("Show OCR text-region overlay by default", isOn: $settings.ocrShowTextRegions)
            LabeledContent("Languages to expect") {
                TextField("en-US, ja-JP", text: Binding(
                    get: { settings.ocrLanguageHintsText },
                    set: { settings.setOCRLanguageHintsText($0) }
                )).frame(maxWidth: 260).accessibilityLabel("OCR language hints, comma separated")
            }
            Divider()
            stepper("Longest edge sent for LLM OCR", value: $settings.llmOCRMaxUploadLongEdge, in: 800...5000, step: 100, unit: " px")
            Toggle("Include Mac OCR as LLM OCR hint", isOn: $settings.llmOCRIncludeLocalOCRHint)
            helpText("LLM OCR still asks before uploading the edited screenshot image.")
        }
    }

    private var permissionsPage: some View {
        settingsSection("macOS Permissions", subtitle: "Bello Box asks lazily, but granting here makes setup predictable.", systemImage: "lock.shield") {
            permissionRow(
                title: "Accessibility access",
                detail: accessibilityTrusted
                    ? "Granted — Bello Box can read your selection and paste replacements."
                    : "Required to read selected text and replace it.",
                trusted: accessibilityTrusted,
                actionTitle: "Grant…",
                action: {
                    AccessibilityService.requestPermissionPrompt()
                    AccessibilityService.openAccessibilitySettings()
                }
            )
            permissionRow(
                title: "Screen Recording",
                detail: screenRecordingTrusted
                    ? "Granted — Bello Box can capture screenshots and recordings."
                    : "Required for screenshots and recordings.",
                trusted: screenRecordingTrusted,
                actionTitle: "Grant…",
                action: {
                    _ = ScreenCapturePermission.requestPrompt()
                    ScreenCapturePermission.openSettings()
                }
            )
            permissionRow(
                title: "Microphone",
                detail: microphonePermission == .granted
                    ? "Granted — Bello Box can record microphone audio when enabled."
                    : "Optional for recording microphone audio.",
                trusted: microphonePermission == .granted,
                actionTitle: "Grant…",
                action: {
                    Task {
                        microphonePermission = await MicrophonePermission.request()
                    }
                }
            )
            permissionRow(
                title: "Input Monitoring",
                detail: inputMonitoringPermission == .granted
                    ? "Granted — Bello Box can show click and keyboard overlays while recording."
                    : "Optional for click and keyboard overlays while recording.",
                trusted: inputMonitoringPermission == .granted,
                actionTitle: "Grant…",
                action: {
                    inputMonitoringPermission = InputMonitoringPermission.request()
                }
            )
        }
    }

    private var promptPage: some View {
        settingsSection("System Prompt", subtitle: "This instruction is sent with text AI actions.", systemImage: "text.alignleft") {
            LiteralTextEditor(text: $settings.systemPrompt, label: "System prompt")
                .frame(height: 260).padding(8).toolSurface(.input, cornerRadius: 8)
            Button("Reset to default") { settings.resetSystemPrompt() }
                .font(.caption)
        }
    }

    private func stepper(_ title: String, value: Binding<Int>, in range: ClosedRange<Int>, step: Int = 1, unit: String = "") -> some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                Text(value.wrappedValue.formatted() + unit).monospacedDigit().foregroundStyle(BoxTheme.secondaryText)
                Stepper(title, value: value, in: range, step: step).labelsHidden()
                    .accessibilityValue(value.wrappedValue.formatted() + unit)
            }
        }
    }

    private func settingsSection<Content: View>(
        _ title: String,
        subtitle: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                ToolBadge(symbol: systemImage, size: 32, tint: BoxTheme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(subtitle).font(.caption).foregroundStyle(BoxTheme.secondaryText).fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .surfaceCard()
    }

    private func captureHint(_ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(BoxTheme.accent)
                .frame(width: 54, alignment: .leading)
            Text(detail)
                .font(.caption)
                .foregroundStyle(BoxTheme.secondaryText)
        }
    }

    private func helpText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(BoxTheme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func permissionWarning(_ message: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lock.slash")
                .foregroundStyle(BoxTheme.warning)
            VStack(alignment: .leading, spacing: 5) {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(BoxTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Accessibility Settings", action: action)
                    .font(.caption)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(BoxTheme.warning.opacity(0.10)))
    }

    @ViewBuilder
    private func hotkeyConflictWarnings() -> some View {
        ForEach(settings.hotkeyConflictMessages, id: \.self) { message in
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(BoxTheme.warning)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func permissionRow(title: String, detail: String, trusted: Bool, actionTitle: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: trusted ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(trusted ? BoxTheme.success : BoxTheme.warning)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(BoxTheme.secondaryText)
            }
            Spacer()
            if !trusted {
                Button(actionTitle, action: action)
            }
        }
        .padding(.vertical, 3)
    }

    func exportCaptureDiagnostics(in window: NSWindow?) {
        let panel = NSSavePanel()
        panel.title = "Export Bello Box Diagnostics"
        panel.nameFieldStringValue = "bello-box-capture-diagnostics.log"
        panel.canCreateDirectories = true

        WindowDialogPresenter.present(panel, for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try CaptureDiagnostics.exportLog(to: url)
                diagnosticsExportMessage = "Exported."
            } catch {
                diagnosticsExportMessage = error.localizedDescription
            }
        }
    }
}

enum SettingsCategory: String, CaseIterable, Identifiable {
    case general
    case appShortcuts
    case ai
    case capture
    case recording
    case ocr
    case permissions
    case prompt

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appShortcuts: return "App Shortcuts"
        case .general: return "General"
        case .ai: return "AI Provider"
        case .capture: return "Screenshots"
        case .recording: return "Recording"
        case .ocr: return "OCR"
        case .permissions: return "Permissions"
        case .prompt: return "Prompt"
        }
    }

    var subtitle: String {
        switch self {
        case .appShortcuts: return "Launch & switch"
        case .general: return "Startup & hint"
        case .ai: return "Endpoint & model"
        case .capture: return "Shortcut & flow"
        case .recording: return "Audio & privacy"
        case .ocr: return "Screenshot text"
        case .permissions: return "macOS access"
        case .prompt: return "AI instruction"
        }
    }

    var explanation: String {
        switch self {
        case .appShortcuts:
            return "Open an app or bring it to the front from anywhere while Bello Box is running."
        case .general:
            return "Set how Bello Box starts, appears, and follows your system theme."
        case .ai:
            return "Connect your AI and tune how each model responds across Bello Box."
        case .capture:
            return "Shortcuts and options for screenshots and for copying text off the screen."
        case .recording:
            return "Set default recording options before choosing an area, window, or screen."
        case .ocr:
            return "Tune OCR defaults. OCR runs only from the screenshot editor after you request it."
        case .permissions:
            return "Review the macOS permissions needed for selection tools, screenshots, and recordings."
        case .prompt:
            return "Customize the system prompt used for text AI actions."
        }
    }

    var symbol: String {
        switch self {
        case .appShortcuts: return "keyboard"
        case .general: return "gearshape"
        case .ai: return "sparkles"
        case .capture: return "camera.viewfinder"
        case .recording: return "record.circle"
        case .ocr: return "text.viewfinder"
        case .permissions: return "lock.shield"
        case .prompt: return "text.alignleft"
        }
    }
}
