import Foundation

enum EpochUnit: String, CaseIterable {
    case automatic = "Auto", seconds = "Seconds", milliseconds = "Milliseconds", microseconds = "Microseconds", nanoseconds = "Nanoseconds"
    var short: String {
        switch self {
        case .automatic: return "Auto"
        case .seconds: return "s"
        case .milliseconds: return "ms"
        case .microseconds: return "µs"
        case .nanoseconds: return "ns"
        }
    }
    var perSecond: Double {
        switch self {
        case .automatic, .seconds: return 1
        case .milliseconds: return 1_000
        case .microseconds: return 1_000_000
        case .nanoseconds: return 1_000_000_000
        }
    }
    /// The unit that gives a date people work with, by the size of the number.
    static func likely(for number: Double) -> EpochUnit {
        switch abs(number) {
        case 100_000_000_000_000_000...: return .nanoseconds
        case 100_000_000_000_000...: return .microseconds
        case 100_000_000_000...: return .milliseconds
        default: return .seconds
        }
    }
}
enum DeveloperTime {
    static func date(_ text: String, unit: EpochUnit = .automatic, zone: TimeZone = .current, now: Date = Date()) throws -> Date {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = text.replacingOccurrences(of: "_", with: "").replacingOccurrences(of: ",", with: "")
        if let number = Double(digits), number.isFinite, digits.range(of: #"^[-+]?[0-9.]+(?:[eE][-+]?[0-9]+)?$"#, options: .regularExpression) != nil {
            let seconds = number / (unit == .automatic ? EpochUnit.likely(for: number) : unit).perSecond
            guard (-62_135_596_800...253_402_300_799).contains(seconds) else { throw UtilityError("Choose the correct timestamp unit. Supported dates are years 1–9999.") }
            return Date(timeIntervalSince1970: seconds)
        }
        if let date = TimestampSummary.make(from: text, timeZone: zone)?.date { return date }
        switch text.lowercased() {
        case "now": return now
        case "today": return calendar(zone).startOfDay(for: now)
        default: break
        }
        if let date = written(text, zone: zone, lenient: false) { return date }
        // The clock skips an hour when summer time starts; that hour has no date.
        if let near = written(text, zone: zone, lenient: true) {
            let parts = calendar(zone).dateComponents([.hour, .minute], from: near)
            if let time = text.range(of: #"\b[0-2]?\d:[0-5]\d"#, options: .regularExpression).map({ String(text[$0]) }),
               time.suffix(5) != String(format: "%02d:%02d", parts.hour!, parts.minute!), zone.nextDaylightSavingTimeTransition(after: near.addingTimeInterval(-86_400)).map({ abs($0.timeIntervalSince(near)) < 7_300 }) == true {
                throw UtilityError("\(time) does not exist on that day in \(zone.identifier): the clocks go forward past it.")
            }
        }
        throw UtilityError("Enter a Unix timestamp or a date such as 2026-09-06T09:30:00Z.")
    }

    private static func calendar(_ zone: TimeZone) -> Calendar { var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone; return calendar }

    /// Dates as logs, mail, web servers and people write them.
    private static func written(_ text: String, zone: TimeZone, lenient: Bool) -> Date? {
        guard (8...60).contains(text.count), text.range(of: #"\d{4}"#, options: .regularExpression) != nil else { return nil }
        var value = text.trimmingCharacters(in: CharacterSet(charactersIn: "[]\"'`"))
            .replacingOccurrences(of: #"(\d)(?:st|nd|rd|th)\b"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"(:\d{2}),(\d{1,9})"#, with: "$1.$2", options: .regularExpression) // Python and Java logs
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        value = value.replacingOccurrences(of: #" at "#, with: " ")
        var formats: [String] = []
        for day in ["yyyy-MM-dd", "yyyy/MM/dd", "yyyy.MM.dd", "MMM d, yyyy", "MMMM d, yyyy", "MMM d yyyy", "MMMM d yyyy", "d MMM yyyy", "d MMMM yyyy", "EEE, d MMM yyyy", "EEEE, d MMMM yyyy", "EEE, MMM d, yyyy", "EEEE, MMMM d, yyyy"] {
            formats.append(day)
            for time in ["HH:mm:ss", "HH:mm", "HH:mm:ss.SSSSSS", "h:mm a", "h:mm:ss a"] {
                for separator in [" ", ", ", "'T'"] where separator != "'T'" || day == "yyyy-MM-dd" {
                    formats += [day + separator + time, day + separator + time + "XXXXX", day + separator + time + " Z", day + separator + time + " zzz"]
                }
            }
        }
        formats += ["dd/MMM/yyyy:HH:mm:ss Z", "yyyyMMdd'T'HHmmssXXXXX", "yyyyMMdd'T'HHmmss", "EEE MMM d HH:mm:ss yyyy", "EEE MMM d HH:mm:ss zzz yyyy"]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar(zone)
        formatter.timeZone = zone
        formatter.isLenient = lenient
        // The shape rules most formats out before the slow part.
        let shape = value.filter { !$0.isLetter && !$0.isNumber && $0 != " " && $0 != "+" && $0 != "-" }
        for format in formats where format.filter({ ",:/.".contains($0) }) == shape {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return date }
        }
        return nil
    }

    static func summary(_ text: String, unit: EpochUnit, zone: TimeZone, comparedWith other: String = "") throws -> String {
        let date = try date(text, unit: unit, zone: zone)
        let posix = Locale(identifier: "en_US_POSIX"), seconds = date.timeIntervalSince1970, isWhole = seconds == seconds.rounded()
        func format(_ pattern: String, _ zone: TimeZone, _ date: Date = date) -> String {
            let formatter = DateFormatter()
            formatter.locale = posix; formatter.timeZone = zone; formatter.dateFormat = pattern
            return formatter.string(from: date)
        }
        let utc = TimeZone(secondsFromGMT: 0)!, fraction = isWhole ? "" : ".SSS"
        var rows = ["UTC: " + format("yyyy-MM-dd'T'HH:mm:ss\(fraction)'Z'", utc),
                    "\(zone.identifier): " + format("yyyy-MM-dd HH:mm:ss\(fraction) XXX", zone),
                    "Unix seconds: " + (isWhole ? String(format: "%.0f", locale: posix, seconds) : String(format: "%.3f", locale: posix, seconds)),
                    "Unix milliseconds: \(Int64((seconds * 1_000).rounded()))",
                    "RFC 2822: " + format("EEE, dd MMM yyyy HH:mm:ss Z", zone),
                    "HTTP date: " + format("EEE, dd MMM yyyy HH:mm:ss 'GMT'", utc),
                    "Week and day: " + isoWeek(date, zone)]
        // One wall-clock time, two moments: the hour repeated when summer time ends.
        if !text.contains(where: { "Z+".contains($0) }), Double(text) == nil, text.contains(":") {
            let clock = format("yyyy-MM-dd HH:mm:ss", zone)
            for shift in [3_600.0, 1_800, -3_600, -1_800] where format("yyyy-MM-dd HH:mm:ss", zone, date.addingTimeInterval(shift)) == clock {
                rows.insert("This time happens twice that day. The other one is " + format("yyyy-MM-dd'T'HH:mm:ss'Z'", utc, date.addingTimeInterval(shift)) + ".", at: 2)
                break
            }
        }
        if !other.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let delta = try Self.date(other, unit: unit, zone: zone).timeIntervalSince(date)
            rows += ["", "Difference (second − first): \(MathTool.display((delta * 1_000).rounded() / 1_000)) seconds"]
            if abs(delta) >= 60 { rows += [length(delta), "\(String(format: "%.3f", locale: posix, delta / 3_600)) hours · \(String(format: "%.3f", locale: posix, delta / 86_400)) days"] }
        }
        return rows.joined(separator: "\n")
    }

    /// "2026-W52-5 · day 359 of 365"
    private static func isoWeek(_ date: Date, _ zone: TimeZone) -> String {
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = zone
        let week = iso.dateComponents([.yearForWeekOfYear, .weekOfYear, .weekday], from: date), gregorian = calendar(zone)
        let day = gregorian.ordinality(of: .day, in: .year, for: date) ?? 0, days = gregorian.range(of: .day, in: .year, for: date)?.count ?? 365
        return String(format: "%04d-W%02d-%d", week.yearForWeekOfYear!, week.weekOfYear!, (week.weekday! + 5) % 7 + 1) + " · day \(day) of \(days)"
    }

    /// "1 day 3 hours 5 minutes": exact, leaving out what is zero.
    static func length(_ seconds: TimeInterval) -> String {
        var rest = Int64(min(abs(seconds), 1e15).rounded()), parts: [String] = []
        for (unit, size) in [("day", 86_400), ("hour", 3_600), ("minute", 60), ("second", 1)] as [(String, Int64)] {
            if rest / size > 0 { parts.append(counted(Int(rest / size), unit)) }
            rest %= size
        }
        return (seconds < 0 && !parts.isEmpty ? "minus " : "") + (parts.isEmpty ? "less than a second" : parts.joined(separator: " "))
    }
}

extension DeveloperTime {
    /// "Wednesday, 23 December 2026 · in 7 hours"
    static func spoken(_ date: Date, zone: TimeZone, now: Date = Date()) -> String {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = zone
        day.dateFormat = "EEEE, d MMMM yyyy"
        let distance = date.timeIntervalSince(now)
        let relative = abs(distance) < 1 ? "now" : distance > 0 ? "in \(roughly(distance.rounded()))" : "\(roughly(-distance.rounded())) ago"
        return "\(day.string(from: date)) · \(relative)"
    }
    /// A length of time for reading, not for arithmetic: "23 days", "2 hours".
    static func roughly(_ seconds: TimeInterval) -> String {
        if seconds == 86_400 || seconds == 3_600 || seconds == 60 { return seconds == 60 ? "1 minute" : seconds == 3_600 ? "1 hour" : "1 day" }
        for (unit, length) in [("day", 86_400.0), ("hour", 3_600), ("minute", 60)] where seconds >= length * 2 {
            return "\(Int(min(seconds / length, 1e9))) \(unit)s"
        }
        let whole = Int(max(0, seconds))
        return "\(whole) second\(whole == 1 ? "" : "s")"
    }
}

struct CronSchedule {
    struct Field {
        let values: Set<Int>
        let wildcard: Bool
        let source: String
    }
    let fields: [Field]
    let expression: String
    /// How something other than five plain fields was read.
    private(set) var note: String?

    /// Five fields out of a crontab line, a schedule with seconds (Spring,
    /// node-cron), or the forms Quartz and AWS use.
    private static func normalized(_ expression: String) throws -> (parts: [String], note: String?) {
        var text = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("cron("), text.hasSuffix(")") { text = String(text.dropFirst(5).dropLast()) }
        var parts = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count > 5 else { return (parts, nil) }
        let isField = { (part: String) in part.range(of: #"^(?:\*|\?|\d+|[A-Za-z]{3}(?=[-,/]|$))(?:[-/,](?:\d+|[A-Za-z]{3}|\*))*$"#, options: .regularExpression) != nil }
        let leading = parts.prefix(while: isField).count
        // Quartz and AWS count the days of the week from 1 = Sunday.
        func standard(_ week: String) -> String {
            week.split(separator: "/", omittingEmptySubsequences: false).enumerated().map { index, piece in
                index > 0 ? String(piece) : piece.replacingOccurrences(of: "?", with: "*").split(separator: ",", omittingEmptySubsequences: false)
                    .map { $0.split(separator: "-", omittingEmptySubsequences: false).map { Int($0).map { String($0 - 1) } ?? String($0) }.joined(separator: "-") }.joined(separator: ",")
            }.joined(separator: "/")
        }
        if leading == parts.count, parts.count <= 7 {
            if parts.count == 6, parts[2] == "?" || parts[4] == "?" {
                let year = parts.removeLast()
                guard year == "*" else { throw UtilityError("This schedule only runs in \(year). Leave out the year to see its times.") }
                return ([parts[0], parts[1], parts[2] == "?" ? "*" : parts[2], parts[3], standard(parts[4])], "Read as an AWS schedule: minute, hour, day, month, weekday (1 = Sunday), year")
            }
            let isQuartz = parts[3] == "?" || parts[5] == "?"
            if parts.count == 7 {
                guard parts[6] == "*" else { throw UtilityError("This schedule only runs in \(parts[6]). Leave out the year to see its times.") }
                parts.removeLast()
            }
            let seconds = parts.removeFirst()
            if isQuartz { parts = [parts[0], parts[1], parts[2] == "?" ? "*" : parts[2], parts[3], standard(parts[4])] }
            let detail = seconds == "0" || seconds == "00" ? "" : "; the times below leave out the seconds (\(seconds))"
            return (parts, (isQuartz ? "Read as Quartz: seconds first, weekday 1 = Sunday" : "The first of six fields is read as seconds") + detail)
        }
        guard leading >= 5, leading < parts.count else { return (parts, nil) }
        return (Array(parts.prefix(5)), "Runs: " + parts.dropFirst(5).joined(separator: " "))
    }

    init(_ expression: String) throws {
        if expression.lowercased().trimmingCharacters(in: .whitespaces).hasPrefix("@reboot") { throw UtilityError("@reboot runs once when the computer starts, so it has no times to list.") }
        let aliases = ["@yearly": "0 0 1 1 *", "@annually": "0 0 1 1 *", "@monthly": "0 0 1 * *", "@weekly": "0 0 * * 0", "@daily": "0 0 * * *", "@midnight": "0 0 * * *", "@hourly": "0 * * * *"]
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines), first = trimmed.prefix { !$0.isWhitespace }
        let expanded = aliases[first.lowercased()].map { $0 + trimmed.dropFirst(first.count) } ?? trimmed
        let read = try Self.normalized(expanded), parts = read.parts.map { $0.uppercased() }
        note = read.note
        let shape = "Cron needs five fields: minute, hour, day of month, month, weekday."
        guard parts.count >= 5 else { throw UtilityError(incomplete: shape + " This has \(parts.count).") }
        guard parts.count == 5 else { throw UtilityError(shape + " A command may follow them.") }
        self.expression = parts.joined(separator: " ")
        let bounds = [0...59, 0...23, 1...31, 1...12, 0...7]
        let months = Dictionary(uniqueKeysWithValues: ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"].enumerated().map { ($0.element, $0.offset + 1) })
        let days = Dictionary(uniqueKeysWithValues: ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"].enumerated().map { ($0.element, $0.offset) })
        fields = try parts.enumerated().map { index, source in
            let range = bounds[index], names = index == 3 ? months : index == 4 ? days : [:]
            func number(_ text: String) throws -> Int {
                guard let n = Int(text) ?? names[text], range.contains(n) else { throw UtilityError("Invalid cron field \(index + 1): \(source)") }
                return n
            }
            var values = Set<Int>()
            for chunk in source.split(separator: ",", omittingEmptySubsequences: false) {
                let stepped = chunk.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                guard (1...2).contains(stepped.count), !stepped[0].isEmpty else { throw UtilityError("Invalid cron list or step.") }
                let step: Int
                if stepped.count == 2 {
                    guard let n = Int(stepped[1]), n > 0, n <= range.count else { throw UtilityError("Cron steps must be positive and within the field range.") }
                    step = n
                } else { step = 1 }
                let span = stepped[0].split(separator: "-", omittingEmptySubsequences: false).map(String.init)
                let start: Int, end: Int
                if stepped[0] == "*" { start = range.lowerBound; end = range.upperBound }
                else if span.count == 2 { start = try number(span[0]); end = try number(span[1]) }
                else if span.count == 1 { start = try number(span[0]); end = stepped.count == 2 ? range.upperBound : start }
                else { throw UtilityError("Invalid cron range.") }
                guard start <= end else { throw UtilityError("Cron ranges must run from lower to higher values.") }
                for n in stride(from: start, through: end, by: step) { values.insert(index == 4 && n == 7 ? 0 : n) }
            }
            return Field(values: values, wildcard: source.hasPrefix("*"), source: source)
        }
    }

    /// The schedule in words, or nothing when no short sentence is exact.
    var summary: String? {
        guard let time = timeSummary, let day = daySummary else { return nil }
        let months = fields[3].values.sorted()
        let monthNames = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
        let month = months.count == 12 ? "" : Self.isRun(months)
            ? ", \(monthNames[months[0] - 1]) to \(monthNames[months.last! - 1])" : ", in " + Self.list(months.map { monthNames[$0 - 1] })
        return time + day + month
    }

    private var timeSummary: String? {
        let minutes = fields[0].values.sorted(), hours = fields[1].values.sorted()
        func clock(_ hour: Int, _ minute: Int) -> String { String(format: "%02d:%02d", hour, minute) }
        if minutes.count * hours.count <= 4 {
            return "At " + Self.list(hours.flatMap { hour in minutes.map { clock(hour, $0) } })
        }
        let window = hours.count == 24 ? "" : " from \(clock(hours[0], minutes[0])) to \(clock(hours.last!, minutes.last!))"
        if minutes.count > 1 {
            guard let step = Self.step(minutes, of: 60), hours.last! - hours[0] == hours.count - 1 else { return nil }
            return (step == 1 ? "Every minute" : "Every \(step) minutes") + window
        }
        let past = minutes[0] == 0 ? "on the hour" : "at \(minutes[0]) minute\(minutes[0] == 1 ? "" : "s") past"
        if hours.count == 24 || Self.isRun(hours) { return "Every hour \(past)" + window }
        return Self.step(hours, of: 24).map { "Every \($0) hours \(past)" }
    }

    private var daySummary: String? {
        let days = fields[2].values.sorted(), week = fields[4].values.sorted()
        let names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        let weekday = Self.isRun(week) ? "\(names[week[0]]) to \(names[week.last!])" : "on " + Self.list(week.map { names[$0] })
        let monthDay: String? = Self.isRun(days) ? "on days \(days[0]) to \(days.last!) of the month"
            : days.count <= 6 ? "on day\(days.count == 1 ? "" : "s") \(Self.list(days.map(String.init))) of the month" : nil
        switch (days.count == 31, week.count == 7) {
        case (true, true): return ", every day"
        case (true, false): return ", " + weekday
        case (false, true): return monthDay.map { ", " + $0 }
        case (false, false):
            guard !fields[2].wildcard, !fields[4].wildcard else { return nil }
            return monthDay.map { ", \($0) or \(weekday)" }
        }
    }

    /// Three or more values without a gap.
    private static func isRun(_ values: [Int]) -> Bool { values.count > 2 && values.last! - values[0] == values.count - 1 }
    /// The step of values that divide the whole cycle evenly, starting at zero.
    private static func step(_ values: [Int], of cycle: Int) -> Int? {
        guard values.count > 1, cycle % values.count == 0 else { return nil }
        let step = cycle / values.count
        return values == Array(stride(from: 0, to: cycle, by: step)) ? step : nil
    }
    private static func list(_ items: [String]) -> String {
        items.count < 2 ? items.joined() : items.dropLast().joined(separator: ", ") + " and " + items.last!
    }

    var explanation: String {
        let names = ["Minutes", "Hours (24-hour)", "Days of month", "Months", "Days of week (0 = Sunday)"]
        var lines = [summary, note].compactMap { $0 }.map { $0 + "." }
        if !lines.isEmpty { lines.append("") }
        for (name, field) in zip(names, fields) {
            let value = field.source == "*" ? "every value" : field.source.hasPrefix("*/") ? "every \(field.source.dropFirst(2))" : field.source
            lines.append(name + ": " + value)
        }
        if !fields[2].wildcard && !fields[4].wildcard { lines.append("Runs when either day-of-month or day-of-week matches.") }
        return lines.joined(separator: "\n")
    }

    func next(after now: Date, zone: TimeZone, count: Int = 5) throws -> [Date] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var day = calendar.startOfDay(for: now)
        var output: [Date] = []
        let hours = fields[1].values.sorted(), minutes = fields[0].values.sorted()
        for _ in 0..<(366 * 8) {
            try Task.checkCancellation()
            let parts = calendar.dateComponents([.year, .month, .day, .weekday], from: day)
            let dom = fields[2].values.contains(parts.day!), dow = fields[4].values.contains(parts.weekday! - 1)
            let matchesDay = fields[2].wildcard || fields[4].wildcard ? dom && dow : dom || dow
            if fields[3].values.contains(parts.month!) && matchesDay {
                let end = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
                if zone.secondsFromGMT(for: day) == zone.secondsFromGMT(for: end.addingTimeInterval(-1)), end.timeIntervalSince(day) == 86_400 {
                    for hour in hours {
                        for minute in minutes {
                            let date = day.addingTimeInterval(Double(hour * 3_600 + minute * 60))
                            if date > now { output.append(date) }
                            if output.count == count { return output }
                        }
                    }
                } else {
                    // The clocks change: walk the day as it happens, so a skipped
                    // time is left out and a repeated one runs twice.
                    for date in stride(from: day, to: end, by: 60) where date > now {
                        let time = calendar.dateComponents([.hour, .minute], from: date)
                        if fields[1].values.contains(time.hour!), fields[0].values.contains(time.minute!) { output.append(date) }
                        if output.count == count { return output }
                    }
                }
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return output
    }
}
