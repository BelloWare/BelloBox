import Foundation

/// Date questions for the palette: "today + 30 days", "2 weeks ago",
/// "days until dec 25" and "2026-12-23 to 2027-01-15". Everything is counted in
/// calendar days, so a clock change never shifts a result: only today's date
/// depends on the zone, and the rest works in UTC, where every day has 24 hours.
struct LauncherDateAnswer {
    private let calendar: Calendar
    private let today: Date

    init(zone: TimeZone, now: Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = zone
        let local = calendar.dateComponents([.year, .month, .day], from: now)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        self.calendar = calendar
        today = calendar.date(from: local) ?? calendar.startOfDay(for: now)
    }

    func answer(_ query: String) -> LauncherQuickAnswer? {
        let text = query.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let amount = #"(\d{1,5}) ?(days?|weeks?|months?|years?)"#
        if let parts = LauncherQuickAnswer.match("^(.+?) ?([+-]) ?\(amount)$", text), let start = date(parts[0]) {
            return moved(from: start, by: parts[2], unit: parts[3], backwards: parts[1] == "-")
        }
        if let parts = LauncherQuickAnswer.match("^in \(amount)$", text) ?? LauncherQuickAnswer.match("^\(amount) from (?:now|today)$", text) {
            return moved(from: today, by: parts[0], unit: parts[1], backwards: false)
        }
        if let parts = LauncherQuickAnswer.match("^\(amount) ago$", text) {
            return moved(from: today, by: parts[0], unit: parts[1], backwards: true)
        }
        if let parts = LauncherQuickAnswer.match(#"^(?:how many )?days (until|till|to|since) (.+)$"#, text) {
            let since = parts[0] == "since"
            guard let target = date(parts[1], prefersPast: since), let days = days(from: today, to: target) else { return nil }
            let headline: String
            if since { headline = days <= 0 ? count(-days) : "in \(count(days))" } else { headline = days >= 0 ? count(days) : "\(count(-days)) ago" }
            return .init(kind: .date, text: headline, detail: [described(target), weeks(abs(days))].compactMap { $0 }.joined(separator: " · "))
        }
        if let parts = LauncherQuickAnswer.match(#"^(.+?) (?:to|until|-|–|→) (.+)$"#, text),
           let start = date(parts[0]), let end = date(parts[1]), let days = days(from: start, to: end) {
            return .init(kind: .date, text: count(abs(days)),
                         detail: ["\(iso(start)) to \(iso(end))", weeks(abs(days))].compactMap { $0 }.joined(separator: " · "))
        }
        return nil
    }

    // MARK: - Reading dates

    private func date(_ text: String, prefersPast: Bool = false) -> Date? {
        switch text {
        case "today", "now": return today
        case "tomorrow": return calendar.date(byAdding: .day, value: 1, to: today)
        case "yesterday": return calendar.date(byAdding: .day, value: -1, to: today)
        default: break
        }
        if let parts = LauncherQuickAnswer.match(#"^(\d{4})-(\d{2})-(\d{2})$"#, text)?.compactMap(Int.init), parts.count == 3 {
            return date(year: parts[0], month: parts[1], day: parts[2])
        }
        let named = LauncherQuickAnswer.match(#"^([a-z]{3,9}) (\d{1,2})(?:,? (\d{4}))?$"#, text)
            ?? LauncherQuickAnswer.match(#"^(\d{1,2}) ([a-z]{3,9})(?: (\d{4}))?$"#, text).map { [$0[1], $0[0], $0[2]] }
        guard let named, let month = Self.month(named[0]), let day = Int(named[1]) else { return nil }
        if let year = Int(named[2]) { return date(year: year, month: month, day: day) }
        // Without a year it is the next such day, or the last one for "since".
        // Eight years always contain a February 29.
        let thisYear = calendar.component(.year, from: today)
        return (0...8).lazy.compactMap { offset in
            self.date(year: thisYear + (prefersPast ? -offset : offset), month: month, day: day)
        }.first { prefersPast ? $0 <= today : $0 >= today }
    }

    /// `Calendar` would turn February 30 into March 2.
    private func date(year: Int, month: Int, day: Int) -> Date? {
        guard (1...9999).contains(year),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else { return nil }
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return parts.year == year && parts.month == month && parts.day == day ? date : nil
    }

    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]

    private static func month(_ name: String) -> Int? {
        months.firstIndex { $0 == name || $0.prefix(3) == name || (name == "sept" && $0 == "september") }.map { $0 + 1 }
    }

    // MARK: - Working them out

    private func moved(from start: Date, by amount: String, unit: String, backwards: Bool) -> LauncherQuickAnswer? {
        let components: [Character: Calendar.Component] = ["d": .day, "w": .weekOfYear, "m": .month, "y": .year]
        guard let value = Int(amount), let component = unit.first.flatMap({ components[$0] }),
              let result = calendar.date(byAdding: component, value: backwards ? -value : value, to: start),
              calendar.component(.era, from: result) == 1, calendar.component(.year, from: result) <= 9999,
              let days = days(from: start, to: result) else { return nil }
        let singular = unit.hasSuffix("s") ? String(unit.dropLast()) : unit
        let step = "\(value) \(singular)\(value == 1 ? "" : "s")"
        let anchor = start == today ? "today" : iso(start)
        // Months and years have no fixed length, so say what this one came to.
        let length = component == .day ? nil : count(abs(days))
        return .init(kind: .date, text: iso(result),
                     detail: ["\(weekday(result)), \(step) \(backwards ? "before" : "after") \(anchor)", length].compactMap { $0 }.joined(separator: " · "))
    }

    private func days(from start: Date, to end: Date) -> Int? {
        calendar.dateComponents([.day], from: start, to: end).day
    }

    // MARK: - Wording

    private func count(_ days: Int) -> String { "\(days) day\(days == 1 ? "" : "s")" }

    private func weeks(_ days: Int) -> String? {
        guard days >= 7 else { return nil }
        let weeks = "\(days / 7) week\(days / 7 == 1 ? "" : "s")"
        return days % 7 == 0 ? weeks : "\(weeks) and \(count(days % 7))"
    }

    private func iso(_ date: Date) -> String { format(date, "yyyy-MM-dd") }
    private func weekday(_ date: Date) -> String { format(date, "EEEE") }
    private func described(_ date: Date) -> String { format(date, "EEEE, d MMMM yyyy") }

    private func format(_ date: Date, _ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}
