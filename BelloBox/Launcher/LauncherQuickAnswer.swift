import Foundation

/// An answer to something typed into the palette's search field: a sum, a unit
/// conversion, a date question, the time somewhere, a color, or a Unix timestamp. Parsing is strict
/// on purpose, so app names, lone dates, and version numbers stay searches.
struct LauncherQuickAnswer: Equatable {
    enum Kind: Equatable { case math, unit, color(UtilityColor), time, date }
    let kind: Kind
    /// What the row shows large and what Return copies.
    let text: String
    /// How the question was understood, plus any other useful form.
    let detail: String

    var symbol: String {
        switch kind {
        case .math: return "equal"
        case .unit: return "ruler"
        case .color: return "eyedropper"
        case .time: return "clock"
        case .date: return "calendar"
        }
    }

    static func make(_ query: String, zone: TimeZone = .current, now: Date = Date()) -> LauncherQuickAnswer? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...200).contains(text.count) else { return nil }
        return color(text) ?? time(text, zone: zone) ?? LauncherDateAnswer(zone: zone, now: now).answer(text)
            ?? unit(text) ?? LauncherPlaceTimeAnswer(zone: zone, now: now).answer(text) ?? math(text)
    }

    // MARK: - Kinds

    private static func color(_ text: String) -> LauncherQuickAnswer? {
        let lower = text.lowercased()
        guard lower.hasPrefix("#") || lower.hasPrefix("rgb") || lower.hasPrefix("hsl"),
              let color = try? UtilityColor.parse(text) else { return nil }
        let isHex = lower.hasPrefix("#")
        return .init(kind: .color(color), text: isHex ? color.rgb : color.hex,
                     detail: isHex ? "\(color.hex) · \(color.hsl)" : lower.hasPrefix("rgb") ? color.hsl : color.rgb)
    }

    /// Ten digits are seconds and thirteen are milliseconds; other lengths are just numbers.
    private static func time(_ text: String, zone: TimeZone) -> LauncherQuickAnswer? {
        guard [10, 13].contains(text.count), text.first != "0", text.allSatisfy({ $0.isASCII && $0.isNumber }),
              let date = try? DeveloperTime.date(text, unit: text.count == 13 ? .milliseconds : .seconds) else { return nil }
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.timeZone = zone
        local.dateFormat = "yyyy-MM-dd HH:mm:ss xxx"
        let utc = ISO8601DateFormatter()
        return .init(kind: .time, text: local.string(from: date), detail: "Unix \(text.count == 13 ? "milliseconds" : "seconds") · \(utc.string(from: date))")
    }

    private static func unit(_ text: String) -> LauncherQuickAnswer? {
        guard let parts = match(#"^([-+]?[\d.,]+)\s*([a-zA-Z°/]+)\s*(?:\s(?:to|in|as)\s|->|→)\s*([a-zA-Z°/]+)$"#, text),
              let value = number(parts[0]), let from = unitNames[parts[1].lowercased()], let to = unitNames[parts[2].lowercased()],
              from != to, let result = try? UnitTool.convert(MathTool.display(value), from: from, to: to),
              let converted = Double(result.text.dropLast(to.count + 1)) else { return nil }
        return .init(kind: .unit, text: "\(rounded(converted)) \(to)", detail: "\(MathTool.display(value)) \(from) in \(to)")
    }

    private static func math(_ text: String) -> LauncherQuickAnswer? {
        var expression = text.lowercased()
        for (symbol, plain) in [("×", "*"), ("÷", "/"), ("−", "-"), ("**", "^")] { expression = expression.replacingOccurrences(of: symbol, with: plain) }
        if expression.hasSuffix("=") { expression = expression.dropLast().trimmingCharacters(in: .whitespaces) }
        // Dates such as 2026-12-23 and 12/23/2026 are not sums.
        guard match(#"^\d{1,4}([-/])\d{1,2}\1\d{1,4}$"#, expression) == nil,
              match(#"^\d{4}-\d{2}$"#, expression) == nil else { return nil }
        if let parts = match(#"^([\d.,]+)\s*%\s*(of|off)\s*([\d.,]+)$"#, expression),
           let percent = number(parts[0]), let whole = number(parts[2]) {
            let share = whole * percent / 100
            return answer(parts[1] == "of" ? share : whole - share, for: expression)
        }
        if let parts = match(#"^([\d.,]+)\s*([+-])\s*([\d.,]+)\s*%$"#, expression),
           let whole = number(parts[0]), let percent = number(parts[2]) {
            let share = whole * percent / 100
            return answer(parts[1] == "+" ? whole + share : whole - share, for: expression)
        }
        // Commas separate function arguments; elsewhere they may only group thousands.
        if !expression.contains(where: \.isLetter), expression.contains(",") {
            guard match(#"^(?:[^\d,.]|\d{1,3}(?:,\d{3})+(?![\d,])(?:\.\d+)?|\d+(?![\d,])(?:\.\d+)?)+$"#, expression) != nil else { return nil }
            expression = expression.replacingOccurrences(of: ",", with: "")
        }
        // A lone number or a name is a search. There must be something to work out.
        guard expression.contains(where: { $0.isASCII && $0.isNumber }),
              expression.dropFirst().contains(where: { "+-*/^%(".contains($0) }),
              let result = try? MathTool.calculate(expression), let value = Double(result.text) else { return nil }
        return answer(value, for: expression)
    }

    // MARK: - Helpers

    private static func answer(_ value: Double, for expression: String) -> LauncherQuickAnswer? {
        guard value.isFinite else { return nil }
        return .init(kind: .math, text: rounded(value), detail: "\(expression) =")
    }

    /// Twelve digits hide binary noise such as 0.30000000000000004.
    private static func rounded(_ value: Double) -> String {
        let posix = Locale(identifier: "en_US_POSIX")
        if value == value.rounded(), abs(value) < 1e15 { return value == 0 ? "0" : String(format: "%.0f", locale: posix, value) }
        return String(format: "%.12g", locale: posix, value)
    }

    private static func number(_ text: String) -> Double? {
        if text.contains(",") {
            guard match(#"^[-+]?\d{1,3}(?:,\d{3})+(?:\.\d+)?$"#, text) != nil else { return nil }
        }
        return Double(text.replacingOccurrences(of: ",", with: "")).flatMap { $0.isFinite ? $0 : nil }
    }

    static func match(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let found = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<found.numberOfRanges).map { Range(found.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }

    /// Everyday spellings for the units the converter knows, matched without case.
    private static let unitNames: [String: String] = {
        var names = [String: String]()
        for unit in UnitTool.units where unit.name != "bit" { names[unit.name.lowercased()] = unit.name }
        let spellings: [String: [String]] = [
            "m": ["meter", "meters", "metre", "metres"], "km": ["kilometer", "kilometers", "kilometre", "kilometres", "kms"],
            "cm": ["centimeter", "centimeters", "centimetre", "centimetres"], "mm": ["millimeter", "millimeters", "millimetre", "millimetres"],
            "in": ["inch", "inches"], "ft": ["foot", "feet"], "yd": ["yard", "yards"], "mi": ["mile", "miles"],
            "kg": ["kilogram", "kilograms", "kilo", "kilos"], "g": ["gram", "grams"], "lb": ["lbs", "pound", "pounds"], "oz": ["ounce", "ounces"],
            "°C": ["c", "celsius"], "°F": ["f", "fahrenheit"], "K": ["kelvin"],
            "B": ["byte", "bytes"], "bit": ["bit", "bits"], "s": ["sec", "secs", "second", "seconds"], "ms": ["millisecond", "milliseconds"],
            "min": ["mins", "minute", "minutes"], "h": ["hr", "hrs", "hour", "hours"], "day": ["d", "days"], "week": ["weeks"],
            "km/h": ["kph", "kmh"], "knot": ["knots", "kn"]
        ]
        for (unit, spelled) in spellings { for name in spelled { names[name] = unit } }
        return names
    }()
}
