import Foundation
import Testing
@testable import NibMarkdown

/// Footnotes in Live Preview: a reference stays whole and is set as a superscript; a
/// definition's `[^` and `]:` hide unless the caret touches its label.
@Suite struct MarkdownFootnoteTests {
    private func styles(_ text: String, caret: Int?, mode: MDMode = .livePreview) -> [MDStyle] {
        let d = MarkdownDocument(text)
        var out = [MDStyle](repeating: MDStyle(), count: d.length)
        for r in MarkdownStyler.runs(in: d, range: NSRange(location: 0, length: d.length),
                                     selection: caret.map { NSRange(location: $0, length: 0) }, mode: mode) {
            for k in r.range.location..<r.range.end { out[k] = r.style }
        }
        return out
    }

    @Test func referencesAreSuperscriptsAndLabelsHideTheirBrackets() {
        let text = "x[^1] y\n\n[^1]: note\n\nAway line"
        for caret in [4, 17, text.utf16.count] {
            let s = styles(text, caret: caret)
            #expect((1..<5).allSatisfy { s[$0].superscript && s[$0].syntax == .none }, "caret \(caret)")
            #expect(!s[0].superscript && !s[6].superscript)
            #expect(s[9].syntax == .hidden && s[10].syntax == .hidden, "caret \(caret)")
            #expect(s[11].syntax == .none, "caret \(caret)")
            #expect(s[12].syntax == .hidden && s[13].syntax == .hidden, "caret \(caret)")
            // The space after `]:` stays: the id and the note keep their gap.
            #expect(s[14].syntax == .none, "caret \(caret)")
        }
        // The caret on the label shows it; Source mode shows all and raises nothing.
        let on = styles(text, caret: 11)
        #expect(on[9].syntax == .shown && on[12].syntax == .shown)
        let src = styles(text, caret: nil, mode: .source)
        #expect(src.allSatisfy { !$0.superscript })
    }

    @Test func inlineHTMLTakesItsLookAndHidesItsTagsAwayFromTheCaret() {
        let text = "x <b>html</b> y\n\nAway line"
        let away = styles(text, caret: text.utf16.count)
        #expect((2..<5).allSatisfy { away[$0].syntax == .hidden } && (9..<13).allSatisfy { away[$0].syntax == .hidden })
        #expect((5..<9).allSatisfy { away[$0].strong && away[$0].syntax == .none })
        #expect(!away[0].strong && !away[14].strong)
        let at = styles(text, caret: 7)
        #expect((2..<13).allSatisfy { at[$0].syntax != .hidden })
        #expect(at[6].strong)
        // Attributes, capitals, nesting with Markdown inside.
        let m = styles("<mark class=\"a\">**hi**</MARK>\n\nz", caret: 30)
        #expect(m[18].highlight && m[18].strong)
        #expect(styles("a<sup>2</sup>\n\nz", caret: 16)[6].superscript)
        #expect(styles("a<sub>2</sub>\n\nz", caret: 16)[6].subscripted)
        #expect(styles("<u>x</u>\n\nz", caret: 11)[3].underline)
        // Not drawn: unknown elements, no closing tag, a closing tag on another line.
        for src in ["<span>x</span>\n\nz", "<b>x\n\nz", "<b>x\ny</b>\n\nz", "<bx>y</bx>\n\nz"] {
            let s = styles(src, caret: src.utf16.count)
            #expect(s.allSatisfy { $0.syntax != .hidden && !$0.strong }, "\(src.debugDescription)")
        }
    }
}
