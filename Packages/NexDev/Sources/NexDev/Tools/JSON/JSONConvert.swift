import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public enum DataFormat: String, Codable, CaseIterable, Sendable, Identifiable {
    case json, yaml, xml, csv, plist
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .json: "JSON"
        case .yaml: "YAML"
        case .xml: "XML"
        case .csv: "CSV"
        case .plist: "Property List"
        }
    }
    public var fileExtension: String { self == .plist ? "plist" : rawValue }
}

public enum JSONConvert {
    // MARK: Out

    public static func string(_ v: JSONValue, as format: DataFormat, indent: JSONIndent = .two) throws -> String {
        switch format {
        case .json: return JSONWriter.write(v, indent: indent)
        case .yaml: return toYAML(v)
        case .xml: return toXML(v)
        case .csv: return try toCSV(v)
        case .plist: return try toPlist(v)
        }
    }

    public static func parse(_ text: String, from format: DataFormat) throws -> JSONValue {
        switch format {
        case .json: return try JSONParser.parse(text).value
        case .yaml: return try YAMLReader.parse(text)
        case .xml: return try XMLToJSON.parse(text)
        case .csv: return try fromCSV(text)
        case .plist: return try fromPlist(text)
        }
    }

    /// Guesses the format of pasted text.
    public static func detect(_ text: String) -> DataFormat {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("{") || t.hasPrefix("[") { return .json }
        if t.hasPrefix("<?xml"), t.contains("<plist") { return .plist }
        if t.hasPrefix("<plist") { return .plist }
        if t.hasPrefix("<") { return .xml }
        if t.hasPrefix("---") || t.range(of: "^[A-Za-z_][\\w -]*:( |$)", options: [.regularExpression, .anchored]) != nil { return .yaml }
        if let first = t.split(separator: "\n").first, first.contains(",") || first.contains(";") || first.contains("\t") { return .csv }
        return .yaml
    }

    // MARK: YAML

    public static func toYAML(_ v: JSONValue) -> String {
        var out = ""
        switch v {
        case .array, .object: yamlBlock(v, level: 0, into: &out)
        default: out = yamlScalar(v)
        }
        return out.hasSuffix("\n") ? String(out.dropLast()) : out
    }

    static func yamlBlock(_ v: JSONValue, level: Int, into out: inout String) {
        let pad = String(repeating: "  ", count: level)
        switch v {
        case .object(let o):
            for (k, val) in o {
                let key = yamlKey(k)
                switch val {
                case .object(let c) where !c.isEmpty:
                    out += "\(pad)\(key):\n"; yamlBlock(val, level: level + 1, into: &out)
                case .array(let c) where !c.isEmpty:
                    out += "\(pad)\(key):\n"; yamlBlock(val, level: level, into: &out)
                default:
                    out += "\(pad)\(key): \(yamlScalar(val))\n"
                }
            }
        case .array(let a):
            for item in a {
                switch item {
                case .object(let c) where !c.isEmpty:
                    var inner = ""
                    yamlBlock(item, level: level + 1, into: &inner)
                    // First line goes after "- ".
                    let innerPad = String(repeating: "  ", count: level + 1)
                    out += "\(pad)- " + String(inner.dropFirst(innerPad.count))
                case .array(let c) where !c.isEmpty:
                    var inner = ""
                    yamlBlock(item, level: level + 1, into: &inner)
                    let innerPad = String(repeating: "  ", count: level + 1)
                    out += "\(pad)- " + String(inner.dropFirst(innerPad.count))
                default:
                    out += "\(pad)- \(yamlScalar(item))\n"
                }
            }
        default:
            out += pad + yamlScalar(v) + "\n"
        }
    }

    static func yamlKey(_ k: String) -> String {
        let plain = !k.isEmpty && k.range(of: "^[A-Za-z0-9_][A-Za-z0-9_ .-]*$", options: .regularExpression) != nil
            && !k.hasSuffix(" ") && !yamlReserved(k)
        return plain ? k : JSONWriter.quote(k)
    }

    static func yamlReserved(_ s: String) -> Bool {
        let lower = s.lowercased()
        return ["true", "false", "yes", "no", "on", "off", "null", "~", "y", "n"].contains(lower)
            || Double(s) != nil || s.range(of: "^0[xo][0-9a-f]+$", options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func yamlScalar(_ v: JSONValue) -> String {
        switch v {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .number(let n): return n
        case .array: return "[]"
        case .object: return "{}"
        case .string(let s):
            let special = "-?:,[]{}#&*!|>'\"%@`"
            let needsQuotes = s.isEmpty || yamlReserved(s) || s.first.map { special.contains($0) || $0 == " " } == true
                || s.last == " " || s.contains(": ") || s.contains(" #") || s.contains("\n") || s.contains("\t")
                || s.hasSuffix(":") || s.unicodeScalars.contains { $0.value < 0x20 }
            return needsQuotes ? JSONWriter.quote(s) : s
        }
    }

    // MARK: XML

    public static func toXML(_ v: JSONValue, root: String = "root") -> String {
        var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        xmlElement(name: root, value: v, level: 0, into: &out)
        return out.hasSuffix("\n") ? String(out.dropLast()) : out
    }

    static func xmlName(_ k: String) -> String {
        var s = k.replacingOccurrences(of: "[^A-Za-z0-9_.-]", with: "_", options: .regularExpression)
        if s.isEmpty || s.first!.isNumber || s.first == "-" || s.first == "." || s.lowercased().hasPrefix("xml") { s = "_" + s }
        return s
    }

    static func xmlElement(name: String, value: JSONValue, level: Int, into out: inout String) {
        let pad = String(repeating: "  ", count: level)
        let n = xmlName(name)
        switch value {
        case .object(let o):
            // "@attr" keys become attributes and "#text" becomes text (the reverse of XML → JSON).
            let attrs = o.filter { $0.key.hasPrefix("@") }
            let text = o.first { $0.key == "#text" }?.value
            let children = o.filter { !$0.key.hasPrefix("@") && $0.key != "#text" }
            var open = "<\(n)"
            for a in attrs { open += " \(xmlName(String(a.key.dropFirst())))=\"\(xmlEscape(scalarText(a.value), attribute: true))\"" }
            if children.isEmpty {
                if let text { out += "\(pad)\(open)>\(xmlEscape(scalarText(text)))</\(n)>\n" }
                else { out += "\(pad)\(open)/>\n" }
                return
            }
            out += "\(pad)\(open)>\n"
            if let text { out += "\(pad)  \(xmlEscape(scalarText(text)))\n" }
            for c in children {
                if case .array(let items) = c.value {
                    for item in items { xmlElement(name: c.key, value: item, level: level + 1, into: &out) }
                } else {
                    xmlElement(name: c.key, value: c.value, level: level + 1, into: &out)
                }
            }
            out += "\(pad)</\(n)>\n"
        case .array(let a):
            out += "\(pad)<\(n)>\n"
            for item in a { xmlElement(name: "item", value: item, level: level + 1, into: &out) }
            out += "\(pad)</\(n)>\n"
        case .null:
            out += "\(pad)<\(n)/>\n"
        default:
            out += "\(pad)<\(n)>\(xmlEscape(scalarText(value)))</\(n)>\n"
        }
    }

    static func scalarText(_ v: JSONValue) -> String {
        switch v {
        case .null: ""
        case .bool(let b): b ? "true" : "false"
        case .number(let n): n
        case .string(let s): s
        default: JSONWriter.write(v, indent: .minified)
        }
    }

    static func xmlEscape(_ s: String, attribute: Bool = false) -> String {
        var r = s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        if attribute { r = r.replacingOccurrences(of: "\"", with: "&quot;") }
        return r
    }

    // MARK: CSV

    /// Flattens nested objects into dot paths ("address.city"); arrays inside rows become JSON text.
    public static func toCSV(_ v: JSONValue, delimiter: Character = ",") throws -> String {
        let rows: [JSONValue]
        switch v {
        case .array(let a): rows = a
        case .object: rows = [v]
        default: throw CodecError("CSV needs an array of objects (or one object).")
        }
        var headers: [String] = []
        var seen = Set<String>()
        var flatRows: [[String: String]] = []
        for row in rows {
            var flat: [String: String] = [:]
            flatten(row, prefix: "", into: &flat, order: &headers, seen: &seen)
            flatRows.append(flat)
        }
        if headers.isEmpty { return "" }
        var out = headers.map { csvField($0, delimiter) }.joined(separator: String(delimiter))
        for r in flatRows {
            out += "\n" + headers.map { csvField(r[$0] ?? "", delimiter) }.joined(separator: String(delimiter))
        }
        return out
    }

    static func flatten(_ v: JSONValue, prefix: String, into flat: inout [String: String], order: inout [String], seen: inout Set<String>) {
        func put(_ key: String, _ value: String) {
            if seen.insert(key).inserted { order.append(key) }
            flat[key] = value
        }
        switch v {
        case .object(let o):
            if o.isEmpty && !prefix.isEmpty { put(prefix, "{}") }
            for (k, val) in o { flatten(val, prefix: prefix.isEmpty ? k : "\(prefix).\(k)", into: &flat, order: &order, seen: &seen) }
        case .array:
            put(prefix.isEmpty ? "value" : prefix, JSONWriter.write(v, indent: .minified))
        default:
            put(prefix.isEmpty ? "value" : prefix, scalarText(v))
        }
    }

    static func csvField(_ s: String, _ d: Character) -> String {
        if s.contains(d) || s.contains("\"") || s.contains("\n") || s.contains("\r") || s.hasPrefix(" ") || s.hasSuffix(" ") {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }

    /// RFC 4180 reader with delimiter detection (comma, semicolon, tab). Numbers and true/false are typed.
    public static func parseCSV(_ text: String) -> [[String]] {
        let firstLine = text.prefix { $0 != "\n" }
        let candidates: [Character] = [",", ";", "\t", "|"]
        let d = candidates.max { a, b in firstLine.filter { $0 == a }.count < firstLine.filter { $0 == b }.count } ?? ","
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            if inQuotes {
                if c == "\"" {
                    let n = text.index(after: i)
                    if n < text.endIndex, text[n] == "\"" { field.append("\""); i = n }
                    else { inQuotes = false }
                } else { field.append(c) }
            } else if c == "\"" && field.isEmpty {
                inQuotes = true
            } else if c == d {
                row.append(field); field = ""
            } else if c == "\n" || c == "\r\n" || c == "\r" {
                row.append(field); field = ""
                rows.append(row); row = []
            } else {
                field.append(c)
            }
            i = text.index(after: i)
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows.filter { !($0.count == 1 && $0[0].isEmpty) }
    }

    public static func fromCSV(_ text: String) throws -> JSONValue {
        let rows = parseCSV(text)
        guard let header = rows.first else { throw CodecError("The CSV is empty.") }
        var keys: [String] = []
        for (i, h) in header.enumerated() {
            var k = h.trimmingCharacters(in: .whitespaces)
            if k.isEmpty { k = "column\(i + 1)" }
            while keys.contains(k) { k += "_" }
            keys.append(k)
        }
        return .array(rows.dropFirst().map { r in
            .object(keys.enumerated().map { i, k in (key: k, value: typed(i < r.count ? r[i] : "")) })
        })
    }

    static func typed(_ s: String) -> JSONValue {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t == "true" { return .bool(true) }
        if t == "false" { return .bool(false) }
        if t == "null" { return .null }
        // Keep leading zeros (phone numbers, ZIP codes) as text.
        if t.range(of: "^-?(0|[1-9][0-9]*)(\\.[0-9]+)?([eE][-+]?[0-9]+)?$", options: .regularExpression) != nil, t.count < 30 {
            return .number(t)
        }
        return .string(s)
    }

    // MARK: Property list

    static func plistObject(_ v: JSONValue) -> Any? {
        switch v {
        case .null: return nil
        case .bool(let b): return b
        case .number(let n): return Int(n).map { $0 as Any } ?? Double(n) ?? n
        case .string(let s): return s
        case .array(let a): return a.compactMap(plistObject)
        case .object(let o):
            var d: [String: Any] = [:]
            for (k, val) in o { if let x = plistObject(val) { d[k] = x } }
            return d
        }
    }

    public static func toPlist(_ v: JSONValue) throws -> String {
        guard let obj = plistObject(v) else { throw CodecError("A property list can't be just null.") }
        let data = try PropertyListSerialization.data(fromPropertyList: obj, format: .xml, options: 0)
        return String(decoding: data, as: UTF8.self)
    }

    public static func fromPlist(_ text: String) throws -> JSONValue {
        do {
            let obj = try PropertyListSerialization.propertyList(from: Data(text.utf8), options: [], format: nil)
            return JSONValue(foundation: obj)
        } catch {
            throw CodecError("This isn't a valid property list.")
        }
    }
}

// MARK: - XML → JSON

/// Elements become keys; repeated elements become arrays; attributes become "@name"; text in an element with
/// children or attributes becomes "#text".
final class XMLToJSON: NSObject, XMLParserDelegate {
    private final class Node {
        let name: String
        var attributes: [(String, String)]
        var children: [Node] = []
        var text = ""
        init(name: String, attributes: [(String, String)]) { self.name = name; self.attributes = attributes }
    }

    private var stack: [Node] = []
    private var root: Node?

    static func parse(_ text: String) throws -> JSONValue {
        let handler = XMLToJSON()
        let parser = XMLParser(data: Data(text.utf8))
        parser.delegate = handler
        guard parser.parse(), let root = handler.root else {
            let e = parser.parserError as NSError?
            throw CodecError("This isn't valid XML (line \(parser.lineNumber), column \(parser.columnNumber))\(e.map { ": \($0.localizedDescription)" } ?? ".")")
        }
        return .object([(key: root.name, value: value(of: root))])
    }

    private static func value(of n: Node) -> JSONValue {
        let text = n.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.children.isEmpty && n.attributes.isEmpty { return text.isEmpty ? .null : JSONConvert.typed(text) }
        var members: [(key: String, value: JSONValue)] = n.attributes.map { (key: "@" + $0.0, value: JSONConvert.typed($0.1)) }
        var order: [String] = []
        var groups: [String: [JSONValue]] = [:]
        for c in n.children {
            if groups[c.name] == nil { order.append(c.name) }
            groups[c.name, default: []].append(value(of: c))
        }
        for name in order {
            let vals = groups[name] ?? []
            members.append((key: name, value: vals.count == 1 ? vals[0] : .array(vals)))
        }
        if !text.isEmpty { members.append((key: "#text", value: JSONConvert.typed(text))) }
        return .object(members)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        let node = Node(name: elementName, attributes: attributeDict.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
        stack.last?.children.append(node)
        if stack.isEmpty { root = node }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        _ = stack.popLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        stack.last?.text += String(decoding: CDATABlock, as: UTF8.self)
    }
}
