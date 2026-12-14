import Foundation

/// Three-way merge of a Markdown note by line, for a file changed on disk (another app, another device) while the
/// editor had unsaved edits, and for iCloud conflict versions. Works on UTF-8 bytes: lines keep their terminators and
/// are compared byte for byte (never as Unicode text, which would call NFC and NFD forms equal), so the result is the
/// exact bytes of the inputs, chunk by chunk. Where both sides changed the same lines differently, ours wins in the
/// merged text and the caller keeps theirs whole as a conflict copy: nothing is lost.
public enum MarkdownMerge {
    public struct Result: Equatable, Sendable {
        public var text: String
        /// Both sides changed the same lines differently; `text` holds ours there.
        public var conflicted: Bool

        public init(text: String, conflicted: Bool) {
            self.text = text
            self.conflicted = conflicted
        }

        public static func == (a: Result, b: Result) -> Bool {
            a.conflicted == b.conflicted && a.text.utf8.elementsEqual(b.text.utf8)
        }
    }

    /// Largest edit distance (in lines) diffed exactly. Past it the sides count as conflicting (ours kept, theirs
    /// copied), which is safe; memory stays near `maxD²` integers.
    static let maxD = 1500

    typealias Line = ArraySlice<UInt8>

    public static func merge(base: String, ours: String, theirs: String) -> Result {
        let b8 = Array(base.utf8), o8 = Array(ours.utf8), t8 = Array(theirs.utf8)
        if o8 == t8 { return Result(text: ours, conflicted: false) }
        if o8 == b8 { return Result(text: theirs, conflicted: false) }
        if t8 == b8 { return Result(text: ours, conflicted: false) }
        let b = lines(b8), o = lines(o8), t = lines(t8)
        guard let mo = matches(b, o), let mt = matches(b, t) else {
            return Result(text: ours, conflicted: true)
        }
        var out: [UInt8] = []
        out.reserveCapacity(max(o8.count, t8.count))
        var conflicted = false
        var i = 0, j = 0, k = 0
        while true {
            while i < b.count, mo[i] == j, mt[i] == k {
                out += b[i]; i += 1; j += 1; k += 1
            }
            var s = i
            while s < b.count, !(mo[s] >= 0 && mt[s] >= 0) { s += 1 }
            let oEnd = s < b.count ? mo[s] : o.count
            let tEnd = s < b.count ? mt[s] : t.count
            if i == s, j == oEnd, k == tEnd { break }
            let bc = b[i..<s], oc = o[j..<oEnd], tc = t[k..<tEnd]
            if oc.elementsEqual(bc) {
                for l in tc { out += l }
            } else if tc.elementsEqual(bc) || oc.elementsEqual(tc) {
                for l in oc { out += l }
            } else {
                for l in oc { out += l }
                conflicted = true
            }
            i = s; j = oEnd; k = tEnd
        }
        return Result(text: String(decoding: out, as: UTF8.self), conflicted: conflicted)
    }

    /// Lines of UTF-8 bytes with their terminators (`\n`, `\r\n` or `\r`); the last may have none. Splitting at ASCII
    /// bytes never cuts a multi-byte character.
    static func lines(_ u: [UInt8]) -> [Line] {
        var out: [Line] = []
        var start = 0
        var i = 0
        while i < u.count {
            let c = u[i]
            if c == 10 || c == 13 {
                var next = i + 1
                if c == 13, next < u.count, u[next] == 10 { next += 1 }
                out.append(u[start..<next])
                start = next
                i = next
                continue
            }
            i += 1
        }
        if start < u.count { out.append(u[start...]) }
        return out
    }

    /// Lines of a string, as UTF-8 byte slices (tests).
    static func lines(_ s: String) -> [Line] { lines(Array(s.utf8)) }

    /// For each line of `a`, the index of the line of `b` it is matched to in a longest common subsequence,
    /// or -1. nil when the inputs differ by more than `maxD` lines (the caller treats that as a conflict).
    static func matches(_ a: [Line], _ b: [Line]) -> [Int]? {
        var m = [Int](repeating: -1, count: a.count)
        var pre = 0
        while pre < a.count, pre < b.count, a[pre] == b[pre] { m[pre] = pre; pre += 1 }
        var suf = 0
        while suf < a.count - pre, suf < b.count - pre, a[a.count - 1 - suf] == b[b.count - 1 - suf] {
            m[a.count - 1 - suf] = b.count - 1 - suf
            suf += 1
        }
        let a0 = pre, a1 = a.count - suf, b0 = pre, b1 = b.count - suf
        let n = a1 - a0, w = b1 - b0
        guard n > 0, w > 0 else { return m }
        // Myers' greedy diff. Row d of the trace keeps only diagonals -d...d (V before step d).
        let limit = min(n + w, maxD)
        let off = limit + 1
        var v = [Int](repeating: 0, count: 2 * limit + 3)
        var trace: [[Int]] = []
        var found = false
        outer: for d in 0...limit {
            trace.append(Array(v[(off - d)...(off + d)]))
            for kk in stride(from: -d, through: d, by: 2) {
                var x: Int
                if kk == -d || (kk != d && v[off + kk - 1] < v[off + kk + 1]) { x = v[off + kk + 1] } else { x = v[off + kk - 1] + 1 }
                var y = x - kk
                while x < n, y < w, a[a0 + x] == b[b0 + y] { x += 1; y += 1 }
                v[off + kk] = x
                if x >= n, y >= w { found = true; break outer }
            }
        }
        guard found else { return nil }
        // Walk back through the trace to recover the diagonal (matching) moves.
        var x = n, y = w
        for d in stride(from: trace.count - 1, to: 0, by: -1) {
            let row = trace[d]
            func at(_ k: Int) -> Int { row[k + d] } // row index 0 is diagonal -d
            let kk = x - y
            let prevK = (kk == -d || (kk != d && at(kk - 1) < at(kk + 1))) ? kk + 1 : kk - 1
            let px = at(prevK), py = px - prevK
            while x > px, y > py { x -= 1; y -= 1; m[a0 + x] = b0 + y }
            x = px; y = py
        }
        while x > 0, y > 0 { x -= 1; y -= 1; m[a0 + x] = b0 + y }
        return m
    }
}
