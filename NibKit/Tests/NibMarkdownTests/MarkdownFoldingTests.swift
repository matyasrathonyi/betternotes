import Foundation
import Testing
@testable import NibMarkdown

/// Folding: which lines stay when a line is folded.
struct MarkdownFoldingTests {
    /// The lines left after folding line `n` (0-based); nil when it is not foldable.
    func shown(_ text: String, fold n: Int) -> [String]? {
        let doc = MarkdownDocument(units: Array(text.utf16))
        let ns = text as NSString
        var starts: [Int] = [0]
        var i = 0
        while i < ns.length {
            let r = ns.lineRange(for: NSRange(location: i, length: 0))
            i = NSMaxRange(r)
            if i < ns.length || (i == ns.length && ns.length > 0 && [10, 13].contains(ns.character(at: ns.length - 1))) { starts.append(i) }
        }
        guard n < starts.count, let hidden = MarkdownFolding.hiddenRange(doc, line: starts[n]) else { return nil }
        let kept = ns.replacingCharacters(in: hidden, with: "")
        return kept.components(separatedBy: "\n")
    }

    @Test func headings() {
        let t = "# A\n\npara a\n\n## B\n\nb text\n\n### C\n\nc\n\n## D\n\nd\n\n# E\n\ne"
        #expect(shown(t, fold: 0) == ["# A", "# E", "", "e"])
        #expect(shown(t, fold: 4) == ["# A", "", "para a", "", "## B", "## D", "", "d", "", "# E", "", "e"])
        #expect(shown(t, fold: 8) == ["# A", "", "para a", "", "## B", "", "b text", "", "### C", "## D", "", "d", "", "# E", "", "e"])
        #expect(shown(t, fold: 12) == ["# A", "", "para a", "", "## B", "", "b text", "", "### C", "", "c", "", "## D", "# E", "", "e"])
        #expect(shown("# A\npara\n\n\n# B", fold: 0) == ["# A", "# B"])
        #expect(shown("## H\n- a\n  - b\n## H2", fold: 0) == ["## H", "## H2"])
        #expect(shown("# Last", fold: 0) == nil)
        #expect(shown("# A\ntext", fold: 0) == ["# A", ""])
    }

    @Test func setextHeadings() {
        #expect(shown("Title\n===\nbody\n\nTwo\n===\nmore", fold: 0) == ["Title", "===", "Two", "===", "more"])
    }

    @Test func indents() {
        let t = "- one\n  - two\n    - three\n  - four\n- five"
        #expect(shown(t, fold: 0) == ["- one", "- five"])
        #expect(shown(t, fold: 1) == ["- one", "  - two", "  - four", "- five"])
        #expect(shown(t, fold: 2) == nil)
        #expect(shown("- one\n  cont\n- two", fold: 0) == ["- one", "- two"])
        #expect(shown("1. one\n   - sub\n2. two", fold: 0) == ["1. one", "2. two"])
        #expect(shown("- [ ] task\n  - sub\n- x", fold: 0) == ["- [ ] task", "- x"])
        #expect(shown("para\n  indented\nnext", fold: 0) == ["para", "next"])
        #expect(shown("## H\n- a\n  - b\n## H2", fold: 1) == ["## H", "- a", "## H2"])
        // Blank lines between children go with them; blank lines after them stay.
        #expect(shown("- a\n  - b\n\n  - c\n\nafter", fold: 0) == ["- a", "", "after"])
        // Tabs are 4 columns.
        #expect(shown("- a\n\t- b\n- c", fold: 0) == ["- a", "- c"])
    }

    @Test func notFromCode() {
        #expect(shown("```\nx\n  y\n```", fold: 1) == nil)
        #expect(shown("- a\n  ```\n  code\n  ```\n- b", fold: 0) == ["- a", "- b"])
    }

    @Test func crlfAndEdges() {
        #expect(MarkdownFolding.hiddenRange(MarkdownDocument(units: []), line: 0) == nil)
        let doc = MarkdownDocument(units: Array("- a\r\n  - b\r\n- c".utf16))
        #expect(MarkdownFolding.hiddenRange(doc, line: 0) == NSRange(location: 5, length: 7))
        let last = MarkdownDocument(units: Array("- a\n  - b".utf16))
        #expect(MarkdownFolding.hiddenRange(last, line: 0) == NSRange(location: 4, length: 5))
    }

    @Test func mergedRanges() {
        let doc = MarkdownDocument(units: Array("# A\n- a\n  - b\n# B\nx".utf16))
        // The heading's fold holds the list's: one range.
        #expect(MarkdownFolding.hiddenRanges(doc, folded: [4, 0]) == [NSRange(location: 4, length: 10)])
    }
}
