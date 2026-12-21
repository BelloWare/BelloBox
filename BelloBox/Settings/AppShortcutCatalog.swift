import AppKit

/// In-memory inventory for Settings and launcher search. Discovering an app never assigns a key.
enum AppShortcutCatalog {
    enum Filter: String, CaseIterable {
        case all = "All", assigned = "Assigned", running = "Running"
    }

    static var roots: [URL] {
        let apps = FileManager.default.urls(for: .applicationDirectory, in: [.userDomainMask, .localDomainMask, .systemDomainMask])
        return apps + ["/System/Applications", "/System/Library/CoreServices/Applications",
                       "/System/Library/CoreServices/Finder.app"].map { URL(fileURLWithPath: $0) }
    }

    /// Walk application folders (including Utilities) off the main thread.
    /// Skip package contents so embedded helpers never swamp the results.
    static func discover(in directories: [URL] = roots) async -> [AppShortcut] {
        var seen = Set<String>()
        var results: [AppShortcut] = []
        var visited = Set<String>()
        var folders = directories
        var index = 0
        while index < folders.count {
            let folder = folders[index].standardizedFileURL
            index += 1
            guard visited.insert(folder.path).inserted else { continue }
            if folder.pathExtension.lowercased() == "app" {
                if let app = AppShortcut(url: folder), seen.insert(app.id).inserted { results.append(app) }
                continue
            }
            guard let entries = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in entries {
                if Task.isCancelled { return [] }
                guard url.pathExtension.lowercased() == "app" else { continue }
                entries.skipDescendants()
                guard let app = AppShortcut(url: url) else { continue }
                if app.id == "com.apple.dt.Xcode" {
                    folders.append(url.appendingPathComponent("Contents/Applications"))
                }
                if seen.insert(app.id).inserted { results.append(app) }
            }
        }
        return results
    }

    @MainActor static func runningApplications() -> [AppShortcut] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, let url = app.bundleURL else { return nil }
            return AppShortcut(url: url)
        }
    }

    static func rows(installed: [AppShortcut], running: [AppShortcut], saved: [AppShortcut],
                     query: String, filter: Filter) -> [AppShortcut] {
        // User-selected copies take precedence over alternate installations.
        let runningIDs = Set(running.map(\.id))
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var seen = Set<String>()
        return (saved + installed + running).filter { app in
            guard seen.insert(app.id).inserted else { return false }
            if filter == .assigned && app.hotkey == nil { return false }
            if filter == .running && !runningIDs.contains(app.id) { return false }
            return words.allSatisfy { word in
                app.name.localizedStandardContains(word) || app.id.localizedStandardContains(word)
            }
        }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}

extension AppSettings {
    /// Publish only one change so registering the new shortcut is atomic.
    func assignShortcut(_ key: GlobalHotkey, to app: AppShortcut) {
        guard AppShortcut.accepts(key), shortcutConflict(key, excluding: app.id) == nil else { return }
        var updated = app
        updated.hotkey = key
        updated.enabled = true
        if let index = appShortcuts.firstIndex(where: { $0.id == app.id }) {
            appShortcuts[index] = updated
        } else {
            appShortcuts.append(updated)
        }
    }
}
