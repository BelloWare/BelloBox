import Foundation
import CryptoKit

// MARK: - Case conversion

enum CaseConverter {
    enum Style: String, CaseIterable, Identifiable {
        case upper = "UPPERCASE"
        case lower = "lowercase"
        case title = "Title Case"
        case sentence = "Sentence case"
        case camel = "camelCase"
        case pascal = "PascalCase"
        case snake = "snake_case"
        case kebab = "kebab-case"
        case constant = "CONSTANT_CASE"
        case slug = "url-slug"
        var id: String { rawValue }
        /// Names in code: every line becomes one name.
        var isIdentifier: Bool { ![Style.upper, .lower, .title, .sentence].contains(self) }
    }

    /// Splits text into words at separators, camelCase boundaries and the end of
    /// an acronym: "parseHTTPResponse" is parse, HTTP, Response.
    static func words(in text: String) -> [String] {
        let characters = Array(text)
        var result: [String] = [], current = ""
        for (index, ch) in characters.enumerated() {
            if ch.isLetter || ch.isNumber {
                if let last = current.last, ch.isUppercase {
                    let startsWord = last.isLowercase || last.isNumber
                        || last.isUppercase && index + 1 < characters.count && characters[index + 1].isLowercase
                    if startsWord { result.append(current); current = "" }
                }
                current.append(ch)
            } else if "'’".contains(ch), let last = current.last, last.isLetter, index + 1 < characters.count, characters[index + 1].isLetter {
                continue // "don't" is one word.
            } else if !current.isEmpty {
                result.append(current)
                current = ""
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    static func convert(_ text: String, to style: Style) -> String {
        guard style.isIdentifier else {
            switch style {
            case .upper: return text.uppercased()
            case .lower: return text.lowercased()
            case .title: return capitalized(text, everyWord: true)
            default: return capitalized(text, everyWord: false)
            }
        }
        // A list of names stays a list, with its indentation.
        guard text.contains(where: \.isNewline) else { return identifier(text, style) }
        return LineTool.lines(text).map { $0.prefix { $0 == " " || $0 == "\t" } + identifier($0, style) }.joined(separator: "\n")
    }

    private static func identifier(_ text: String, _ style: Style) -> String {
        func capital(_ word: String) -> String { word.prefix(1).uppercased() + word.dropFirst().lowercased() }
        let words = words(in: text)
        switch style {
        case .camel: return (words.first?.lowercased() ?? "") + words.dropFirst().map(capital).joined()
        case .pascal: return words.map(capital).joined()
        case .snake: return words.map { $0.lowercased() }.joined(separator: "_")
        case .constant: return words.map { $0.uppercased() }.joined(separator: "_")
        case .slug:
            // Addresses read best in plain letters: "Café à la carte" is cafe-a-la-carte.
            let plain = text.replacingOccurrences(of: "ß", with: "ss").folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
            return Self.words(in: plain).map { $0.lowercased() }.joined(separator: "-")
        default: return words.map { $0.lowercased() }.joined(separator: "-")
        }
    }

    /// Title and sentence case keep acronyms and names such as API and iPhone,
    /// unless the whole text is in capitals and says nothing about them.
    private static func capitalized(_ text: String, everyWord: Bool) -> String {
        let shouting = !text.contains(where: \.isLowercase)
        var output = "", word = "", startsSentence = true, ended = false
        output.reserveCapacity(text.utf8.count)
        func finish() {
            guard !word.isEmpty else { return }
            let letters = word.filter(\.isLetter)
            let special = !shouting && letters.dropFirst().contains(where: \.isUppercase) || word == "I"
            if special { output += everyWord || startsSentence ? word : word }
            else if everyWord || startsSentence { output += word.prefix(1).uppercased() + word.dropFirst().lowercased() }
            else { output += word.lowercased() }
            startsSentence = false; word = ""
        }
        for ch in text {
            if ch.isLetter || ch.isNumber || ("'’".contains(ch) && !word.isEmpty) { word.append(ch); ended = false; continue }
            finish()
            // "example.com" and "3.5" are not the end of a sentence.
            if ch.isNewline || ch.isWhitespace && ended { startsSentence = true }
            if !ch.isWhitespace { ended = ".!?…".contains(ch) || ended && "\"')]”’".contains(ch) }
            if "。！？".contains(ch) { startsSentence = true }
            output.append(ch)
        }
        finish()
        return output
    }
}

// MARK: - Encoding

enum TextEncoder {
    enum Method: String, CaseIterable, Identifiable {
        case base64 = "Base64"
        case base64URL = "Base64 URL-safe"
        case url = "URL"
        case html = "HTML entities"
        case hex = "Hex"
        var id: String { rawValue }
    }

    private static let urlUnreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static func encode(_ text: String, _ method: Method) -> String {
        switch method {
        case .base64:
            return Data(text.utf8).base64EncodedString()
        case .base64URL:
            return Data(text.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        case .url:
            return text.addingPercentEncoding(withAllowedCharacters: urlUnreserved) ?? text
        case .html:
            return htmlEscape(text)
        case .hex:
            return HexCodec.encode(Data(text.utf8))
        }
    }

    static func htmlEscape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s {
            switch ch {
            case "&": out.append(contentsOf: "&amp;")
            case "<": out.append(contentsOf: "&lt;")
            case ">": out.append(contentsOf: "&gt;")
            case "\"": out.append(contentsOf: "&quot;")
            case "'": out.append(contentsOf: "&#39;")
            default: out.append(ch)
            }
        }
        return out
    }
}

// MARK: - Decoding (with auto-detection)

enum TextDecoder {
    struct Decoded: Equatable {
        let format: String
        let output: String
    }

    enum Format: String, CaseIterable, Identifiable {
        case auto = "Auto-detect"
        case base64 = "Base64"
        case url = "URL"
        case html = "HTML entities"
        case hex = "Hex"
        var id: String { rawValue }
    }

    static func decode(_ text: String, as format: Format) -> Decoded? {
        switch format {
        case .auto: return autoDecode(text)
        case .base64: return base64Decode(text).map { Decoded(format: "Base64", output: $0) }
        case .url: return urlDecode(text).map { Decoded(format: "URL", output: $0) }
        case .html: return Decoded(format: "HTML entities", output: htmlUnescape(text))
        case .hex: return hexDecode(text).map { Decoded(format: "Hex", output: $0) }
        }
    }

    static func autoDecode(_ text: String) -> Decoded? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }

        if t.range(of: "%[0-9A-Fa-f]{2}", options: .regularExpression) != nil,
           let decoded = urlDecode(t), decoded != t {
            return Decoded(format: "URL", output: decoded)
        }
        if t.range(of: "&(#[0-9]+|#x[0-9A-Fa-f]+|[a-zA-Z][a-zA-Z0-9]+);", options: .regularExpression) != nil {
            let decoded = htmlUnescape(t)
            if decoded != t { return Decoded(format: "HTML entities", output: decoded) }
        }
        if looksLikeBase64(t), let decoded = base64Decode(t), isPrintable(decoded) {
            return Decoded(format: "Base64", output: decoded)
        }
        if looksLikeHex(t), let decoded = hexDecode(t), isPrintable(decoded) {
            return Decoded(format: "Hex", output: decoded)
        }
        return nil
    }

    /// Standard and URL-safe Base64, with or without padding, line breaks or a
    /// "data:…;base64," prefix. Anything else in the text makes it something else.
    static func base64Data(_ s: String) -> Data? {
        var text = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("data:"), let marker = text.range(of: ";base64,", options: .caseInsensitive) { text = String(text[marker.upperBound...]) }
        text.removeAll { $0.isWhitespace }
        while text.last == "=" { text.removeLast() }
        guard !text.isEmpty, text.utf8.count % 4 != 1 else { return nil }
        text = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: text + String(repeating: "=", count: (4 - text.utf8.count % 4) % 4))
    }

    static func base64Decode(_ s: String) -> String? { base64Data(s).flatMap { String(data: $0, encoding: .utf8) } }

    /// Decodes every valid %XX and leaves the rest, so "100% of caf%C3%A9" still reads.
    static func urlDecode(_ s: String) -> String? {
        // A form writes a space as "+"; a text that writes %20 means the plus itself.
        let source = Array((s.contains("%20") ? s : s.replacingOccurrences(of: "+", with: " ")).utf8)
        func digit(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 48...57: return byte - 48
            case 65...70: return byte - 55
            case 97...102: return byte - 87
            default: return nil
            }
        }
        var output: [UInt8] = [], index = 0
        output.reserveCapacity(source.count)
        while index < source.count {
            if source[index] == 37, index + 2 < source.count, let high = digit(source[index + 1]), let low = digit(source[index + 2]) {
                output.append(high << 4 | low); index += 3
            } else { output.append(source[index]); index += 1 }
        }
        return String(bytes: output, encoding: .utf8)
    }

    /// "48 69", "0x48 0x69", "\x48\x69", "48:69" and plain "4869".
    static func hexData(_ s: String) -> Data? {
        let cleaned = s.replacingOccurrences(of: #"\\x|0[xX]|[\s:,]"#, with: "", options: .regularExpression)
        let digits = Array(cleaned.utf8)
        guard digits.count % 2 == 0, !digits.isEmpty else { return nil }
        func value(_ digit: UInt8) -> UInt8? {
            switch digit { case 48...57: return digit - 48; case 65...70: return digit - 55; case 97...102: return digit - 87; default: return nil }
        }
        var bytes: [UInt8] = []
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let high = value(digits[index]), let low = value(digits[index + 1]) else { return nil }
            bytes.append(high << 4 | low)
        }
        return Data(bytes)
    }

    static func hexDecode(_ s: String) -> String? { hexData(s).flatMap { String(data: $0, encoding: .utf8) } }

    /// Why a chosen format gives no text, when there is something useful to say.
    static func explanation(_ text: String, as format: Format) -> String? {
        let decoded: (name: String, data: Data?)
        switch format {
        case .base64: decoded = ("Base64", base64Data(text))
        case .hex: decoded = ("hex", hexData(text))
        // Ordinary words are valid Base64 too; only a clear case is worth explaining.
        case .auto where looksLikeBase64(text) && (text.contains("=") || text.contains(";base64,") || text.utf8.count >= 24 && text.contains(where: \.isNumber) && text.contains(where: \.isUppercase)): decoded = ("Base64", base64Data(text))
        default: return nil
        }
        guard let data = decoded.data else { return format == .auto ? nil : "This is not valid \(decoded.name)." }
        guard String(data: data, encoding: .utf8) == nil else { return nil }
        return "This \(decoded.name) holds \(data.count == 1 ? "1 byte" : "\(data.count.formatted()) bytes") of \(kind(of: data) ?? "binary data"), not text."
    }

    private static func kind(of data: Data) -> String? {
        for (name, magic) in [("a PNG image", [0x89, 0x50, 0x4E, 0x47]), ("a JPEG image", [0xFF, 0xD8, 0xFF]), ("gzip data", [0x1F, 0x8B]), ("a certificate or key", [0x30, 0x82])] as [(String, [UInt8])]
        where data.starts(with: magic) { return name }
        return nil
    }

    /// Reads each entity once, so "&amp;lt;" is the text "&lt;" and not "<".
    static func htmlUnescape(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var output = "", rest = s[...]
        output.reserveCapacity(s.utf8.count)
        while let start = rest.firstIndex(of: "&") {
            output += rest[..<start]
            rest = rest[start...]
            let limit = rest.prefix(12)
            if let end = limit.firstIndex(of: ";"), let text = entity(rest[rest.index(after: start)..<end]) {
                output += text
                rest = rest[rest.index(after: end)...]
            } else {
                output.append("&")
                rest = rest.dropFirst()
            }
        }
        return output + rest
    }

    private static func entity(_ name: Substring) -> String? {
        guard name.first == "#" else { return namedEntities[String(name)] }
        let digits = name.dropFirst(), hex = digits.first == "x" || digits.first == "X"
        guard let code = UInt32(hex ? digits.dropFirst() : digits, radix: hex ? 16 : 10), code != 0 else { return nil }
        // Old pages write Windows-1252 codes: &#146; is ’.
        if (128..<160).contains(code), let text = String(bytes: [UInt8(code)], encoding: .windowsCP1252) { return text }
        return Unicode.Scalar(code).map { String(Character($0)) }
    }

    private static let namedEntities: [String: String] = {
        var table = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ensp": " ", "emsp": " ", "thinsp": " ", "zwnj": "\u{200C}", "zwj": "\u{200D}",
            "ndash": "–", "mdash": "—", "lsquo": "‘", "rsquo": "’", "sbquo": "‚", "ldquo": "“", "rdquo": "”", "bdquo": "„", "hellip": "…", "bull": "•", "middot": "·",
            "trade": "™", "euro": "€", "dagger": "†", "Dagger": "‡", "permil": "‰", "lsaquo": "‹", "rsaquo": "›", "larr": "←", "uarr": "↑", "rarr": "→", "darr": "↓", "harr": "↔",
            "minus": "−", "ne": "≠", "le": "≤", "ge": "≥", "asymp": "≈", "infin": "∞", "sum": "∑", "radic": "√", "part": "∂", "int": "∫", "OElig": "Œ", "oelig": "œ", "Scaron": "Š", "scaron": "š",
            "hearts": "♥", "check": "✓", "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "Delta": "Δ", "lambda": "λ", "mu": "μ", "pi": "π", "sigma": "σ", "Sigma": "Σ", "omega": "ω", "Omega": "Ω",
            "lbrace": "{", "rbrace": "}", "lbrack": "[", "rbrack": "]", "lpar": "(", "rpar": ")", "colon": ":", "comma": ",", "period": ".", "sol": "/", "NewLine": "\n", "Tab": "\t"]
        // ISO 8859-1, U+00A1 to U+00FF, in order.
        let latin = "iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml"
        for (offset, name) in latin.split(separator: " ").enumerated() { table[String(name)] = String(Character(Unicode.Scalar(UInt32(0xA1 + offset))!)) }
        return table
    }()

    // Heuristics

    static func looksLikeBase64(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.lowercased().hasPrefix("data:"), t.prefix(200).contains(";base64,") { return true }
        // Wrapped at a fixed width, as in mail and PEM files, but never words with spaces between them.
        let lines = t.split(whereSeparator: \.isNewline)
        guard t.utf8.count >= 8, lines.count == 1 || lines.dropLast().allSatisfy({ $0.utf8.count == lines[0].utf8.count && $0.utf8.count >= 40 }) else { return false }
        return t.range(of: "^[A-Za-z0-9+/_\\-\r\n]+={0,2}$", options: .regularExpression) != nil
    }

    static func looksLikeHex(_ s: String) -> Bool {
        let t = s.replacingOccurrences(of: #"\\x|0[xX]|[\s:,]"#, with: "", options: .regularExpression)
        guard t.count >= 4, t.count % 2 == 0 else { return false }
        return t.range(of: "^[0-9A-Fa-f]+$", options: .regularExpression) != nil
    }

    static func isPrintable(_ s: String) -> Bool {
        guard !s.isEmpty else { return false }
        return !s.unicodeScalars.contains { scalar in
            // Reject C0 control characters other than tab/newline/carriage return.
            scalar.value < 0x20 && scalar != "\t" && scalar != "\n" && scalar != "\r"
        }
    }
}

// MARK: - Hashing

enum HashTool {
    enum Algorithm: String, CaseIterable, Identifiable {
        case md5 = "MD5"
        case sha1 = "SHA-1"
        case sha256 = "SHA-256"
        case sha512 = "SHA-512"
        var id: String { rawValue }
    }

    static func hash(_ text: String, _ algorithm: Algorithm) -> String {
        let data = Data(text.utf8)
        switch algorithm {
        case .md5: return hex(Insecure.MD5.hash(data: data))
        case .sha1: return hex(Insecure.SHA1.hash(data: data))
        case .sha256: return hex(SHA256.hash(data: data))
        case .sha512: return hex(SHA512.hash(data: data))
        }
    }

    private static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        HexCodec.encode(digest)
    }
}

// MARK: - Line operations

enum LineTool {
    enum Operation: String, CaseIterable, Identifiable {
        case sortAscending = "Sort A→Z"
        case sortDescending = "Sort Z→A"
        case reverse = "Reverse"
        case dedupe = "Remove duplicates"
        case removeEmpty = "Remove empty lines"
        case trim = "Trim each line"
        case tally = "Count repeats"
        case number = "Number lines"
        case join = "Join with commas"
        case quote = "Quoted list"
        case split = "Split at commas"
        var id: String { rawValue }
    }

    /// Lines without their line endings. The end of the last line is not one more line.
    static func lines(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
    }

    static func apply(_ text: String, _ operation: Operation) -> String {
        var lines = lines(text)
        let endsWithNewline = lines.count > 1 && lines.last == ""
        if endsWithNewline { lines.removeLast() }
        var output: [String]
        var filled: [String] { lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        switch operation {
        // file2 comes before file10.
        case .sortAscending: output = lines.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        case .sortDescending: output = lines.sorted { $0.localizedStandardCompare($1) == .orderedDescending }
        case .reverse: output = lines.reversed()
        case .dedupe:
            var seen = Set<String>()
            output = lines.filter { seen.insert($0).inserted }
        case .removeEmpty: output = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        case .trim: output = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        case .tally:
            var counts: [String: Int] = [:], order: [String] = []
            for line in lines { if counts.updateValue(counts[line, default: 0] + 1, forKey: line) == nil { order.append(line) } }
            let rows = order.enumerated().sorted { (counts[$0.element]!, $1.offset) > (counts[$1.element]!, $0.offset) }
            output = rows.map { "\(counts[$0.element]!)\t\($0.element)" }
        case .number:
            let width = String(lines.count).count
            output = lines.enumerated().map { index, line in
                let number = String(index + 1)
                return String(repeating: " ", count: width - number.count) + number + "  " + line
            }
        case .join: return filled.joined(separator: ", ")
        case .quote: return filled.map { "'" + $0.replacingOccurrences(of: "'", with: "''") + "'" }.joined(separator: ", ")
        case .split:
            return text.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isNewline || $0 == "，" || $0 == "、" })
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
        }
        return output.joined(separator: "\n") + (endsWithNewline && !output.isEmpty ? "\n" : "")
    }
}

// MARK: - Counting

enum TextStats {
    static func characters(_ s: String) -> Int { s.count }

    static func charactersNoSpaces(_ s: String) -> Int { s.reduce(0) { $1.isWhitespace ? $0 : $0 + 1 } }

    /// Chinese and Japanese have no spaces: each character counts as a word there.
    static func words(_ s: String) -> Int {
        var count = 0, inWord = false
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: count += 1; inWord = false
            case 0x3000...0x303F, 0xFF01...0xFF0F, 0xFF1A...0xFF20: inWord = false
            default:
                if scalar.properties.isWhitespace { inWord = false }
                else if !inWord { count += 1; inWord = true }
            }
        }
        return count
    }

    static func lines(_ s: String) -> Int {
        guard !s.isEmpty else { return 0 }
        let lines = LineTool.lines(s)
        return lines.count > 1 && lines.last == "" ? lines.count - 1 : lines.count
    }
}

private enum HexCodec {
    private static let digits = Array("0123456789abcdef".utf8)

    static func encode<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        var output: [UInt8] = []
        output.reserveCapacity(bytes.underestimatedCount * 2)
        for byte in bytes {
            output.append(digits[Int(byte >> 4)])
            output.append(digits[Int(byte & 0x0f)])
        }
        return String(decoding: output, as: UTF8.self)
    }
}
