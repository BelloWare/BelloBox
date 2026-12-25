import SwiftUI

struct LauncherView: View {
    @ObservedObject var model: LauncherModel
    @ObservedObject private var closedTools = ClosedTools.shared
    var onSearchReady: (LauncherSearchTextField) -> Void
    var onCopilotFieldReady: (LauncherSearchTextField) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            search
            if model.context.hasText || model.contextMessage != nil { selectionContext }
            Divider().opacity(0.6)
            HStack {
                Text(model.query.isEmpty ? (model.suggestions.isEmpty ? "Your tools" : "Suggested for your selection") : "Results")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(BoxTheme.secondaryText)
                Spacer()
                Text("\(model.results.count)").font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
            }.padding(.horizontal, 18).frame(height: 25)
            commandList
            Divider().opacity(0.6)
            footer
        }
        .workspaceBackground(role: .popup).tint(BoxTheme.accent).accentColor(BoxTheme.accentFill)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.12), lineWidth: 1))
    }

    private var search: some View {
        HStack(spacing: 13) {
            Image(systemName: "magnifyingglass").font(.system(size: 18, weight: .medium)).foregroundStyle(BoxTheme.secondaryText)
            LauncherSearchField(text: $model.query, onMove: model.move, onSubmit: model.openSelected,
                onEscape: model.onClose, onReady: onSearchReady).frame(height: 26)
            if !model.query.isEmpty {
                Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
            keycap("esc")
        }.padding(.horizontal, 20).frame(height: 64)
    }

    private var selectionContext: some View {
        HStack(spacing: 10) {
            Image(systemName: model.context.exceedsLimit ? "text.badge.minus" : "text.alignleft")
                .font(.system(size: 12)).foregroundStyle(BoxTheme.secondaryText)
                .frame(width: 26, height: 26).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                if let message = model.contextMessage {
                    Text(message).font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText)
                } else if model.context.exceedsLimit {
                    Text("Selection exceeds 500 KB").font(.system(size: 11, weight: .medium))
                    Text("Select a smaller passage. Tools will open with an empty input.")
                        .font(.system(size: 10)).foregroundStyle(BoxTheme.secondaryText)
                } else {
                    HStack(spacing: 5) {
                        Text(model.selection.appName ?? "Selected text")
                        Text("·").foregroundStyle(.tertiary)
                        Text("\(model.context.characterCount.formatted()) \(model.context.characterCount == 1 ? "character" : "characters")")
                    }.font(.system(size: 10, weight: .medium)).foregroundStyle(BoxTheme.secondaryText)
                    Text(model.context.preview).font(.system(size: 11)).lineLimit(1).truncationMode(.tail).foregroundStyle(BoxTheme.secondaryText)
                }
            }
            Spacer(minLength: 6)
            Button(action: model.clearSelection) { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                .buttonStyle(.plain).foregroundStyle(BoxTheme.secondaryText).help("Clear selected text").accessibilityLabel("Clear selected text")
        }.padding(.horizontal, 18).padding(.bottom, 8).frame(height: 48)
    }

    private var commandList: some View {
        ScrollViewReader { reader in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    if model.results.isEmpty {
                        VStack(spacing: 7) {
                            Text("No matching apps or tools").font(.system(size: 13, weight: .medium))
                            Text("Try an app name, JSON, diff, or capture.").font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText)
                            Button("Clear search") { model.query = "" }.buttonStyle(ToolLinkButtonStyle()).font(.system(size: 11))
                        }.frame(maxWidth: .infinity).frame(height: 118)
                    }
                    ForEach(model.results) { result in
                        switch result {
                        case .answer(let answer):
                            LauncherAnswerRow(answer: answer, selected: model.selectedID == result.id) { model.copy(answer) }
                                .id(result.id)
                        case .action(let action):
                            LauncherActionRow(result: action, selected: model.selectedID == result.id) { model.perform(action) }
                                .id(result.id)
                        case .snippet(let snippet):
                            LauncherSnippetRow(snippet: snippet, ready: model.isReady(snippet),
                                               selected: model.selectedID == result.id) { model.use(snippet) }
                                .id(result.id)
                        case .application(let app):
                            LauncherAppRow(app: app, selected: model.selectedID == result.id,
                                           running: model.isRunning(app)) { model.onOpenApp(app) }
                                .id(result.id)
                        case .tool(let command):
                            let expanded = model.expandedCommand == command
                            LauncherCommandRow(command: command, selected: model.selectedID == command.id,
                                favorite: model.favorites.contains(command.id), bestMatch: model.bestMatch == command,
                                expanded: expanded, preview: expanded ? model.expandedPreview : nil,
                                session: expanded ? model.expandedSession : nil,
                                previewHeight: model.expandedPreviewHeight,
                                hostWindow: model.hostWindow,
                                onOpen: { model.open(command) },
                                onLaunch: { customize in model.open(command, customize: customize) },
                                onFavorite: { model.toggleFavorite(command) },
                                onOpenSettings: { model.open(.settings) },
                                onFocusSearch: model.onFocusSearch,
                                onCopilotFieldReady: onCopilotFieldReady)
                                .id(result.id)
                        }
                    }
                }.padding(.horizontal, 8).padding(.vertical, 6)
            }
            .onChange(of: model.selectedID) { id in
                if let id { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { reader.scrollTo(id) } }
            }
        }
    }

    private func pasteLabel(_ action: LauncherModel.PasteAction) -> String {
        switch action { case .replaceSelection: return "Replace"; case .insert(_, let app): return "Insert in \(app.prefix(24))" }
    }
    private var openLabel: String {
        if case .application(let app) = model.selectedResult {
            return model.isRunning(app) ? "Bring to Front" : "Open App"
        }
        if case .answer = model.selectedResult { return "Copy" }
        if case .action(let action) = model.selectedResult { return action.canCopy ? "Copy" : "Open" }
        if case .snippet(let snippet) = model.selectedResult { return model.isReady(snippet) ? "Copy" : "Fill In" }
        return "Open"
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button { model.useClipboard() } label: {
                Label("Use Clipboard", systemImage: "doc.on.clipboard").font(.system(size: 11))
            }.buttonStyle(.plain).foregroundStyle(BoxTheme.secondaryText).help("Use clipboard text as input")
            if let closed = closedTools.latest {
                Divider().frame(height: 12).padding(.horizontal, 3)
                Button { model.onReopenClosed() } label: {
                    Label("Reopen \(closed.title)", systemImage: "arrow.uturn.backward").font(.system(size: 11)).lineLimit(1)
                }.buttonStyle(.plain).foregroundStyle(BoxTheme.secondaryText).help("Go on where you left it (⇧⌘T)")
            }
            Spacer()
            if model.featuresClock, model.query.isEmpty {
                keycap("←"); keycap("→")
                Text("Time").font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText)
                    .help("← → move 15 minutes, ⌥ moves an hour, ⇧ moves a day")
                Divider().frame(height: 12).padding(.horizontal, 3)
            }
            if let action = model.pasteAction {
                Text(pasteLabel(action)).font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText).lineLimit(1)
                    .help(pasteLabel(action) == "Replace" ? "Replace the selected text with the result" : "Type the result at the cursor")
                keycap("⌘↵")
                Divider().frame(height: 12).padding(.horizontal, 3)
            }
            keycap("↑"); keycap("↓")
            Text("Navigate").font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText)
            Divider().frame(height: 12).padding(.horizontal, 3)
            Text(openLabel).font(.system(size: 11, weight: .medium)).foregroundStyle(BoxTheme.secondaryText)
            keycap("↵")
        }.padding(.horizontal, 16).frame(height: 41)
            .background(ChromeSurface())
    }
    private func keycap(_ key: String) -> some View {
        Text(key).font(.system(size: 10, weight: .medium)).foregroundStyle(BoxTheme.secondaryText)
            .padding(.horizontal, 5).frame(height: 19)
            .background(BoxTheme.fill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// One command. The focused row is the expanded one: it shows the command's
/// interactive preview under its title, so arrowing through the list tries
/// each tool on the selection without opening anything.
private struct LauncherCommandRow: View {
    let command: LauncherCommand
    let selected: Bool
    let favorite: Bool
    /// The top interpretation of the selection; labelled, whether or not focused.
    let bestMatch: Bool
    let expanded: Bool
    let preview: LauncherPreview?
    let session: LauncherInteractivePreview?
    let previewHeight: CGFloat
    let hostWindow: () -> NSWindow?
    let onOpen: () -> Void
    let onLaunch: ((inout LauncherCommandContext) -> Void) -> Void
    let onFavorite: () -> Void
    let onOpenSettings: () -> Void
    let onFocusSearch: () -> Void
    let onCopilotFieldReady: (LauncherSearchTextField) -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
          HStack(spacing: 8) {
            Button(action: onOpen) {
                HStack(spacing: 11) {
                    ToolBadge(symbol: command.symbol, size: 27)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(command.title).font(.system(size: 13, weight: .medium))
                        Text(command.subtitle).font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText)
                    }.lineLimit(1)
                    Spacer(minLength: 12)
                    if bestMatch {
                        Text("Best match").font(.system(size: 10, weight: .medium)).foregroundStyle(BoxTheme.accent)
                            .padding(.horizontal, 7).frame(height: 18)
                            .background(BoxTheme.accent.opacity(0.12), in: Capsule())
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(command.subtitle).accessibilityIdentifier("command_\(command.id)")
                .accessibilityLabel(command.title).accessibilityHint(command.subtitle)
                .accessibilityValue((selected ? "Selected" : "Not selected") + (expanded ? ". " + accessibilityPreview : ""))
            Button(action: onFavorite) {
                Image(systemName: favorite ? "star.fill" : "star").font(.system(size: 10))
                    .foregroundStyle(favorite ? BoxTheme.secondaryText : BoxTheme.secondaryText.opacity(0.6))
                    .opacity(favorite || selected || hovered ? 1 : 0)
                    .frame(width: 24, height: 28).contentShape(Rectangle())
            }.buttonStyle(.plain).help(favorite ? "Remove favorite" : "Add favorite")
                .accessibilityLabel("\(favorite ? "Unfavorite" : "Favorite") \(command.title)")
          }.padding(.horizontal, 10).frame(height: 42)
          if expanded {
              // Interactive: the preview's controls own their input. Enter still opens.
              // A group, so the preview's own controls keep their labels and identifiers.
              LauncherInteractivePreviewView(command: command, session: session, preview: preview, height: previewHeight,
                  hostWindow: hostWindow, onOpen: onOpen, onLaunch: onLaunch, onOpenSettings: onOpenSettings,
                  onFocusSearch: onFocusSearch, onCopilotFieldReady: onCopilotFieldReady)
                  .accessibilityElement(children: .contain)
                  .accessibilityLabel("\(command.title) preview")
                  .accessibilityIdentifier("launcherPreview_\(command.id)")
          }
        }
        .background {
            if selected || hovered {
                ToolSurface(role: selected ? .card : .control)
                    .clipShape(RoundedRectangle(cornerRadius: expanded ? 12 : 8))
            }
        }
        .overlay(RoundedRectangle(cornerRadius: expanded ? 12 : 8).strokeBorder(expanded ? BoxTheme.separator : .clear))
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: selected)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
    }
    /// The session's current state; the original selection's summary only
    /// stands in while there is no session (an oversized selection's notice).
    private var accessibilityPreview: String {
        if let session { return session.accessibilitySummary }
        return preview?.accessibilitySummary ?? "Preparing preview"
    }
}

/// The worked-out result of what was typed. Return or a click copies it.
private struct LauncherAnswerRow: View {
    let answer: LauncherQuickAnswer
    let selected: Bool
    let onCopy: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: onCopy) {
            HStack(spacing: 11) {
                if case .color(let color) = answer.kind {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: color.alpha))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(BoxTheme.separator))
                        .frame(width: 27, height: 27).accessibilityHidden(true)
                } else {
                    ToolBadge(symbol: answer.symbol, size: 27)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(answer.text).font(.system(size: 15, weight: .semibold)).monospacedDigit()
                    Text(answer.detail).font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText)
                }.lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Label("Copy", systemImage: "doc.on.doc").font(.system(size: 11, weight: .medium))
                    .foregroundStyle(BoxTheme.accent).opacity(selected || hovered ? 1 : 0)
            }
            .padding(.horizontal, 10).frame(height: 42)
            .background {
                if selected || hovered {
                    ToolSurface(role: selected ? .card : .control).clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? BoxTheme.separator : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Copy \(answer.text)")
        .accessibilityIdentifier("launcherAnswer")
        .accessibilityLabel("\(answer.detail) \(answer.text)").accessibilityHint("Copies the answer")
        .accessibilityValue(selected ? "Selected" : "Not selected")
        .onHover { hovered = $0 }
    }
}

/// A step done right in the palette, showing the result it would copy.
private struct LauncherActionRow: View {
    let result: LauncherActionResult
    let selected: Bool
    let onUse: () -> Void
    @State private var hovered = false

    private var headline: String {
        guard let output = result.output else { return result.action.title }
        // Only what fits on a line; a break shows as ⏎.
        let start = output.unicodeScalars.prefix(400)
        return String(String.UnicodeScalarView(start)).replacingOccurrences(of: "\r\n", with: " ⏎ ").replacingOccurrences(of: "\n", with: " ⏎ ")
    }
    private var detail: String {
        guard let output = result.output else { return result.detail }
        let lines = TextStats.lines(output)
        return lines > 1 ? "\(result.detail) · \(counted(lines, "line"))" : result.detail
    }

    var body: some View {
        Button(action: onUse) {
            HStack(spacing: 11) {
                ToolBadge(symbol: result.action.symbol, size: 27)
                VStack(alignment: .leading, spacing: 1) {
                    Text(headline).font(.system(size: 13, weight: .medium, design: result.output == nil ? .default : .monospaced))
                    Text(detail).font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText)
                }.lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                Label(result.canCopy ? "Copy" : "Open", systemImage: result.canCopy ? "doc.on.doc" : "arrow.up.forward.square")
                    .font(.system(size: 11, weight: .medium)).fixedSize()
                    .foregroundStyle(BoxTheme.accent).opacity(selected || hovered ? 1 : 0)
            }
            .padding(.horizontal, 10).frame(height: 42)
            .background {
                if selected || hovered {
                    ToolSurface(role: selected ? .card : .control).clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? BoxTheme.separator : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(result.canCopy ? "Copy the result" : "Open \(result.action.tool.title)")
        .accessibilityIdentifier("launcherAction_\(result.action.id)")
        .accessibilityLabel(result.output == nil ? "\(result.action.title). \(detail)" : "\(detail): \(headline)")
        .accessibilityHint(result.canCopy ? "Copies the result" : "Opens the tool")
        .accessibilityValue(selected ? "Selected" : "Not selected")
        .onHover { hovered = $0 }
    }
}

/// A saved snippet found by name.
private struct LauncherSnippetRow: View {
    let snippet: DeveloperSnippet
    let ready: Bool
    let selected: Bool
    let onUse: () -> Void
    @State private var hovered = false

    private var summary: String {
        let line = snippet.template.prefix(400).split(whereSeparator: \.isNewline).first.map { String($0.prefix(160)) } ?? ""
        return "Snippet · " + line
    }

    var body: some View {
        Button(action: onUse) {
            HStack(spacing: 11) {
                ToolBadge(symbol: LauncherCommand.snippets.symbol, size: 27)
                VStack(alignment: .leading, spacing: 1) {
                    Text(snippet.name).font(.system(size: 13, weight: .medium))
                    Text(summary).font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText)
                }.lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                Label(ready ? "Copy" : "Fill In", systemImage: ready ? "doc.on.doc" : "square.and.pencil")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(BoxTheme.accent).opacity(selected || hovered ? 1 : 0)
            }
            .padding(.horizontal, 10).frame(height: 42)
            .background {
                if selected || hovered {
                    ToolSurface(role: selected ? .card : .control).clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? BoxTheme.separator : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(ready ? "Copy this snippet" : "Fill in this snippet's fields")
        .accessibilityIdentifier("launcherSnippet")
        .accessibilityLabel("Snippet \(snippet.name)").accessibilityHint(ready ? "Copies the text" : "Opens the snippet to fill in its fields")
        .accessibilityValue(selected ? "Selected" : "Not selected")
        .onHover { hovered = $0 }
    }
}

private struct LauncherAppRow: View {
    let app: AppShortcut
    let selected: Bool
    let running: Bool
    let onOpen: () -> Void
    @State private var icon: NSImage?
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 11) {
                Group {
                    if let icon { Image(nsImage: icon).resizable() }
                    else { Image(systemName: "app").resizable() }
                }.frame(width: 27, height: 27).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name).font(.system(size: 13, weight: .medium))
                    Text(running ? "Application · Running" : "Application").font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText)
                }.lineLimit(1)
                Spacer(minLength: 8)
                if running {
                    Label("Running", systemImage: "circle.fill")
                        .labelStyle(.iconOnly).font(.system(size: 6)).foregroundStyle(BoxTheme.success)
                }
                Image(systemName: "return").font(.system(size: 11, weight: .medium))
                    .foregroundStyle(BoxTheme.accent).frame(width: 24).opacity(selected ? 1 : 0)
            }
            .padding(.horizontal, 10).frame(height: 42)
            .background {
                if selected || hovered {
                    ToolSurface(role: selected ? .card : .control).clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? BoxTheme.separator : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(app.path)
        .accessibilityIdentifier("launcherApp_\(app.id)")
        .accessibilityLabel("\(app.name), application")
        .accessibilityValue(selected ? "Selected" : "Not selected")
        .accessibilityHint(running ? "Bring to front" : "Open application")
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: selected)
        .task(id: app.path) { icon = NSWorkspace.shared.icon(forFile: app.path) }
    }
}
