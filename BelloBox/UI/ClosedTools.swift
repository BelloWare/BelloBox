import AppKit
import Combine

/// Tools closed with something in them (typed text, an answer) can be opened
/// again where they were left. Kept in memory only, never written anywhere.
@MainActor
final class ClosedTools: ObservableObject {
    struct Item {
        let title: String
        let reopen: () -> Void
    }
    static let shared = ClosedTools()
    static let limit = 5
    @Published private(set) var items: [Item] = []

    var latest: Item? { items.last }

    /// `replacesSame` keeps one item of this kind, for screenshots: their images are large.
    func add(_ title: String, replacesSame: Bool = false, reopen: @escaping () -> Void) {
        items = (items.filter { !replacesSame || $0.title != title } + [Item(title: title, reopen: reopen)]).suffix(Self.limit)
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
