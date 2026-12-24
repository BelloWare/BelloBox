import Foundation

/// JSON Tools: pretty, minified or checked, and forgiving about the almost-JSON
/// people actually have on the clipboard. A corrected copy always says so.
enum JSONFormatTool {
    static func run(_ input: String, mode: String, sortsKeys: Bool) throws -> WorkbenchResult {
        let value: DeveloperJSON
        do { value = try DeveloperJSON.parse(input) }
        catch let problem as UtilityError {
            guard mode != "Validate", let fixed = JSONRepair.make(input) else { throw problem }
            let text = try lay(out: fixed.json, value: DeveloperJSON.parse(fixed.json, allowsDuplicates: true), pretty: mode == "Pretty-print", sortsKeys: sortsKeys)
            return WorkbenchResult(text: text, status: "Corrected copy · numbers preserved", warning: true,
                                   notice: "\(problem.message.components(separatedBy: "\n")[0]) Corrected below: \(fixed.summary).")
        }
        if mode == "Validate" {
            return WorkbenchResult(text: "Valid JSON.\n\(input.utf8.count.formatted()) UTF-8 bytes · \(input.count.formatted()) characters", status: "Valid JSON")
        }
        let pretty = mode == "Pretty-print"
        // An API or a log often delivers a document as text inside a string.
        if case .string(let inner) = value, let first = inner.first(where: { !$0.isWhitespace }), "{[".contains(first), let document = try? DeveloperJSON.parse(inner) {
            return WorkbenchResult(text: try lay(out: inner, value: document, pretty: pretty, sortsKeys: sortsKeys),
                                   status: "The JSON inside this text · numbers preserved", notice: "The input is one text that holds JSON. The result shows the JSON inside it.")
        }
        return WorkbenchResult(text: try lay(out: input, value: value, pretty: pretty, sortsKeys: sortsKeys),
                               status: "Valid JSON · \(sortsKeys ? "keys sorted" : "key order kept") · numbers preserved")
    }

    private static func lay(out text: String, value: DeveloperJSON, pretty: Bool, sortsKeys: Bool) throws -> String {
        sortsKeys ? value.formatted(pretty: pretty, sortsKeys: true) : DeveloperJSON.reformatted(text, pretty: pretty)
    }
}

extension DeveloperJSON {
    /// For tools that turn JSON into something else: almost-JSON is corrected
    /// first, and `note` says how. The error describes the original text.
    static func read(_ text: String) throws -> (value: DeveloperJSON, note: String?) {
        do { return (try parse(text), nil) }
        catch let problem as UtilityError {
            guard let fixed = JSONRepair.make(text), let value = try? parse(fixed.json, allowsDuplicates: true) else { throw problem }
            return (value, "Input corrected first: \(fixed.summary)")
        }
    }
}
