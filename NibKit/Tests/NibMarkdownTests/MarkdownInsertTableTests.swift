import Foundation
import Testing
@testable import NibMarkdown

/// Insert Table in Source mode. `‸` the caret,
/// `«»` a selection; the expected text marks the caret with `‸`.
@Suite struct MarkdownInsertTableTests {
    /// The table after its first pipe, where the caret lands.
    static let t = "     |     |\n| --- | --- |\n|     |     |\n"
    static let cases: [(String, String)] = [
        ("‸", "\n|‸" + t),
        ("abc‸", "abc\n\n|‸" + t),
        ("ab‸c", "abc\n\n|‸" + t),
        ("‸abc", "abc\n\n|‸" + t),
        ("one\n‸\ntwo", "one\n\n|‸" + t + "\ntwo"),
        ("one\n‸two", "one\ntwo\n\n|‸" + t),
        ("one\ntwo‸\n", "one\ntwo\n\n|‸" + t + "\n"),
        ("- item‸", "- item\n\n|‸" + t),
        ("«word» here", "word here\n\n|‸" + t),
        ("«one\ntwo»", "one\n\n|‸" + t + "\ntwo"),
        ("# Head‸", "# Head\n\n|‸" + t),
    ]

    @Test(arguments: cases) func insertsTable(_ c: (String, String)) {
        var text = c.0, sel = NSRange(location: 0, length: 0)
        if let r = text.range(of: "‸") {
            sel.location = text.utf16.distance(from: text.startIndex, to: r.lowerBound)
            text.removeSubrange(r)
        } else {
            let a = text.range(of: "«")!
            let from = text.utf16.distance(from: text.startIndex, to: a.lowerBound)
            text.removeSubrange(a)
            let b = text.range(of: "»")!
            let to = text.utf16.distance(from: text.startIndex, to: b.lowerBound)
            text.removeSubrange(b)
            sel = NSRange(location: from, length: to - from)
        }
        let doc = MarkdownDocument(text)
        let edit = MarkdownEditing.insertTable(doc, selection: sel, lineEnding: "\n")
        var out = text as NSString
        for ch in edit.changes { out = out.replacingCharacters(in: ch.range, with: ch.text) as NSString }
        let caret = edit.selection.location
        let shown = out.replacingCharacters(in: NSRange(location: caret, length: 0), with: "‸")
        #expect(shown == c.1)
    }

    @Test func crlfNotes() {
        let doc = MarkdownDocument("abc\r\nx")
        let edit = MarkdownEditing.insertTable(doc, selection: NSRange(location: 1, length: 0), lineEnding: "\r\n")
        #expect(edit.changes.count == 1)
        #expect(edit.changes[0].range == NSRange(location: 3, length: 0))
        #expect(edit.changes[0].text == "\r\n\r\n|     |     |\r\n| --- | --- |\r\n|     |     |\r\n")
        #expect(edit.selection == NSRange(location: 8, length: 0))
    }
}
