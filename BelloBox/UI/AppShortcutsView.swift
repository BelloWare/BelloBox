import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AppShortcutsView: View {
    @ObservedObject var settings: AppSettings
    let host: DialogWindowReference
    @State private var notice: String?
    @State private var running: [AppShortcut] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Button(action: choose) {
                    Label("Add App…", systemImage: "plus")
                }.buttonStyle(PrimaryButtonStyle())
                Menu("Running Apps") {
                    ForEach(running) { app in
                        Button(app.name) { add(app) }
                    }
                }
                .fixedSize()
                .disabled(running.isEmpty)
                Spacer()
                Text("\(settings.appShortcuts.filter { $0.enabled && $0.hotkey != nil && !settings.unavailableAppShortcuts.contains($0.id) }.count) active")
                    .font(.caption).foregroundStyle(BoxTheme.secondaryText)
            }
            if let notice {
                Label(notice, systemImage: "info.circle").font(.callout)
                    .foregroundStyle(BoxTheme.secondaryText)
            }
            if settings.appShortcuts.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "macwindow.badge.plus").font(.system(size: 32)).foregroundStyle(BoxTheme.accent)
                    Text("Switch apps with a keystroke").font(.headline)
                    Text("Choose an app, click Record, then press a shortcut like ⌃⌥M.")
                        .foregroundStyle(BoxTheme.secondaryText)
                }
                .frame(maxWidth: .infinity, minHeight: 180).toolSurface(cornerRadius: 12)
            } else {
                VStack(spacing: 0) {
                    ForEach(settings.appShortcuts) { app in
                        if app.id != settings.appShortcuts.first?.id {
                            Rectangle().fill(BoxTheme.separator).frame(height: 1)
                        }
                        AppShortcutRow(settings: settings, app: app) {
                            settings.appShortcuts.removeAll { $0.id == app.id }
                            notice = nil
                        }
                    }
                }.padding(.horizontal, 14).toolSurface(cornerRadius: 12)
            }
            Text("Use Control, Option or Command with a key. Avoid shortcuts you use for typing or editing. Turn off a shortcut to keep it for later.")
                .font(.caption).foregroundStyle(BoxTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear(perform: refreshApps)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in refreshApps() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in refreshApps() }
    }

    private func refreshApps() {
        var seen = Set<String>()
        running = NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, let url = app.bundleURL,
                  let shortcut = AppShortcut(url: url), seen.insert(shortcut.id).inserted else { return nil }
            return shortcut
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func choose() {
        settings.activeShortcutRecorderID = nil
        let panel = NSOpenPanel()
        panel.title = "Choose an Application"
        panel.prompt = "Add App"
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
            add(app)
        }
    }

    private func add(_ app: AppShortcut) {
        settings.activeShortcutRecorderID = nil
        notice = settings.appShortcuts.contains(where: { $0.id == app.id })
            ? "Kept the existing shortcut for \(app.name) and moved it to the top." : nil
        settings.addApplication(app)
    }
}

private struct AppShortcutRow: View {
    @ObservedObject var settings: AppSettings
    let app: AppShortcut
    let remove: () -> Void
    @State private var icon: NSImage?
    @State private var issue: String?

    private func update(_ change: (inout AppShortcut) -> Void) {
        guard let index = settings.appShortcuts.firstIndex(where: { $0.id == app.id }) else { return }
        issue = nil
        change(&settings.appShortcuts[index])
    }

    private func conflict(_ key: GlobalHotkey) -> String? {
        if !AppShortcut.accepts(key) {
            return "Include Control, Option or Command to keep typing available."
        }
        return settings.shortcutConflict(key, excluding: app.id).map { "Already used by \($0). Try another shortcut." }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Group {
                    if let icon { Image(nsImage: icon).resizable() }
                    else { Image(systemName: "app").resizable() }
                }.frame(width: 32, height: 32).accessibilityHidden(true)
                Text(app.name).font(.body.weight(.medium)).lineLimit(1).help(app.path)
                    .frame(minWidth: 86, maxWidth: .infinity, alignment: .leading)
                HotkeyRecorderControl(
                    hotkey: app.hotkey,
                    setHotkey: { key in update { $0.hotkey = key; $0.enabled = true } },
                    isEnabled: true,
                    activeRecorderID: settings.activeShortcutRecorderID,
                    setActiveRecorderID: { settings.activeShortcutRecorderID = $0 },
                    validate: conflict
                ).frame(maxWidth: 280, alignment: .trailing)
                Toggle("Enable \(app.name)", isOn: Binding(
                    get: { app.enabled && app.hotkey != nil },
                    set: { value in
                        if value, let key = app.hotkey, let message = conflict(key) {
                            issue = message
                        } else { update { $0.enabled = value } }
                    }
                )).labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(app.hotkey == nil)
                Button { app.open() } label: { Image(systemName: "arrow.up.forward.app") }
                    .buttonStyle(ToolIconButtonStyle()).help("Open \(app.name)").accessibilityLabel("Open \(app.name)")
                Button(action: remove) { Image(systemName: "trash") }
                    .buttonStyle(ToolIconButtonStyle()).help("Remove shortcut").accessibilityLabel("Remove \(app.name) shortcut")
            }
            if let issue {
                Label(issue, systemImage: "info.circle").font(.caption).foregroundStyle(BoxTheme.warning)
            } else if settings.unavailableAppShortcuts.contains(app.id), let key = app.hotkey, app.enabled {
                Label(conflict(key) ?? "macOS couldn’t register this shortcut. Change it or turn it off and back on to retry.",
                      systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(BoxTheme.warning)
            }
        }
        .padding(.vertical, 12)
        .task(id: app.path) {
            let url = app.resolve(lookup: NSWorkspace.shared.urlForApplication(withBundleIdentifier:))
            icon = url.map { NSWorkspace.shared.icon(forFile: $0.path) }
        }
    }
}
