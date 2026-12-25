import Foundation

enum MathTool {
    /// A finite number whose commas, if any, group thousands.
    static func number(_ text: String) -> Double? {
        if text.contains(",") {
            guard LauncherQuickAnswer.match(#"^[-+]?\d{1,3}(?:,\d{3})+(?:\.\d+)?$"#, text) != nil else { return nil }
        }
        return Double(text.replacingOccurrences(of: ",", with: "")).flatMap { $0.isFinite ? $0 : nil }
    }

    static func display(_ value: Double) -> String { value == 0 ? "0" : String(format: "%.15g", locale: Locale(identifier: "en_US_POSIX"), value) }
    static func calculate(_ input: String) throws -> WorkbenchResult {
        guard input.utf8.count <= 4_096 else { throw UtilityError("Keep expressions within 4 KB.") }
        var parser = Parser(chars: Array(input.lowercased()))
        let value = try parser.expression()
        parser.space()
        guard parser.index == parser.chars.count else { throw UtilityError("Unexpected character at position \(parser.index + 1).") }
        guard value.isFinite else { throw UtilityError("The expression has no finite real result. Check division by zero and function domains.") }
        return WorkbenchResult(text: display(value), status: "Calculated · 15 significant digits · angles in radians")
    }
    private struct Parser {
        let chars: [Character]
        var index = 0, depth = 0
        func finite(_ value: Double) throws -> Double {
            guard value.isFinite else { throw UtilityError("A step in the expression has no finite real result. Check division by zero and function domains.") }
            return value
        }
        mutating func space() { while index < chars.count && chars[index].isWhitespace { index += 1 } }
        mutating func take(_ c: Character) -> Bool { space(); if index < chars.count && chars[index] == c { index += 1; return true }; return false }
        mutating func expression() throws -> Double {
            var v = try term()
            while true { if take("+") { v += try term() } else if take("-") { v -= try term() } else { return try finite(v) } }
        }
        mutating func term() throws -> Double {
            var v = try unary()
            while true { if take("*") { v *= try unary() } else if take("/") { v /= try unary() } else if take("%") { v = v.truncatingRemainder(dividingBy: try unary()) } else { return try finite(v) } }
        }
        mutating func unary() throws -> Double {
            depth += 1; defer { depth -= 1 }
            guard depth <= 64 else { throw UtilityError("The expression is nested too deeply (maximum 64).") }
            if take("+") { return try unary() }
            if take("-") { return -(try unary()) }
            let value = try primary()
            if take("^") { return pow(value, try unary()) }
            return value
        }
        mutating func primary() throws -> Double {
            space()
            if take("(") { let v = try expression(); guard take(")") else { throw UtilityError("Add the closing parenthesis.") }; return v }
            let start = index
            while index < chars.count && (chars[index].isASCII && (chars[index].isLetter || (index > start && chars[index].isNumber))) { index += 1 }
            if index > start {
                let name = String(chars[start..<index])
                if name == "pi" { return .pi }; if name == "e" { return M_E }
                guard take("(") else { throw UtilityError("Unknown constant \(name). Functions need parentheses.") }
                let v = try expression()
                var second: Double?
                if take(",") { second = try expression() }
                guard take(")") else { throw UtilityError("Add the closing parenthesis after \(name).") }
                if let second {
                    switch name { case "min": return min(v, second); case "max": return max(v, second); case "pow": return pow(v, second); default: throw UtilityError("\(name) does not take two arguments.") }
                }
                switch name {
                case "sqrt": return sqrt(v); case "abs": return abs(v); case "sin": return sin(v); case "cos": return cos(v); case "tan": return tan(v)
                case "ln": return log(v); case "log", "log10": return log10(v); case "exp": return exp(v); case "floor": return floor(v); case "ceil": return ceil(v); case "round": return v.rounded()
                default: throw UtilityError("Use sqrt, abs, sin, cos, tan, ln, log, exp, floor, ceil, round, min, max, or pow.")
                }
            }
            while index < chars.count && ((chars[index].isASCII && chars[index].isNumber) || chars[index] == ".") { index += 1 }
            if index > start && index < chars.count && chars[index] == "e" {
                index += 1
                if index < chars.count && (chars[index] == "+" || chars[index] == "-") { index += 1 }
                while index < chars.count && chars[index].isASCII && chars[index].isNumber { index += 1 }
            }
            guard index > start, let value = Double(String(chars[start..<index])), value.isFinite else { throw UtilityError("Enter a number or function at position \(start + 1).") }
            return value
        }
    }
}

enum UnitTool {
    struct Unit { let name: String, dimension: String; let scale: Double; var offset: Double = 0 }
    static let units: [Unit] = [
        .init(name: "m", dimension: "Length", scale: 1), .init(name: "km", dimension: "Length", scale: 1000), .init(name: "cm", dimension: "Length", scale: 0.01), .init(name: "mm", dimension: "Length", scale: 0.001), .init(name: "in", dimension: "Length", scale: 0.0254), .init(name: "ft", dimension: "Length", scale: 0.3048), .init(name: "yd", dimension: "Length", scale: 0.9144), .init(name: "mi", dimension: "Length", scale: 1609.344),
        .init(name: "kg", dimension: "Mass", scale: 1), .init(name: "g", dimension: "Mass", scale: 0.001), .init(name: "lb", dimension: "Mass", scale: 0.45359237), .init(name: "oz", dimension: "Mass", scale: 0.028349523125),
        .init(name: "°C", dimension: "Temperature", scale: 1, offset: 273.15), .init(name: "°F", dimension: "Temperature", scale: 5/9, offset: 273.15 - 32 * 5/9), .init(name: "K", dimension: "Temperature", scale: 1),
        .init(name: "B", dimension: "Data", scale: 1), .init(name: "bit", dimension: "Data", scale: 0.125), .init(name: "kB", dimension: "Data", scale: 1000), .init(name: "MB", dimension: "Data", scale: 1e6), .init(name: "GB", dimension: "Data", scale: 1e9), .init(name: "TB", dimension: "Data", scale: 1e12), .init(name: "KiB", dimension: "Data", scale: 1024), .init(name: "MiB", dimension: "Data", scale: 1048576), .init(name: "GiB", dimension: "Data", scale: 1073741824), .init(name: "TiB", dimension: "Data", scale: 1099511627776),
        .init(name: "s", dimension: "Duration", scale: 1), .init(name: "ms", dimension: "Duration", scale: 0.001), .init(name: "min", dimension: "Duration", scale: 60), .init(name: "h", dimension: "Duration", scale: 3600), .init(name: "day", dimension: "Duration", scale: 86400), .init(name: "week", dimension: "Duration", scale: 604800),
        .init(name: "m/s", dimension: "Speed", scale: 1), .init(name: "km/h", dimension: "Speed", scale: 1/3.6), .init(name: "mph", dimension: "Speed", scale: 0.44704), .init(name: "knot", dimension: "Speed", scale: 1852/3600)
    ]
    /// A number on its own or with its unit: "5", "1,500 m", "72°F".
    static func reading(_ input: String) -> (value: Double, unit: String?)? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 128 else { return nil }
        if let value = MathTool.number(text) { return (value, nil) }
        guard let parts = LauncherQuickAnswer.match(#"^([-+]?[\d.,]+)\s*([a-zA-Z°/]+)$"#, text),
              let value = MathTool.number(parts[0]), let unit = name(for: parts[1]) else { return nil }
        return (value, unit)
    }

    static func name(for spelling: String) -> String? { spellings[spelling.lowercased()] }

    /// The unit people usually want next to this one.
    static func counterpart(of name: String) -> String {
        let pairs = [["km", "mi"], ["m", "ft"], ["cm", "in"], ["kg", "lb"], ["g", "oz"], ["°C", "°F"], ["MB", "MiB"], ["GB", "GiB"], ["km/h", "mph"], ["h", "min"]]
        if let pair = pairs.first(where: { $0.contains(name) }) { return pair[0] == name ? pair[1] : pair[0] }
        let dimension = units.first { $0.name == name }?.dimension
        return units.first { $0.dimension == dimension && $0.name != name }?.name ?? name
    }

    /// Everyday spellings for the units the converter knows, matched without case.
    private static let spellings: [String: String] = {
        var names = [String: String]()
        for unit in units where unit.name != "bit" { names[unit.name.lowercased()] = unit.name }
        let everyday: [String: [String]] = [
            "m": ["meter", "meters", "metre", "metres"], "km": ["kilometer", "kilometers", "kilometre", "kilometres", "kms"],
            "cm": ["centimeter", "centimeters", "centimetre", "centimetres"], "mm": ["millimeter", "millimeters", "millimetre", "millimetres"],
            "in": ["inch", "inches"], "ft": ["foot", "feet"], "yd": ["yard", "yards"], "mi": ["mile", "miles"],
            "kg": ["kilogram", "kilograms", "kilo", "kilos"], "g": ["gram", "grams"], "lb": ["lbs", "pound", "pounds"], "oz": ["ounce", "ounces"],
            "°C": ["c", "celsius"], "°F": ["f", "fahrenheit"], "K": ["kelvin"],
            "B": ["byte", "bytes"], "bit": ["bit", "bits"], "s": ["sec", "secs", "second", "seconds"], "ms": ["millisecond", "milliseconds"],
            "min": ["mins", "minute", "minutes"], "h": ["hr", "hrs", "hour", "hours"], "day": ["d", "days"], "week": ["weeks"],
            "km/h": ["kph", "kmh"], "knot": ["knots", "kn"]
        ]
        for (unit, spelled) in everyday { for name in spelled { names[name] = unit } }
        return names
    }()

    static func convert(_ input: String, from: String, to: String) throws -> WorkbenchResult {
        guard let written = reading(input) else { throw UtilityError("Enter a number, with or without a unit, such as 5 or 5 km.") }
        let value = written.value
        guard let a = units.first(where: { $0.name == written.unit ?? from }), let b = units.first(where: { $0.name == to }), a.dimension == b.dimension else { throw UtilityError("Choose two units of the same kind.") }
        let base = value * a.scale + a.offset
        guard a.dimension != "Temperature" || base >= -1e-10 else { throw UtilityError("Temperature cannot be below absolute zero.") }
        let converted = (base - b.offset) / b.scale
        guard converted.isFinite else { throw UtilityError("This value is too large to convert.") }
        return WorkbenchResult(text: "\(MathTool.display(converted)) \(b.name)", status: "\(a.dimension) · \(MathTool.display(value)) \(a.name) → \(b.name)")
    }
}

enum NumberBaseTool {
    private static func prefixBase(_ text: String) -> Int? {
        LauncherQuickAnswer.match(#"^\s*[-+]?0([xXbBoO])[0-9a-fA-F]"#, text).flatMap { ["x": 16, "b": 2, "o": 8][$0[0].lowercased()] }
    }
    /// "0xff", "255 in hex" or "0b1010 to decimal", typed into the palette.
    static func answer(_ text: String) -> LauncherQuickAnswer? {
        let bases = ["hex": 16, "hexadecimal": 16, "binary": 2, "bin": 2, "octal": 8, "oct": 8, "decimal": 10, "dec": 10]
        guard let parts = LauncherQuickAnswer.match(#"^([-+]?(?:0[xX][0-9a-fA-F_]+|0[bB][01_]+|0[oO][0-7_]+|\d[\d_,]*))(?:\s+(?:to|in|as)\s+([a-zA-Z]+))?$"#, text) else { return nil }
        let written = prefixBase(parts[0])
        guard parts.count > 1 && !parts[1].isEmpty ? bases[parts[1].lowercased()] != nil : written != nil else { return nil }
        let target = parts.count > 1 ? bases[parts[1].lowercased()] ?? 10 : 10
        func format(_ base: Int) -> String? {
            guard let digits = (try? convert(parts[0], base: written ?? 10, outputBase: base))?.text else { return nil }
            let prefix = [16: "0x", 2: "0b", 8: "0o"][base] ?? ""
            return digits.hasPrefix("-") ? "-" + prefix + digits.dropFirst() : prefix + digits
        }
        guard let result = format(target) else { return nil }
        return .init(kind: .math, text: result, detail: [10, 16, 2, 8].filter { $0 != target }.compactMap(format).joined(separator: " · "))
    }
    static func convert(_ input: String, base: Int, outputBase: Int? = nil) throws -> WorkbenchResult {
        guard [2, 8, 10, 16].contains(base) else { throw UtilityError("Choose base 2, 8, 10, or 16.") }
        // 0xFF says its base itself. (In base 16, 0b1 is a plain number.)
        let written = prefixBase(input), base = written.map { $0 == 2 && base == 16 ? 16 : $0 } ?? base
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // Digits are often grouped: 1_000_000, 1111 0000, 1,000.
        raw.removeAll { $0 == "_" || $0 == " " || (base == 10 && $0 == ",") }
        let negative = raw.hasPrefix("-")
        if raw.hasPrefix("-") || raw.hasPrefix("+") { raw.removeFirst() }
        let prefix = base == 2 ? "0b" : base == 8 ? "0o" : base == 16 ? "0x" : ""
        if !prefix.isEmpty && raw.hasPrefix(prefix) { raw.removeFirst(2) }
        guard !raw.isEmpty, raw.utf8.count <= 256 else { throw UtilityError("Enter 1–256 digits in the chosen base.") }
        let alphabet = Array("0123456789abcdef")
        var bytes = [0]
        for char in raw {
            guard let digit = alphabet.firstIndex(of: char), digit < base else { throw UtilityError("‘\(char)’ is not a base-\(base) digit.") }
            var carry = digit
            for i in bytes.indices { let value = bytes[i] * base + carry; bytes[i] = value % 256; carry = value / 256 }
            while carry > 0 { bytes.append(carry % 256); carry /= 256 }
        }
        func format(_ radix: Int) -> String {
            var remaining = bytes, digits: [Character] = []
            while remaining.contains(where: { $0 != 0 }) {
                var remainder = 0
                for i in remaining.indices.reversed() { let value = remainder * 256 + remaining[i]; remaining[i] = value / radix; remainder = value % radix }
                digits.append(alphabet[remainder])
            }
            let value = digits.isEmpty ? "0" : String(digits.reversed())
            return negative && value != "0" ? "-" + value : value
        }
        if let outputBase {
            guard [2, 8, 10, 16].contains(outputBase) else { throw UtilityError("Choose output base 2, 8, 10, or 16.") }
            return WorkbenchResult(text: format(outputBase), status: "Exact integer · base \(base) → \(outputBase)")
        }
        return WorkbenchResult(text: "Decimal  \(format(10))\nHex      \(format(16).uppercased())\nOctal    \(format(8))\nBinary   \(format(2))", status: "Exact integer · no floating-point rounding")
    }
}
