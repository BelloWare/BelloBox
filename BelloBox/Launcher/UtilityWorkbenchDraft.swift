import AppKit

/// Everything a developer tool lets someone enter. One value, so a change the
/// app makes for them (Clear, Paste, Example, Use as Input, Load Snippet…) can
/// be taken back as a whole with ⌘Z.
struct UtilityWorkbenchDraft: Equatable {
    var input = "", secondInput = ""
    var options: [String: String] = [:]
    var regexPattern = "", replacement = ""
    var zoneID = ""
    var epochUnit = EpochUnit.automatic
    var fromFormat = DataFormat.json, toFormat = DataFormat.yaml
    var snippetID: UUID?
    var snippetName = ""
    var snippetValues: [String: String] = [:]
    var url: URLInspection?
    var request = HTTPRequestDraft()
}

extension UtilityWorkbenchModel {
    var draft: UtilityWorkbenchDraft {
        UtilityWorkbenchDraft(input: input, secondInput: secondInput, options: utilityOptions, regexPattern: regexPattern,
                              replacement: replacement, zoneID: zoneID,
                              epochUnit: epochUnit, fromFormat: fromFormat, toFormat: toFormat, snippetID: snippetID,
                              snippetName: snippetName, snippetValues: snippetValues, url: urlDraft, request: request)
    }

    /// Makes a change on the user's behalf that one ⌘Z takes back, with every
    /// option it touched. Typing keeps the editors' own undo; both share the
    /// window's history, in the order they happened.
    func edit(_ name: String, _ change: () -> Void) {
        if let window = hostWindow() { NativeTextInputs.commitTyping(in: window) }
        let before = draft
        change()
        guard draft != before, let window = hostWindow(), let undo = window.undoManager else { return }
        NativeTextInputs.adoptBoundText(in: window)
        remember(before, as: name, in: undo)
    }

    private func remember(_ before: UtilityWorkbenchDraft, as name: String, in undo: UndoManager) {
        undo.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                let now = model.draft
                model.restore(before)
                if let window = model.hostWindow() { NativeTextInputs.adoptBoundText(in: window) }
                model.remember(now, as: name, in: undo)
            }
        }
        undo.setActionName(name)
    }

    /// Changes only what differs: writing the input starts a new calculation,
    /// which would drop edits made in the URL or request fields.
    private func restore(_ draft: UtilityWorkbenchDraft) {
        if secondInput != draft.secondInput { secondInput = draft.secondInput }
        if regexPattern != draft.regexPattern { regexPattern = draft.regexPattern }
        if replacement != draft.replacement { replacement = draft.replacement }
        if zoneID != draft.zoneID { zoneID = draft.zoneID }
        if epochUnit != draft.epochUnit { epochUnit = draft.epochUnit }
        if fromFormat != draft.fromFormat { fromFormat = draft.fromFormat }
        if toFormat != draft.toFormat { toFormat = draft.toFormat }
        if snippetID != draft.snippetID { snippetID = draft.snippetID }
        if snippetName != draft.snippetName { snippetName = draft.snippetName }
        if snippetValues != draft.snippetValues { snippetValues = draft.snippetValues }
        if !input.utf8.elementsEqual(draft.input.utf8) { input = draft.input }
        // After the input: a written unit ("5 km") may have moved the menu.
        if utilityOptions != draft.options { utilityOptions = draft.options }
        restoreFields(url: draft.url, request: draft.request)
    }
}

/// The native editors and fields in a window hold their own copy of the text
/// they are bound to, and SwiftUI refreshes it a moment later. Undo needs it at
/// once: the next ⌘Z may belong to typing done before the change.
@MainActor
enum NativeTextInputs {
    /// Before a button changes something: what was typed so far is its own step.
    static func commitTyping(in window: NSWindow) {
        // A field's shared editor has the field as its delegate, which the compiler takes for impossible.
        guard let editor = window.firstResponder as? NSTextView,
              let field = editor.delegate as AnyObject? as? LauncherSearchTextField else { return }
        (field.delegate as? LauncherSearchField.Coordinator)?.commitTyping(in: field)
    }
    static func adoptBoundText(in window: NSWindow) {
        guard let root = window.contentView else { return }
        visit(root)
    }
    private static func visit(_ view: NSView) {
        if let editor = view as? LiteralTextView { (editor.delegate as? LiteralTextEditor.Coordinator)?.adoptBoundText(in: editor); return }
        if let field = view as? LauncherSearchTextField { (field.delegate as? LauncherSearchField.Coordinator)?.adoptBoundText(in: field); return }
        view.subviews.forEach(visit)
    }
}
