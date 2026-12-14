import Foundation
import Testing
@testable import NibMarkdown

/// Math in Live Preview: `$...$` and a closed `$$` block are typeset away from the caret
/// (their source hidden, the app draws the formula) and are source while the caret touches them.
@Suite struct MarkdownMathTests {
    private func styles(_ text: String, caret: Int?, mode: MDMode = .livePreview) -> [MDStyle] {
        let d = MarkdownDocument(text)
        var out = [MDStyle](repeating: MDStyle(), count: d.length)
        for r in MarkdownStyler.runs(in: d, range: NSRange(location: 0, length: d.length),
                                     selection: caret.map { NSRange(location: $0, length: 0) }, mode: mode) {
            for k in r.range.location..<r.range.end { out[k] = r.style }
        }
        return out
    }

    @Test func inlineMathHidesAwayAndShowsAtTheCaret() {
        let text = "x $a^2$ y\n\nAway line"
        let away = styles(text, caret: text.utf16.count)
        #expect((2..<7).allSatisfy { away[$0].syntax == .hidden && away[$0].math })
        #expect(away[0].syntax == .none && away[8].syntax == .none)
        for caret in [2, 5, 7] {
            #expect(styles(text, caret: caret)[2..<7].allSatisfy { $0.syntax == .none && $0.math }, "caret \(caret)")
        }
        #expect(styles(text, caret: nil, mode: .source)[2..<7].allSatisfy { $0.syntax == .none })
    }

    @Test func aClosedBlockCollapsesToItsFirstLine() {
        let text = "$$\nx = 1\n$$\n\nAway line"
        let away = styles(text, caret: text.utf16.count)
        #expect((0..<3).allSatisfy { away[$0].syntax == .hidden })
        #expect((3..<12).allSatisfy { away[$0].syntax == .hiddenLine })
        #expect(away[12].syntax == .none)
        for caret in [0, 5, 11] {
            #expect(styles(text, caret: caret)[0..<11].allSatisfy { $0.syntax == .none }, "caret \(caret)")
        }
        // Open: stays source.
        let open = "$$\nx = 1\n\nAway"
        #expect(styles(open, caret: open.utf16.count).allSatisfy { $0.syntax == .none })
        // One line.
        let one = "$$x$$\n\nz"
        #expect((0..<5).allSatisfy { styles(one, caret: 8)[$0].syntax == .hidden })
    }
}
