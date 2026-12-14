import Foundation
import Testing
@testable import NibMarkdown

/// Marks the Mac editor uses for the inline look: inline code's first and last unit (its padding) and the external
/// link's icon place.
@Suite struct MarkdownInlineLookTests {
    private func styles(_ text: String, caret: Int?, mode: MDMode = .livePreview) -> [MDStyle] {
        let d = MarkdownDocument(text)
        var out = [MDStyle](repeating: MDStyle(), count: d.length)
        for r in MarkdownStyler.runs(in: d, range: NSRange(location: 0, length: d.length),
                                     selection: caret.map { NSRange(location: $0, length: 0) }, mode: mode) {
            for k in r.range.location..<r.range.end { out[k] = r.style }
        }
        return out
    }

    @Test func inlineCodeEdges() {
        let t = "a `code` b"
        let s = styles(t, caret: 0)
        #expect(s[2].codeStart && !s[2].codeEnd)
        #expect(s[7].codeEnd && !s[7].codeStart)
        #expect((3...6).allSatisfy { !s[$0].codeStart && !s[$0].codeEnd && s[$0].code })
        #expect(!s[0].codeStart && !s[9].codeEnd)
    }

    @Test func externalLinkIconHiddenOrShown() {
        let t = "a [link](https://example.com) b"
        let end = 2 + "[link](https://example.com)".utf16.count - 1
        #expect(styles(t, caret: 0)[end].linkIcon)
        #expect(styles(t, caret: 0).filter(\.linkIcon).count == 1)
        // The caret on the link shows its destination: the icon stays, after the `)`.
        #expect(styles(t, caret: 4)[end].linkIcon)
        #expect(!styles(t, caret: nil, mode: .source).contains { $0.linkIcon })
    }

    @Test func onlyLinksWithASchemeAreExternal() {
        #expect(styles("[m](mailto:a@b.c) x", caret: 18).contains { $0.linkIcon })
        #expect(styles("[a](<https://x.y/a b>) x", caret: 23).contains { $0.linkIcon })
        #expect(!styles("[n](other note.md) x", caret: 19).contains { $0.linkIcon })
        #expect(!styles("[n](#heading) x", caret: 14).contains { $0.linkIcon })
        #expect(!styles("[[wiki]] x", caret: 9).contains { $0.linkIcon })
        #expect(!styles("<https://auto.example.com> x", caret: 27).contains { $0.linkIcon })
    }

    @Test func linkUnderlineHiddenAndShown() {
        let t = "a [link](https://x.y) b"
        // Hidden: the text's units (and the hidden syntax, which draws nothing) carry the line.
        let hidden = styles(t, caret: 0)
        #expect((3...6).allSatisfy { hidden[$0].linkLine && !hidden[$0].linkTarget })
        // Shown: only the destination, in the link colour; the text and the markers not.
        let shown = styles(t, caret: 4)
        let dest = 9..<20
        #expect(dest.allSatisfy { shown[$0].linkLine && shown[$0].linkTarget })
        #expect(([2] + Array(3...6) + [7, 8, 20]).allSatisfy { !shown[$0].linkLine })
        // A bare URL: its text, hidden or shown; nothing in Source mode.
        #expect(styles("<https://a.b> x", caret: 14)[3].linkLine)
        #expect(!styles(t, caret: nil, mode: .source).contains { $0.linkLine })
    }
}
