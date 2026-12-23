import AppKit
import Combine

/// Tools closed with something in them (typed text, an answer) can be opened
/// again where they were left. Kept in memory only, never written anywhere.
@MainActor
final class ClosedTools: ObservableObject {
    struct Item {
        let id = UUID()
        let title: String
        let reopen: () -> Void
    }
    static let shared = ClosedTools()
    static let limit = 5
    @Published private(set) var items: [Item] = []

    var latest: Item? { items.last }

    /// `replacesSame` keeps one item of this kind. Screenshots are also let go after a
    /// while: a full display takes tens of megabytes.
    func add(_ title: String, replacesSame: Bool = false, keepFor seconds: TimeInterval? = nil, reopen: @escaping () -> Void) {
        let item = Item(title: title, reopen: reopen)
        items = (items.filter { !replacesSame || $0.title != title } + [item]).suffix(Self.limit)
        guard let seconds else { return }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            self?.items.removeAll { $0.id == item.id }
        }
    }
    static let screenshotLifetime: TimeInterval = 600
    /// Requests and tokens can hold credentials: long enough to undo a slip, no longer.
    static let credentialLifetime: TimeInterval = 600
    static func lifetime(for command: LauncherCommand) -> TimeInterval? {
        [.http, .jwt, .hmac].contains(command) ? credentialLifetime : nil
    }

    func discardLatest() { _ = items.popLast() }

    /// The most recently closed one first, like reopening tabs in a browser.
    @discardableResult
    func reopenLatest() -> Bool {
        guard let item = items.popLast() else { return false }
        item.reopen()
        return true
    }
}
