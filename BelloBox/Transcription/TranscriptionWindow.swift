import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class TranscriptionOptions: ObservableObject {
    @Published var replay: Bool
    init(_ settings: AppSettings) { replay = settings.captionReplay }
}

struct TranscriptionPreview: View {
    @ObservedObject var options: TranscriptionOptions
    var onOpen: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Start in the window to send microphone audio to your OpenAI gateway.")
                .foregroundStyle(BoxTheme.secondaryText)
            HStack {
                Toggle("Keep audio in memory for replay", isOn: $options.replay)
                Spacer()
                Button("Open Transcribe", action: onOpen).buttonStyle(SecondaryButtonStyle())
            }
        }
        .padding(12).toolSurface()
    }
}

struct CaptionDelayPicker: View {
    @Binding var delay: CaptionDelay
    var body: some View {
        ToolMenuPicker("Caption delay", value: delay.label, selection: $delay) {
            ForEach(CaptionDelay.allCases, id: \.self) { Text($0.label).tag($0) }
        }
    }
}

@MainActor
final class TranscriptionWindowController: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    private var session: TranscriptionSession?
    /// Replaced by review fixtures, which must not open the microphone.
    var makeSession: (_ replay: Bool, _ delay: CaptionDelay) -> TranscriptionSession = { TranscriptionSession(replay: $0, delay: $1) }
    var canStop: Bool {
        guard let session else { return false }
        return session.phase == .live || session.phase == .paused || session.phase == .preparing
    }
    var hasUnsavedWork: Bool { session?.hasUnsavedWork == true }
    func stop() {
        guard canStop else { return }
        session?.stop()
        bringForward()
    }
    func bringForward() {
        AppActivation.bringAppForward()
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func show(settings: AppSettings, replay: Bool?, onSettings: @escaping () -> Void) {
        if let window {
            AppActivation.bringAppForward()
            if window.isMiniaturized { window.deminiaturize(nil) }
            AppWindowChrome.place(window, on: window.screen, centered: false)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let session = makeSession(replay ?? settings.captionReplay, settings.captionDelay)
        self.session = session
        let minimum = NSSize(width: 630, height: 510)
        let view = TranscriptionView(session: session, settings: settings, onSettings: onSettings,
            onNew: { [weak self] in self?.confirmDiscard(close: false, defaults: settings) },
            onSave: { [weak self] audio in self?.save(audio: audio) })
        let hosting = NSHostingController(rootView: ToolViewport(minimumSize: minimum) { view }
            .workspaceBackground().windowSurfacePreferences(settings))
        let window = NSWindow(contentViewController: hosting)
        AppWindowChrome.apply(to: window, title: "Live Transcribe — Bello Box")
        window.delegate = self
        AppWindowChrome.size(window, content: NSSize(width: 700, height: 520), minimum: minimum)
        AppWindowChrome.place(window, centered: true)
        self.window = window
        AppActivation.bringAppForward()
        window.makeKeyAndOrderFront(nil)
    }

    private func save(audio: Bool) {
        guard let session, let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [audio ? .wav : .plainText]
        panel.nameFieldStringValue = (audio ? "Speech " : "Transcript ") + ImageExportService.stamp(session.startedAt) + (audio ? ".wav" : ".txt")
        WindowDialogPresenter.present(panel, for: window) { [weak session] response in
            guard response == .OK, let url = panel.url, let session,
                  let data = audio ? session.exportAudio() : Data(session.transcript.utf8) else { return }
            let words = session.transcript
            Task {
                do {
                    try await Task.detached { try data.write(to: url, options: .atomic) }.value
                    session.notice = "Saved \(url.lastPathComponent)"
                    if audio { session.savedAudio() } else { session.savedWords = words }
                } catch { session.notice = "Couldn’t save the file. Choose another location and try again." }
            }
        }
    }

    private func confirmDiscard(close: Bool, defaults: AppSettings? = nil) {
        guard let window, let session else { return }
        if !close, !session.hasUnsavedWork {
            renew(session, defaults)
            return
        }
        if session.phase == .live { session.pauseOrResume() }
        if session.playing { session.play() }
        let alert = NSAlert()
        alert.messageText = "Discard this session?"
        alert.informativeText = "Any unsaved transcript and replay audio will be lost."
        alert.addButton(withTitle: "Keep Session")
        alert.addButton(withTitle: "Discard").hasDestructiveAction = true
        WindowDialogPresenter.present(alert, for: window) { [weak self, weak window, weak session] response in
            guard response == .alertSecondButtonReturn else { return }
            if let session { self?.renew(session, defaults) }
            if close { window?.close() }
        }
    }

    private func renew(_ session: TranscriptionSession, _ defaults: AppSettings?) {
        session.clear()
        guard let defaults else { return }
        session.replay = defaults.captionReplay
        session.delay = defaults.captionDelay
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard hasUnsavedWork else { return true }
        confirmDiscard(close: true)
        return false
    }

    func windowWillClose(_ notification: Notification) {
        session?.clear()
        session = nil
        window = nil
    }
}

/// ⌘F in a transcript: which parts match, and which of them is shown.
struct TranscriptFind: Equatable {
    var isOpen = false
    var query = "" { didSet { if query != oldValue { index = 0 } } }
    private(set) var index = 0

    func matches(_ segments: [CaptionBuffer.Segment]) -> [Int] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isOpen, !query.isEmpty else { return [] }
        return segments.filter { $0.text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }.map(\.id)
    }
    func current(_ segments: [CaptionBuffer.Segment]) -> Int? {
        let found = matches(segments)
        return found.isEmpty ? nil : found[min(index, found.count - 1)]
    }
    mutating func step(_ direction: Int, in segments: [CaptionBuffer.Segment]) {
        let count = matches(segments).count
        guard count > 0 else { return }
        index = (min(index, count - 1) + direction + count) % count
    }
    func position(_ segments: [CaptionBuffer.Segment]) -> String {
        let count = matches(segments).count
        return count == 0 ? "No matches" : "\(min(index, count - 1) + 1) of \(count)"
    }
}

/// Tells whether a scroll by hand left the end in view, from inside the scrolled
/// content. Text that grows, or scrolling done by the app, reports nothing.
struct ScrolledByHand: NSViewRepresentable {
    var atEnd: (Bool) -> Void

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.atEnd = atEnd }

    final class Probe: NSView {
        var atEnd: (Bool) -> Void = { _ in }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard window != nil, let scroll = enclosingScrollView else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSScrollView.didLiveScrollNotification, object: scroll)
        }
        @objc private func scrolled() {
            guard let scroll = enclosingScrollView, let content = scroll.documentView else { return }
            atEnd(content.bounds.maxY - scroll.documentVisibleRect.maxY < 28)
        }
    }
}

struct TranscriptionView: View {
    @ObservedObject var session: TranscriptionSession
    @ObservedObject var settings: AppSettings
    let onSettings: () -> Void
    let onNew: () -> Void
    let onSave: (Bool) -> Void
    @State private var find = TranscriptFind()
    @State private var following = true

    private var setup: Bool { !session.active && session.elapsed == 0 && session.phase != .complete }
    private var host: String {
        if !setup { return session.destination }
        return URLComponents(string: settings.openAIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host ?? "Check gateway URL"
    }
    private var statusColor: Color {
        switch session.phase {
        case .live: return BoxTheme.danger
        case .complete: return BoxTheme.success
        case .failed: return BoxTheme.warning
        default: return BoxTheme.secondaryText
        }
    }
    private func time(_ seconds: Double) -> String {
        String(format: "%02d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                ToolBadge(symbol: "waveform", size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Live Transcribe").font(.title2.bold())
                    Text("\(host)  ·  \(setup ? settings.transcriptionModel : session.model)")
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(BoxTheme.secondaryText)
                }
                Spacer()
                Button("AI Settings", action: onSettings).buttonStyle(SecondaryButtonStyle())
            }
            // Before the first start there is no session to report on.
            if !setup || session.phase != .idle { HStack(spacing: 10) {
                Circle().fill(statusColor).frame(width: 8, height: 8)
                Text(session.phase.rawValue).fontWeight(.semibold)
                Text(time(session.elapsed)).monospacedDigit()
                if session.phase == .live {
                    ProgressView(value: session.level).frame(width: 70).accessibilityLabel("Microphone level")
                }
                Spacer()
                if session.reconnecting {
                    Text("Reconnecting…").foregroundStyle(BoxTheme.warning)
                } else if !setup {
                    Label(session.replay ? "Keeping audio for replay" : "Not keeping audio", systemImage: session.replay ? "waveform" : "waveform.slash")
                }
            }.padding(12).toolSurface() }
            if setup {
                preferences
            } else {
                if find.isOpen { findRow }
                captions
            }
            if let failure = session.failure {
                HStack {
                    Text(failure.message).foregroundStyle(BoxTheme.danger).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if failure == .permission {
                        Button("Microphone Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                                NSWorkspace.shared.open(url)
                            }
                        }.buttonStyle(SecondaryButtonStyle())
                    }
                }
            } else if let notice = session.notice {
                Text(notice).lineLimit(1).foregroundStyle(BoxTheme.secondaryText)
            }
            if session.hasAudio { playback }
            controls
        }
        .padding(20)
        .accentColor(BoxTheme.accentFill)
        .foregroundStyle(BoxTheme.primaryText)
        .onChange(of: settings.captionReplay) { if setup { session.replay = $0 } }
        .onChange(of: settings.captionDelay) { if setup { session.delay = $0 } }
    }

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Before you start", systemImage: "mic").font(.headline)
            Text("Start sends your default microphone to \(host) for up to 30 minutes. Make sure everyone agrees. That service’s own retention policy applies.")
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Toggle("Keep audio in memory for replay and WAV export", isOn: $session.replay)
            Text(session.replay ? "Closing or clearing this session discards the audio. Nothing saves automatically." :
                    "Only unfinished speech is buffered for reconnects. You can still copy or save the transcript.")
                .foregroundStyle(BoxTheme.secondaryText).fixedSize(horizontal: false, vertical: true)
            if settings.transcriptionModel.contains("gpt-live-transcribe") {
                CaptionDelayPicker(delay: $session.delay).fixedSize()
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(20).toolSurface(cornerRadius: 12)
    }

    private var captions: some View {
        let shown = find.current(session.segments)
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if session.segments.isEmpty {
                        Text(session.active ? "Waiting for speech…" : "No speech transcribed.")
                            .foregroundStyle(BoxTheme.secondaryText)
                    }
                    ForEach(session.segments) { segment in
                        let start = Double(segment.id) / Double(CaptionAudio.bytesPerSecond)
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            if session.hasAudio {
                                Button { session.play(from: start) } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "play.fill").font(.caption2)
                                        Text(time(start)).monospacedDigit()
                                    }
                                }.buttonStyle(.plain).foregroundStyle(BoxTheme.accent)
                                    .accessibilityLabel("Play from \(time(start))").help("Play from here")
                            } else {
                                Text(time(start)).monospacedDigit().foregroundStyle(BoxTheme.secondaryText)
                            }
                            Text(highlighted(segment, isCurrent: segment.id == shown)).textSelection(.enabled).font(.system(size: 15))
                                .foregroundStyle(segment.final ? BoxTheme.primaryText : BoxTheme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(ScrolledByHand { following = $0 })
                    .clearScrollerTrack()
            }
            .onChange(of: following) { if $0 { reader.scrollTo("bottom", anchor: .bottom) } }
            // New words keep the end in view, unless someone reads or looks for something further up.
            .onChange(of: session.segments.last?.text) { _ in if following, find.matches(session.segments).isEmpty { reader.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: find) { find in if let id = find.current(session.segments) { following = false; reader.scrollTo(id, anchor: .center) } }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).toolSurface(.output, cornerRadius: 12)
    }

    private var findRow: some View {
        HStack(spacing: 8) {
            ToolField("Find in the transcript", text: $find.query, takesFocus: true,
                      onSubmit: { find.step(1, in: session.segments) }, onEscape: { find = TranscriptFind() })
            if !find.query.isEmpty {
                Text(find.position(session.segments)).font(.caption).monospacedDigit().foregroundStyle(BoxTheme.secondaryText)
            }
            Group {
                Button { find.step(-1, in: session.segments) } label: { Image(systemName: "chevron.up") }
                    .keyboardShortcut("g", modifiers: [.command, .shift]).accessibilityLabel("Previous match").help("Previous match (⇧⌘G)")
                Button { find.step(1, in: session.segments) } label: { Image(systemName: "chevron.down") }
                    .keyboardShortcut("g", modifiers: .command).accessibilityLabel("Next match").help("Next match (⌘G)")
            }.buttonStyle(ToolIconButtonStyle()).disabled(find.matches(session.segments).isEmpty)
            Button("Done") { find = TranscriptFind() }.buttonStyle(SecondaryButtonStyle()).help("Close (esc)")
        }
    }

    private func highlighted(_ segment: CaptionBuffer.Segment, isCurrent: Bool) -> AttributedString {
        var text = AttributedString(segment.text)
        let query = find.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard find.isOpen, !query.isEmpty else { return text }
        var from = text.startIndex
        while let range = text[from...].range(of: query, options: [.caseInsensitive, .diacriticInsensitive]), !range.isEmpty {
            text[range].backgroundColor = BoxTheme.accentFill.opacity(isCurrent ? 0.42 : 0.18)
            from = range.upperBound
        }
        return text
    }

    private var playback: some View {
        HStack {
            Button { session.play() } label: {
                Image(systemName: session.playing ? "pause.fill" : "play.fill")
            }.buttonStyle(ToolIconButtonStyle()).accessibilityLabel(session.playing ? "Pause replay" : "Play recording")
            Text(time(session.position)).monospacedDigit()
            Slider(value: Binding(get: { session.position }, set: session.seek), in: 0...session.elapsed)
                .accessibilityLabel("Playback position")
            Text(time(session.elapsed)).monospacedDigit()
            Button("Save WAV") { onSave(true) }.buttonStyle(SecondaryButtonStyle())
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            if !setup {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(session.transcript, forType: .string)
                    session.notice = "Transcript copied"
                }.disabled(session.segments.isEmpty).keyboardShortcut("c", modifiers: [.command, .shift]).help("Copy the transcript (⇧⌘C)")
                Button("Save TXT") { onSave(false) }.disabled(session.segments.isEmpty).keyboardShortcut("s", modifiers: .command).help("Save the transcript (⌘S)")
                Button { find.isOpen = true } label: { Image(systemName: "magnifyingglass") }.buttonStyle(ToolIconButtonStyle())
                    .disabled(session.segments.isEmpty).keyboardShortcut("f", modifiers: .command)
                    .accessibilityLabel("Find in the transcript").help("Find in the transcript (⌘F)")
                if session.active, !following {
                    Button { find = TranscriptFind(); following = true } label: { Label("Latest", systemImage: "arrow.down") }
                        .help("Go to the newest words and keep following them")
                }
            } else {
                Text("Microphone only").foregroundStyle(BoxTheme.secondaryText)
            }
            Spacer()
            switch session.phase {
            case .preparing, .finishing:
                ProgressView().controlSize(.small)
                Button("Cancel") { session.stop() }.keyboardShortcut(".", modifiers: .command)
            case .live, .paused:
                Button(session.phase == .paused ? "Resume" : "Pause") { session.pauseOrResume() }
                    .keyboardShortcut("p", modifiers: .command).help(session.phase == .paused ? "Resume (⌘P)" : "Pause (⌘P)")
                Button("Stop") { session.stop() }.buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(".", modifiers: .command).help("Stop and finish the transcript (⌘.)")
            case .complete where !setup, .failed where !setup:
                Button("New Session", action: onNew).keyboardShortcut("n", modifiers: .command)
                if session.canRetry {
                    Button("Retry Unfinished") { session.start(settings: settings) }.buttonStyle(PrimaryButtonStyle())
                }
            default:
                Button("Start Transcribing") { session.start(settings: settings) }.buttonStyle(PrimaryButtonStyle())
                    // Not plain Return: a held key from the palette must never open the microphone.
                    .keyboardShortcut(.return, modifiers: .command).help("Start transcribing (⌘Return)")
            }
        }.buttonStyle(SecondaryButtonStyle())
    }
}
