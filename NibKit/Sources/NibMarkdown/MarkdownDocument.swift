import Foundation

/// A Markdown note's source as UTF-16 units and its block parse, kept in step with edits. Pure: no UIKit.
public struct MarkdownDocument: Sendable {
    public private(set) var units: [UInt16]
    public private(set) var blocks: [MDBlock]

    public init(_ text: String) {
        self.init(units: Array(text.utf16))
    }

    public init(units: [UInt16]) {
        self.units = units
        self.blocks = MarkdownDocument.parseAll(units)
    }

    public var string: String { String(decoding: units, as: UTF16.self) }
    public var length: Int { units.count }

    static func parseAll(_ u: [UInt16]) -> [MDBlock] {
        let p = MDBlockParser(u: u)
        var out: [MDBlock] = []
        var pos = 0
        while pos < u.count {
            let b = p.block(at: pos)
            precondition(b.range.length > 0, "a block must advance")
            out.append(b)
            pos = b.range.end
        }
        return out
    }

    /// Index of the block that holds `location` (the last block for the end of the text).
    public func blockIndex(at location: Int) -> Int? {
        guard !blocks.isEmpty else { return nil }
        var lo = 0, hi = blocks.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if blocks[mid].range.location <= location { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// Applies an edit and reparses only what it can change. Returns the range, in the new text, whose blocks
    /// were reparsed (styles there must be recomputed).
    @discardableResult
    public mutating func replace(_ range: NSRange, with replacement: [UInt16]) -> NSRange {
        precondition(range.location >= 0 && range.end <= units.count)
        let wasDelimiter = Self.touchesDelimiterLine(units, range)
        units.replaceSubrange(range.location..<range.end, with: replacement)
        let delta = replacement.count - range.length
        guard !blocks.isEmpty else {
            blocks = Self.parseAll(units)
            return NSRange(location: 0, length: units.count)
        }
        let oldEditEnd = range.end
        let newEditEnd = range.location + replacement.count
        let hit = blockIndex(at: range.location) ?? 0
        // A `---` first line becomes frontmatter when a closing `---` or `...` line appears anywhere below, and stops
        // being frontmatter when that line goes: only an edit on such a line can do either.
        let opensFrontmatter = units.count >= 3 && units[0] == C.minus && units[1] == C.minus && units[2] == C.minus
        let reachesBack = opensFrontmatter && blocks[0].kind != .frontmatter
            && (wasDelimiter || Self.touchesDelimiterLine(units, NSRange(location: range.location, length: replacement.count)))
        let first = reachesBack ? 0 : max(0, hit - 1)
        let start = blocks[first].range.location

        let parser = MDBlockParser(u: units)
        var fresh: [MDBlock] = []
        var pos = start
        var old = first
        var resumeOld = blocks.count
        while pos < units.count {
            // Resync: a new block starts where an old block, past the edit, started.
            if pos >= newEditEnd {
                while old < blocks.count, blocks[old].range.location + delta < pos
                    || blocks[old].range.location < oldEditEnd { old += 1 }
                if old < blocks.count, blocks[old].range.location + delta == pos,
                   blocks[old].range.location >= oldEditEnd, !(pos == 0), !parser.dependsOnLinesAbove(pos) {
                    resumeOld = old
                    break
                }
            }
            let b = parser.block(at: pos)
            fresh.append(b)
            pos = b.range.end
        }
        var tail = Array(blocks[resumeOld...])
        if delta != 0 { for k in tail.indices { tail[k].range.location += delta } }
        blocks.replaceSubrange(first..., with: fresh + tail)
        let dirtyEnd = fresh.last?.range.end ?? start
        return NSRange(location: start, length: dirtyEnd - start)
    }

    /// Whether a line that `range` touches is `---` or `...` (spaces around allowed): a frontmatter delimiter.
    static func touchesDelimiterLine(_ u: [UInt16], _ range: NSRange) -> Bool {
        var start = range.location
        while start > 0, !C.isLineEnd(u[start - 1]) { start -= 1 }
        var i = start
        let stop = min(u.count, range.end)
        repeat {
            var e = i
            while e < u.count, !C.isLineEnd(u[e]) { e += 1 }
            var a = i, z = e
            while a < z, C.isSpace(u[a]) { a += 1 }
            while z > a, C.isSpace(u[z - 1]) { z -= 1 }
            if z - a == 3, (u[a] == C.minus || u[a] == C.dot), u[a + 1] == u[a], u[a + 2] == u[a] { return true }
            i = e
            if i < u.count, u[i] == C.cr { i += 1 }
            if i < u.count, u[i] == C.lf { i += 1 }
        } while i <= stop && i < u.count && i > start
        return false
    }

    public mutating func replace(_ range: NSRange, with string: String) -> NSRange {
        replace(range, with: Array(string.utf16))
    }
}
