import AppKit
import Combine
import SwiftUI

/// Favorites and recent tools as Home shows them. The palette owns the stored
/// lists; Home follows them and can change favorites.
@MainActor
final class HomeShelf: ObservableObject {
    @Published private(set) var favoriteIDs: Set<String> = []
    @Published private(set) var recentIDs: [String] = []
    private let defaults: UserDefaults
    private var observer: AnyCancellable?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reload()
        observer = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: defaults)
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.reload() }
    }

    /// Catalog order, so a card never moves when another one is added.
    var favorites: [LauncherCommand] { LauncherCommand.allCases.filter { favoriteIDs.contains($0.id) } }
    /// The latest tools that are not already shown as favorites.
    var recents: [LauncherCommand] {
        recentIDs.compactMap(LauncherCommand.init(rawValue:))
            .filter { !favoriteIDs.contains($0.id) && $0.family != .app }
    }
    func isFavorite(_ command: LauncherCommand) -> Bool { favoriteIDs.contains(command.id) }

    func toggleFavorite(_ command: LauncherCommand) {
        var ids = LauncherStoredLists.favorites(in: defaults)
        if ids.remove(command.id) == nil { ids.insert(command.id) }
        LauncherStoredLists.save(favorites: ids, in: defaults)
        reload()
    }

    /// Defaults change for many reasons; publish only real differences.
    func reload() {
        let favorites = LauncherStoredLists.favorites(in: defaults), recents = LauncherStoredLists.recents(in: defaults)
        if favorites != favoriteIDs { favoriteIDs = favorites }
        if recents != recentIDs { recentIDs = recents }
    }
}

/// One of the four large actions at the top of Overview.
struct HomeStartTile: View {
    let command: LauncherCommand
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 14) {
                ToolBadge(symbol: command.symbol, size: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text(command.shortTitle).font(.system(size: 14, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    Text(detail).font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }.buttonStyle(ToolCardButtonStyle())
            .help(command.subtitle).accessibilityLabel(command.title).accessibilityHint(command.subtitle)
    }

    private var detail: String {
        switch command {
        case .screenshot: return "Area, window, or screen"
        case .recording: return "Movie or GIF"
        case .ai: return "Rewrite, explain, ask"
        case .transcribe: return "Speech to text"
        default: return command.subtitle
        }
    }
}

struct HomeToolCard: View {
    let command: LauncherCommand
    let favorite: Bool
    var enterHint = false
    let onFavorite: () -> Void
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 11) {
                ToolBadge(symbol: command.symbol, size: 32)
                VStack(alignment: .leading, spacing: 3) {
                    Text(command.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
                        .padding(.trailing, hovered || enterHint ? 20 : 0)
                    Text(command.subtitle).font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText)
                        .lineLimit(2).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(12).frame(maxHeight: .infinity, alignment: .top)
        }.buttonStyle(ToolCardButtonStyle())
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(BoxTheme.accent.opacity(enterHint ? 0.6 : 0)).allowsHitTesting(false))
            .accessibilityLabel(command.title).accessibilityHint(command.subtitle)
            .overlay(alignment: .topTrailing) { corner }
            .onHover { hovered = $0 }.help(command.subtitle)
    }

    @ViewBuilder private var corner: some View {
        if enterHint, !hovered {
            ShortcutBadge(text: "↵").padding(8).allowsHitTesting(false).accessibilityHidden(true)
        } else {
            Button(action: onFavorite) {
                Image(systemName: favorite ? "star.fill" : "star").font(.system(size: 11))
                    .foregroundStyle(BoxTheme.secondaryText).frame(width: 26, height: 26).contentShape(Rectangle())
            }.buttonStyle(.plain).padding(5)
                // Kept in the tree while hidden, so VoiceOver can always reach it.
                .opacity(hovered ? 1 : 0)
                .help(favorite ? "Remove from Favorites" : "Add to Favorites")
                .accessibilityLabel("\(favorite ? "Unfavorite" : "Favorite") \(command.title)")
        }
    }
}

/// One-click filter for the developer tools' task groups.
struct HomeGroupBar: View {
    @Binding var selection: AdditionalUtilityKind.Group?

    var body: some View {
        // Two short rows in a narrow window; names are never cut off.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { chips([nil, .data, .text, .math, .design, .security]) }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) { chips([nil, .data, .text]) }
                HStack(spacing: 6) { chips([.math, .design, .security]) }
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Tool group")
    }

    private func chips(_ groups: [AdditionalUtilityKind.Group?]) -> some View {
        ForEach(groups, id: \.self) { chip($0?.rawValue ?? "All", group: $0) }
    }

    private func chip(_ title: String, group: AdditionalUtilityKind.Group?) -> some View {
        let selected = selection == group
        return Button { selection = group } label: {
            Text(title).font(.system(size: 12, weight: selected ? .semibold : .medium)).lineLimit(1)
                .foregroundStyle(selected ? BoxTheme.accent : BoxTheme.primaryText)
                .padding(.horizontal, 11).frame(height: 27)
                .background(selected ? BoxTheme.accent.opacity(0.12) : BoxTheme.fill, in: Capsule())
                .contentShape(Capsule())
        }.buttonStyle(.plain)
            .accessibilityValue(selected ? "Selected" : "Not selected")
            .accessibilityIdentifier("homeGroup_\(group?.rawValue ?? "All")")
    }
}
