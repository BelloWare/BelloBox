import SwiftUI

struct DictationPreferences: View {
    @ObservedObject var settings: AppSettings
    let trusted: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ToolMenuPicker("Hold to talk", value: settings.dictationKey.label, selection: $settings.dictationKey) {
                ForEach(DictationKey.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Text("Hold a key by itself to stream your microphone and see live captions. Release to copy the final text. Esc cancels. Shortcut audio is never saved for replay.")
                .font(.caption).foregroundStyle(BoxTheme.secondaryText).fixedSize(horizontal: false, vertical: true)
            if settings.dictationKey != .off {
                Toggle("Also paste into the original field if focus stays there", isOn: $settings.pasteDictation)
                if settings.dictationKey == .fn {
                    Text("If Globe opens emoji or starts Apple Dictation, set the Globe action to Do Nothing and change the Dictation shortcut in System Settings → Keyboard.")
                        .font(.caption).foregroundStyle(BoxTheme.secondaryText).fixedSize(horizontal: false, vertical: true)
                }
                if !trusted {
                    HStack {
                        Text("Global dictation needs Accessibility access.").foregroundStyle(BoxTheme.warning)
                        Button("Allow Access") {
                            AccessibilityService.requestPermissionPrompt()
                            AccessibilityService.openAccessibilitySettings()
                        }
                    }
                }
            }
        }
    }
}

struct TranscriptionProbe: View {
    @ObservedObject var settings: AppSettings
    @State private var session: TranscriptionSession?
    @State private var timeout: Task<Void, Never>?
    @State private var timedOut = false
    @State private var running = false
    @State private var host = DialogWindowReference()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button(action: test) {
                    Label(running ? "Cancel Test" : "Test Transcription", systemImage: "mic")
                }
                .disabled(settings.transcriptionModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && session == nil)
                Text("Sends up to 6 seconds of microphone audio to \(gatewayHost). No replay or clipboard changes.")
                    .font(.caption).foregroundStyle(BoxTheme.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
            if timedOut {
                Text("Test timed out. Check your network and the gateway’s Realtime route.").foregroundStyle(BoxTheme.danger)
            } else if let session {
                ProbeStatus(session: session, cancel: reset)
                    .onReceive(session.$phase) { phase in
                        if phase == .complete || phase == .failed {
                            timeout?.cancel()
                            running = false
                        }
                    }
            }
        }
        .onChange(of: settings.openAIBaseURL) { _ in reset() }
        .onChange(of: settings.providerKind) { _ in reset() }
        .onChange(of: settings.apiKey) { _ in reset() }
        .onChange(of: settings.transcriptionModel) { _ in reset() }
        .onChange(of: settings.captionDelay) { _ in reset() }
        .onDisappear { reset() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            if let window = note.object as? NSWindow, window === host.window { reset() }
        }
        .background(DialogWindowReader { host.window = $0 })
    }

    private var gatewayHost: String {
        URLComponents(string: settings.openAIBaseURL)?.host ?? "your OpenAI gateway"
    }

    private func test() {
        let cancel = session?.active == true
        reset()
        guard !cancel else { return }
        let probe = TranscriptionSession(replay: false, delay: settings.captionDelay)
        session = probe
        running = true
        probe.start(settings: settings, maximumSeconds: 6)
        timeout = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard !Task.isCancelled, probe.active, session === probe else { return }
            reset()
            timedOut = true
        }
    }

    private func reset() {
        timeout?.cancel()
        timeout = nil
        session?.clear()
        session = nil
        timedOut = false
        running = false
    }
}

private struct ProbeStatus: View {
    @ObservedObject var session: TranscriptionSession
    let cancel: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch session.phase {
            case .preparing, .finishing:
                HStack {
                    ProgressView().controlSize(.small)
                    Text(session.phase == .preparing ? "Connecting… Wait to speak." : "Waiting for final text…")
                }
            case .live:
                HStack {
                    Text("Speak now · \(max(1, 6 - Int(session.elapsed)))s").monospacedDigit()
                    ProgressView(value: session.level).frame(width: 100).accessibilityLabel("Microphone level")
                    Spacer()
                    Button("Finish Early") { session.stop() }
                }
            case .complete:
                if session.transcript.isEmpty {
                    Text("Connected, but no words returned. Check the input device and speak again.").foregroundStyle(BoxTheme.warning)
                } else {
                    Label("\(session.model) returned text", systemImage: "checkmark.circle.fill").foregroundStyle(BoxTheme.success)
                }
            case .failed:
                Text(session.failure?.message ?? "Test failed").foregroundStyle(BoxTheme.danger)
            default: EmptyView()
            }
            if !session.segments.isEmpty { Text(session.transcript).lineLimit(3).textSelection(.enabled) }
            if !session.active { Button("Clear Result", action: cancel).buttonStyle(ToolLinkButtonStyle()) }
        }.font(.caption).frame(maxWidth: .infinity, alignment: .leading).padding(10).toolSurface()
    }
}
