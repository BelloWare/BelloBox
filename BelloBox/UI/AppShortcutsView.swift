import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AppShortcutsView: View {
    @ObservedObject var settings: AppSettings
    let host: DialogWindowReference
    @State private var installed: [AppShortcut] = []
    @State private var running: [AppShortcut] = []
    @State private var query = ""
    @State private var filter = AppShortcutCatalog.Filter.all
    @State private var refreshID = UUID()
    @State private var scanning = true
    @State private var notice: String?
    @FocusState private var searching: Bool

    var body: some View {
        let gutter = NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        let apps = AppShortcutCatalog.rows(installed: installed, running: running,
                                           saved: settings.appShortcuts, query: query, filter: filter)
        VStack(alignment: .leading, spacing: 10) {
            toolbar
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text("Application").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Hotkey").frame(width: 124)
                    Text("Enabled").frame(width: 56)
                    Color.clear.frame(width: 24, height: 1)
                }
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(BoxTheme.secondaryText)
                .padding(.horizontal, 14).padding(.trailing, gutter).frame(height: 32).background(ChromeSurface())
                Rectangle().fill(BoxTheme.separator).frame(height: 1)
                // Keep columns aligned even when a short search hides the legacy scrollbar.
                GeometryReader { geometry in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                                AppShortcutRow(settings: settings, app: app)
                                    .background(index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.035))
                            }
                        }
                        .frame(width: max(0, geometry.size.width - gutter))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .id(SearchState(query: query, filter: filter))
                }
                .overlay {
                    if apps.isEmpty {
                        VStack(spacing: 10) {
                            if scanning {
                                ProgressView().controlSize(.small)
                                Text("Finding applications…")
                            } else {
                                Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(BoxTheme.secondaryText)
                                Text(filter == .assigned && query.isEmpty ? "No shortcuts assigned" : "No matching apps")
                                Button("Show All Apps") { query = ""; filter = .all; searching = true }
                                    .buttonStyle(ToolLinkButtonStyle())
                            }
                        }
                    }
                }
            }
            .toolSurface(cornerRadius: 10)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(BoxTheme.separator))
            if let notice {
                Label(notice, systemImage: "info.circle").font(.caption).foregroundStyle(BoxTheme.warning)
            }
            HStack {
                Text("Click a hotkey to record. Use ⌃, ⌥ or ⌘ with a key. Esc cancels.")
                Spacer()
                Text("\(apps.count) \(apps.count == 1 ? "app" : "apps")").monospacedDigit()
            }.font(.caption).foregroundStyle(BoxTheme.secondaryText)
        }
        .onAppear { refreshRunning(); searching = true }
        .task(id: refreshID) {
            scanning = true
            let apps = await AppShortcutCatalog.discover()
            guard !Task.isCancelled else { return }
            installed = apps
            scanning = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshID = UUID()
        }
        .onChange(of: searching) { if $0 { settings.activeShortcutRecorderID = nil } }
        .onChange(of: settings.activeShortcutRecorderID) { if $0 != nil { searching = false } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in refreshRunning() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in refreshRunning() }
    }

    private struct SearchState: Hashable {
        let query: String
        let filter: AppShortcutCatalog.Filter
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(BoxTheme.secondaryText)
                TextField("Search apps", text: $query)
                    .textFieldStyle(.plain).focused($searching)
                    .onExitCommand { query = "" }
                    .accessibilityLabel("Search apps").accessibilityIdentifier("appShortcutSearch")
                if !query.isEmpty {
                    Button { query = ""; searching = true } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(BoxTheme.secondaryText).accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 10).frame(height: 32).toolSurface(.input, cornerRadius: 8)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(searching ? BoxTheme.accent.opacity(0.7) : BoxTheme.separator))
            ToolChoiceBar(selection: $filter, choices: AppShortcutCatalog.Filter.allCases.map { ($0, $0.rawValue) },
                          label: "Filter apps").frame(width: 250)
            Button { refreshRunning(); refreshID = UUID() } label: {
                if scanning { ProgressView().controlSize(.small) }
                else { Image(systemName: "arrow.clockwise") }
            }.buttonStyle(ToolIconButtonStyle()).disabled(scanning).help("Refresh apps").accessibilityLabel("Refresh apps")
            Button(action: choose) { Image(systemName: "plus") }
                .buttonStyle(ToolIconButtonStyle()).help("Choose another application…").accessibilityLabel("Choose another application")
        }
    }

    private func refreshRunning() {
        running = AppShortcutCatalog.runningApplications()
    }

    private func choose() {
        settings.activeShortcutRecorderID = nil
        let panel = NSOpenPanel()
        panel.title = "Choose an Application"
        panel.prompt = "Choose"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        WindowDialogPresenter.present(panel, for: host.window) { result in
            guard result == .OK, let url = panel.url else { return }
            guard let app = AppShortcut(url: url) else {
                notice = "Choose a macOS application with a bundle identifier."
                return
            }
            notice = nil
            settings.addApplication(app)
            filter = .all
            query = app.name
        }
    }
}

private struct AppShortcutRow: View {
    @Environment(\.undoManager) private var undoManager
    @ObservedObject var settings: AppSettings
    let app: AppShortcut
    @State private var icon: NSImage?
    @State private var issue: String?
    @State private var hovered = false

    private func conflict(_ key: GlobalHotkey) -> String? {
        if !AppShortcut.accepts(key) { return "Include Control, Option or Command." }
        return settings.shortcutConflict(key, excluding: app.id).map { "Already used by \($0). Try another shortcut." }
    }

    private func toggle(_ value: Bool) {
        guard let index = settings.appShortcuts.firstIndex(where: { $0.id == app.id }) else { return }
        if value, let key = app.hotkey, let message = conflict(key) {
            issue = message
        } else {
            issue = nil
            settings.appShortcuts[index].enabled = value
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                HStack(spacing: 9) {
                    Group {
                        if let icon { Image(nsImage: icon).resizable() }
                        else { Image(systemName: "app").resizable() }
                    }.frame(width: 23, height: 23).accessibilityHidden(true)
                    Text(app.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 0)
                    if hovered {
                        Button { app.open() } label: { Image(systemName: "arrow.up.forward.app") }
                            .buttonStyle(ToolIconButtonStyle(size: 24)).help("Open \(app.name)").accessibilityLabel("Open \(app.name)")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).help(app.path)
                HotkeyRecorderControl(
                    hotkey: app.hotkey,
                    setHotkey: { key in issue = nil; settings.assignShortcut(key, to: app) },
                    isEnabled: true,
                    activeRecorderID: settings.activeShortcutRecorderID,
                    setActiveRecorderID: { settings.activeShortcutRecorderID = $0 },
                    inlineAppName: app.name, validate: conflict
                ).frame(width: 124)
                Toggle("Enable \(app.name)", isOn: Binding(
                    get: { app.enabled && app.hotkey != nil }, set: toggle
                )).labelsHidden().toggleStyle(.checkbox).disabled(app.hotkey == nil).frame(width: 56)
                Button {
                    issue = nil
                    settings.replace(\.appShortcuts, with: settings.appShortcuts.filter { $0.id != app.id }, name: "Clear Hotkey", undo: undoManager)
                } label: { Image(systemName: "xmark.circle") }
                .buttonStyle(ToolIconButtonStyle(size: 24))
                .help("Clear hotkey (⌘Z brings it back)").accessibilityLabel("Clear hotkey for \(app.name)")
                .disabled(app.hotkey == nil).opacity(app.hotkey == nil ? 0 : 1)
            }
            if let issue {
                Label(issue, systemImage: "info.circle").font(.caption).foregroundStyle(BoxTheme.warning)
            } else if settings.unavailableAppShortcuts.contains(app.id), let key = app.hotkey, app.enabled {
                Label(conflict(key) ?? "macOS couldn’t register this shortcut. Change it or turn it off and back on to retry.",
                      systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(BoxTheme.warning)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 5)
        .background(hovered ? BoxTheme.accentSoft : .clear)
        .onHover { hovered = $0 }
        .contextMenu { Button("Open \(app.name)") { app.open() } }
        .task(id: app.path) { icon = NSWorkspace.shared.icon(forFile: app.path) }
    }
}
