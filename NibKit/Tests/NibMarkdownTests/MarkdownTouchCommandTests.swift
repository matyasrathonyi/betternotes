import Foundation
import Testing
@testable import NibMarkdown

/// The touch row's commands in a Markdown note. Notation as `MarkdownEditingTests`: `‸` caret, `«` `»` a selection.
@Suite struct MarkdownTouchCommandTests {
    func after(_ s: String, _ key: MDKey, lineEnding: String = "\n") -> String? {
        let (text, sel) = MarkdownEditingTests.parse(s)
        let doc = MarkdownDocument(text)
        guard let edit = MarkdownKeys.edit(key, doc, selection: sel, lineEnding: lineEnding, rules: .note) else { return nil }
        let out = edit.applied(to: text)
        #expect(edit.selection.end <= out.utf16.count)
        return MarkdownEditingTests.mark(out, edit.selection)
    }

    // MARK: Toggle blockquote

    @Test func quoteGoesOnAtTheLineStart() {
        #expect(after("plain te‸xt", .quote) == "> plain te‸xt")
        // A caret at the line start moves with the text.
        #expect(after("‸plain", .quote) == "> ‸plain")
        #expect(after("‸", .quote) == "> ‸")
        // Before the indent, not after it.
        #expect(after("  - nest‸ed", .quote) == ">   - nest‸ed")
        #expect(after("# head‸ing", .quote) == "> # head‸ing")
        #expect(after("- [ ] ta‸sk", .quote) == "> - [ ] ta‸sk")
    }

    @Test func quoteComesOffOneLevel() {
        #expect(after("> quo‸te", .quote) == "quo‸te")
        #expect(after(">quo‸te", .quote) == "quo‸te")
        #expect(after("> > deep‸", .quote) == "> deep‸")
        #expect(after("   > x‸", .quote) == "x‸")
        // Four spaces after `>` are indented code in the quote: only `>` goes.
        #expect(after(">    code‸", .quote) == "    code‸")
        #expect(after(">     code‸", .quote) == "    code‸")
        #expect(after("> - ite‸m", .quote) == "- ite‸m")
    }

    @Test func quoteOverSeveralLines() {
        #expect(after("«one\ntwo»", .quote) == "> «one\n> two»")
        // Blank lines are quoted too, so the quote stays one block.
        #expect(after("«one\n\ntwo»", .quote) == "> «one\n> \n> two»")
        // Not every line quoted: the others get a marker, the quoted ones stay.
        #expect(after("«> a\nb»", .quote) == "«> a\n> b»")
        #expect(after("«> a\n> b»", .quote) == "«a\nb»")
        #expect(after("«> a\n>\n> b»", .quote) == "«a\n\nb»")
        // A selection that ends at a line's start leaves that line out.
        #expect(after("«one\n»two", .quote) == "> «one\n»two")
        #expect(after("x\n«one\n\ntwo»", .quote) == "x\n> «one\n> \n> two»")
    }

    @Test func quoteKeepsLineEndingsAndFrontMatter() {
        #expect(after("«one\r\ntwo»", .quote, lineEnding: "\r\n") == "> «one\r\n> two»")
        #expect(after("«> one\r\n> two»", .quote, lineEnding: "\r\n") == "«one\r\ntwo»")
        #expect(after("---\ntitle: a\n---\nbo‸dy", .quote) == "---\ntitle: a\n---\n> bo‸dy")
        #expect(after("---\r\ntitle: a\r\n---\r\nbo‸dy", .quote, lineEnding: "\r\n") == "---\r\ntitle: a\r\n---\r\n> bo‸dy")
    }

    // MARK: Inline code (the bold command with a backtick)

    @Test func inlineCodeToggles() {
        #expect(after("a «word» b", .inlineCode) == "a `«word»` b")
        #expect(after("a `«word»` b", .inlineCode) == "a «word» b")
        #expect(after("a «`word`» b", .inlineCode) == "a «word» b")
        // At a caret: inside code the backticks go; in a word the word is wrapped; elsewhere an empty pair.
        #expect(after("a `co‸de` b", .inlineCode) == "a co‸de b")
        #expect(after("wo‸rd", .inlineCode) == "`wo‸rd`")
        #expect(after("a ‸", .inlineCode) == "a `‸`")
        #expect(after("a `‸`", .inlineCode) == "a ‸")
        // Over several lines each line's part.
        #expect(after("«one\ntwo»", .inlineCode) == "`«one`\n`two»`")
        #expect(after("«one\r\ntwo»", .inlineCode, lineEnding: "\r\n") == "`«one`\r\n`two»`")
    }

    // MARK: Internal link, embed, tag

    @Test func wikilinkAroundTheSelection() {
        #expect(after("a ‸", .wikilink) == "a [[‸]]")
        #expect(after("a «word» b", .wikilink) == "a [[word‸]] b")
        #expect(after("‸", .embed) == "![[‸]]")
        #expect(after("«pic.png»", .embed) == "![[pic.png‸]]")
    }

    @Test func tagGoesBeforeTheSelection() {
        #expect(after("a ‸", .tag) == "a #‸")
        #expect(after("«word»", .tag) == "#‸word")
    }

    // MARK: The row's other commands, through the same entry the row uses

    @Test func rowCommandsThroughMarkdownKeys() {
        #expect(after("te‸xt", .bold) == "**te‸xt**")
        #expect(after("te‸xt", .italic) == "*te‸xt*")
        #expect(after("te‸xt", .heading(2)) == "## te‸xt")
        #expect(after("## te‸xt", .heading(0)) == "te‸xt")
        #expect(after("te‸xt", .bulletList) == "- te‸xt")
        #expect(after("te‸xt", .numberedList) == "1. te‸xt")
        #expect(after("te‸xt", .task) == "- [ ] te‸xt")
        #expect(after("«word»", .link) == "[word](‸)")
        #expect(after("«one\r\ntwo»", .bulletList, lineEnding: "\r\n") == "- «one\r\n- two»")
        #expect(after("---\ntitle: a\n---\nte‸xt", .heading(1)) == "---\ntitle: a\n---\n# te‸xt")
    }

    // MARK: Selected buttons

    func active(_ s: String) -> MDActiveFormats {
        let (text, sel) = MarkdownEditingTests.parse(s)
        return MarkdownEditing.activeFormats(MarkdownDocument(text), selection: sel)
    }

    @Test func activeInlineFormats() {
        #expect(active("a **bo‸ld** b").bold)
        #expect(!active("a **bold** ‸b").bold)
        #expect(active("a ***b‸i*** c").bold && active("a ***b‸i*** c").italic)
        #expect(active("a *it‸al* b").italic && !active("a *it‸al* b").bold)
        #expect(active("~~s‸~~").strike)
        #expect(active("==h‸==").highlight)
        #expect(active("`co‸de`").code)
        #expect(active("a **«bold»** b").bold)
        #expect(!active("«a **bold»** b").bold)
        #expect(active("plain‸") == MDActiveFormats())
    }

    @Test func activeLineFormats() {
        #expect(active("> q‸").quote)
        #expect(active("«> a\n> b»").quote)
        #expect(!active("«> a\n\n> b»").quote)
        #expect(active("- it‸em").bulletList)
        #expect(!active("- [ ] ta‸sk").bulletList)
        #expect(active("- [x] ta‸sk").checkedTask)
        #expect(!active("- [ ] ta‸sk").checkedTask)
        #expect(active("1. it‸em").numberedList)
        #expect(active("«- a\n\n- b»").bulletList)
        #expect(active("## he‸ad").heading == 2)
        #expect(active("> ### he‸ad").heading == 3)
        #expect(active("«# a\n## b»").heading == 0)
        #expect(active("«# a\n# b»").heading == 1)
        #expect(active("#tag‸").heading == 0)
        #expect(active("«one\r\ntwo»").heading == 0)
        #expect(active("«- one\r\n- two»").bulletList)
    }
}
