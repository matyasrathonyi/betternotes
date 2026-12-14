import Darwin
import Foundation
import Testing
@testable import NibMarkdown

/// Speed of the Markdown note's pure logic per keystroke and per open, on generated notes of
/// 200, 2,000 and 10,000 lines with frontmatter, tables, images, math, callouts, embeds and code. Thread CPU time.
///
///     NIB_SPEED_BENCH=1 swift test -c release --filter SpeedMarkdownBench
///
/// Skipped without `NIB_SPEED_BENCH=1`; one `NIBBENCH {json}` line per result.
@Suite(.serialized) struct SpeedMarkdownBench {
    static var enabled: Bool { ProcessInfo.processInfo.environment["NIB_SPEED_BENCH"] == "1" }

    static func cpuNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }

    static func emit(_ name: String, _ value: Double, _ unit: String, _ extra: [String: Any] = [:]) {
        var l = [Double](repeating: 0, count: 3)
        _ = getloadavg(&l, 3)
        var o: [String: Any] = ["name": name, "value": (value * 1000).rounded() / 1000, "unit": unit, "load1": l[0]]
        #if DEBUG
        o["configuration"] = "debug"
        #else
        o["configuration"] = "release"
        #endif
        for (k, v) in extra { o[k] = v }
        let d = try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
        print("NIBBENCH " + String(decoding: d, as: UTF8.self))
    }

    /// Median thread CPU ms of `body` over `n` runs.
    static func cpu(_ n: Int, _ body: () -> Void) -> Double {
        var v: [Double] = []
        for _ in 0..<n {
            let a = cpuNs()
            body()
            v.append(Double(cpuNs() - a) / 1e6)
        }
        return v.sorted()[v.count / 2]
    }

    @Test(.enabled(if: SpeedMarkdownBench.enabled), arguments: [200, 2000, 10000])
    func perNote(lines: Int) {
        let text = SpeedNotes.note(lines: lines)
        let units = Array(text.utf16)
        let p: [String: Any] = ["lines": lines, "units": units.count]

        // Open: the parse and the styling of the whole note (MarkdownNoteViewController.show).
        Self.emit("md.parse", Self.cpu(5) { _ = MarkdownDocument(units: units) }, "ms", p)
        let doc = MarkdownDocument(units: units)
        let all = NSRange(location: 0, length: units.count)
        Self.emit("md.styleAll", Self.cpu(5) { _ = MarkdownStyler.runs(in: doc, range: all, selection: nil, mode: .livePreview) }, "ms", p)
        Self.emit("md.frontmatter", Self.cpu(9) { _ = MDFrontmatter.of(doc) }, "ms", p)
        Self.emit("md.tableGrids", Self.cpu(5) {
            for b in doc.blocks where b.kind == .table { _ = MDTableGrid(b, units: doc.units) }
        }, "ms", p)

        // Per key: the edit (reparse of the touched blocks) and the styling of its dirty range, at the end, in the
        // middle (a paragraph) and in a table cell.
        for (place, at) in [("end", units.count - 1), ("middle", SpeedNotes.paragraphEnd(units, near: units.count / 2)),
                            ("table", SpeedNotes.tableCell(units, near: units.count / 2))] {
            var d = doc
            var loc = at
            var cpuKey: [Double] = []
            var cpuStyle: [Double] = []
            var dirtyUnits = 0
            var copyKey: [Double] = []
            for k in 0..<60 {
                let a = Self.cpuNs()
                let dirty = d.replace(NSRange(location: loc, length: 0), with: [UInt16(97 + k % 10)])
                let b = Self.cpuNs()
                _ = MarkdownStyler.runs(in: d, range: dirty, selection: NSRange(location: loc + 1, length: 0), mode: .livePreview)
                let c = Self.cpuNs()
                // What the undo group takes at a group start: a copy of the units (MDUndoGroup base).
                var snapshot = d.units
                snapshot.append(0)
                let e = Self.cpuNs()
                cpuKey.append(Double(b - a) / 1e6)
                cpuStyle.append(Double(c - b) / 1e6)
                copyKey.append(Double(e - c) / 1e6)
                dirtyUnits += dirty.length
                loc += 1
            }
            var q = p
            q["place"] = place
            Self.emit("md.key.replace", cpuKey.sorted()[30], "ms", q)
            Self.emit("md.key.style", cpuStyle.sorted()[30], "ms", q)
            Self.emit("md.key.dirtyUnits", Double(dirtyUnits) / 60, "units", q)
            Self.emit("md.key.unitsCopy", copyKey.sorted()[30], "ms", q)
        }

        // Caret moves by line: the blocks the selection change restyles.
        var moves: [Double] = []
        var restyled = 0
        var old = NSRange(location: 0, length: 0)
        let step = max(1, units.count / 200)
        for k in 1...200 {
            let new = NSRange(location: min(units.count, k * step), length: 0)
            let a = Self.cpuNs()
            let blocks = MarkdownStyler.blocksToRestyle(doc, from: old, to: new)
            moves.append(Double(Self.cpuNs() - a) / 1e6)
            restyled += blocks.count
            old = new
        }
        Self.emit("md.move.blocksToRestyle", moves.sorted()[100], "ms", p)

        // Merge (an outside change while editing): one line changed on each side.
        var ours = text, theirs = text
        ours.insert(contentsOf: "x", at: ours.index(ours.startIndex, offsetBy: text.count / 3))
        theirs.insert(contentsOf: "y", at: theirs.index(theirs.startIndex, offsetBy: 2 * text.count / 3))
        Self.emit("md.merge", Self.cpu(3) { _ = MarkdownMerge.merge(base: text, ours: ours, theirs: theirs) }, "ms", p)
    }
}

/// The generated notes.
enum SpeedNotes {
    static let words = ("alpha beta gamma delta epsilon zeta theta kappa lambda sigma omega river stone field window paper "
        + "signal margin column vector matrix circle square orbit harbor meadow lantern").split(separator: " ").map(String.init)

    static func sentence(_ i: Int, _ n: Int = 14) -> String {
        var w = (0..<n).map { words[(i * 7 + $0 * 3) % words.count] }
        w[0] = w[0].capitalized
        return w.joined(separator: " ") + "."
    }

    static func paragraph(_ i: Int) -> String {
        "\(sentence(i)) Some **bold text \(i)** and *italic words* with `code \(i)` and a [[Note \(i % 50)]] link, "
            + "a #tag\(i % 9) and inline math $a_{\(i % 7)}^2 + b^2 = c^2$. \(sentence(i + 1, 10))"
    }

    static func block(_ i: Int) -> [String] {
        var out = ["## Section \(i)", "", paragraph(i), ""]
        for k in 0..<6 { out.append("- item \(k) of section \(i) with *emphasis* and [[Note \(k)]]") }
        out.append("")
        for k in 0..<4 { out.append("- [\(k % 2 == 1 ? "x" : " ")] task \(k) in section \(i)") }
        out.append("")
        out += ["| Name | Value | Unit | Note |", "| --- | ---: | :---: | --- |"]
        for k in 0..<6 { out.append("| row \(k) | \(Double(k) * 3.5) | mm | **cell** \(i)-\(k) |") }
        out += ["", "![[perf-image.png]]", "", "$$", "\\int_0^{\(i % 5 + 1)} x^2 \\, dx = \\frac{x^3}{3}", "$$", ""]
        out += ["> [!note] Callout \(i)", "> \(sentence(i + 2))", "> \(sentence(i + 3))", ""]
        out += ["![[Embed target#Section \(i % 3)]]", ""]
        out += ["```swift", "let value\(i) = \(i) * 2", "print(value)", "```", "", "### Notes \(i)", ""]
        while out.count < 98 {
            out.append(paragraph(i * 100 + out.count))
            out.append("")
        }
        return out
    }

    static func note(lines: Int) -> String {
        var out = ["---", "title: Speed note", "tags:", "  - speed", "  - generated", "aliases: [Speed]",
                   "date: 2026-12-09", "rating: 4", "---", "", "# Speed note", ""]
        var i = 0
        while out.count < lines {
            out += block(i)
            i += 1
        }
        return out.prefix(lines).joined(separator: "\n") + "\n"
    }

    /// The end of the paragraph line at or after `near` (before its line break).
    static func paragraphEnd(_ u: [UInt16], near: Int) -> Int {
        var i = near
        while i < u.count {
            var e = i
            while e < u.count, u[e] != 10 { e += 1 }
            if e - i > 80, u[i] != 124, u[i] != 62, u[i] != 45 { return e }
            i = e + 1
        }
        return u.count - 1
    }

    /// Inside the first table cell text at or after `near`.
    static func tableCell(_ u: [UInt16], near: Int) -> Int {
        var i = near
        while i < u.count {
            var e = i
            while e < u.count, u[e] != 10 { e += 1 }
            if u[i] == 124, e - i > 4, u[i + 2] != 45 { return i + 4 }
            i = e + 1
        }
        return u.count - 1
    }
}
