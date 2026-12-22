import Foundation

/// Times in other places for the palette: "time in tokyo" is now over there,
/// "15:00 london" is their 15:00 on the clock here, and "9am in tokyo" is our
/// 9:00 on the clock there.
struct LauncherPlaceTimeAnswer {
    let zone: TimeZone
    let now: Date

    func answer(_ query: String) -> LauncherQuickAnswer? {
        let text = query.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if let place = LauncherQuickAnswer.match(#"^(?i:what time is it in|current time in|time in|now in) (.+)$"#, text)?.first
            ?? LauncherQuickAnswer.match(#"^(.+) (?i:time)$"#, text)?.first {
            return option(place).flatMap(current)
        }
        guard let parts = LauncherQuickAnswer.match(#"^(\d{1,2})(?::(\d{2}))? ?((?i:am|pm))? ?(.+)$"#, text),
              !parts[1].isEmpty || !parts[2].isEmpty,
              let minutes = minutes(hour: parts[0], minute: parts[1], half: parts[2].lowercased()) else { return nil }
        let rest = parts[3]
        if let target = LauncherQuickAnswer.match(#"^(?i:in|to) (.+)$"#, rest)?.first {
            return option(target).flatMap { convert(minutes, from: nil, to: $0) }
        }
        if let pair = LauncherQuickAnswer.match(#"^(.+) (?i:in|to) (.+)$"#, rest), let from = option(pair[0]), let to = option(pair[1]) {
            return convert(minutes, from: from, to: to)
        }
        return option(rest).flatMap { convert(minutes, from: $0, to: nil) }
    }

    private func option(_ place: String) -> WorldClockZoneOption? { WorldClockZoneCatalog.zone(named: place) }

    private func minutes(hour: String, minute: String, half: String) -> Int? {
        guard var hour = Int(hour), let minute = minute.isEmpty ? 0 : Int(minute), minute < 60 else { return nil }
        if half.isEmpty { return hour < 24 ? hour * 60 + minute : nil }
        guard (1...12).contains(hour) else { return nil }
        hour = hour % 12 + (half == "pm" ? 12 : 0)
        return hour * 60 + minute
    }

    private func current(_ place: WorldClockZoneOption) -> LauncherQuickAnswer? {
        guard let there = TimeZone(identifier: place.id) else { return nil }
        return .init(kind: .time, text: format(now, "HH:mm", there),
                     detail: "\(place.name) · \(format(now, "EEEE, d MMMM", there)) · \(difference(there))")
    }

    private func convert(_ minutes: Int, from: WorldClockZoneOption?, to: WorldClockZoneOption?) -> LauncherQuickAnswer? {
        guard let source = from.map({ TimeZone(identifier: $0.id) }) ?? zone, let target = to.map({ TimeZone(identifier: $0.id) }) ?? zone else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = source
        // A time skipped by a clock change has no answer.
        guard let date = calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: now),
              calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date) == minutes else { return nil }
        let time = format(date, "HH:mm", target)
        let days = day(format(date, "yyyy-MM-dd", target)) - day(format(date, "yyyy-MM-dd", source))
        let shift = days == 0 ? "" : days > 0 ? " next day" : " previous day"
        return .init(kind: .time, text: time + shift,
                     detail: "\(to?.name ?? "Here"), when it is \(format(date, "HH:mm", source)) \(from.map { "in \($0.name)" } ?? "here")")
    }

    private func difference(_ there: TimeZone) -> String {
        let minutes = (there.secondsFromGMT(for: now) - zone.secondsFromGMT(for: now)) / 60
        guard minutes != 0 else { return "same time as here" }
        let (hours, rest) = abs(minutes).quotientAndRemainder(dividingBy: 60)
        let amount = [hours == 0 ? nil : "\(hours) hour\(hours == 1 ? "" : "s")", rest == 0 ? nil : "\(rest) minutes"].compactMap { $0 }
        return amount.joined(separator: " ") + (minutes > 0 ? " ahead" : " behind")
    }

    /// Days since a fixed date; comparing calendar days ignores clock changes.
    private func day(_ iso: String) -> Int {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        return Int((formatter.date(from: iso)?.timeIntervalSince1970 ?? 0) / 86_400)
    }

    private func format(_ date: Date, _ pattern: String, _ zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}
