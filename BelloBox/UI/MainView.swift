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
        case .overview: return [.screenshot, .recording, .worldClock, .json, .textTools, .qr, .ai, .snippets, .compare]
        case .developer: return LauncherCommand.allCases.filter(\.isDeveloperTool)
        case .capture: return [.screenshot, .scrollCapture, .recording, .videoToGIF, .transcribe]
        case .text: return [.ai, .transcribe, .textTools, .qr, .worldClock, .snippets, .compare]
        }
    }
    var subtitle: String {
        switch self {
        case .overview: return "A focused space for the things you do every day."
        case .developer: return "Inspect, transform, and build. Your tools stay close."
        case .capture: return "Capture a moment, a longer page, or the whole workflow."
        case .text: return "Give words, ideas, and time a little more structure."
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

    @State private var category: HomeCategory = .overview
    @State private var toolQuery = ""
    @State private var toolGroup: AdditionalUtilityKind.Group?
    @State private var newToolsOnly = false
    @State private var trusted = AccessibilityService.isTrusted
    private let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    searchButton
                    if !trusted { permissionNotice }
                    ToolSectionHeading(title: category == .overview ? "Quick access" : "\(category.rawValue) tools",
                                       detail: "\(category.commands.count) tools")
                    if category == .developer {
                        developerFilters
                        ForEach([AdditionalUtilityKind.Group.data, .text, .math, .design, .security], id: \.self) { group in
                            let commands = filteredTools.filter { DeveloperToolBrowser.group(for: $0) == group }
                            if !commands.isEmpty {
                                ToolSectionHeading(title: group.rawValue, detail: "\(commands.count) tools")
                                toolGrid(commands)
                            }
                        }
                        if filteredTools.isEmpty {
                            VStack(spacing: 12) {
                                Image(systemName: "magnifyingglass").font(.system(size: 24)).foregroundStyle(BoxTheme.secondaryText)
                                Text("No tools match these filters").font(.system(size: 14, weight: .medium))
                                Button("Clear filters") { toolQuery = ""; toolGroup = nil; newToolsOnly = false }
                            }.frame(maxWidth: .infinity).padding(30).surfaceCard()
                        }
                    } else { toolGrid(category.commands) }
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "cursorarrow.rays").foregroundStyle(BoxTheme.accent)
                        Text(settings.globalHotkeyEnabled
                             ? "Select text in another app, then press \(settings.globalHotkey.displayString) for tools that fit your selection."
                             : "Enable the command palette shortcut in Settings to open your tools from any app.")
                            .font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(14).surfaceCard()
                }.padding(24)
            }.id(category)
        }
        .workspaceBackground().buttonStyle(SecondaryButtonStyle()).tint(BoxTheme.accent).accentColor(BoxTheme.accentFill)
        .windowSurfacePreferences(settings)
        .frame(minWidth: 900, minHeight: 640)
        .onReceive(timer) { _ in trusted = AccessibilityService.isTrusted }
        .onAppear { if let requested = navigation.requested { category = requested } }
        .onReceive(navigation.$requested) { requested in if let requested { category = requested } }
    }

    private func toolGrid(_ commands: [LauncherCommand]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 12)], spacing: 12) {
            ForEach(commands) { command in homeTool(command) }
        }
    }
    private var filteredTools: [LauncherCommand] { DeveloperToolBrowser.commands(query: toolQuery, group: toolGroup, newOnly: newToolsOnly) }
    private var developerFilters: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(BoxTheme.secondaryText)
                    TextField("Find a developer tool…", text: $toolQuery).textFieldStyle(.plain)
                        .disableAutocorrection(true).accessibilityLabel("Filter developer tools")
                        .onSubmit { if filteredTools.count == 1, let command = filteredTools.first { open(command) } }
                    if !toolQuery.isEmpty { Button { toolQuery = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(BoxTheme.secondaryText).accessibilityLabel("Clear tool filter") }
                }.padding(10).toolSurface(.input, cornerRadius: 9)
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(BoxTheme.separator))
                Menu {
                    Button("All groups") { toolGroup = nil }
                    ForEach(AdditionalUtilityKind.Group.allCases, id: \.self) { group in Button(group.rawValue) { toolGroup = group } }
                } label: { Text(toolGroup?.rawValue ?? "All groups") }
                    .menuStyle(.borderlessButton).fixedSize().padding(10).toolSurface(.input, cornerRadius: 9)
                    .accessibilityLabel("Tool group").accessibilityValue(toolGroup?.rawValue ?? "All groups")
            }
            HStack(spacing: 10) {
                Toggle("New in 0.0.74", isOn: $newToolsOnly).toggleStyle(.checkbox)
                Spacer()
                Text("\(filteredTools.count) tools · Enter opens a single match").foregroundStyle(BoxTheme.secondaryText)
            }.font(.system(size: 11))
        }
    }
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                AppBrandIcon(size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bello Box").font(.system(size: 15, weight: .semibold))
                    Text("Your workspace").font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText)
                }
            }.padding(.vertical, 22).padding(.horizontal, 16)
            ForEach(Array(HomeCategory.allCases.enumerated()), id: \.element.id) { index, item in
                Button { category = item } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.symbol).frame(width: 20)
                        Text(item.rawValue).font(.system(size: 13, weight: category == item ? .semibold : .medium))
                        Spacer()
                    }
                }.buttonStyle(SidebarItemStyle(selected: category == item)).padding(.horizontal, 10)
                    .accessibilityValue(category == item ? "Selected" : "Not selected")
                    .accessibilityIdentifier("homeCategory_\(item.id)")
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
            Spacer(minLength: 20)
            VStack(alignment: .leading, spacing: 12) {
                Label(trusted ? "Selection tools ready" : "Selection access needed", systemImage: trusted ? "checkmark.shield" : "lock")
                    .foregroundStyle(trusted ? BoxTheme.teal : .secondary)
                Label(settings.isConfigured ? "AI connected" : "AI is optional", systemImage: "sparkles").foregroundStyle(BoxTheme.secondaryText)
            }.font(.system(size: 11)).padding(18)
            Divider().padding(.horizontal, 16)
            sidebarAction("Settings", symbol: "gearshape", action: onOpenSettings)
            sidebarAction("Setup guide", symbol: "questionmark.circle", action: onOpenGuide)
            if canCheckForUpdates { sidebarAction("Check for updates", symbol: "arrow.triangle.2.circlepath", action: onCheckForUpdates) }
            Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                .font(.system(size: 10)).foregroundStyle(.tertiary).padding(18)
        }.frame(width: BoxTheme.sidebarWidth).background(ChromeSurface())
    }
    private func sidebarAction(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol).font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading) }
            .buttonStyle(SidebarItemStyle()).padding(.horizontal, 10)
    }
    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(category == .overview ? "Everything within reach." : category.rawValue)
                .font(.system(size: 28, weight: .semibold)).tracking(-0.6)
            Text(category.subtitle).font(.system(size: 12)).foregroundStyle(BoxTheme.secondaryText)
        }
    }
    private var searchButton: some View {
        Button(action: onOpenLauncher) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundStyle(BoxTheme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Search all tools and commands").font(.system(size: 13, weight: .medium))
                    Text("\(LauncherCommand.allCases.count) commands. One place to start.").font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText)
                }
                Spacer()
                ShortcutBadge(text: settings.globalHotkeyEnabled ? settings.globalHotkey.displayString : "Open")
            }.padding(16)
        }.buttonStyle(ToolCardButtonStyle()).accessibilityIdentifier("mainLauncherButton")
            .keyboardShortcut("k", modifiers: .command).help("Search all tools (⌘K)")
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
    private func homeTool(_ command: LauncherCommand) -> some View {
        HomeToolCard(command: command) { open(command) }.accessibilityIdentifier(accessibilityID(command))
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

private struct HomeToolCard: View {
    let command: LauncherCommand
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ToolBadge(symbol: command.symbol, size: 36)
                VStack(alignment: .leading, spacing: 5) {
                    Text(command.title).font(.system(size: 13, weight: .semibold)).lineLimit(2).frame(height: 32, alignment: .topLeading)
                    Text(command.subtitle).font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText).lineLimit(2)
                        .frame(height: 30, alignment: .topLeading)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(hovered ? BoxTheme.accent : BoxTheme.secondaryText.opacity(0.45))
            }.padding(14)
        }.buttonStyle(ToolCardButtonStyle())
            .onHover { hovered = $0 }.help(command.subtitle)
            .accessibilityLabel(command.title).accessibilityHint(command.subtitle)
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
    static func commands(query: String, group: AdditionalUtilityKind.Group?, newOnly: Bool) -> [LauncherCommand] {
        LauncherCommand.search(query, input: "", favorites: [], recents: []).filter {
            $0.isDeveloperTool && (group == nil || self.group(for: $0) == group) && (!newOnly || $0.additionalTool?.extendedDefinition != nil)
        }
    }
}
