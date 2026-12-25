import Foundation

/// XML is represented as an ordered tree, so repeated children, namespaces,
/// attributes and text on either side of a child never silently disappear.
final class OrderedXML: NSObject, XMLParserDelegate {
    private struct Element { let name: String, attributes: [String: String]; var children: [DeveloperJSON] = [] }
    private var stack: [Element] = [], root: DeveloperJSON?, failure: String?, count = 0
    static func run(_ input: String, isPlain: Bool) throws -> WorkbenchResult {
        let tree = try convert(input)
        guard isPlain else { return WorkbenchResult(text: tree.formatted(), status: "Ordered tree · attributes and mixed content preserved") }
        var isMixed = false
        guard case .object(let root) = tree, case .string(let name)? = root["name"] else { throw UtilityError("The XML has no root element.") }
        let plain = DeveloperJSON.object([name: plainValue(tree, isMixed: &isMixed)])
        return WorkbenchResult(text: plain.formatted(), status: "Repeated elements become lists · @ marks attributes",
                               notice: isMixed ? "Some elements mix text with other elements. Ordered tree keeps their exact order." : nil)
    }
    /// The shape people expect: an element with only text is that text, attributes get an @.
    private static func plainValue(_ node: DeveloperJSON, isMixed: inout Bool) -> DeveloperJSON {
        guard case .object(let element) = node else { return node }
        var object = JSONObject(), texts: [String] = [], lists = Set<String>()
        if case .object(let attributes)? = element["attributes"] { for (key, value) in attributes { object["@" + key] = value } }
        if case .array(let children)? = element["children"] {
            for child in children {
                if case .string(let text) = child { if !text.allSatisfy(\.isWhitespace) { texts.append(text.trimmingCharacters(in: .whitespacesAndNewlines)) }; continue }
                guard case .object(let fields) = child, case .string(let name)? = fields["name"] else { continue }
                let value = plainValue(child, isMixed: &isMixed)
                if let earlier = object[name] {
                    if lists.contains(name), case .array(let values) = earlier { object[name] = .array(values + [value]) } else { object[name] = .array([earlier, value]); lists.insert(name) }
                } else { object[name] = value }
            }
        }
        if object.isEmpty { return .string(texts.joined(separator: " ")) }
        if !texts.isEmpty {
            if object.keys.contains(where: { !$0.hasPrefix("@") }) { isMixed = true }
            object["#text"] = .string(texts.joined(separator: " "))
        }
        return .object(object)
    }
    static func convert(_ input: String) throws -> DeveloperJSON {
        guard !input.localizedCaseInsensitiveContains("<!DOCTYPE"), !input.localizedCaseInsensitiveContains("<!ENTITY") else { throw UtilityError("DTD and entity declarations are not supported. Paste self-contained XML.") }
        let delegate = OrderedXML(), parser = XMLParser(data: Data(input.utf8))
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = delegate
        guard parser.parse(), let result = delegate.root else { throw UtilityError(delegate.failure ?? "Invalid XML at line \(parser.lineNumber), column \(parser.columnNumber).") }
        return result
    }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) {
        count += 1
        guard stack.count < 64, count <= 20_000, !Task.isCancelled else { failure = "XML is limited to 64 levels and 20,000 elements."; parser.abortParsing(); return }
        stack.append(Element(name: qName ?? elementName, attributes: attributes))
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard !stack.isEmpty else { return }
        let i = stack.count - 1
        if case .string(let previous) = stack[i].children.last { stack[i].children[stack[i].children.count - 1] = .string(previous + string) }
        else { stack[i].children.append(.string(string)) }
    }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { self.parser(parser, foundCharacters: String(decoding: CDATABlock, as: UTF8.self)) }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard let element = stack.popLast() else { return }
        let value = DeveloperJSON.object(["name": .string(element.name), "attributes": .object(JSONObject(uniqueKeysWithValues: element.attributes.sorted { $0.key < $1.key }.map { ($0.key, .string($0.value)) })), "children": .array(element.children)])
        if stack.isEmpty { root = value } else { stack[stack.count - 1].children.append(value) }
    }
    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? { nil }
}
