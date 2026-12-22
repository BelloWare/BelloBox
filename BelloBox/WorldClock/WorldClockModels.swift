import Foundation

enum MeetingTimeQuality: Int, CaseIterable, Comparable {
    case poor
    case extended
    case working

    static func < (lhs: MeetingTimeQuality, rhs: MeetingTimeQuality) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var label: String {
        switch self {
        case .working: return "Working hours"
        case .extended: return "Outside core hours"
        case .poor: return "Late night / early morning"
        }
    }

    static func at(_ date: Date, in timeZone: TimeZone) -> MeetingTimeQuality {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.hour, .minute], from: date)
        let minuteOfDay = (components.hour ?? 0) * 60 + (components.minute ?? 0)

        switch minuteOfDay {
        case (9 * 60)..<(17 * 60):
            return .working
        case (7 * 60)..<(9 * 60), (17 * 60)..<(21 * 60):
            return .extended
        default:
            return .poor
        }
    }

    static func combined(at date: Date, timeZones: [TimeZone]) -> MeetingTimeQuality {
        guard !timeZones.isEmpty else { return .poor }
        let qualities = timeZones.map { at(date, in: $0) }
        if qualities.allSatisfy({ $0 == .working }) { return .working }
        if qualities.contains(.poor) { return .poor }
        return .extended
    }
}

struct WorldClockTimeline: Equatable {
    let anchorTimeZone: TimeZone
    let start: Date
    let end: Date

    init(containing date: Date, anchorTimeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = anchorTimeZone
        let start = calendar.startOfDay(for: date)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else {
            preconditionFailure("A Gregorian calendar day must have a successor")
        }

        self.anchorTimeZone = anchorTimeZone
        self.start = start
        self.end = end
    }

    var duration: TimeInterval { end.timeIntervalSince(start) }

    func date(at offset: TimeInterval) -> Date {
        start.addingTimeInterval(min(max(offset, 0), duration))
    }

    func offset(for date: Date) -> TimeInterval {
        min(max(date.timeIntervalSince(start), 0), duration)
    }

    func moving(byDays dayDelta: Int, preservingLocalTimeOf date: Date) -> (timeline: WorldClockTimeline, date: Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = anchorTimeZone
        guard let targetDay = calendar.date(byAdding: .day, value: dayDelta, to: start) else {
            preconditionFailure("A Gregorian calendar day must be movable")
        }

        let targetTimeline = WorldClockTimeline(containing: targetDay, anchorTimeZone: anchorTimeZone)
        let time = calendar.dateComponents([.hour, .minute, .second], from: date)
        let matching = DateComponents(hour: time.hour, minute: time.minute, second: time.second)
        let searchStart = targetTimeline.start.addingTimeInterval(-1)
        let targetDate = calendar.nextDate(
            after: searchStart,
            matching: matching,
            matchingPolicy: .nextTime,
            repeatedTimePolicy: .first,
            direction: .forward
        ) ?? targetTimeline.start

        return (targetTimeline, min(targetDate, targetTimeline.end))
    }
}

struct WorldClockZoneOption: Identifiable, Equatable {
    let id: String
    let name: String
    let region: String
    fileprivate let searchTerms: String

    var subtitle: String {
        region.isEmpty ? id : "\(region) · \(id)"
    }
}

enum WorldClockZoneCatalog {
    private static let suggestedIDs = [
        "UTC",
        "America/Los_Angeles",
        "America/New_York",
        "Europe/London",
        "Europe/Berlin",
        "Asia/Singapore",
        "Asia/Tokyo",
        "Asia/Kolkata",
        "Australia/Sydney",
    ]

    private static let preferredNames: [String: String] = [
        "America/Chicago": "Chicago",
        "America/Denver": "Denver",
        "America/Los_Angeles": "Los Angeles",
        "America/New_York": "New York",
        "America/Sao_Paulo": "Sao Paulo",
        "America/Toronto": "Toronto",
        "America/Vancouver": "Vancouver",
        "Asia/Dubai": "Dubai",
        "Asia/Hong_Kong": "Hong Kong",
        "Asia/Kolkata": "India",
        "Asia/Seoul": "Seoul",
        "Asia/Shanghai": "Shanghai",
        "Asia/Singapore": "Singapore",
        "Asia/Tokyo": "Tokyo",
        "Australia/Sydney": "Sydney",
        "Europe/Berlin": "Berlin",
        "Europe/London": "London",
        "Europe/Paris": "Paris",
        "Pacific/Auckland": "Auckland",
        "UTC": "UTC",
    ]

    /// Large cities without a zone of their own, countries, and abbreviations.
    /// Commas separate the names, so a single place can be matched exactly.
    private static let aliases: [String: String] = [
        "America/Los_Angeles": "san francisco, bay area, seattle, san diego, las vegas, silicon valley, california, pacific time, pacific, pst, pdt",
        "America/New_York": "boston, washington, washington dc, miami, atlanta, philadelphia, nyc, eastern time, eastern, est, edt",
        "America/Chicago": "dallas, houston, austin, texas, central time, central, cst, cdt",
        "America/Denver": "salt lake city, mountain time, mountain, mst, mdt",
        "America/Toronto": "ottawa, montreal",
        "America/Sao_Paulo": "são paulo, rio de janeiro, brasilia",
        "Asia/Dubai": "abu dhabi, uae",
        "Asia/Ho_Chi_Minh": "hanoi, saigon, vietnam",
        "Asia/Hong_Kong": "hkt",
        "Asia/Jakarta": "indonesia",
        "Asia/Kolkata": "bengaluru, bangalore, mumbai, delhi, new delhi, chennai, hyderabad, india, ist",
        "Asia/Seoul": "korea, south korea, kst",
        "Asia/Shanghai": "beijing, shenzhen, guangzhou, hangzhou, chengdu, china, cst",
        "Asia/Singapore": "sgt",
        "Asia/Taipei": "taiwan",
        "Asia/Tokyo": "osaka, kyoto, japan, jst",
        "Australia/Sydney": "canberra, aest, aedt",
        "Europe/Amsterdam": "netherlands",
        "Europe/Berlin": "munich, frankfurt, hamburg, cologne, germany, cet, cest",
        "Europe/London": "uk, britain, england, scotland, edinburgh, manchester, gmt, bst",
        "Europe/Madrid": "barcelona, spain",
        "Europe/Paris": "lyon, france",
        "Europe/Rome": "milan, italy",
        "Europe/Zurich": "geneva, switzerland",
        "Pacific/Auckland": "wellington, new zealand",
        "UTC": "gmt, universal, coordinated",
    ]

    private static let abbreviations: Set<String> = [
        "pst", "pdt", "est", "edt", "cdt", "mst", "mdt", "dc", "nyc", "uae", "ist", "kst", "sgt", "jst", "hkt", "aest", "aedt", "cet", "cest", "uk", "bst"
    ]

    static let all: [WorldClockZoneOption] = {
        var identifiers = TimeZone.knownTimeZoneIdentifiers
        if TimeZone(identifier: "UTC") != nil, !identifiers.contains("UTC") {
            identifiers.append("UTC")
        }

        return identifiers.map(option(for:)).sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }()

    static func option(for identifier: String) -> WorldClockZoneOption {
        let components = identifier.split(separator: "/").map(String.init)
        let fallbackName = (components.last ?? identifier).replacingOccurrences(of: "_", with: " ")
        let region = components.dropLast().joined(separator: " / ").replacingOccurrences(of: "_", with: " ")
        let name = preferredNames[identifier] ?? fallbackName
        let searchTerms = [name, region, identifier, aliases[identifier] ?? ""]
            .joined(separator: " ")
            .lowercased()
        return WorldClockZoneOption(id: identifier, name: name, region: region, searchTerms: searchTerms)
    }

    /// The one zone a place name stands for, or nothing when it is unknown or
    /// ambiguous. Unlike `search`, part of a name is not enough.
    static func zone(named place: String) -> WorldClockZoneOption? {
        func plain(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let place = plain(place.trimmingCharacters(in: .whitespacesAndNewlines))
        guard place.count >= 2 else { return nil }
        // GMT also names London, which leaves it in summer.
        if ["utc", "gmt"].contains(place) { return option(for: "UTC") }
        if let named = all.first(where: { plain($0.name) == place }) { return named }
        let matches = aliases.filter { plain($0.value).components(separatedBy: ", ").contains(place) }
        guard matches.count == 1, let identifier = matches.first?.key else { return nil }
        // Someone asking for Seattle should read Seattle, not Los Angeles.
        let name = place.split(separator: " ").map { abbreviations.contains(String($0)) ? $0.uppercased() : $0.capitalized }.joined(separator: " ")
        let zone = option(for: identifier)
        return WorldClockZoneOption(id: zone.id, name: name, region: zone.region, searchTerms: zone.searchTerms)
    }

    static func search(_ query: String, excluding excludedIDs: Set<String>, limit: Int = 10) -> [WorldClockZoneOption] {
        let words = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)

        if words.isEmpty {
            let optionsByID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
            return suggestedIDs
                .compactMap { optionsByID[$0] }
                .filter { !excludedIDs.contains($0.id) }
                .prefix(max(0, limit))
                .map { $0 }
        }

        let matches = all.lazy.filter { option in
            !excludedIDs.contains(option.id)
                && words.allSatisfy { option.searchTerms.contains($0) }
        }
        return Array(matches.prefix(max(0, limit)))
    }

    static func validIdentifiers(_ identifiers: [String]) -> [String] {
        var seen = Set<String>()
        return identifiers.filter { identifier in
            TimeZone(identifier: identifier) != nil && seen.insert(identifier).inserted
        }
    }

    static func defaultIdentifiers(current: TimeZone = .current) -> [String] {
        let candidates = [current.identifier, "UTC"]
        let valid = validIdentifiers(candidates)
        return valid.isEmpty ? ["UTC"] : valid
    }
}

struct WorldClockPreferencesStore {
    private enum Keys {
        static let zoneIDs = "worldClock.zoneIDs"
        static let anchorZoneID = "worldClock.anchorZoneID"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadZoneIDs(current: TimeZone = .current) -> [String] {
        let stored = defaults.stringArray(forKey: Keys.zoneIDs) ?? []
        let valid = WorldClockZoneCatalog.validIdentifiers(stored)
        return valid.isEmpty ? WorldClockZoneCatalog.defaultIdentifiers(current: current) : valid
    }

    func loadAnchorZoneID(validZoneIDs: [String]) -> String {
        if let stored = defaults.string(forKey: Keys.anchorZoneID), validZoneIDs.contains(stored) {
            return stored
        }
        return validZoneIDs.first ?? "UTC"
    }

    func save(zoneIDs: [String], anchorZoneID: String) {
        defaults.set(zoneIDs, forKey: Keys.zoneIDs)
        defaults.set(anchorZoneID, forKey: Keys.anchorZoneID)
    }
}

#if DEBUG
extension WorldClockPreferencesStore {
    /// Isolated sample locations for reviews, from
    /// BELLOBOX_E2E_WORLD_CLOCK_ZONES="Asia/Singapore,Europe/London". The
    /// suite is reset on every launch so it never leaks into real defaults.
    static func e2eFixture(environment: [String: String] = ProcessInfo.processInfo.environment) -> WorldClockPreferencesStore? {
        guard let raw = environment["BELLOBOX_E2E_WORLD_CLOCK_ZONES"] else { return nil }
        let ids = WorldClockZoneCatalog.validIdentifiers(raw.components(separatedBy: ","))
        guard let first = ids.first, let defaults = UserDefaults(suiteName: "BelloBox.WorldClockPreview") else { return nil }
        defaults.removePersistentDomain(forName: "BelloBox.WorldClockPreview")
        let store = WorldClockPreferencesStore(defaults: defaults)
        store.save(zoneIDs: ids, anchorZoneID: first)
        return store
    }
}
#endif
