import Foundation

/// The fields of a JSON object in the order they were written, so converting,
/// redacting or generating code never shuffles someone's document. Two objects
/// with the same fields are equal whatever their order.
struct JSONObject: Equatable, Sequence, ExpressibleByDictionaryLiteral {
    private(set) var keys: [String] = []
    private var fields: [String: DeveloperJSON] = [:]

    init() {}
    init(dictionaryLiteral elements: (String, DeveloperJSON)...) { self.init(uniqueKeysWithValues: elements) }
    init<S: Sequence>(uniqueKeysWithValues pairs: S) where S.Element == (String, DeveloperJSON) {
        for (key, value) in pairs { self[key] = value }
    }

    var count: Int { keys.count }
    var isEmpty: Bool { keys.isEmpty }
    var values: [DeveloperJSON] { keys.map { fields[$0]! } }

    /// Replacing a value keeps its place; a new field goes last.
    subscript(key: String) -> DeveloperJSON? {
        get { fields[key] }
        set {
            if let newValue {
                if fields.updateValue(newValue, forKey: key) == nil { keys.append(key) }
            } else if fields.removeValue(forKey: key) != nil {
                keys.removeAll { $0 == key }
            }
        }
    }

    func mapValues<T>(_ transform: (DeveloperJSON) throws -> T) rethrows -> [(key: String, value: T)] {
        try keys.map { ($0, try transform(fields[$0]!)) }
    }

    func makeIterator() -> AnyIterator<(key: String, value: DeveloperJSON)> {
        var rest = keys.makeIterator()
        return AnyIterator { rest.next().map { ($0, fields[$0]!) } }
    }

    static func == (a: Self, b: Self) -> Bool { a.fields == b.fields }

    /// Every field name of the records, in the order they first appear.
    static func columns<S: Sequence>(of records: S) -> [String] where S.Element == JSONObject {
        var seen = Set<String>(), names: [String] = []
        for record in records { for key in record.keys where seen.insert(key).inserted { names.append(key) } }
        return names
    }
}
