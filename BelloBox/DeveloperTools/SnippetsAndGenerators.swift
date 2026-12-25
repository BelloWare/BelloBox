import Foundation
import Security

struct DeveloperSnippet: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var template: String
}
@MainActor
final class SnippetStore: ObservableObject {
    @Published private(set) var snippets: [DeveloperSnippet] = []
    private let url: URL
    private var loadFailure: String?
    init(url: URL? = nil) {
        self.url = url ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BelloBox/Snippets.json")
        if FileManager.default.fileExists(atPath: self.url.path) {
            do {
                let data = try Data(contentsOf: self.url, options: .mappedIfSafe)
                guard data.count <= 5_000_000 else { throw UtilityError("The snippet library exceeds 5 MB.") }
                snippets = try JSONDecoder().decode([DeveloperSnippet].self, from: data)
            } catch { loadFailure = "The saved snippet library could not be read. It has been kept intact at \(self.url.path)." }
        }
    }
    func save(_ snippet: DeveloperSnippet) throws {
        guard !snippet.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !snippet.template.isEmpty else { throw UtilityError("Give the snippet a name and some text.") }
        try UtilityLimits.check(snippet.template)
        var updated = snippets
        if let index = updated.firstIndex(where: { $0.id == snippet.id }) { updated[index] = snippet }
        else { updated.append(snippet) }
        try persist(updated)
    }
    func remove(_ id: UUID) throws { try persist(snippets.filter { $0.id != id }) }
    private func persist(_ values: [DeveloperSnippet]) throws {
        if let loadFailure { throw UtilityError(loadFailure) }
        let data = try JSONEncoder().encode(values)
        guard data.count <= 5_000_000 else { throw UtilityError("Keep your snippet library under 5 MB.") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        snippets = values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
enum SnippetTemplate {
    static let builtIn: Set<String> = ["selection", "date", "timestamp", "uuid"]
    static func customFields(_ text: String) -> [String] { placeholders(text).filter { !builtIn.contains($0) } }
    /// Nothing is left to fill in: no fields of its own, and text for {{selection}} if it asks for it.
    static func isReady(_ text: String, selection: String) -> Bool {
        customFields(text).isEmpty && (!selection.isEmpty || !placeholders(text).contains("selection"))
    }
    static func placeholders(_ text: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: #"\{\{([A-Za-z][A-Za-z0-9_ -]{0,59})\}\}"#)
        let ns = text as NSString
        var seen = Set<String>()
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }.filter { seen.insert($0).inserted }
    }
    static func render(_ text: String, selection: String, values: [String: String], now: Date = Date(), uuid: String = UUID().uuidString.lowercased()) -> String {
        let iso = ISO8601DateFormatter().string(from: now)
        var substitutions = values
        substitutions["selection"] = selection
        substitutions["date"] = String(iso.prefix(10))
        substitutions["timestamp"] = String(Int64(now.timeIntervalSince1970))
        substitutions["uuid"] = uuid
        // Replace matches in the original template only; inserted text is never evaluated again.
        let regex = try! NSRegularExpression(pattern: #"\{\{([A-Za-z][A-Za-z0-9_ -]{0,59})\}\}"#)
        let ns = text as NSString
        let result = NSMutableString(string: text)
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let key = ns.substring(with: match.range(at: 1))
            result.replaceCharacters(in: match.range, with: substitutions[key] ?? "{{\(key)}}")
        }
        return result as String
    }
}

enum GeneratorKind: String, CaseIterable {
    case uuid = "UUID", uuid7 = "UUID v7", ulid = "ULID", password = "Password", random = "Random string", lorem = "Placeholder text", timestamps = "Timestamps", records = "Sample records"
    var shortName: String {
        switch self {
        case .random: return "Random"
        case .lorem: return "Text"
        case .records: return "Records"
        case .timestamps: return "Times"
        default: return rawValue
        }
    }
    var hasLength: Bool { self == .random || self == .password }
}
enum GeneratorFormat: String, CaseIterable { case lines = "Lines", json = "JSON", csv = "CSV" }
enum DeveloperGenerator {
    private static func random(_ count: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { throw UtilityError("Secure random generation failed. Try again.") }
        return bytes
    }
    /// Six bytes of milliseconds since 1970, the start of a UUID v7 and a ULID.
    private static func clock(_ now: Date) -> [UInt8] {
        let milliseconds = UInt64(max(0, now.timeIntervalSince1970 * 1_000))
        return (0..<6).map { UInt8(truncatingIfNeeded: milliseconds >> (40 - 8 * UInt64($0))) }
    }
    /// RFC 9562: the time first, then random bits.
    static func uuid7(now: Date = Date()) throws -> String {
        var b = clock(now) + (try random(10))
        b[6] = b[6] & 0x0F | 0x70
        b[8] = b[8] & 0x3F | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15])).uuidString.lowercased()
    }
    static func ulid(now: Date = Date()) throws -> String {
        let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ"), bytes = clock(now) + (try random(10))
        // 128 bits in 26 characters of five bits, two empty bits in front.
        return String((0..<26).map { position -> Character in
            let value = (0..<5).reduce(0) { value, offset in
                let bit = position * 5 + offset - 2
                return value << 1 | (bit < 0 ? 0 : Int(bytes[bit / 8] >> UInt8(7 - bit % 8)) & 1)
            }
            return alphabet[value]
        })
    }
    /// Every kind of character at least once, without the ones that look alike.
    static func password(length: Int) throws -> String {
        guard (8...128).contains(length) else { throw UtilityError("Choose a password length from 8 to 128.") }
        let kinds = ["abcdefghijkmnopqrstuvwxyz", "ABCDEFGHJKLMNPQRSTUVWXYZ", "23456789", "!#$%&*+-=?@_"].map(Array.init), alphabet = kinds.flatMap { $0 }
        while true {
            var output: [Character] = []
            while output.count < length {
                for byte in try random(64) where Int(byte) < 256 - 256 % alphabet.count && output.count < length { output.append(alphabet[Int(byte) % alphabet.count]) }
            }
            // Drawing again keeps every position equally random.
            if kinds.allSatisfy({ kind in output.contains { kind.contains($0) } }) { return String(output) }
        }
    }
    static func loremParagraph(_ index: Int) -> String {
        let sentences = ["Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua.",
            "Ut enim ad minim veniam, quis nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo consequat.",
            "Duis aute irure dolor in reprehenderit in voluptate velit esse cillum dolore eu fugiat nulla pariatur.",
            "Excepteur sint occaecat cupidatat non proident, sunt in culpa qui officia deserunt mollit anim id est laborum.",
            "Sed ut perspiciatis unde omnis iste natus error sit voluptatem accusantium doloremque laudantium.",
            "Nemo enim ipsam voluptatem quia voluptas sit aspernatur aut odit aut fugit.",
            "At vero eos et accusamus et iusto odio dignissimos ducimus qui blanditiis praesentium voluptatum deleniti atque corrupti."]
        return (0..<4).map { sentences[(index * 4 + $0) % sentences.count] }.joined(separator: " ")
    }
    static func lorem(paragraphs: Int) -> String { (0..<paragraphs).map(loremParagraph).joined(separator: "\n\n") }
    static func randomString(length: Int) throws -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        guard (1...256).contains(length) else { throw UtilityError("Choose a random-string length from 1 to 256.") }
        var output = ""
        while output.count < length {
            var bytes = [UInt8](repeating: 0, count: 64)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw UtilityError("Secure random generation failed. Try again.") }
            for byte in bytes where byte < 248 {
                output.append(alphabet[Int(byte) % alphabet.count])
                if output.count == length { break }
            }
        }
        return output
    }
    static func generate(kind: GeneratorKind, count: Int, length: Int, format: GeneratorFormat, now: Date = Date()) throws -> String {
        guard (1...1_000).contains(count) else { throw UtilityError("Generate between 1 and 1,000 items.") }
        let values: [DeveloperJSON] = try (0..<count).map { index in
            switch kind {
            case .uuid: return .string(UUID().uuidString.lowercased())
            case .uuid7: return .string(try uuid7(now: now.addingTimeInterval(Double(index) / 1_000)))
            case .ulid: return .string(try ulid(now: now.addingTimeInterval(Double(index) / 1_000)))
            case .password: return .string(try password(length: min(128, max(8, length))))
            case .lorem: return .string(loremParagraph(index))
            case .random: return .string(try randomString(length: length))
            case .timestamps: return .number(String(Int64(now.timeIntervalSince1970) + Int64(index)))
            case .records: return .object(["id": .string(UUID().uuidString.lowercased()), "name": .string("Example \(index + 1)"), "email": .string("user\(index + 1)@example.com"), "active": .bool(index % 2 == 0)])
            }
        }
        switch format {
        case .lines: return values.map { $0.scalarText }.joined(separator: kind == .lorem ? "\n\n" : "\n")
        case .json: return DeveloperJSON.array(values).formatted()
        case .csv: return try CSVCodec.encode(.array(kind == .records ? values : values.map { .object(["value": $0]) }), delimiter: ",")
        }
    }
}
