import Foundation
import Testing
@testable import NibMarkdown

@Suite struct MarkdownParseTests {
    private func doc(_ s: String) -> MarkdownDocument { MarkdownDocument(s) }

    private func text(_ d: MarkdownDocument, _ blk: MDBlock, _ r: NSRange) -> String {
        String(decoding: d.units[(blk.range.location + r.location)..<(blk.range.location + r.end)], as: UTF16.self)
    }

    /// Shown text of the probe paragraph for a caret.
    private func shown(_ s: String, caret: Int?, selection: NSRange? = nil) -> String {
        let d = doc(s)
        let sel = selection ?? caret.map { NSRange(location: $0, length: 0) }
        let runs = MarkdownStyler.runs(in: d, range: NSRange(location: 0, length: d.length), selection: sel, mode: .livePreview)
        var out = ""
        for r in runs where r.style.syntax != .hidden && r.style.syntax != .hiddenLine {
            out += String(decoding: d.units[r.range.location..<r.range.end], as: UTF16.self)
        }
        return out
    }

    @Test func blocksCoverTheSourceExactly() {
        for s in MarkdownCorpus.hostile + [MarkdownCorpus.note(lines: 400)] {
            let d = doc(s)
            var pos = 0
            for b in d.blocks {
                #expect(b.range.location == pos)
                #expect(b.range.length > 0)
                pos = b.range.end
            }
            #expect(pos == d.length)
        }
    }

    @Test func probeParagraphRevealsPerToken() {
        let p = "Plain paragraph with **bold text**, *italic text*, ~~struck text~~, ==highlighted text== and `inline code` in one line."
        let ns = p as NSString
        #expect(shown(p, caret: nil) == "Plain paragraph with bold text, italic text, struck text, highlighted text and inline code in one line.")
        #expect(shown(p, caret: 0) == "Plain paragraph with bold text, italic text, struck text, highlighted text and inline code in one line.")
        let inBold = ns.range(of: "bold").location
        #expect(shown(p, caret: inBold) == "Plain paragraph with **bold text**, italic text, struck text, highlighted text and inline code in one line.")
        let beforeBold = ns.range(of: "**").location
        #expect(shown(p, caret: beforeBold).contains("**bold text**"))
        let inItalic = ns.range(of: "italic").location
        #expect(shown(p, caret: inItalic) == "Plain paragraph with bold text, *italic text*, struck text, highlighted text and inline code in one line.")
        let inHigh = ns.range(of: "highlighted").location
        #expect(shown(p, caret: inHigh).contains("==highlighted text== and inline code"))
        let afterCode = ns.range(of: "code`").end
        #expect(shown(p, caret: afterCode).hasSuffix("and `inline code` in one line."))
        let plain = ns.range(of: "paragraph").location + 2
        #expect(shown(p, caret: plain) == shown(p, caret: nil))
        let sel = NSRange(location: inBold, length: inItalic - inBold)
        #expect(shown(p, caret: nil, selection: sel).contains("**bold text**, *italic text*, struck"))
    }

    @Test func headingMarkerShowsOnTheCaretLineOnly() {
        let s = "# Title\nbody\n"
        #expect(shown(s, caret: 9) == "Title\nbody\n")
        #expect(shown(s, caret: 4) == "# Title\nbody\n")
        #expect(shown(s, caret: 7) == "# Title\nbody\n")
    }

    @Test func bulletAndTaskMarkersRevealOnlyOnTheMarker() {
        let d = doc("- one\n- [ ] two\n")
        let caretInText = NSRange(location: 3, length: 0)
        let runs = MarkdownStyler.runs(in: d, range: NSRange(location: 0, length: d.length), selection: caretInText, mode: .livePreview)
        #expect(runs.first?.style.syntax == .bullet)
        let onMarker = MarkdownStyler.runs(in: d, range: NSRange(location: 0, length: d.length), selection: NSRange(location: 1, length: 0), mode: .livePreview)
        #expect(onMarker.first?.style.syntax == .shown)
        let task = d.blocks[1]
        #expect(task.tokens.first?.kind == .task(checked: false))
        let taskRuns = MarkdownStyler.runs(for: task, units: d.units, selection: NSRange(location: 13, length: 0), mode: .livePreview)
        #expect(taskRuns.contains { $0.style.syntax == .task(checked: false) })
        let onTask = MarkdownStyler.runs(for: task, units: d.units, selection: NSRange(location: 6 + 4, length: 0), mode: .livePreview)
        #expect(!onTask.contains { $0.style.syntax == .task(checked: false) })
    }

    @Test func doneTasksAreStruckThroughInLivePreviewOnly() {
        let d = doc("- [x] done\r\n- [ ] open\n")
        let all = NSRange(location: 0, length: d.length)
        let live = MarkdownStyler.runs(in: d, range: all, selection: nil, mode: .livePreview)
        let struck = live.filter { $0.style.strike }.map { (d.string as NSString).substring(with: $0.range) }
        #expect(struck == ["done"])
        let source = MarkdownStyler.runs(in: d, range: all, selection: nil, mode: .source)
        #expect(!source.contains { $0.style.strike })
    }

    @Test func fencesShowWhenBackspaceWouldReachThem() {
        let s = "a\n\n```swift\nlet x = 1\n```\nb\n"
        let firstCodeLine = (s as NSString).range(of: "let").location
        let lineBelow = (s as NSString).range(of: "b\n").location
        #expect(shown(s, caret: firstCodeLine) == s)
        // The line below keeps them hidden; Backspace there moves onto the closing fence instead.
        #expect(shown(s, caret: lineBelow) == "a\n\nlet x = 1\nb\n")
        let d = MarkdownDocument(s)
        let below = NSRange(location: lineBelow, length: 0)
        #expect(MarkdownEditing.hiddenFenceStop(d, NSRange(location: lineBelow - 1, length: 1), selection: below) == lineBelow - 1)
        // Forward Delete at the end of the blank line above: onto the opening line's start.
        let above = NSRange(location: 2, length: 0)
        #expect(MarkdownEditing.hiddenFenceStop(d, NSRange(location: 2, length: 1), selection: above) == 3)
        // Option-Backspace from below crossing the whole hidden block: the closing fence, not the opening one.
        #expect(MarkdownEditing.hiddenFenceStop(d, NSRange(location: 2, length: lineBelow - 2), selection: below) == lineBelow - 1)
        // A replacement in the code itself (Find and Replace from elsewhere): allowed.
        #expect(MarkdownEditing.hiddenFenceStop(d, NSRange(location: 12, length: 3), selection: NSRange(location: 0, length: 0)) == nil)
        // An empty block starting the note: nothing hidden goes.
        let e = MarkdownDocument("```\n```\nb")
        #expect(MarkdownEditing.hiddenFenceStop(e, NSRange(location: 0, length: 8), selection: NSRange(location: 8, length: 0)) == 7)
        // With the fences shown, or deleting the whole block, or text elsewhere: allowed.
        let onFence = NSRange(location: lineBelow - 1, length: 0)
        #expect(MarkdownEditing.hiddenFenceStop(d, NSRange(location: lineBelow - 2, length: 1), selection: onFence) == nil)
        #expect(MarkdownEditing.hiddenFenceStop(d, NSRange(location: lineBelow, length: 1), selection: below) == nil)
        // Anywhere in the code both fences show.
        #expect(shown(s, caret: firstCodeLine + 2) == s)
    }

    @Test func codeFenceLinesShowTogether() {
        let s = "a\n\n```swift\nlet x = **y**\n```\nb\n"
        #expect(shown(s, caret: 0) == "a\n\nlet x = **y**\nb\n")
        #expect(shown(s, caret: 15) == s)
        #expect(shown(s, caret: 5) == s)
        #expect(shown(s, caret: 28) == s)
    }

    @Test func blockKinds() {
        let d = doc(MarkdownCorpus.constructs.joined(separator: "\n"))
        let kinds = Set(d.blocks.map(\.kind))
        for k: MDBlockKind in [.frontmatter, .heading(1), .heading(2), .heading(6), .setextHeading(1), .setextHeading(2),
                               .paragraph, .quote, .callout, .listItem, .table, .fence, .mathBlock, .comment,
                               .thematicBreak, .footnoteDefinition, .blank] {
            #expect(kinds.contains(k), "missing \(k)")
        }
        let tokenKinds = Set(d.blocks.flatMap { $0.tokens.map(\.kind) })
        for k: MDTokenKind in [.strong, .emphasis, .strike, .highlight, .code, .math, .comment, .link, .image, .wikilink,
                               .embed, .url, .autolink, .tag, .footnoteRef, .inlineFootnote, .escape, .blockID,
                               .task(checked: true), .task(checked: false), .bullet, .ordered, .calloutHeader] {
            #expect(tokenKinds.contains(k), "missing \(k)")
        }
    }

    @Test func wikilinkAliasHidesTarget() {
        let d = doc("See [[Note|alias]] here")
        let t = d.blocks[0].tokens.first { $0.kind == .wikilink }!
        #expect(t.syntax.map { text(d, d.blocks[0], $0) } == ["[[", "Note|", "]]"])
        #expect(shown("See [[Note|alias]] here", caret: 0) == "See alias here")
    }

    @Test func emphasisEdgeCases() {
        #expect(shown("snake_case_word", caret: nil) == "snake_case_word")
        #expect(shown("***x***", caret: nil) == "x")
        #expect(shown("**a *b* c**", caret: nil) == "a b c")
        #expect(shown("2 * 3 * 4", caret: nil) == "2 * 3 * 4")
        #expect(shown("~one~ ~~two~~", caret: nil) == "~one~ two")
        #expect(shown("`**x**`", caret: nil) == "**x**")
    }

    /// Indented code (CommonMark) only after a blank line or at the start and outside a list;
    /// a `-` under a list's indented continuation starts an item, not a setext underline.
    @Test func indentedCodeAndListContinuations() {
        func kinds(_ t: String) -> [MDBlockKind] { doc(t).blocks.map(\.kind).filter { $0 != .blank } }
        #expect(kinds("\tplain") == [.indentedCode])
        #expect(kinds("text\n\n    code\n\n    more\nafter") == [.paragraph, .indentedCode, .paragraph])
        #expect(kinds("- a\n\t- b") == [.listItem, .listItem])
        #expect(kinds("- a\n\n\t- b") == [.listItem, .listItem])
        #expect(kinds("text\n\t- b") == [.paragraph, .listItem])
        #expect(kinds("- a\n  cont\n- ") == [.listItem, .paragraph, .listItem])
        #expect(kinds("  cont\n- ") == [.paragraph, .listItem])
        // Setext underlines: one `-` never is one.
        #expect(kinds("text\n-") == [.paragraph])
        #expect(kinds("text\n -") == [.paragraph])
        #expect(kinds("text\n- ") == [.paragraph, .listItem])
        #expect(kinds("text\n-  ") == [.paragraph, .listItem])
        #expect(kinds("text\n-\nnext") == [.paragraph])
        #expect(kinds("text\n--") == [.setextHeading(2)])
        #expect(kinds("text\n----") == [.setextHeading(2)])
        #expect(kinds("text\n=") == [.setextHeading(1)])
        #expect(kinds("text\n= ") == [.setextHeading(1)])
        #expect(kinds("text\n===") == [.setextHeading(1)])
        // An edit above changes what the indented block is; the incremental parse follows.
        var d = doc("x\n\n\tcode\n")
        #expect(d.blocks.map(\.kind).contains(.indentedCode))
        d.replace(NSRange(location: 0, length: 1), with: "- x")
        #expect(d.blocks == MarkdownDocument(units: d.units).blocks)
        #expect(!d.blocks.map(\.kind).contains(.indentedCode))
    }

    /// The incremental reparse equals a full parse after every edit, over random edits on the corpus.
    @Test func incrementalEqualsFullParse() {
        var rng = SplitMix(seed: 7)
        let pieces = ["a", " ", "\n", "...", "-", "\r\n", "**", "`", "```", "---", "$$", "%%", "> ", "- ", "1. ", "- [ ] ", "#", "# ",
                      "|", "| - |", "[[", "]]", "=", "\n---\n", "😀", "\t", "["]
        for (n, seedText) in (MarkdownCorpus.hostile + [MarkdownCorpus.note(lines: 300, seed: 3)]).enumerated() {
            var d = doc(seedText)
            for step in 0..<400 {
                let len = d.length
                let loc = len == 0 ? 0 : Int(rng.next() % UInt64(len + 1))
                let del = rng.next() % 3 == 0 ? Int(rng.next() % UInt64(min(12, len - loc) + 1)) : 0
                var ins = rng.next() % 4 == 0 ? "" : pieces[Int(rng.next() % UInt64(pieces.count))]
                if del == 0 && ins.isEmpty { ins = "x" }
                // Do not split a surrogate pair or a CRLF in a way a text view would not.
                d.replace(NSRange(location: loc, length: del), with: ins)
                let full = MarkdownDocument(units: d.units)
                if d.blocks != full.blocks {
                    Issue.record("corpus \(n) step \(step): incremental parse differs at edit \(loc) -\(del) +\(ins.debugDescription)")
                    return
                }
            }
        }
    }

    @Test func timing2000Lines() {
        let text = MarkdownCorpus.note(lines: 2000, seed: 11)
        let t0 = cpu()
        var d = MarkdownDocument(text)
        let full = MarkdownStyler.runs(in: d, range: NSRange(location: 0, length: d.length), selection: nil, mode: .livePreview)
        let parseAndStyle = cpu() - t0
        var rng = SplitMix(seed: 5)
        var worst = 0.0, total = 0.0
        for _ in 0..<500 {
            let loc = Int(rng.next() % UInt64(d.length))
            let t = cpu()
            let dirty = d.replace(NSRange(location: loc, length: 0), with: "x")
            _ = MarkdownStyler.runs(in: d, range: dirty, selection: NSRange(location: loc + 1, length: 0), mode: .livePreview)
            let dt = cpu() - t
            worst = max(worst, dt); total += dt
        }
        print("2000 lines, \(d.length) units, \(d.blocks.count) blocks, \(full.count) runs: parse+style all \(ms(parseAndStyle)) ms; keystroke mean \(ms(total / 500)) ms, worst \(ms(worst)) ms (thread CPU)")
        #expect(total / 500 < 0.004)
    }

    @Test func deeplyNestedLinksDoNotOverflow() {
        let text = String(repeating: "[", count: 3000) + "a" + String(repeating: "](x)", count: 3000)
        let d = MarkdownDocument(text)
        #expect(d.blocks.count == 1)
    }

    /// A note whose first line is `---` without a closing line: an ordinary keystroke does not reparse from the top.
    @Test func openFrontmatterDoesNotReparseEverything() {
        var d = MarkdownDocument("---\n" + String(repeating: "para line\n\n", count: 2000))
        let dirty = d.replace(NSRange(location: d.length - 5, length: 0), with: "x")
        #expect(dirty.location > 1000)
        // Typing the closing line turns the top into frontmatter.
        d.replace(NSRange(location: 4, length: 0), with: "a: 1\n---\n")
        #expect(d.blocks[0].kind == .frontmatter)
        #expect(d.blocks == MarkdownDocument(units: d.units).blocks)
    }

    /// Pathological paragraphs stay linear: each of these is one 200,000 character paragraph.
    @Test func hostileParagraphsAreLinear() {
        for unit in ["*a", "[", "`", "$a", "**a* ", "[[", "%", "_a_", "~~", "<", "![", "^["] {
            let text = String(repeating: unit, count: 200_000 / unit.count)
            let t = cpu()
            var d = MarkdownDocument(text)
            _ = MarkdownStyler.runs(in: d, range: NSRange(location: 0, length: d.length), selection: nil, mode: .livePreview)
            d.replace(NSRange(location: d.length / 2, length: 0), with: "x")
            #expect(cpu() - t < 2.0, "\(unit.debugDescription) took \(cpu() - t) s")
        }
    }

    private func cpu() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
    }
    private func ms(_ s: Double) -> String { String(format: "%.3f", s * 1000) }
}
