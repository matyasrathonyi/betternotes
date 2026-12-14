import Foundation
import NibEditing
import NibFormat
import Testing

/// Inline Markdown typing: the closing marker typed at the end of `line` converts (or not).
@Suite struct MarkdownTypingInlineTests {
    func match(_ line: String, protected: [Range<Int>] = []) -> MarkdownTyping.InlineMatch? {
        MarkdownTyping.inlineMatch(in: line, endingAt: line.utf16.count, protected: protected)
    }

    func kind(_ line: String) -> MarkdownTyping.Inline? { match(line)?.kind }

    @Test func boldItalicStrikeHighlightCode() {
        #expect(match("a **bold**") == .init(kind: .bold, open: 2 ..< 4, content: 4 ..< 8, close: 8 ..< 10))
        #expect(match("*it*") == .init(kind: .italic, open: 0 ..< 1, content: 1 ..< 3, close: 3 ..< 4))
        #expect(kind("_it_") == .italic)
        #expect(kind("__b__") == .bold)
        #expect(kind("~~gone~~") == .strike)
        #expect(kind("==mark==") == .highlight)
        #expect(match("say `x`") == .init(kind: .code, open: 4 ..< 5, content: 5 ..< 6, close: 6 ..< 7))
        #expect(kind("(*a*") == .italic)
        #expect(kind("x **two words**") == .bold)
    }

    @Test func halfWayStaysText() {
        // The first `*` of a closing `**` is not an italic closer.
        #expect(match("**bold*") == nil)
        #expect(match("~gone~") == nil)
        #expect(match("=mark=") == nil)
        #expect(match("***both***") == nil)
        #expect(match("**") == nil)
        #expect(match("``") == nil)
    }

    @Test func proseWithMarkersStaysText() {
        #expect(match("2 * 3 *") == nil)
        #expect(match("2 * 3 * 4 *") == nil)
        #expect(match("foo*bar*") == nil)
        #expect(match("snake_case_") == nil)
        #expect(match("https://example.org/a_b_") == nil)
        #expect(match("a == b ==") == nil)
        #expect(match("x ~~ y ~~") == nil)
        #expect(match("* not *") == nil)
        // Addresses: a bare URL, and a link destination still being typed.
        #expect(match("see https://x.org/_a_") == nil)
        #expect(match("[t](http://a.com/_x_") == nil)
        #expect(match("www.a.org/**b**") == nil)
    }

    @Test func emojiAndCJKBeforeMarkers() {
        #expect(kind("\u{1F600}**x**") == .bold)
        #expect(kind("中文**粗体**") == .bold)
        #expect(kind("日本語*斜体*") == .italic)
    }

    @Test func codeSpansAreProtected() {
        // Inside inline code already made: nothing converts.
        #expect(match("`a *b*", protected: [0 ..< 6]) == nil)
        // A backtick between the markers: emphasis does not reach across it.
        #expect(match("*a `b*") == nil)
        // A code span holds markers.
        #expect(kind("`**x**`") == .code)
        // Inside a code span whose closing backtick is already there (paired ahead of the caret): text.
        #expect(MarkdownTyping.inlineMatch(in: "`a *b*`", endingAt: 6) == nil)
        #expect(MarkdownTyping.inlineMatch(in: "x `a` *b*", endingAt: 9)?.kind == .italic)
        #expect(MarkdownTyping.codeSpans(Array("a ``x`y`` `z`".utf16)) == [2 ..< 9, 10 ..< 13])
    }

    @Test func links() {
        #expect(match("see [docs](https://example.org/a_b)")
                == .init(kind: .link("https://example.org/a_b"), open: 4 ..< 5, content: 5 ..< 9, close: 9 ..< 35))
        #expect(match("[a](b c)") == nil)
        #expect(match("[](x)") == nil)
        #expect(match("[a]()") == nil)
        #expect(match("![alt](pic.png)") == nil)
        #expect(match("(just parens)") == nil)
        #expect(match("[a] (x)") == nil)
    }

    @Test func pairs() {
        typealias M = MarkdownTyping
        #expect(M.pairAction(typed: "[", before: nil, after: nil, selection: false, autoCloserAfter: false) == .pair(open: "[", close: "]"))
        #expect(M.pairAction(typed: "(", before: " ", after: " ", selection: false, autoCloserAfter: false) == .pair(open: "(", close: ")"))
        #expect(M.pairAction(typed: "\"", before: " ", after: nil, selection: false, autoCloserAfter: false) == .pair(open: "\"", close: "\""))
        #expect(M.pairAction(typed: "`", before: nil, after: nil, selection: false, autoCloserAfter: false) == .pair(open: "`", close: "`"))
        #expect(M.pairAction(typed: "(", before: nil, after: "]", selection: false, autoCloserAfter: false) == .pair(open: "(", close: ")"))
        // In front of a word, or a quote after a letter: single.
        #expect(M.pairAction(typed: "[", before: nil, after: "w", selection: false, autoCloserAfter: false) == nil)
        #expect(M.pairAction(typed: "\"", before: "n", after: nil, selection: false, autoCloserAfter: false) == nil)
        // Not paired, as observed: `*` and `$`.
        #expect(M.pairAction(typed: "*", before: nil, after: nil, selection: false, autoCloserAfter: false) == nil)
        #expect(M.pairAction(typed: "$", before: nil, after: nil, selection: false, autoCloserAfter: false) == nil)
        // Typing the closer steps over the paired one, not over one that was there.
        #expect(M.pairAction(typed: "]", before: "a", after: "]", selection: false, autoCloserAfter: true) == .typeThrough)
        #expect(M.pairAction(typed: "]", before: "a", after: "]", selection: false, autoCloserAfter: false) == nil)
        // A selection is wrapped.
        #expect(M.pairAction(typed: "*", before: nil, after: nil, selection: true, autoCloserAfter: false) == .wrap(open: "*", close: "*"))
        #expect(M.pairAction(typed: "[", before: nil, after: nil, selection: true, autoCloserAfter: false) == .wrap(open: "[", close: "]"))
        #expect(M.pairAction(typed: "=", before: nil, after: nil, selection: true, autoCloserAfter: false) == .wrap(open: "=", close: "="))
        #expect(M.pairAction(typed: "a", before: nil, after: nil, selection: true, autoCloserAfter: false) == nil)
        #expect(M.deletesPair(before: "[", after: "]"))
        #expect(M.deletesPair(before: "\"", after: "\""))
        #expect(!M.deletesPair(before: "[", after: ")"))
        #expect(!M.deletesPair(before: "*", after: "*"))
    }

    @Test func tableCellConversion() {
        let yellow = RGBA(red: 1, green: 1, blue: 0, alpha: 0.45)
        let text = "a **b** c"
        let m = MarkdownTyping.inlineMatch(in: text, endingAt: 7)!
        let out = MarkdownTyping.convertingCell(text, runs: [], match: m, highlight: yellow)!
        #expect(out.text == "a b c")
        #expect(out.runs.count == 1)
        #expect(out.runs[0].start == 2 && out.runs[0].length == 1 && out.runs[0].bold == true)
        // An italic run already there stays, split around the new bold.
        let t2 = "*x* ==hi=="
        let m2 = MarkdownTyping.inlineMatch(in: t2, endingAt: 10)!
        let o2 = MarkdownTyping.convertingCell(t2, runs: [TextRun(start: 0, length: 4, italic: true)], match: m2, highlight: yellow)!
        #expect(o2.text == "*x* hi")
        #expect(o2.runs.map { [$0.start, $0.length] } == [[0, 4], [4, 2]])
        #expect(o2.runs[1].highlight == yellow && o2.runs[1].italic == nil)
        let link = "[go](https://example.org)"
        let o3 = MarkdownTyping.convertingCell(link, runs: [], match: MarkdownTyping.inlineMatch(in: link, endingAt: 25)!, highlight: yellow)!
        #expect(o3.text == "go" && o3.runs.first?.link?.url == "https://example.org")
        #expect(MarkdownTyping.convertingCell("`x`", runs: [], match: MarkdownTyping.inlineMatch(in: "`x`", endingAt: 3)!, highlight: yellow) == nil)
    }
}
