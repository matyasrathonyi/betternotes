import Foundation
import Testing
@testable import NibMarkdown

/// Callouts in Live Preview: a box with an icon and a title while the caret is elsewhere, the source while it is on
/// one of the callout's lines.
@Suite struct MarkdownCalloutTests {
    private func styles(_ text: String, caret: Int?, mode: MDMode = .livePreview) -> [MDStyle] {
        let d = MarkdownDocument(text)
        var out = [MDStyle](repeating: MDStyle(), count: d.length)
        for r in MarkdownStyler.runs(in: d, range: NSRange(location: 0, length: d.length),
                                     selection: caret.map { NSRange(location: $0, length: 0) }, mode: mode) {
            for k in r.range.location..<r.range.end { out[k] = r.style }
        }
        return out
    }

    @Test func awayFromTheCaretACalloutIsABox() {
        let text = "> [!note] Title\n> body\n\nAway"
        let s = styles(text, caret: text.utf16.count)
        // `[!note]` is the icon; `>` hidden; the title and the body shown in the box.
        #expect((2..<9).allSatisfy { s[$0].syntax == .calloutIcon })
        #expect(s[0].syntax == .hidden && s[16].syntax == .hidden)
        #expect(s[10].syntax == .none && s[18].syntax == .none)
        #expect(s[10].callout == MDCalloutLine(kind: .note, first: true, last: false))
        #expect(s[18].callout == MDCalloutLine(kind: .note, first: false, last: true))
        #expect(s[2].callout?.defaultTitle == nil)
        // The line after the callout is not in the box.
        #expect(s[23].callout == nil)
    }

    @Test func theCaretOnAnyLineShowsTheSource() {
        let text = "> [!note] Title\n> body\n\nAway"
        for caret in [0, 5, 12, 15, 16, 20, 22] {
            let s = styles(text, caret: caret)
            #expect(s.allSatisfy { $0.callout == nil }, "caret \(caret)")
            #expect(s[2].syntax == .none, "caret \(caret)")
        }
        #expect(styles(text, caret: nil, mode: .source).allSatisfy { $0.callout == nil })
    }

    @Test func kindsAliasesAndDefaultTitles() {
        let s = styles("> [!warning]\n> b\n\nx", caret: 18)
        #expect(s[2].callout == MDCalloutLine(kind: .warning, first: true, last: false, defaultTitle: "Warning"))
        let faq = styles("> [!FAQ]- Why\n> a\n\nx", caret: 20)
        #expect(faq[2].callout?.kind == .question)
        #expect((2..<9).allSatisfy { faq[$0].syntax == .calloutIcon })
        #expect(faq[2].callout?.defaultTitle == nil)
        #expect(MDCalloutKind(type: "custom") == .note)
        #expect(MDCalloutKind(type: "tldr") == .abstract)
        #expect(MDCalloutKind.defaultTitle("tip") == "Tip")
        // A one-line callout is its own first and last line; CRLF lines split like LF ones.
        let one = styles("> [!tip]\r\n\r\nx", caret: 12)
        #expect(one[2].callout == MDCalloutLine(kind: .tip, first: true, last: true, defaultTitle: "Tip"))
        #expect(one[9].callout?.last == true)
    }
}
