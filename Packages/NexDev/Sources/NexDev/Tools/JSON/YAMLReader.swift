import Foundation
import Yams

/// YAML → JSONValue through Yams (keeps mapping order by reading the node tree).
enum YAMLReader {
    static func parse(_ text: String) throws -> JSONValue {
        do {
            guard let node = try Yams.compose(yaml: text) else { return .null }
            return convert(node)
        } catch {
            throw CodecError("This isn't valid YAML: \(error)")
        }
    }

    static func convert(_ node: Node) -> JSONValue {
        switch node {
        case .scalar(let s):
            if s.style == .doubleQuoted || s.style == .singleQuoted || s.style == .literal || s.style == .folded {
                return .string(s.string)
            }
            let t = s.string
            if t == "~" || t == "null" || t == "Null" || t == "NULL" || t.isEmpty { return .null }
            if ["true", "True", "TRUE"].contains(t) { return .bool(true) }
            if ["false", "False", "FALSE"].contains(t) { return .bool(false) }
            if t.range(of: "^-?(0|[1-9][0-9_]*)$", options: .regularExpression) != nil { return .number(t.replacingOccurrences(of: "_", with: "")) }
            if t.range(of: "^-?[0-9]*\\.[0-9]+([eE][-+]?[0-9]+)?$|^-?[0-9]+(\\.[0-9]*)?[eE][-+]?[0-9]+$", options: .regularExpression) != nil {
                var n = t
                if n.hasPrefix(".") { n = "0" + n }
                if n.hasPrefix("-.") { n = "-0" + n.dropFirst() }
                return .number(n)
            }
            if t.hasPrefix("0x"), let v = Int(t.dropFirst(2), radix: 16) { return .number(String(v)) }
            return .string(t)
        case .mapping(let m):
            return .object(m.map { pair in
                let key: String
                if case .scalar(let ks) = pair.key { key = ks.string } else { key = JSONWriter.write(convert(pair.key), indent: .minified) }
                return (key: key, value: convert(pair.value))
            })
        case .sequence(let seq):
            return .array(seq.map { convert($0) })
        default:
            return .null
        }
    }
}
