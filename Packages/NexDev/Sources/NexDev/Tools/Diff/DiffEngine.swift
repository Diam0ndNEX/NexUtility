import Foundation

public struct DiffOptions: Codable, Hashable, Sendable {
    public var ignoreWhitespace = false
    public var ignoreCase = false
    public var ignoreLineEndings = true
    public var wordLevel = true
    public init(ignoreWhitespace: Bool = false, ignoreCase: Bool = false, ignoreLineEndings: Bool = true, wordLevel: Bool = true) {
        self.ignoreWhitespace = ignoreWhitespace; self.ignoreCase = ignoreCase
        self.ignoreLineEndings = ignoreLineEndings; self.wordLevel = wordLevel
    }
}

public enum DiffOp: Equatable, Sendable {
    case equal(Int, Int)   // index in left, index in right
    case delete(Int)
    case insert(Int)
}

/// One row of the side-by-side view.
public struct DiffRow: Sendable, Equatable {
    public enum Kind: Sendable { case same, changed, removed, added }
    public let kind: Kind
    public let left: Int?
    public let right: Int?
}

/// A piece of a changed line for intra-line highlighting.
public struct InlineSegment: Sendable, Equatable {
    public let text: String
    public let changed: Bool
}

public struct DiffResult: Sendable {
    public let left: [String]
    public let right: [String]
    public let ops: [DiffOp]
    public var added: Int { ops.reduce(0) { (n: Int, op: DiffOp) -> Int in if case .insert = op { return n + 1 }; return n } }
    public var removed: Int { ops.reduce(0) { (n: Int, op: DiffOp) -> Int in if case .delete = op { return n + 1 }; return n } }
    public var identical: Bool { added == 0 && removed == 0 }

    /// Pairs a run of removed lines with the following added lines as "changed" rows.
    public var rows: [DiffRow] {
        var rows: [DiffRow] = []
        var i = 0
        while i < ops.count {
            switch ops[i] {
            case .equal(let l, let r): rows.append(DiffRow(kind: .same, left: l, right: r)); i += 1
            case .delete, .insert:
                var dels: [Int] = [], ins: [Int] = []
                while i < ops.count {
                    if case .delete(let l) = ops[i] { dels.append(l) } else if case .insert(let r) = ops[i] { ins.append(r) } else { break }
                    i += 1
                }
                for k in 0..<max(dels.count, ins.count) {
                    let l = k < dels.count ? dels[k] : nil
                    let r = k < ins.count ? ins[k] : nil
                    rows.append(DiffRow(kind: l != nil && r != nil ? .changed : (l != nil ? .removed : .added), left: l, right: r))
                }
            }
        }
        return rows
    }
}

public enum DiffEngine {
    public static func lines(_ text: String, options: DiffOptions) -> [String] {
        var t = text
        if options.ignoreLineEndings { t = t.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") }
        if t.isEmpty { return [] }
        var l = t.components(separatedBy: "\n")
        if l.last == "" { l.removeLast() }
        return l
    }

    static func key(_ line: String, _ o: DiffOptions) -> String {
        var s = line
        if o.ignoreWhitespace { s = s.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ") }
        if o.ignoreCase { s = s.lowercased() }
        return s
    }

    public static func diff(_ a: String, _ b: String, options: DiffOptions = DiffOptions()) -> DiffResult {
        let left = lines(a, options: options), right = lines(b, options: options)
        return DiffResult(left: left, right: right, ops: diffOps(left.map { key($0, options) }, right.map { key($0, options) }))
    }

    /// Myers diff (the standard library's CollectionDifference) on interned lines, after trimming the common
    /// prefix and suffix so large, mostly equal files stay fast.
    public static func diffOps<T: Hashable>(_ a: [T], _ b: [T]) -> [DiffOp] {
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        var table: [T: Int] = [:]
        func intern(_ x: T) -> Int { if let v = table[x] { return v }; let v = table.count; table[x] = v; return v }
        let midA = a[prefix..<(a.count - suffix)].map(intern)
        let midB = b[prefix..<(b.count - suffix)].map(intern)
        let d = midB.difference(from: midA)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in d {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var ops: [DiffOp] = (0..<prefix).map { .equal($0, $0) }
        var i = 0, j = 0
        while i < midA.count || j < midB.count {
            if i < midA.count, removed.contains(i) { ops.append(.delete(prefix + i)); i += 1 }
            else if j < midB.count, inserted.contains(j) { ops.append(.insert(prefix + j)); j += 1 }
            else if i < midA.count, j < midB.count { ops.append(.equal(prefix + i, prefix + j)); i += 1; j += 1 }
            else if i < midA.count { ops.append(.delete(prefix + i)); i += 1 }
            else { ops.append(.insert(prefix + j)); j += 1 }
        }
        for k in 0..<suffix { ops.append(.equal(a.count - suffix + k, b.count - suffix + k)) }
        return ops
    }

    /// Word- or character-level segments of two changed lines.
    public static func inline(_ a: String, _ b: String, wordLevel: Bool) -> (left: [InlineSegment], right: [InlineSegment]) {
        let ta = tokens(a, wordLevel: wordLevel), tb = tokens(b, wordLevel: wordLevel)
        if ta.count * tb.count > 4_000_000 { return ([InlineSegment(text: a, changed: true)], [InlineSegment(text: b, changed: true)]) }
        let ops = diffOps(ta, tb)
        var l: [InlineSegment] = [], r: [InlineSegment] = []
        func add(_ arr: inout [InlineSegment], _ s: String, _ changed: Bool) {
            if let last = arr.last, last.changed == changed { arr[arr.count - 1] = InlineSegment(text: last.text + s, changed: changed) }
            else { arr.append(InlineSegment(text: s, changed: changed)) }
        }
        for op in ops {
            switch op {
            case .equal(let i, let j): add(&l, ta[i], false); add(&r, tb[j], false)
            case .delete(let i): add(&l, ta[i], true)
            case .insert(let j): add(&r, tb[j], true)
            }
        }
        return (l, r)
    }

    static func tokens(_ s: String, wordLevel: Bool) -> [String] {
        guard wordLevel else { return s.map(String.init) }
        var out: [String] = []
        var cur = ""
        var curIsWord: Bool?
        for c in s {
            let w = c.isLetter || c.isNumber || c == "_"
            if let cw = curIsWord, cw == w, w { cur.append(c) }
            else { if !cur.isEmpty { out.append(cur) }; cur = String(c); curIsWord = w }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// Unified diff ("diff -u" style) with `context` lines around each change.
    public static func unified(_ r: DiffResult, leftName: String = "a", rightName: String = "b", context: Int = 3) -> String {
        guard !r.identical else { return "" }
        let ops = r.ops
        let changes = ops.indices.filter { (k: Int) -> Bool in if case .equal = ops[k] { return false }; return true }
        var hunks: [Range<Int>] = []
        var hs = max(0, changes[0] - context), last = changes[0]
        for c in changes.dropFirst() {
            if c - last > 2 * context { hunks.append(hs..<min(ops.count, last + 1 + context)); hs = max(0, c - context) }
            last = c
        }
        hunks.append(hs..<min(ops.count, last + 1 + context))
        var out = "--- \(leftName)\n+++ \(rightName)\n"
        for h in hunks {
            let hunk = ops[h]
            var lCount = 0, rCount = 0
            for op in hunk {
                switch op {
                case .equal: lCount += 1; rCount += 1
                case .delete: lCount += 1
                case .insert: rCount += 1
                }
            }
            let lBefore = previousLeft(ops, before: h.lowerBound), rBefore = previousRight(ops, before: h.lowerBound)
            out += "@@ -\(lCount == 0 ? lBefore : lBefore + 1),\(lCount) +\(rCount == 0 ? rBefore : rBefore + 1),\(rCount) @@\n"
            for op in hunk {
                switch op {
                case .equal(let l, _): out += " \(r.left[l])\n"
                case .delete(let l): out += "-\(r.left[l])\n"
                case .insert(let j): out += "+\(r.right[j])\n"
                }
            }
        }
        return out
    }

    static func previousLeft(_ ops: [DiffOp], before: Int) -> Int {
        var n = 0
        for op in ops[..<before] { switch op { case .equal, .delete: n += 1; default: break } }
        return n
    }

    static func previousRight(_ ops: [DiffOp], before: Int) -> Int {
        var n = 0
        for op in ops[..<before] { switch op { case .equal, .insert: n += 1; default: break } }
        return n
    }

    /// Applies a unified diff to `text`. Hunks must match exactly (context and removed lines).
    public static func applyPatch(_ patch: String, to text: String) throws -> String {
        var lines = text.components(separatedBy: "\n")
        let hadTrailingNewline = lines.last == ""
        if hadTrailingNewline { lines.removeLast() }
        var offset = 0
        let pl = patch.components(separatedBy: "\n")
        var i = 0
        var hunks = 0
        while i < pl.count {
            let line = pl[i]
            guard line.hasPrefix("@@") else { i += 1; continue }
            let nums = line.components(separatedBy: CharacterSet(charactersIn: "-+, @")).compactMap { Int($0) }
            guard nums.count >= 2 else { throw CodecError("Hunk header “\(line)” isn't readable.") }
            var start = nums[0] - 1 + offset
            if nums.count >= 2, line.contains(",0 +") || nums[1] == 0 { start = nums[0] + offset }
            i += 1
            var old: [String] = [], new: [String] = []
            while i < pl.count, !pl[i].hasPrefix("@@") {
                let l = pl[i]
                if l.hasPrefix("---") || l.hasPrefix("+++") || l.hasPrefix("diff ") { break }
                if l.hasPrefix(" ") { old.append(String(l.dropFirst())); new.append(String(l.dropFirst())) }
                else if l.hasPrefix("-") { old.append(String(l.dropFirst())) }
                else if l.hasPrefix("+") { new.append(String(l.dropFirst())) }
                else if l.isEmpty && i == pl.count - 1 { }
                else if l.hasPrefix("\\") { }
                else if l.isEmpty { old.append(""); new.append("") }
                i += 1
            }
            start = max(0, start)
            guard start + old.count <= lines.count, Array(lines[start..<(start + old.count)]) == old else {
                throw CodecError("Hunk \(hunks + 1) doesn't match the text at line \(start + 1). The patch was made for a different version.")
            }
            lines.replaceSubrange(start..<(start + old.count), with: new)
            offset += new.count - old.count
            hunks += 1
        }
        if hunks == 0 { throw CodecError("No hunks (@@ … @@) found in the patch.") }
        return lines.joined(separator: "\n") + (hadTrailingNewline ? "\n" : "")
    }
}
