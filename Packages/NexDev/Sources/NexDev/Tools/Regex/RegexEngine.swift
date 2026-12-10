import Foundation
#if canImport(JavaScriptCore)
import JavaScriptCore
#endif

public enum RegexFlavor: String, Codable, CaseIterable, Sendable, Identifiable {
    case icu, javascript
    public var id: String { rawValue }
    public var title: String { self == .icu ? "Swift / ICU" : "JavaScript" }
}

public struct RegexFlags: Codable, Hashable, Sendable {
    public var caseInsensitive = false
    public var multiline = true
    public var dotAll = false
    public var extended = false
    public var unicode = true
    public init(caseInsensitive: Bool = false, multiline: Bool = true, dotAll: Bool = false, extended: Bool = false) {
        self.caseInsensitive = caseInsensitive; self.multiline = multiline; self.dotAll = dotAll; self.extended = extended
    }

    var icuOptions: NSRegularExpression.Options {
        var o: NSRegularExpression.Options = []
        if caseInsensitive { o.insert(.caseInsensitive) }
        if multiline { o.insert(.anchorsMatchLines) }
        if dotAll { o.insert(.dotMatchesLineSeparators) }
        if extended { o.insert(.allowCommentsAndWhitespace) }
        return o
    }

    var jsFlags: String {
        var f = "g"
        if caseInsensitive { f += "i" }
        if multiline { f += "m" }
        if dotAll { f += "s" }
        if unicode { f += "u" }
        return f
    }
}

/// One match: the whole range plus each capture group (nil when the group didn't take part). UTF-16 ranges.
public struct RegexMatch: Sendable, Equatable {
    public let range: NSRange
    public let groups: [NSRange?]
    public let groupNames: [String?]
}

public struct RegexRun: Sendable {
    public var matches: [RegexMatch] = []
    public var replaced: String?
    public var timedOut = false
    public var truncated = false
    public var duration: TimeInterval = 0
}

public enum RegexEngine {
    public static let maxMatches = 5000

    /// Names of named groups in order of their opening parenthesis (index = group number - 1).
    public static func groupNames(in pattern: String) -> [String?] {
        var names: [String?] = []
        let chars = Array(pattern)
        var i = 0
        var inClass = false
        while i < chars.count {
            let c = chars[i]
            if c == "\\" { i += 2; continue }
            if inClass { if c == "]" { inClass = false }; i += 1; continue }
            if c == "[" { inClass = true; i += 1; continue }
            if c == "(" {
                if i + 1 < chars.count, chars[i + 1] == "?" {
                    // (?<name> or (?P<name> or (?'name'
                    var j = i + 2
                    if j < chars.count, chars[j] == "P" { j += 1 }
                    if j < chars.count, chars[j] == "<" || chars[j] == "'", j + 1 < chars.count, chars[j + 1] != "=" && chars[j + 1] != "!" {
                        let close: Character = chars[j] == "<" ? ">" : "'"
                        var k = j + 1
                        var name = ""
                        while k < chars.count, chars[k] != close { name.append(chars[k]); k += 1 }
                        names.append(name)
                    }
                } else {
                    names.append(nil)
                }
            }
            i += 1
        }
        return names
    }

    public static func validate(_ pattern: String, flavor: RegexFlavor, flags: RegexFlags) -> String? {
        guard !pattern.isEmpty else { return nil }
        switch flavor {
        case .icu:
            do { _ = try NSRegularExpression(pattern: pattern, options: flags.icuOptions); return nil }
            catch { return "This pattern isn't valid: \(describe(error))" }
        case .javascript:
            #if canImport(JavaScriptCore)
            let ctx = JSContext()!
            ctx.setObject(pattern, forKeyedSubscript: "p" as NSString)
            ctx.setObject(flags.jsFlags, forKeyedSubscript: "f" as NSString)
            let r = ctx.evaluateScript("(function(){ try { new RegExp(p, f); return ''; } catch (e) { return String(e.message); } })()")
            let msg = r?.toString() ?? ""
            return msg.isEmpty ? nil : "This pattern isn't valid: \(msg)"
            #else
            return nil
            #endif
        }
    }

    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        if let p = ns.userInfo["NSInvalidValue"] as? String { return "check near “\(p.suffix(12))”" }
        return "check brackets, parentheses and escapes"
    }

    /// Runs the pattern with a time limit. ICU stops itself at the deadline; JavaScript runs on its own thread
    /// and is abandoned when it takes too long.
    public static func run(pattern: String, text: String, flavor: RegexFlavor, flags: RegexFlags,
                           replacement: String?, timeout: TimeInterval = 2) async throws -> RegexRun {
        let start = Date()
        var result: RegexRun
        switch flavor {
        case .icu: result = try runICU(pattern: pattern, text: text, flags: flags, replacement: replacement, deadline: start.addingTimeInterval(timeout))
        case .javascript: result = try await runJS(pattern: pattern, text: text, flags: flags, replacement: replacement, timeout: timeout)
        }
        result.duration = Date().timeIntervalSince(start)
        return result
    }

    static func runICU(pattern: String, text: String, flags: RegexFlags, replacement: String?, deadline: Date) throws -> RegexRun {
        let re: NSRegularExpression
        do { re = try NSRegularExpression(pattern: pattern, options: flags.icuOptions) }
        catch { throw CodecError("This pattern isn't valid: \(describe(error))") }
        let names = groupNames(in: pattern)
        var run = RegexRun()
        let full = NSRange(location: 0, length: (text as NSString).length)
        re.enumerateMatches(in: text, options: [.reportProgress], range: full) { m, _, stop in
            if Date() > deadline { run.timedOut = true; stop.pointee = true; return }
            guard let m else { return }
            if run.matches.count >= maxMatches { run.truncated = true; stop.pointee = true; return }
            var groups: [NSRange?] = []
            for g in stride(from: 1, to: m.numberOfRanges, by: 1) {
                let r = m.range(at: g)
                groups.append(r.location == NSNotFound ? nil : r)
            }
            run.matches.append(RegexMatch(range: m.range, groups: groups,
                                          groupNames: (0..<groups.count).map { $0 < names.count ? names[$0] : nil }))
        }
        if let replacement, !run.timedOut {
            run.replaced = re.stringByReplacingMatches(in: text, range: full, withTemplate: replacement)
        }
        return run
    }

    static func runJS(pattern: String, text: String, flags: RegexFlags, replacement: String?, timeout: TimeInterval) async throws -> RegexRun {
        #if canImport(JavaScriptCore)
        let names = groupNames(in: pattern)
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<RegexRun, Error>) in
            let lock = NSLock()
            var finished = false
            func finish(_ r: Result<RegexRun, Error>) {
                lock.lock(); defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                cont.resume(with: r)
            }
            let thread = Thread {
                let ctx = JSContext()!
                ctx.setObject(pattern, forKeyedSubscript: "p" as NSString)
                ctx.setObject(flags.jsFlags + "d", forKeyedSubscript: "f" as NSString)
                ctx.setObject(text, forKeyedSubscript: "t" as NSString)
                ctx.setObject(replacement ?? NSNull(), forKeyedSubscript: "r" as NSString)
                let script = """
                (function(){
                  try {
                    var re = new RegExp(p, f); var out = []; var m; var n = 0;
                    while ((m = re.exec(t)) !== null) {
                      var g = [];
                      for (var i = 1; i < m.indices.length; i++) { g.push(m.indices[i] ? [m.indices[i][0], m.indices[i][1]] : null); }
                      out.push([m.indices[0][0], m.indices[0][1], g]);
                      if (m[0].length === 0) { re.lastIndex++; }
                      if (++n >= \(maxMatches)) break;
                    }
                    var rep = (r === null) ? null : t.replace(new RegExp(p, f.replace('d','')), r);
                    return JSON.stringify({ok: true, m: out, r: rep, trunc: n >= \(maxMatches)});
                  } catch (e) { return JSON.stringify({ok: false, e: String(e.message)}); }
                })()
                """
                let json = ctx.evaluateScript(script)?.toString() ?? ""
                guard let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
                    finish(.failure(CodecError("JavaScript didn't return a result.")))
                    return
                }
                if obj["ok"] as? Bool != true {
                    finish(.failure(CodecError("This pattern isn't valid: \(obj["e"] as? String ?? "unknown error")")))
                    return
                }
                var run = RegexRun()
                run.truncated = obj["trunc"] as? Bool ?? false
                run.replaced = obj["r"] as? String
                for case let m as [Any] in obj["m"] as? [Any] ?? [] {
                    guard m.count == 3, let s = (m[0] as? NSNumber)?.intValue, let e = (m[1] as? NSNumber)?.intValue else { continue }
                    let groups: [NSRange?] = (m[2] as? [Any] ?? []).map { g in
                        guard let pair = g as? [NSNumber], pair.count == 2 else { return nil }
                        return NSRange(location: pair[0].intValue, length: pair[1].intValue - pair[0].intValue)
                    }
                    run.matches.append(RegexMatch(range: NSRange(location: s, length: e - s), groups: groups,
                                                  groupNames: (0..<groups.count).map { $0 < names.count ? names[$0] : nil }))
                }
                finish(.success(run))
            }
            thread.stackSize = 8 << 20
            thread.start()
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                var r = RegexRun(); r.timedOut = true
                finish(.success(r))
            }
        }
        #else
        throw CodecError("JavaScript isn't available.")
        #endif
    }

    // MARK: Code snippets

    public static func snippet(_ language: String, pattern: String, flags: RegexFlags) -> String {
        switch language {
        case "JavaScript":
            let p = pattern.replacingOccurrences(of: "/", with: "\\/")
            return """
            const re = /\(p)/\(flags.jsFlags);
            const matches = [...text.matchAll(re)];
            """
        case "Python":
            var f: [String] = []
            if flags.caseInsensitive { f.append("re.IGNORECASE") }
            if flags.multiline { f.append("re.MULTILINE") }
            if flags.dotAll { f.append("re.DOTALL") }
            if flags.extended { f.append("re.VERBOSE") }
            let raw = pattern.contains("'") ? "r\"\(pattern)\"" : "r'\(pattern)'"
            return """
            import re
            pattern = re.compile(\(raw)\(f.isEmpty ? "" : ", " + f.joined(separator: " | ")))
            matches = pattern.findall(text)
            """
        default:
            var opts: [String] = []
            if flags.caseInsensitive { opts.append(".caseInsensitive") }
            if flags.multiline { opts.append(".anchorsMatchLines") }
            if flags.dotAll { opts.append(".dotMatchesLineSeparators") }
            if flags.extended { opts.append(".allowCommentsAndWhitespace") }
            let hashes = pattern.contains("\"#") ? "##" : "#"
            return """
            let regex = try NSRegularExpression(pattern: \(hashes)"\(pattern)"\(hashes)\(opts.isEmpty ? "" : ", options: [\(opts.joined(separator: ", "))]"))
            let range = NSRange(text.startIndex..., in: text)
            let matches = regex.matches(in: text, range: range)
            """
        }
    }
}

// MARK: - Explainer

public struct RegexToken: Sendable, Equatable {
    public let text: String
    public let meaning: String
}

/// Breaks a pattern into parts with a plain-English meaning for each.
public enum RegexExplainer {
    static let escapes: [Character: String] = [
        "d": "a digit (0–9)", "D": "anything except a digit", "w": "a word character (letter, digit or _)",
        "W": "anything except a word character", "s": "whitespace (space, tab, line break)", "S": "anything except whitespace",
        "b": "a word boundary", "B": "not a word boundary", "n": "a line break", "t": "a tab", "r": "a carriage return",
        "A": "the start of the text", "z": "the end of the text", "Z": "the end of the text (before a final line break)",
        "h": "horizontal whitespace", "R": "any line break", "X": "one full character (grapheme)",
    ]

    public static func explain(_ pattern: String) -> [RegexToken] {
        var out: [RegexToken] = []
        let c = Array(pattern)
        var i = 0
        var group = 0
        var literal = ""
        func flush() { if !literal.isEmpty { out.append(RegexToken(text: literal, meaning: "the text “\(literal)”")); literal = "" } }
        func quantifier(at j: Int) -> (String, String, Int)? {
            guard j < c.count else { return nil }
            var token = "", meaning = "", len = 0
            switch c[j] {
            case "*": token = "*"; meaning = "zero or more times"; len = 1
            case "+": token = "+"; meaning = "one or more times"; len = 1
            case "?": token = "?"; meaning = "optional (zero or one time)"; len = 1
            case "{":
                guard let close = c[j...].firstIndex(of: "}") else { return nil }
                let inside = String(c[(j + 1)..<close])
                let parts = inside.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.allSatisfy({ $0.isEmpty || Int($0) != nil }), !(parts.first?.isEmpty ?? true) else { return nil }
                token = String(c[j...close]); len = close - j + 1
                if parts.count == 1 { meaning = "exactly \(parts[0]) times" }
                else if parts[1].isEmpty { meaning = "\(parts[0]) or more times" }
                else { meaning = "between \(parts[0]) and \(parts[1]) times" }
            default: return nil
            }
            if j + len < c.count, c[j + len] == "?" { token += "?"; meaning += ", as few as possible"; len += 1 }
            else if j + len < c.count, c[j + len] == "+" { token += "+"; meaning += ", without backtracking"; len += 1 }
            return (token, meaning, len)
        }
        func add(_ text: String, _ meaning: String, next: Int) -> Int {
            if let q = quantifier(at: next) {
                out.append(RegexToken(text: text + q.0, meaning: "\(meaning), \(q.1)"))
                return next + q.2
            }
            out.append(RegexToken(text: text, meaning: meaning))
            return next
        }
        while i < c.count {
            let ch = c[i]
            switch ch {
            case "\\":
                guard i + 1 < c.count else { literal.append("\\"); i += 1; continue }
                let e = c[i + 1]
                if let m = escapes[e] { flush(); i = add("\\\(e)", m, next: i + 2); continue }
                if e.isNumber { flush(); i = add("\\\(e)", "the same text as group \(e)", next: i + 2); continue }
                if e == "p" || e == "P", i + 2 < c.count, c[i + 2] == "{", let close = c[(i + 2)...].firstIndex(of: "}") {
                    flush()
                    let name = String(c[(i + 3)..<close])
                    i = add(String(c[i...close]), e == "p" ? "a character in Unicode class \(name)" : "a character not in Unicode class \(name)", next: close + 1)
                    continue
                }
                // Escaped literal: keep it with the following text if no quantifier follows.
                if quantifier(at: i + 2) != nil { flush(); i = add("\\\(e)", "the character “\(e)”", next: i + 2); continue }
                literal.append(e); i += 2
            case "^": flush(); out.append(RegexToken(text: "^", meaning: "the start of a line")); i += 1
            case "$": flush(); out.append(RegexToken(text: "$", meaning: "the end of a line")); i += 1
            case ".": flush(); i = add(".", "any character", next: i + 1)
            case "|": flush(); out.append(RegexToken(text: "|", meaning: "or")); i += 1
            case "[":
                flush()
                var j = i + 1
                if j < c.count, c[j] == "^" { j += 1 }
                if j < c.count, c[j] == "]" { j += 1 }
                while j < c.count, c[j] != "]" { if c[j] == "\\" { j += 1 }; j += 1 }
                let end = min(j, c.count - 1)
                let cls = String(c[i...end])
                let negated = cls.hasPrefix("[^")
                let inner = String(cls.dropFirst(negated ? 2 : 1).dropLast())
                i = add(cls, negated ? "any character except \(inner)" : "one of \(inner)", next: end + 1)
            case "(":
                flush()
                if i + 2 < c.count, c[i + 1] == "?" {
                    let rest = String(c[(i + 2)...])
                    if rest.hasPrefix(":") { out.append(RegexToken(text: "(?:", meaning: "start of a group (not captured)")); i += 3 }
                    else if rest.hasPrefix("=") { out.append(RegexToken(text: "(?=", meaning: "followed by (look-ahead)")); i += 3 }
                    else if rest.hasPrefix("!") { out.append(RegexToken(text: "(?!", meaning: "not followed by")); i += 3 }
                    else if rest.hasPrefix("<=") { out.append(RegexToken(text: "(?<=", meaning: "preceded by (look-behind)")); i += 4 }
                    else if rest.hasPrefix("<!") { out.append(RegexToken(text: "(?<!", meaning: "not preceded by")); i += 4 }
                    else if rest.hasPrefix("<") || rest.hasPrefix("P<"), let close = rest.firstIndex(of: ">") {
                        group += 1
                        let name = rest[rest.index(rest.startIndex, offsetBy: rest.hasPrefix("P") ? 2 : 1)..<close]
                        let len = rest.distance(from: rest.startIndex, to: close) + 3
                        out.append(RegexToken(text: String(c[i..<(i + len)]), meaning: "start of group \(group) named “\(name)”"))
                        i += len
                    } else if let close = rest.firstIndex(of: ")") {
                        let len = rest.distance(from: rest.startIndex, to: close) + 3
                        out.append(RegexToken(text: String(c[i..<(i + len)]), meaning: "turns on matching options"))
                        i += len
                    } else { literal.append(ch); i += 1 }
                } else {
                    group += 1
                    out.append(RegexToken(text: "(", meaning: "start of group \(group)"))
                    i += 1
                }
            case ")":
                flush()
                i = add(")", "end of group", next: i + 1)
            default:
                // A quantifier applies to the last character only.
                if quantifier(at: i + 1) != nil {
                    flush()
                    i = add(String(ch), "the character “\(ch)”", next: i + 1)
                } else {
                    literal.append(ch); i += 1
                }
            }
        }
        flush()
        return out
    }
}

// MARK: - Built-in library

public struct RegexLibraryItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var pattern: String
    public var sample: String

    public static let builtIn: [RegexLibraryItem] = [
        .init(name: "Email address", pattern: "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}", sample: "Write to hello@example.com or info@nex.at"),
        .init(name: "URL", pattern: "https?://[^\\s/$.?#].[^\\s]*", sample: "See https://example.com/path?q=1 and http://nex.at"),
        .init(name: "IPv4 address", pattern: "\\b(?:(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)\\.){3}(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)\\b", sample: "Router 192.168.1.1, bad 999.1.1.1"),
        .init(name: "IPv6 address", pattern: "(?:[0-9A-Fa-f]{1,4}:){7}[0-9A-Fa-f]{1,4}|(?:[0-9A-Fa-f]{1,4}:){1,7}:|::(?:[0-9A-Fa-f]{1,4}:){0,6}[0-9A-Fa-f]{1,4}", sample: "fe80::1 and 2001:0db8:85a3:0000:0000:8a2e:0370:7334"),
        .init(name: "Date (YYYY-MM-DD)", pattern: "\\b(\\d{4})-(0[1-9]|1[0-2])-(0[1-9]|[12]\\d|3[01])\\b", sample: "From 2026-12-10 to 2027-01-31"),
        .init(name: "Date (DD.MM.YYYY)", pattern: "\\b(0?[1-9]|[12]\\d|3[01])\\.(0?[1-9]|1[0-2])\\.(\\d{4})\\b", sample: "Am 10.12.2026 und 1.1.2027"),
        .init(name: "Time (24 h)", pattern: "\\b([01]?\\d|2[0-3]):[0-5]\\d(?::[0-5]\\d)?\\b", sample: "Meet at 09:30 or 18:45:10"),
        .init(name: "Hex color", pattern: "#(?:[0-9A-Fa-f]{3}){1,2}\\b|#[0-9A-Fa-f]{8}\\b", sample: "Accent #22D3EE, red #f00"),
        .init(name: "Phone number", pattern: "\\+?\\d[\\d ()/-]{6,}\\d", sample: "Call +43 1 234 5678 or (01) 555-1234"),
        .init(name: "UUID", pattern: "\\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\\b", sample: "id 123e4567-e89b-12d3-a456-426614174000"),
        .init(name: "IBAN", pattern: "\\b[A-Z]{2}\\d{2}(?: ?[A-Z0-9]{4}){2,7}(?: ?[A-Z0-9]{1,4})?\\b", sample: "AT61 1904 3002 3457 3201"),
        .init(name: "Postal code (AT)", pattern: "\\b[1-9]\\d{3}\\b", sample: "1010 Wien, 8010 Graz"),
        .init(name: "Repeated word", pattern: "\\b(\\w+)\\s+\\1\\b", sample: "This is is a test test."),
        .init(name: "HTML tag", pattern: "<(\\w+)[^>]*>(.*?)</\\1>", sample: "<b>bold</b> and <i class=\"x\">italic</i>"),
        .init(name: "Number with decimals", pattern: "-?\\d+(?:[.,]\\d+)?", sample: "3.14, -2, 1,5"),
        .init(name: "Trailing whitespace", pattern: "[ \\t]+$", sample: "line with spaces   \nclean line"),
    ]
}

public struct SavedRegex: Codable, Hashable, Sendable {
    public var pattern: String
    public var flags: RegexFlags
    public var flavor: RegexFlavor
    public var replacement: String
}
