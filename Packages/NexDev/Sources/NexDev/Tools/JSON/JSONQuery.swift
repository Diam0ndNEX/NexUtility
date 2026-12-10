import Foundation

// MARK: - JSONPath

/// A practical JSONPath subset: $, .key, ['key'], [n], [-n], [a,b], [start:end], * , .. (recursive),
/// and filters [?(@.key)], [?(@.key == 'x')] with == != < <= > >=, also on nested paths (@.a.b) and @ itself.
public enum JSONPath {
    public struct Match: Sendable {
        public let path: String
        public let value: JSONValue
    }

    indirect enum Segment {
        case child(String)
        case index([Int])
        case slice(Int?, Int?)
        case wildcard
        case recursive(Segment?) // nil = all descendants
        case filter(Filter)
    }

    struct Filter {
        var path: [String]
        var op: String?
        var literal: JSONValue?
    }

    public static func query(_ expression: String, in root: JSONValue) throws -> [Match] {
        let segments = try parse(expression)
        var current = [Match(path: "$", value: root)]
        for seg in segments {
            current = current.flatMap { apply(seg, to: $0) }
        }
        return current
    }

    static func apply(_ seg: Segment, to m: Match) -> [Match] {
        switch seg {
        case .child(let k):
            if let v = m.value[k] { return [Match(path: m.path + pathPart(k), value: v)] }
            return []
        case .index(let idx):
            guard case .array(let a) = m.value else { return [] }
            return idx.compactMap { i in
                let j = i < 0 ? a.count + i : i
                return a.indices.contains(j) ? Match(path: m.path + "[\(j)]", value: a[j]) : nil
            }
        case .slice(let s, let e):
            guard case .array(let a) = m.value else { return [] }
            func norm(_ x: Int?, _ def: Int) -> Int {
                guard let x else { return def }
                return x < 0 ? max(0, a.count + x) : min(x, a.count)
            }
            let from = norm(s, 0), to = norm(e, a.count)
            guard from < to else { return [] }
            return (from..<to).map { Match(path: m.path + "[\($0)]", value: a[$0]) }
        case .wildcard:
            switch m.value {
            case .array(let a): return a.enumerated().map { Match(path: m.path + "[\($0.offset)]", value: $0.element) }
            case .object(let o): return o.map { Match(path: m.path + pathPart($0.key), value: $0.value) }
            default: return []
            }
        case .recursive(let inner):
            var all: [Match] = []
            func walk(_ x: Match) {
                all.append(x)
                for c in apply(.wildcard, to: x) { walk(c) }
            }
            walk(m)
            guard let inner else { return Array(all.dropFirst()) }
            return all.flatMap { apply(inner, to: $0) }
        case .filter(let f):
            return apply(.wildcard, to: m).filter { matches(f, $0.value) }
        }
    }

    static func pathPart(_ k: String) -> String {
        k.range(of: "^[A-Za-z_$][A-Za-z0-9_$]*$", options: .regularExpression) != nil ? ".\(k)" : "['\(k.replacingOccurrences(of: "'", with: "\\'"))']"
    }

    static func matches(_ f: Filter, _ v: JSONValue) -> Bool {
        var cur: JSONValue? = v
        for k in f.path { cur = cur?[k] }
        guard let value = cur else { return false }
        guard let op = f.op, let lit = f.literal else {
            if case .null = value { return false }
            if case .bool(false) = value { return false }
            return true
        }
        if case .number(let a) = value, case .number(let b) = lit, let x = Double(a), let y = Double(b) {
            switch op {
            case "==": return x == y
            case "!=": return x != y
            case "<": return x < y
            case "<=": return x <= y
            case ">": return x > y
            case ">=": return x >= y
            default: return false
            }
        }
        if case .string(let a) = value, case .string(let b) = lit {
            switch op {
            case "==": return a == b
            case "!=": return a != b
            case "<": return a < b
            case "<=": return a <= b
            case ">": return a > b
            case ">=": return a >= b
            case "=~": return a.range(of: b, options: .regularExpression) != nil
            default: return false
            }
        }
        switch op {
        case "==": return value == lit
        case "!=": return value != lit
        default: return false
        }
    }

    static func parse(_ expr: String) throws -> [Segment] {
        var s = Substring(expr.trimmingCharacters(in: .whitespaces))
        if s.hasPrefix("$") { s = s.dropFirst() }
        var segs: [Segment] = []
        func fail(_ msg: String) -> CodecError { CodecError("JSONPath: \(msg)") }
        func readName() -> String {
            let name = s.prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" || $0 == "-" }
            s = s.dropFirst(name.count)
            return String(name)
        }
        while !s.isEmpty {
            if s.hasPrefix("..") {
                s = s.dropFirst(2)
                if s.hasPrefix("*") { s = s.dropFirst(); segs.append(.recursive(.wildcard)); continue }
                if s.hasPrefix("[") { let inner = try readBracket(&s); segs.append(.recursive(inner)); continue }
                let n = readName()
                if n.isEmpty { segs.append(.recursive(nil)) } else { segs.append(.recursive(.child(n))) }
            } else if s.hasPrefix(".") {
                s = s.dropFirst()
                if s.hasPrefix("*") { s = s.dropFirst(); segs.append(.wildcard); continue }
                let n = readName()
                if n.isEmpty { throw fail("expected a name after “.”") }
                segs.append(.child(n))
            } else if s.hasPrefix("[") {
                segs.append(try readBracket(&s))
            } else {
                // Allow "store.book" without the leading "$.".
                let n = readName()
                if n.isEmpty { throw fail("unexpected “\(s.first!)”") }
                segs.append(.child(n))
            }
        }
        return segs
    }

    static func readBracket(_ s: inout Substring) throws -> Segment {
        guard let close = matchingBracket(s) else { throw CodecError("JSONPath: a “[” is never closed") }
        let inner = s[s.index(after: s.startIndex)..<close].trimmingCharacters(in: .whitespaces)
        s = s[s.index(after: close)...]
        if inner == "*" { return .wildcard }
        if inner.hasPrefix("?") {
            var f = inner.dropFirst().trimmingCharacters(in: .whitespaces)
            if f.hasPrefix("(") && f.hasSuffix(")") { f = String(f.dropFirst().dropLast()) }
            return .filter(try parseFilter(f))
        }
        if inner.hasPrefix("'") || inner.hasPrefix("\"") {
            return .child(String(inner.dropFirst().dropLast()).replacingOccurrences(of: "\\'", with: "'"))
        }
        if inner.contains(":") {
            let parts = inner.split(separator: ":", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            return .slice(Int(parts[0]), parts.count > 1 ? Int(parts[1]) : nil)
        }
        let idx = inner.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        if idx.isEmpty { throw CodecError("JSONPath: “[\(inner)]” isn't an index, slice, name or filter") }
        return .index(idx)
    }

    static func matchingBracket(_ s: Substring) -> Substring.Index? {
        var depth = 0
        var quote: Character?
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if let q = quote { if c == q { quote = nil } }
            else if c == "'" || c == "\"" { quote = c }
            else if c == "[" { depth += 1 }
            else if c == "]" { depth -= 1; if depth == 0 { return i } }
            i = s.index(after: i)
        }
        return nil
    }

    static func parseFilter(_ f: String) throws -> Filter {
        let ops = ["==", "!=", "<=", ">=", "=~", "<", ">"]
        var lhs = f, op: String?, rhs: String?
        for o in ops {
            if let r = f.range(of: o) {
                lhs = String(f[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                rhs = String(f[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                op = o
                break
            }
        }
        guard lhs.hasPrefix("@") else { throw CodecError("JSONPath: filters start with @, like [?(@.price < 10)]") }
        let path = lhs.dropFirst().split(separator: ".").map(String.init)
        var literal: JSONValue?
        if let rhs {
            if rhs.hasPrefix("'") && rhs.hasSuffix("'") && rhs.count >= 2 { literal = .string(String(rhs.dropFirst().dropLast())) }
            else if rhs.hasPrefix("/") && rhs.hasSuffix("/") && rhs.count >= 2 { literal = .string(String(rhs.dropFirst().dropLast())) }
            else { literal = try JSONParser.parse(rhs).value }
        }
        return Filter(path: path, op: op, literal: literal)
    }
}

// MARK: - Structural diff

public struct JSONChange: Sendable, Equatable {
    public enum Kind: String, Sendable { case added, removed, changed }
    public let kind: Kind
    public let path: String
    public let old: String?
    public let new: String?
}

public enum JSONDiff {
    /// Compares two documents ignoring key order. Arrays compare item by item.
    public static func compare(_ a: JSONValue, _ b: JSONValue, path: String = "$") -> [JSONChange] {
        switch (a, b) {
        case let (.object(x), .object(y)):
            var out: [JSONChange] = []
            let yDict = Dictionary(y.map { ($0.key, $0.value) }, uniquingKeysWith: { f, _ in f })
            let xKeys = Set(x.map(\.key))
            for (k, v) in x {
                let p = path + JSONPath.pathPart(k)
                if let w = yDict[k] { out += compare(v, w, path: p) }
                else { out.append(JSONChange(kind: .removed, path: p, old: short(v), new: nil)) }
            }
            for (k, w) in y where !xKeys.contains(k) {
                out.append(JSONChange(kind: .added, path: path + JSONPath.pathPart(k), old: nil, new: short(w)))
            }
            return out
        case let (.array(x), .array(y)):
            var out: [JSONChange] = []
            for i in 0..<max(x.count, y.count) {
                let p = "\(path)[\(i)]"
                if i < x.count && i < y.count { out += compare(x[i], y[i], path: p) }
                else if i < x.count { out.append(JSONChange(kind: .removed, path: p, old: short(x[i]), new: nil)) }
                else { out.append(JSONChange(kind: .added, path: p, old: nil, new: short(y[i]))) }
            }
            return out
        default:
            return a == b ? [] : [JSONChange(kind: .changed, path: path, old: short(a), new: short(b))]
        }
    }

    static func short(_ v: JSONValue) -> String {
        let s = JSONWriter.write(v, indent: .minified)
        return s.count > 120 ? String(s.prefix(117)) + "…" : s
    }
}

// MARK: - Swift Codable generator

public enum SwiftCodableGenerator {
    final class Context {
        var structs: [(name: String, body: String)] = []
        var usedNames = Set<String>()
        func unique(_ base: String) -> String {
            var n = base, i = 2
            while usedNames.contains(n) { n = "\(base)\(i)"; i += 1 }
            usedNames.insert(n)
            return n
        }
    }

    public static func generate(_ v: JSONValue, rootName: String = "Root") -> String {
        let ctx = Context()
        let rootType = type(for: [v], name: rootName, ctx: ctx)
        var out = "import Foundation\n"
        if case .array = v { out += "\ntypealias \(rootName)List = \(rootType)\n" }
        for s in ctx.structs.reversed() { out += "\n" + s.body }
        return out
    }

    /// The Swift type for a set of sample values seen at the same place.
    static func type(for samples: [JSONValue], name: String, ctx: Context) -> String {
        let nonNull = samples.filter { v -> Bool in if case .null = v { return false }; return true }
        let optional = nonNull.count < samples.count
        guard let first = nonNull.first else { return "String?" }
        var t: String
        switch first {
        case .bool: t = "Bool"
        case .string: t = "String"
        case .number:
            let allInts = nonNull.allSatisfy { v -> Bool in if case .number(let n) = v { return Int(n) != nil }; return false }
            t = allInts ? "Int" : "Double"
        case .array:
            let items = nonNull.flatMap { v -> [JSONValue] in if case .array(let a) = v { return a }; return [] }
            t = "[\(items.isEmpty ? "String" : type(for: items, name: singular(name), ctx: ctx))]"
        case .object:
            t = makeStruct(nonNull, name: name, ctx: ctx)
        case .null:
            t = "String"
        }
        let mixed = nonNull.contains { kind($0) != kind(first) && !(kind($0) == "number" && kind(first) == "number") }
        if mixed { t = "String" } // differing types; fall back
        return optional ? t + "?" : t
    }

    static func kind(_ v: JSONValue) -> String {
        switch v {
        case .null: "null"
        case .bool: "bool"
        case .number: "number"
        case .string: "string"
        case .array: "array"
        case .object: "object"
        }
    }

    static func makeStruct(_ samples: [JSONValue], name: String, ctx: Context) -> String {
        let typeName = ctx.unique(pascal(name))
        var keys: [String] = []
        var values: [String: [JSONValue]] = [:]
        var present: [String: Int] = [:]
        for s in samples {
            guard case .object(let o) = s else { continue }
            for (k, v) in o {
                if values[k] == nil { keys.append(k) }
                values[k, default: []].append(v)
                present[k, default: 0] += 1
            }
        }
        var lines: [String] = []
        var codingKeys: [(String, String)] = []
        var needsKeys = false
        for k in keys {
            var t = type(for: values[k] ?? [], name: k, ctx: ctx)
            if (present[k] ?? 0) < samples.count, !t.hasSuffix("?") { t += "?" }
            var prop = camel(k)
            if swiftKeywords.contains(prop) { prop = "`\(prop)`" }
            if prop != k { needsKeys = true }
            codingKeys.append((prop, k))
            lines.append("    let \(prop): \(t)")
        }
        var body = "struct \(typeName): Codable, Hashable {\n" + lines.joined(separator: "\n") + "\n"
        if needsKeys {
            body += "\n    enum CodingKeys: String, CodingKey {\n"
            for (p, k) in codingKeys { body += p == k ? "        case \(p)\n" : "        case \(p) = \(JSONWriter.quote(k))\n" }
            body += "    }\n"
        }
        body += "}\n"
        ctx.structs.append((name: typeName, body: body))
        return typeName
    }

    static let swiftKeywords: Set<String> = ["class", "struct", "enum", "protocol", "func", "var", "let", "import", "return",
        "if", "else", "for", "while", "in", "switch", "case", "default", "where", "self", "Self", "true", "false", "nil",
        "init", "deinit", "extension", "operator", "static", "public", "private", "internal", "repeat", "do", "try",
        "catch", "throw", "throws", "as", "is", "super", "subscript", "typealias", "associatedtype", "break", "continue",
        "fallthrough", "guard", "defer", "inout", "Type", "Protocol", "any", "some"]

    static func camel(_ k: String) -> String {
        let s = CaseStyle.camel.apply(k)
        guard let f = s.first else { return "value" }
        return f.isNumber ? "_" + s : s
    }

    static func pascal(_ k: String) -> String {
        let s = CaseStyle.pascal.apply(k)
        guard let f = s.first else { return "Item" }
        return f.isNumber ? "T" + s : s
    }

    static func singular(_ k: String) -> String {
        if k.hasSuffix("ies") && k.count > 3 { return String(k.dropLast(3)) + "y" }
        if k.hasSuffix("ses") || k.hasSuffix("xes") { return String(k.dropLast(2)) }
        if k.hasSuffix("s") && !k.hasSuffix("ss") && k.count > 1 { return String(k.dropLast()) }
        return k + "Item"
    }
}
