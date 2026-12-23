import AppKit
import SwiftUI

enum HomeCategory: String, CaseIterable, Identifiable {
    case overview = "Overview", developer = "Developer", capture = "Capture", text = "Text & AI"
    var id: Self { self }
    var symbol: String {
        switch self { case .overview: return "square.grid.2x2"; case .developer: return "curlybraces"; case .capture: return "camera.viewfinder"; case .text: return "text.alignleft" }
    }
    var commands: [LauncherCommand] {
        switch self {
        case .overview: return [.screenshot, .recording, .ai, .transcribe, .screenText, .worldClock, .json, .textTools, .qr, .snippets, .compare]
        case .developer: return LauncherCommand.allCases.filter(\.isDeveloperTool)
        case .capture: return [.screenshot, .screenText, .scrollCapture, .recording, .videoToGIF, .transcribe]
        case .text: return [.ai, .transcribe, .textTools, .qr, .worldClock, .snippets, .compare]
        }
    }
    var subtitle: String {
        switch self {
        case .overview: return "Your most used tools"
        case .developer: return "Everything here runs on this Mac. Only HTTP sends a request, when you press Send."
        case .capture: return "Screenshots, recordings, and captions"
        case .text: return "Write, transform, and share text"
        }
    }
}

struct MainView: View {
    @ObservedObject var settings: AppSettings
    var canCheckForUpdates: Bool
    var onOpenSettings: () -> Void
    var onOpenGuide: () -> Void
    var onOpenLauncher: () -> Void
    var onCapture: () -> Void
    var onScrollCapture: () -> Void
    var onRecord: () -> Void
    var onOpenQR: () -> Void
    var onOpenTextTools: () -> Void
    var onOpenWorldClock: () -> Void
    var onCheckForUpdates: () -> Void
    var onOpenTool: (LauncherCommand) -> Void = { _ in }
    /// Categories requested from outside (the palette's Home preview).
    @ObservedObject var navigation: WindowNavigation<HomeCategory> = WindowNavigation()
    var keyboard = HomeKeyboard()

    @StateObject private var shelf = HomeShelf()
    @State private var category: HomeCategory = .overview
    @State private var query = ""
    /// The result Return opens; the arrows move it.
    @State private var highlighted = 0
    @State private var movedByArrows = false
    @State private var gridWidth: CGFloat = 0
    @State private var toolGroup: AdditionalUtilityKind.Group?
    @State private var trusted = AccessibilityService.isTrusted
    @FocusState private var searchFocused: Bool
    private let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    private static let startTools: [LauncherCommand] = [.screenshot, .recording, .ai, .transcribe]

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(BoxTheme.separator).frame(width: 1)
            VStack(spacing: 0) {
                searchField.padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 16)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            if isSearching { searchResults } else { page }
                        }.padding(.horizontal, 24).padding(.bottom, 24).clearScrollerTrack()
                            .background(GeometryReader { geometry in
                                Color.clear.onAppear { gridWidth = geometry.size.width - 48 }
                                    .onChange(of: geometry.size.width) { gridWidth = $0 - 48 }
                            })
                    }.id(isSearching ? "search" : category.rawValue)
                        .onChange(of: highlighted) { index in
                            guard isSearching, matches.indices.contains(index) else { return }
                            proxy.scrollTo(matches[index].id)
                        }
                }
            }
        }
        .workspaceBackground().buttonStyle(SecondaryButtonStyle()).tint(BoxTheme.accent).accentColor(BoxTheme.accentFill)
        .windowSurfacePreferences(settings)
        .frame(minWidth: 900, minHeight: 640)
        .onReceive(timer) { _ in
            let now = AccessibilityService.isTrusted
            if now != trusted { trusted = now }
        }
        .onAppear {
            if let requested = navigation.requested { category = requested }
            searchFocused = true
            keyboard.onMove = moveHighlight
        }
        .onChange(of: query) { _ in highlighted = 0; movedByArrows = false }
        .onReceive(navigation.$requested) { requested in if let requested { show(requested) } }
    }

    // MARK: Pages

    @ViewBuilder private var page: some View {
        if !trusted { permissionNotice }
        switch category {
        case .overview: overview
        case .developer: developer
        case .capture, .text:
            pageHeading
            toolGrid(category.commands)
        }
    }

    @ViewBuilder private var overview: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            ForEach(Self.startTools) { command in
                HomeStartTile(command: command) { open(command) }.accessibilityIdentifier(accessibilityID(command))
            }
        }
        // The four actions above already cover these; never list a tool twice.
        let favorites = shelf.favorites.filter { !Self.startTools.contains($0) }
        let recents = Array(shelf.recents.filter { !Self.startTools.contains($0) }.prefix(3))
        if !favorites.isEmpty {
            section("Favorites") { toolGrid(favorites) }
        }
        if !recents.isEmpty {
            section("Recent") { toolGrid(recents) }
        }
        let shown = Set(Self.startTools + favorites + recents)
        let others = HomeCategory.overview.commands.filter { !shown.contains($0) }
        if !others.isEmpty {
            section("More tools") { toolGrid(others) }
        }
        selectionTip
    }

    @ViewBuilder private var developer: some View {
        VStack(alignment: .leading, spacing: 14) {
            pageHeading
            HomeGroupBar(selection: $toolGroup)
        }
        ForEach([AdditionalUtilityKind.Group.data, .text, .math, .design, .security].filter { toolGroup == nil || toolGroup == $0 }, id: \.self) { group in
            section(group.rawValue) { toolGrid(DeveloperToolBrowser.commands(query: "", group: group)) }
        }
    }

    private var pageHeading: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(category.rawValue).font(.system(size: 22, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Text(category.subtitle).font(.system(size: 12)).foregroundStyle(BoxTheme.secondaryText)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func toolGrid(_ commands: [LauncherCommand], enterOpens: LauncherCommand? = nil) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10)], spacing: 10) {
            ForEach(commands) { command in
                HomeToolCard(command: command, favorite: shelf.isFavorite(command),
                             enterHint: command == enterOpens,
                             onFavorite: { shelf.toggleFavorite(command) }) { open(command) }
                    .accessibilityIdentifier(accessibilityID(command))
            }
        }
    }

    // MARK: Search

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var matches: [LauncherCommand] {
        LauncherCommand.search(query, input: "", favorites: shelf.favoriteIDs, recents: shelf.recentIDs)
            .filter { $0 != .home }
    }

    private var highlightedMatch: LauncherCommand? {
        let found = matches
        return found.indices.contains(highlighted) ? found[highlighted] : found.first
    }

    /// Rows for ↑ and ↓. ← and → belong to the text until an arrow has moved into the results.
    private func moveHighlight(_ move: HomeKeyboard.Move) -> Bool {
        guard isSearching else { return false }
        let count = matches.count, columns = max(1, Int((gridWidth + 10) / 230))
        guard count > 0 else { return false }
        let step: Int
        switch move {
        case .down: step = columns
        case .up: step = -columns
        case .left, .right:
            guard movedByArrows else { return false }
            step = move == .left ? -1 : 1
        }
        if movedByArrows || step > 0 {
            var target = highlighted + step
            // Down from the last full row still reaches a shorter one below it.
            if move == .down, target >= count, highlighted / columns < (count - 1) / columns { target = count - 1 }
            if (0..<count).contains(target) { highlighted = target }
            // Back on the first row, ← and → edit the text again.
            movedByArrows = !(move == .up && highlighted < columns && target < 0)
        }
        return true
    }

    @ViewBuilder private var searchResults: some View {
        let found = matches
        if found.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.system(size: 24)).foregroundStyle(BoxTheme.secondaryText)
                Text("No tools match “\(query)”").font(.system(size: 14, weight: .medium))
                HStack(spacing: 8) {
                    Button("Clear search") { query = "" }
                    Button("Search apps instead") { onOpenLauncher() }
                }
            }.frame(maxWidth: .infinity).padding(.vertical, 60)
        } else {
            section(found.count == 1 ? "1 tool" : "\(found.count) tools") { toolGrid(found, enterOpens: highlightedMatch) }
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .medium)).foregroundStyle(BoxTheme.secondaryText)
            TextField("Search \(LauncherCommand.allCases.count) tools", text: $query)
                .textFieldStyle(.plain).font(.system(size: 14)).disableAutocorrection(true).focused($searchFocused)
                .accessibilityLabel("Search tools").accessibilityIdentifier("homeSearchField")
                .onSubmit { if isSearching, let match = highlightedMatch { open(match) } }
                .onExitCommand { query = "" }
            if !query.isEmpty {
                Button { query = ""; searchFocused = true } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(BoxTheme.secondaryText).accessibilityLabel("Clear search")
            }
            Button(action: onOpenLauncher) {
                HStack(spacing: 6) {
                    Text("Apps and tools").font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText)
                    ShortcutBadge(text: "⌘K")
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).keyboardShortcut("k", modifiers: .command)
                .help("Open the command palette" + (settings.globalHotkeyEnabled ? ", from any app with \(settings.globalHotkey.displayString)" : ""))
                .accessibilityLabel("Search apps and tools").accessibilityIdentifier("mainLauncherButton")
        }
        .padding(.leading, 14).padding(.trailing, 10).frame(height: 42)
        .toolSurface(.input, cornerRadius: 10)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(searchFocused ? BoxTheme.accent.opacity(0.55) : BoxTheme.separator))
        .background {
            Button("") { searchFocused = true }.keyboardShortcut("f", modifiers: .command)
                .buttonStyle(.plain).opacity(0).accessibilityHidden(true)
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                AppBrandIcon(size: 30)
                Text("Bello Box").font(.system(size: 14, weight: .semibold))
            }.padding(.top, 12).padding(.bottom, 16).padding(.horizontal, 18)
            ForEach(Array(HomeCategory.allCases.enumerated()), id: \.element.id) { index, item in
                let selected = category == item && !isSearching
                Button { show(item) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.symbol).frame(width: 20)
                        Text(item.rawValue).font(.system(size: 13, weight: selected ? .semibold : .medium))
                        Spacer()
                    }
                }.buttonStyle(SidebarItemStyle(selected: selected)).padding(.horizontal, 10)
                    .accessibilityValue(selected ? "Selected" : "Not selected")
                    .accessibilityIdentifier("homeCategory_\(item.id)")
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                    .help("\(item.rawValue) (⌘\(index + 1))")
            }
            Spacer(minLength: 20)
            VStack(alignment: .leading, spacing: 9) {
                status(trusted ? "Selection tools ready" : "Selection access needed", ok: trusted)
                status(settings.isConfigured ? "AI connected" : "AI not set up", ok: settings.isConfigured)
            }.padding(.horizontal, 20).padding(.bottom, 12)
            sidebarAction("Settings", symbol: "gearshape", action: onOpenSettings)
            sidebarAction("Setup guide", symbol: "questionmark.circle", action: onOpenGuide)
            if canCheckForUpdates { sidebarAction("Check for updates", symbol: "arrow.triangle.2.circlepath", action: onCheckForUpdates) }
            Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                .font(.system(size: 10)).foregroundStyle(BoxTheme.secondaryText).padding(.horizontal, 20).padding(.vertical, 12)
        }.frame(width: BoxTheme.sidebarWidth).background(ChromeSurface())
    }
    private func status(_ title: String, ok: Bool) -> some View {
        HStack(spacing: 8) {
            Circle().fill(ok ? BoxTheme.success : BoxTheme.warning).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(title).font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText)
        }
    }
    private func sidebarAction(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 20)
                Text(title).font(.system(size: 12))
                Spacer()
            }
        }.buttonStyle(SidebarItemStyle()).padding(.horizontal, 10)
    }

    private var selectionTip: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "cursorarrow.rays")
            Text(settings.globalHotkeyEnabled
                 ? "Select text in any app and press \(settings.globalHotkey.displayString) for tools that fit it."
                 : "Turn on the command palette shortcut in Settings to open your tools from any app.")
                .fixedSize(horizontal: false, vertical: true)
        }.font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText)
    }
    private var permissionNotice: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.open").foregroundStyle(BoxTheme.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text("Connect to your selection").font(.system(size: 12, weight: .semibold))
                Text("Allow Accessibility to read and replace selected text. You can use the other tools now.")
                    .font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText)
            }
            Spacer()
            Button("Allow access") { AccessibilityService.requestPermissionPrompt(); AccessibilityService.openAccessibilitySettings() }
                .buttonStyle(SecondaryButtonStyle())
        }.padding(14).surfaceCard()
    }

    // MARK: Actions

    private func show(_ requested: HomeCategory) {
        query = ""
        category = requested
    }
    private func accessibilityID(_ command: LauncherCommand) -> String {
        switch command {
        case .screenshot: return "mainScreenshotButton"
        case .scrollCapture: return "mainScrollButton"
        case .recording: return "mainRecordingButton"
        case .videoToGIF: return "mainVideoToGIFButton"
        case .worldClock: return "mainWorldClockButton"
        case .qr: return "mainQRButton"
        case .textTools: return "mainTextToolsButton"
        default: return "homeTool_\(command.id)"
        }
    }
    private func open(_ command: LauncherCommand) {
        switch command {
        case .screenshot: onCapture()
        case .scrollCapture: onScrollCapture()
        case .recording: onRecord()
        case .worldClock: onOpenWorldClock()
        case .qr: onOpenQR()
        case .textTools: onOpenTextTools()
        default: onOpenTool(command)
        }
    }
}

enum DeveloperToolBrowser {
    static func group(for command: LauncherCommand) -> AdditionalUtilityKind.Group {
        if let tool = command.additionalTool { return tool.group }
        switch command {
        case .json, .convert: return .data
        case .time, .cron, .generate: return .math
        case .url, .http, .jwt: return .security
        default: return .text
        }
    }
    static func commands(query: String, group: AdditionalUtilityKind.Group?) -> [LauncherCommand] {
        LauncherCommand.search(query, input: "", favorites: [], recents: []).filter {
            $0.isDeveloperTool && (group == nil || self.group(for: $0) == group)
        }
    }
}
