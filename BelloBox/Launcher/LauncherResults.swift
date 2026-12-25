import AppKit

/// Applications have their own identity and activation path. They never
/// receive a selection, create a tool session, or enter the tool usage store.
enum LauncherResult: Identifiable, Equatable {
    case tool(LauncherCommand)
    case application(AppShortcut)
    /// Something worked out from the search text itself; Return copies it.
    case answer(LauncherQuickAnswer)
    /// A step done right here, on the selection or on what is typed after its name.
    case action(LauncherActionResult)
    /// A saved snippet found by its name; Return copies it, or asks for its fields.
    case snippet(DeveloperSnippet)

    var id: String {
        switch self {
        case .tool(let command): return command.id
        case .application(let app): return "app:" + app.id
        case .answer: return "answer"
        case .action(let result): return "action:" + result.action.id
        case .snippet(let snippet): return "snippet:" + snippet.id.uuidString
        }
    }

    var command: LauncherCommand? {
        if case .tool(let tool) = self { return tool }
        return nil
    }
}

/// Saved snippets by name. Two letters are enough; a whole name beats a tool.
enum LauncherSnippetSearch {
    static let limit = 5

    static func matches(_ query: String, in snippets: [DeveloperSnippet]) -> [(result: LauncherResult, score: Int)] {
        guard !snippets.isEmpty, query.utf8.count <= 512 else { return [] }
        let terms = LauncherAppIndex.words(query)
        let joined = terms.joined()
        guard joined.count >= 2 else { return [] }
        return Array(snippets.compactMap { snippet -> (result: LauncherResult, score: Int)? in
            let words = LauncherAppIndex.words(snippet.name)
            let name = words.joined()
            let score: Int
            if name == joined { score = 12_500 }
            else if name.hasPrefix(joined) { score = 9_400 }
            else if terms.allSatisfy({ term in words.contains { $0.hasPrefix(term) } }) { score = 7_100 }
            else { return nil }
            return (.snippet(snippet), score)
        }.sorted { $0.score > $1.score }.prefix(limit))
    }
}

/// Names are normalized once per inventory, not on every key press.
struct LauncherAppIndex {
    private struct Entry {
        let app: AppShortcut
        let words: [String]
        let name: String

        init(_ app: AppShortcut) {
            self.app = app
            words = LauncherAppIndex.words(app.name)
            name = words.joined()
        }

        func score(_ terms: [String], joined: String, hasSelection: Bool) -> Int? {
            // A same-named tool (Calculator) wins when there is input to work on.
            if name == joined { return hasSelection ? 9_900 : 14_000 }
            if name.hasPrefix(joined) { return hasSelection ? 9_500 : 10_200 }
            if terms.allSatisfy({ term in words.contains { $0.hasPrefix(term) } }) { return 7_200 }
            // Match initials and abbreviations such as "am" and "vscode".
            if joined.count >= 2, words.count > 1 {
                var rest = joined[...]
                for word in words {
                    guard let first = rest.first, word.first == first else { continue }
                    if word.hasPrefix(rest) { return 6_200 }
                    rest = rest.dropFirst()
                }
            }
            if joined.count >= 2 && terms.allSatisfy({ name.contains($0) }) { return 4_800 }
            return nil
        }
    }

    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    private let entries: [Entry]
    let runningIDs: Set<String>

    init(installed: [AppShortcut] = [], running: [AppShortcut] = [], saved: [AppShortcut] = []) {
        runningIDs = Set(running.map(\.id))
        entries = AppShortcutCatalog.rows(installed: installed, running: running, saved: saved,
                                          query: "", filter: .all).map(Entry.init)
    }

    func matches(_ query: String, hasSelection: Bool) -> [(result: LauncherResult, score: Int)] {
        guard !entries.isEmpty, query.utf8.count <= 512 else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = Self.words(trimmed.lowercased().hasSuffix(".app") ? String(trimmed.dropLast(4)) : trimmed)
        guard !terms.isEmpty else { return [] }
        let joined = terms.joined()
        return entries.compactMap { entry in
            guard let score = entry.score(terms, joined: joined, hasSelection: hasSelection) else { return nil }
            return (.application(entry.app), score + (runningIDs.contains(entry.app.id) ? 20 : 0))
        }
    }
}

/// Reuse the last scan across palette invocations. A slow scan never holds
/// up the search field. Running apps and custom paths refresh on every open.
@MainActor
final class LauncherAppCatalog {
    private var installed: [AppShortcut] = []
    private var lastScan: TimeInterval?
    private var scan: Task<[AppShortcut], Never>?
    private let discover: () async -> [AppShortcut]

    init(discover: @escaping () async -> [AppShortcut] = { await AppShortcutCatalog.discover() }) {
        self.discover = discover
    }

    func refreshIfNeeded() -> Task<[AppShortcut], Never>? {
        if let scan { return scan }
        if let lastScan, ProcessInfo.processInfo.systemUptime - lastScan < 30 { return nil }
        let task = Task { [weak self, discover] in
            let apps = await discover()
            self?.installed = apps
            self?.lastScan = ProcessInfo.processInfo.systemUptime
            self?.scan = nil
            return apps
        }
        scan = task
        return task
    }

    func attach(to model: LauncherModel, saved: [AppShortcut], keepFocus: @escaping () -> Bool) -> Task<Void, Never>? {
        let running = AppShortcutCatalog.runningApplications()
        model.setApps(LauncherAppIndex(installed: installed, running: running, saved: saved))
        guard let scan = refreshIfNeeded() else { return nil }
        return Task { [weak model] in
            let apps = await scan.value
            guard !Task.isCancelled, let model else { return }
            model.setApps(LauncherAppIndex(installed: apps, running: running, saved: saved), keepFocus: keepFocus())
        }
    }
}
