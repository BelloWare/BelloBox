import SwiftUI

struct WorldClockView: View {
    @ObservedObject var viewModel: WorldClockViewModel
    var onOpenSettings: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingZonePicker = false
    @State private var showingCopilot = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    timelineSection
                    locationsSection
                }
                .padding(16)
            }
            .accessibilityIdentifier("worldClockLocationList")
            Divider()
            footer
        }
        .frame(minWidth: 640, minHeight: 500)
        .workspaceBackground().buttonStyle(SecondaryButtonStyle()).tint(BoxTheme.accent).accentColor(BoxTheme.accentFill)
        .onReceive(timer) { viewModel.refreshCurrentTime($0) }
        .sheet(isPresented: $showingZonePicker) {
            WorldClockZonePicker(viewModel: viewModel) { showingZonePicker = false }
        }
        .onChange(of: showingCopilot) { visible in
            // Hiding the panel stops an in-flight request; the transcript stays
            // for this window session and is dropped when the window closes.
            if !visible { viewModel.cancelAI() }
        }
        .onAppear {
            if viewModel.copilot.hasTranscript || !viewModel.copilot.trimmedDraft.isEmpty { showingCopilot = true }
        }
        .onChange(of: viewModel.copilotRevealRequest) { _ in showingCopilot = true }
    }

    private var header: some View {
        HStack(spacing: 12) {
            ToolBadge(symbol: LauncherCommand.worldClock.symbol, size: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text("World Clock").font(.system(size: 20, weight: .semibold))
                Text("One moment. Every time zone.").font(.caption).foregroundStyle(BoxTheme.secondaryText)
            }
            Spacer()
            Label(viewModel.isFollowingNow ? "Live time" : "Planning", systemImage: viewModel.isFollowingNow ? "dot.radiowaves.left.and.right" : "calendar")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(viewModel.isFollowingNow ? BoxTheme.success : BoxTheme.accent)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background { ToolSurface(role: .control).clipShape(Capsule()) }
                .accessibilityIdentifier("worldClockTimeMode")
            Button("Now", action: viewModel.goToNow)
                .buttonStyle(SecondaryButtonStyle())
                .keyboardShortcut("n", modifiers: .command)
                .help("Return to live time (⌘N)")
        }
        .padding(16)
    }

    private var timelineSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Label("Meeting planner", systemImage: "calendar.badge.clock")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Menu {
                    ForEach(viewModel.zonePresentations) { zone in
                        Button { viewModel.setAnchorZone(zone.id) } label: {
                            if zone.isAnchor { Label(zone.name, systemImage: "checkmark") }
                            else { Text(zone.name) }
                        }
                    }
                } label: {
                    Label("Reference: \(viewModel.anchorName)", systemImage: "mappin.and.ellipse")
                        .font(.caption)
                }
                .toolMenuStyle().fixedSize()
                .help("The date and timeline use this location")
            }

            HStack(spacing: 10) {
                clockIconButton("chevron.left", label: "Previous day") { viewModel.moveDay(by: -1) }
                DatePicker("Date", selection: Binding(
                    get: { viewModel.timeline.start }, set: { viewModel.selectDay(containing: $0) }
                ), displayedComponents: .date)
                .labelsHidden().environment(\.timeZone, viewModel.anchorTimeZone)
                .accessibilityIdentifier("worldClockDatePicker")
                clockIconButton("chevron.right", label: "Next day") { viewModel.moveDay(by: 1) }
                Divider().frame(height: 22).padding(.horizontal, 3)
                DatePicker("Time", selection: Binding(
                    get: { viewModel.selectedInstant }, set: { viewModel.focus(on: $0) }
                ), displayedComponents: .hourAndMinute)
                .environment(\.timeZone, viewModel.anchorTimeZone).fixedSize()
                .accessibilityIdentifier("worldClockExactTime")
                Spacer(minLength: 8)
                Button("Best Time") { viewModel.goToBestTime() }.buttonStyle(SecondaryButtonStyle())
                    .help("Go to the hour of this day that suits your locations best (⌘B)")
                    .keyboardShortcut("b", modifiers: .command)
                    .accessibilityIdentifier("worldClockBestTime")
                QualityBadge(quality: viewModel.selectedMeetingQuality)
                    .help("Combined availability across all locations; based on local hours")
            }

            VStack(spacing: 8) {
                MeetingTimelineView(qualities: viewModel.timelineQualities, offset: Binding(
                    get: { viewModel.selectedOffset }, set: { viewModel.selectedOffset = $0 }
                ), duration: viewModel.timeline.duration, step: viewModel.timelineStep,
                    onOverflow: { steps in viewModel.nudge(by: steps) })
                .frame(height: 20)
                .help("Drag to pick a time, or scroll sideways to move in 15-minute steps")
                // The native slider below exposes the same value with keyboard support.
                .accessibilityHidden(true)
                Slider(value: Binding(
                    get: { viewModel.selectedOffset }, set: { viewModel.selectedOffset = $0 }
                ), in: 0...viewModel.timeline.duration, step: viewModel.timelineStep)
                .accessibilityLabel("Meeting time")
                .accessibilityValue(viewModel.selectedTimeTitle)
                .accessibilityIdentifier("worldClockTimeSlider")
                HStack {
                    Text(viewModel.dayStartLabel)
                    Spacer()
                    ForEach([MeetingTimeQuality.working, .extended, .poor], id: \.self) { quality in
                        Label(quality.shortLabel, systemImage: quality.symbol)
                            .foregroundStyle(quality.color)
                    }
                    Spacer()
                    Text(viewModel.dayEndLabel)
                }
                .font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText)
            }
        }
        .padding(16).surfaceCard()
    }

    private var locationsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            ToolSectionHeading(title: "Your locations · \(viewModel.zoneIDs.count)", detail: "All times stay in sync")
            LazyVStack(spacing: 8) {
                ForEach(viewModel.zonePresentations) { zone in
                    WorldClockZoneRow(zone: zone, canRemove: viewModel.canRemoveZone,
                        onMakeAnchor: { viewModel.setAnchorZone(zone.id) },
                        onRemove: { viewModel.removeZone(zone.id) })
                }
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button { showingZonePicker = true } label: { Label("Add Location", systemImage: "plus") }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut("l", modifiers: .command)
                    .help("Add a location (⌘L)")
                    .accessibilityIdentifier("worldClockAddLocationButton")
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { showingCopilot.toggle() }
                } label: { Label(showingCopilot ? "Hide Copilot" : "Copilot", systemImage: "sparkles") }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut("j", modifiers: .command)
                    .accessibilityIdentifier("worldClockCopilotButton")
                    .help("Ask your configured AI provider about the selected time and locations (⌘J)")
                Spacer()
                if let message = viewModel.copyMessage {
                    Text(message).font(.caption).foregroundStyle(BoxTheme.secondaryText)
                }
                Button(action: viewModel.copyMeeting) { Label("Copy Times", systemImage: "doc.on.doc") }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .help("Copy the selected date and time for every location (⇧⌘C)")
            }
            if showingCopilot { copilotSection }
        }
        .padding(16).background(ChromeSurface())
        .background {
            Button("") { showingZonePicker = true }.keyboardShortcut("f", modifiers: .command)
                .buttonStyle(.plain).opacity(0).accessibilityHidden(true)
        }
    }

    private var copilotSection: some View {
        WorldClockCopilotView(
            session: viewModel.copilot,
            style: .planner,
            plan: viewModel.copilotPlan(for:),
            onApply: viewModel.applyCopilotPlan(_:from:),
            onOpenSettings: onOpenSettings,
            onEscape: { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { showingCopilot = false } },
            quickPrompts: Self.quickPrompts(for: viewModel)
        )
        .padding(12).toolSurface(.input, cornerRadius: 10)
    }

    static func quickPrompts(for viewModel: WorldClockViewModel) -> [String] {
        var prompts = ["Find a slot today that works for everyone", "Summarize this time for each location"]
        if let other = viewModel.zonePresentations.first(where: { !$0.isAnchor }) {
            prompts.append("Is this a good time in \(other.name)?")
        }
        return prompts
    }
}

private struct WorldClockZoneRow: View {
    let zone: WorldClockZonePresentation
    let canRemove: Bool
    let onMakeAnchor: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: zone.quality.symbol).font(.system(size: 17))
                .foregroundStyle(zone.quality.color).frame(width: 38, height: 38)
                .background(zone.quality.color.opacity(0.09), in: RoundedRectangle(cornerRadius: 11))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(zone.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    if zone.isAnchor {
                        Text("Reference").font(.system(size: 10, weight: .medium))
                            .foregroundStyle(BoxTheme.accent)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(BoxTheme.accentSoft, in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                Text(zone.zoneText).font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText)
            }
            Spacer(minLength: 6)
            QualityBadge(quality: zone.quality).frame(width: 96)
            VStack(alignment: .trailing, spacing: 4) {
                Text(zone.timeText).font(.system(size: 26, weight: .medium, design: .rounded)).monospacedDigit()
                HStack(spacing: 5) {
                    Text(zone.dateText)
                    if zone.dayDifference != 0 {
                        Text(zone.dayDifference > 0 ? "+\(zone.dayDifference)d" : "\(zone.dayDifference)d")
                            .foregroundStyle(BoxTheme.accent).fontWeight(.semibold)
                            .help("\(zone.dayDifference) calendar days from the reference location")
                    }
                }.font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText)
            }.frame(minWidth: 145, alignment: .trailing)
            clockIconButton(zone.isAnchor ? "mappin.circle.fill" : "mappin", label: "Use \(zone.name) as reference", action: onMakeAnchor)
                .foregroundStyle(zone.isAnchor ? BoxTheme.accent : .secondary).disabled(zone.isAnchor)
            clockIconButton("xmark", label: canRemove ? "Remove \(zone.name)" : "Keep at least one location", action: onRemove)
                .foregroundStyle(BoxTheme.secondaryText).disabled(!canRemove)
        }
        .padding(14).surfaceCard()
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(zone.isAnchor ? BoxTheme.accent.opacity(0.25) : .clear))
        .accessibilityElement(children: .contain)
    }
}

private struct WorldClockZonePicker: View {
    @ObservedObject var viewModel: WorldClockViewModel
    var onClose: () -> Void
    @State private var selectedID: String?

    private var results: [WorldClockZoneOption] { viewModel.searchResults }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ToolBadge(symbol: "globe", size: 32)
                Text("Add a location").font(.system(size: 16, weight: .semibold))
                Spacer()
                clockIconButton("xmark", label: "Cancel (Esc)", action: onClose)
            }.padding(16)
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(BoxTheme.secondaryText)
                LauncherSearchField(text: $viewModel.searchQuery, onMove: move, onSubmit: addSelected,
                    onEscape: onClose, onReady: { _ in }, placeholder: "Search city or time zone…",
                    accessibilityID: "worldClockZoneSearch", accessibilityLabel: "Search locations", fontSize: 16)
                    .frame(height: 26)
                if !viewModel.searchQuery.isEmpty {
                    Button { viewModel.searchQuery = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(BoxTheme.secondaryText) }
                        .buttonStyle(.plain).help("Clear search").accessibilityLabel("Clear search")
                }
            }.padding(12).toolSurface(.input, cornerRadius: 10).padding(.horizontal, 16)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        if results.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "globe").font(.title2).foregroundStyle(BoxTheme.teal)
                                Text("No matching locations").font(.headline)
                                Text("Try a nearby city or Asia/Tokyo. Locations already added are hidden.")
                                    .font(.caption).foregroundStyle(BoxTheme.secondaryText)
                            }.multilineTextAlignment(.center).padding(24)
                        }
                        ForEach(results) { option in
                            Button { selectedID = option.id; addSelected() } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(option.name).font(.system(size: 13, weight: .medium))
                                        Text(option.subtitle).font(.system(size: 11)).foregroundStyle(BoxTheme.secondaryText).lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: selectedID == option.id ? "return" : "plus").foregroundStyle(BoxTheme.accent)
                                }
                                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                .background(selectedID == option.id ? BoxTheme.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain).id(option.id)
                                .accessibilityValue(selectedID == option.id ? "Selected" : "Not selected")
                        }
                    }.padding(10)
                }.frame(height: 280)
                    .onChange(of: selectedID) { id in if let id { proxy.scrollTo(id, anchor: .center) } }
            }
            Divider()
            HStack(spacing: 8) {
                ShortcutBadge(text: "↑↓")
                Text("Navigate").font(.caption).foregroundStyle(BoxTheme.secondaryText)
                Spacer()
                Button("Cancel", action: onClose).buttonStyle(SecondaryButtonStyle())
                Button("Add Location", action: addSelected).buttonStyle(PrimaryButtonStyle()).disabled(selectedID == nil)
            }.padding(12).background(ChromeSurface())
        }
        .frame(width: 440).workspaceBackground(newWindow: true).buttonStyle(SecondaryButtonStyle()).tint(BoxTheme.accent).accentColor(BoxTheme.accentFill)
        .onAppear { viewModel.searchQuery = ""; selectedID = results.first?.id }
        .onChange(of: viewModel.searchQuery) { _ in selectedID = results.first?.id }
        .onExitCommand(perform: onClose)
    }

    private func move(_ direction: Int) {
        guard !results.isEmpty else { selectedID = nil; return }
        let current = results.firstIndex { $0.id == selectedID } ?? 0
        selectedID = results[(current + direction % results.count + results.count) % results.count].id
    }
    private func addSelected() {
        guard let selectedID, results.contains(where: { $0.id == selectedID }) else { return }
        viewModel.addZone(selectedID)
        onClose()
    }
}
