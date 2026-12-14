import Foundation
import Testing
@testable import NibMarkdown
import NibEditing

/// The pair rules the app passes in: the rich-text editor's (`MarkdownTyping` in NibEditing), shared.
let sharedPairs: MarkdownEditing.PairRule = { typed, before, after, selection, closer in
    switch MarkdownTyping.pairAction(typed: typed, before: before, after: after, selection: selection, autoCloserAfter: closer) {
    case .pair(let o, let c)?: .pair(open: o, close: c)
    case .typeThrough?: .typeThrough
    case .wrap(let o, let c)?: .wrap(open: o, close: c)
    case nil: nil
    }
}
let sharedDeletes: MarkdownEditing.PairDeleteRule = { MarkdownTyping.deletesPair(before: $0, after: $1) }

/// Typing rules for Markdown notes (`MarkdownEditing`).
/// Notation: `‸` is the caret, `«` and `»` bound a selection, in the text before and after the key.
@Suite struct MarkdownEditingTests {
    typealias Rule = (MarkdownDocument, NSRange) -> MDEdit?

    /// The text without markers and the selection they mark.
    static func parse(_ s: String) -> (String, NSRange) {
        var out: [UInt16] = []
        var a = -1, b = -1
        for c in s.utf16 {
            switch c {
            case 0x2038: a = out.count; b = out.count
            case 0xAB: a = out.count
            case 0xBB: b = out.count
            default: out.append(c)
            }
        }
        precondition(a >= 0 && b >= a, "no caret in \(s)")
        return (String(decoding: out, as: UTF16.self), NSRange(location: a, length: b - a))
    }

    static func mark(_ s: String, _ sel: NSRange) -> String {
        var u = Array(s.utf16)
        if sel.length == 0 {
            u.insert(0x2038, at: sel.location)
        } else {
            u.insert(0xBB, at: sel.end)
            u.insert(0xAB, at: sel.location)
        }
        return String(decoding: u, as: UTF16.self)
    }

    /// The marked text after `rule`, or nil when the rule leaves the key alone.
    func after(_ s: String, _ rule: Rule) -> String? {
        let (text, sel) = Self.parse(s)
        let doc = MarkdownDocument(text)
        guard let edit = rule(doc, sel) else { return nil }
        let out = edit.applied(to: text)
        #expect(edit.selection.end <= out.utf16.count)
        return Self.mark(out, edit.selection)
    }

    let ret: Rule = { MarkdownEditing.returnKey($0, selection: $1) }
    let crlfReturn: Rule = { MarkdownEditing.returnKey($0, selection: $1, lineEnding: "\r\n") }
    let shiftRet: Rule = { MarkdownEditing.shiftReturn($0, selection: $1) }
    let tab: Rule = { MarkdownEditing.tab($0, selection: $1) }
    let shiftTab: Rule = { MarkdownEditing.shiftTab($0, selection: $1) }
    let back: Rule = { MarkdownEditing.backspace($0, selection: $1, deletes: MarkdownEditing.notePairDeleteRule) }
    let link: Rule = { MarkdownEditing.link($0, selection: $1) }
    let task: Rule = { MarkdownEditing.toggleTask($0, selection: $1) }
    func type(_ c: String, closers: [Int] = []) -> Rule {
        { MarkdownEditing.typed(c, $0, selection: $1, closers: closers, pairs: MarkdownEditing.notePairRule) }
    }
    func toggle(_ m: String) -> Rule { { MarkdownEditing.toggle(m, $0, selection: $1) } }

    // MARK: Return

    @Test func returnContinuesBullets() {
        #expect(after("- one‸", ret) == "- one\n- ‸")
        #expect(after("* one‸", ret) == "* one\n* ‸")
        #expect(after("+ one‸\nafter", ret) == "+ one\n+ ‸\nafter")
        #expect(after("- a\n\t- nested‸", ret) == "- a\n\t- nested\n\t- ‸")
        // Text after the caret moves to the new item.
        #expect(after("- on‸e", ret) == "- on\n- ‸e")
    }

    @Test func returnOnEmptyItemEndsTheList() {
        // `- one` Return `two` Return Return `after` gives `- one` / `- two` / `after`.
        #expect(after("- one\n- two\n- ‸", ret) == "- one\n- two\n‸")
        #expect(after("- one\n- ‸\n- three", ret) == "- one\n‸\n- three")
        #expect(after("1. one\n2. ‸", ret) == "1. one\n‸")
        #expect(after("- [ ] buy\n- [ ] ‸", ret) == "- [ ] buy\n‸")
    }

    @Test func returnOnEmptyNestedItemOutdents() {
        #expect(after("- a\n\t- b\n\t- ‸", ret) == "- a\n\t- b\n- ‸")
        #expect(after("- a\n    - b\n    - ‸", ret) == "- a\n    - b\n- ‸")
        // Into a numbered parent: the next number, and the items below renumber.
        #expect(after("1. a\n\t- b\n\t- ‸\n2. c", ret) == "1. a\n\t- b\n- ‸\n1. c")
        // An empty nested task stays a task one level up.
        #expect(after("- [ ] a\n\t- [ ] ‸", ret) == "- [ ] a\n- [ ] ‸")
    }

    @Test func returnNumbersAndRenumbers() {
        // `1. one` Return `two` Return gives `1. one` / `2. two` / `3. `.
        #expect(after("1. one‸", ret) == "1. one\n2. ‸")
        #expect(after("1. one\n2. two‸", ret) == "1. one\n2. two\n3. ‸")
        #expect(after("1) one‸", ret) == "1) one\n2) ‸")
        // Insert in the middle of `1. 2. 3.`: renumbered at once.
        #expect(after("1. a‸\n2. b\n3. c", ret) == "1. a\n2. ‸\n3. b\n4. c")
        // A nested list below is its own level and keeps its numbers.
        #expect(after("1. a‸\n\t1. x\n2. b", ret) == "1. a\n2. ‸\n\t1. x\n3. b")
        // A start other than 1 holds.
        #expect(after("5. e‸\n6. f", ret) == "5. e\n6. ‸\n7. f")
        // Past a blank line is another list: untouched.
        #expect(after("1. a‸\n\n2. b", ret) == "1. a\n2. ‸\n\n2. b")
        // 9 to 10 widens the number; the bytes after it are kept.
        #expect(after("8. h\n9. i‸\n10. j", ret) == "8. h\n9. i\n10. ‸\n11. j")
    }

    @Test func returnContinuesTasksUnchecked() {
        #expect(after("- [ ] buy‸", ret) == "- [ ] buy\n- [ ] ‸")
        #expect(after("- [x] done‸", ret) == "- [x] done\n- [ ] ‸")
        #expect(after("1. [ ] a‸", ret) == "1. [ ] a\n2. [ ] ‸")
    }

    @Test func returnContinuesQuotesAndCallouts() {
        #expect(after("> q1‸", ret) == "> q1\n> ‸")
        // Return on an empty `> ` ends the quote with a blank line.
        #expect(after("> q1\n> q2\n> ‸", ret) == "> q1\n> q2\n\n‸")
        #expect(after("> [!tip] Title‸", ret) == "> [!tip] Title\n> ‸")
        #expect(after("> [!tip] Title\n> body‸", ret) == "> [!tip] Title\n> body\n> ‸")
        #expect(after("> > deep‸", ret) == "> > deep\n> > ‸")
        #expect(after("> > deep\n> > ‸", ret) == "> > deep\n> \n> ‸")
        // A list inside a quote continues inside it, and ends back to the quote.
        #expect(after("> - a‸", ret) == "> - a\n> - ‸")
        #expect(after("> - a\n> - ‸", ret) == "> - a\n> ‸")
    }

    @Test func returnLeavesEverythingElseAlone() {
        for s in ["plain‸", "# Heading‸", "‸", "| a | b |\n| - | - |\n| x‸ | y |", "-‸", "1.‸", "---\ntags: x‸\n---",
                  "%%\n> c‸\n%%", "```\n> q‸"] {
            #expect(after(s, ret) == nil, "\(s)")
        }
        // The caret in the marker: a plain line break.
        #expect(after("‸- one", ret) == nil)
        // The spaces after the caret go (recorded).
        #expect(after("-‸ one", ret) == "-\n‸one")
        // In code a line that starts like an item lines up under its text; in frontmatter a YAML list goes on.
        #expect(after("```\n- in code‸\n```", ret) == "```\n- in code\n  ‸\n```")
        #expect(after("$$\n- a‸\n$$", ret) == "$$\n- a\n  ‸\n$$")
        #expect(after("---\n- a‸\n---\nbody", ret) == "---\n- a\n- ‸\n---\nbody")
        #expect(after(">‸ q", ret) == nil)
    }

    @Test func returnReplacesASelection() {
        #expect(after("- a«bc»d", ret) == nil)
        #expect(after("plain «x»", ret) == nil)
    }

    @Test func returnKeepsTheNotesLineEnding() {
        #expect(after("- a\r\n- b‸", crlfReturn) == "- a\r\n- b\r\n- ‸")
        #expect(after("> a\r\n> ‸", crlfReturn) == "> a\r\n\r\n‸")
    }

    @Test func shiftReturnBreaksInsideTheItem() {
        #expect(after("- one‸", shiftRet) == "- one\n  ‸")
        #expect(after("1. a\n\t1. one‸", shiftRet) == "1. a\n\t1. one\n\t   ‸")
        #expect(after("- [ ] task‸", shiftRet) == "- [ ] task\n      ‸")
        #expect(after("plain‸", shiftRet) == nil)
        #expect(after("```\n- a‸\n```", shiftRet) == nil)
    }

    // MARK: Tab and Shift-Tab

    @Test func tabIndentsTheItem() {
        #expect(after("- a\n- b‸", tab) == "- a\n\t- b‸")
        #expect(after("- a\n- ‸b", tab) == "- a\n\t- ‸b")
        #expect(after("plain‸", tab) == "\tplain‸")
        // Tab on item 2 of `1. 2. 3.`: the child becomes `1.`, the parent list `1. 2.`.
        #expect(after("1. a\n2. b‸\n3. c", tab) == "1. a\n\t1. b‸\n2. c")
        #expect(after("1. a\n\t1. x\n2. b‸", tab) == "1. a\n\t1. x\n\t2. b‸")
        // Inside a quote: after its marker.
        #expect(after("> - a\n> - b‸", tab) == "> - a\n> \t- b‸")
    }

    @Test func tabIndentsEverySelectedLine() {
        #expect(after("«- a\n- b»", tab) == "«- a\n- b»")
        #expect(after("x\n«- a\n- b\n»c", tab) == "x\n«- a\n- b\n»c")
    }

    @Test func tabInCodeTypesATab() {
        #expect(after("```\nlet‸\n```", tab) == "```\n\tlet‸\n```")
        #expect(after("| a | b |\n| - | - |\n| x‸ | y |", tab) == "| a | b |\n| - | - |\n\t| x‸ | y |")
    }

    @Test func shiftTabOutdents() {
        #expect(after("- a\n\t- b‸", shiftTab) == "- a\n- b‸")
        #expect(after("- a\n  - b‸", shiftTab) == "- a\n- b‸")
        #expect(after("- a‸", shiftTab) == "- a‸")
        #expect(after("\tplain‸", shiftTab) == "plain‸")
        // Back into the parent's numbering; its old siblings below become its children from 1.
        #expect(after("1. a\n\t1. b‸\n\t2. c\n2. d", shiftTab) == "1. a\n2. b‸\n\t1. c\n3. d")
    }

    // MARK: Pairs

    @Test func bracketsAndQuotesPair() {
        #expect(after("‸", type("[")) == "[‸]")
        #expect(after("‸", type("(")) == "(‸)")
        #expect(after("say ‸", type("\"")) == "say \"‸\"")
        #expect(after("‸", type("`")) == "`‸`")
        // `[[`: the inner pair inside the outer one.
        #expect(after("[‸]", type("[")) == "[[‸]]")
        #expect(after("a ‸)", type("(")) == "a (‸))")
    }

    @Test func pairsOnlyWhereTheNoteRulePairs() {
        // `$` and `=` are not paired without a selection; `*` is (recorded fixtures).
        #expect(after("‸", type("*")) == "*‸*")
        #expect(after("‸", type("$")) == nil)
        #expect(after("‸", type("=")) == nil)
        // Before a word: no pair.
        #expect(after("‸word", type("(")) == nil)
        // After a letter: a quote or backtick is closing or an apostrophe-like mark.
        #expect(after("word‸", type("\"")) == nil)
        #expect(after("word‸", type("`")) == nil)
        // In code, frontmatter and math pairs work as anywhere (recorded); inside a code span the next character decides.
        #expect(after("```\n‸\n```", type("(")) == "```\n(‸)\n```")
        #expect(after("a `co‸de` b", type("[")) == nil)
        #expect(after("---\nk: ‸\n---", type("[")) == "---\nk: [‸]\n---")
        #expect(after("$$\n‸\n$$", type("(")) == "$$\n(‸)\n$$")
    }

    @Test func typingTheCloserStepsOverIt() {
        #expect(after("[‸]", type("]", closers: [1])) == "[]‸")
        #expect(after("(ab‸)", type(")", closers: [3])) == "(ab)‸")
        // A closer the person typed is typed again.
        #expect(after("[‸]", type("]", closers: [])) == nil)
    }

    @Test func threeBackticksAddTheClosingFence() {
        #expect(after("``‸", type("`")) == "```‸\n```")
        #expect(after("text\n``‸", type("`")) == "text\n```‸\n```")
        #expect(after("  ``‸", type("`")) == "  ```‸\n  ```")
        #expect(after("a\r\n``‸\r\nb", type("`")) == "a\r\n```‸\r\n```\r\nb")
        // Closing an open fence: nothing added.
        #expect(after("```\ncode\n``‸", type("`")) == nil)
        // Not at the start of a line, or with text after.
        #expect(after("a ``‸", type("`")) == nil)
        #expect(after("``‸x", type("`")) == nil)
        #expect(after("- ``‸", type("`")) == nil)
    }

    @Test func backspaceRemovesAnEmptyPair() {
        #expect(after("[‸]", back) == "‸")
        #expect(after("a (‸) b", back) == "a ‸ b")
        #expect(after("\"‸\"", back) == "‸")
        #expect(after("`‸`", back) == "‸")
        #expect(after("[[‸]]", back) == "[‸]")
        #expect(after("[a‸]", back) == nil)
        #expect(after("```\n(‸)\n```", back) == "```\n‸\n```")
        #expect(after("``‸``", back) == nil)
    }

    @Test func closersFollowEdits() {
        #expect(MarkdownEditing.mapClosers([5, 9], through: NSRange(location: 2, length: 0), newLength: 3) == [8, 12])
        #expect(MarkdownEditing.mapClosers([5, 9], through: NSRange(location: 4, length: 2), newLength: 0) == [7])
        // A storage edit reported over the typed character and the closer after it: the closer stays.
        let units = { (s: String) in Array(s.utf16) }
        #expect(MarkdownEditing.mapClosers([4], through: NSRange(location: 4, length: 1), old: units("_"), new: units("q_")) == [5])
        #expect(MarkdownEditing.mapClosers([4], through: NSRange(location: 3, length: 2), old: units("x_"), new: units("xq_")) == [5])
        // A real replacement of the closer still drops it.
        #expect(MarkdownEditing.mapClosers([4], through: NSRange(location: 4, length: 1), old: units("_"), new: units("q")) == [])
        let u = Array("[a] x\n(b)".utf16)
        #expect(MarkdownEditing.liveClosers([2, 8], units: u, selection: NSRange(location: 1, length: 0)) == [2])
        // Behind the caret on its line it still counts (type `(x`, Right, Left: `)` steps over).
        #expect(MarkdownEditing.liveClosers([2], units: u, selection: NSRange(location: 3, length: 0)) == [2])
        // On another line it does not.
        #expect(MarkdownEditing.liveClosers([2], units: u, selection: NSRange(location: 7, length: 0)) == [])
    }

    // MARK: Wrapping

    @Test func aMarkerTypedOverASelectionWrapsIt() {
        // Select, type `*` / `=` / backtick / `[`: one character each side.
        #expect(after("a «word »b", type("*")) == "a *«word »*b")
        #expect(after("«word»", type("=")) == "=«word»=")
        #expect(after("«word»", type("`")) == "`«word»`")
        #expect(after("«word»", type("[")) == "[«word»]")
        #expect(after("«word»", type("(")) == "(«word»)")
        #expect(after("«word»", type("~")) == "~«word»~")
        #expect(after("«word»", type("_")) == "_«word»_")
        // A second `*` makes it bold.
        #expect(after("*«word»*", type("*")) == "**«word»**")
        #expect(after("«word»", type("a")) == nil)
        #expect(after("```\n«code»\n```", type("*")) == "```\n*«code»*\n```")
    }

    // MARK: Cmd-B, Cmd-I, highlight, strike

    @Test func boldTogglesOnASelection() {
        #expect(after("a «word» b", toggle("**")) == "a **«word»** b")
        #expect(after("a **«word»** b", toggle("**")) == "a «word» b")
        #expect(after("a «**word**» b", toggle("**")) == "a «word» b")
        #expect(after("***«word»***", toggle("**")) == "*«word»*")
        #expect(after("«word»", toggle("==")) == "==«word»==")
        #expect(after("~~«word»~~", toggle("~~")) == "«word»")
    }

    @Test func italicTogglesWithoutEatingBold() {
        #expect(after("«word»", toggle("*")) == "*«word»*")
        #expect(after("*«word»*", toggle("*")) == "«word»")
        // Bold markers around it are not italic.
        #expect(after("**«word»**", toggle("*")) == "***«word»***")
        #expect(after("***«word»***", toggle("*")) == "**«word»**")
    }

    @Test func boldAtACaret() {
        // Cmd-B with no selection, then typing, gives `**bold**`.
        #expect(after("a ‸", toggle("**")) == "a **‸**")
        #expect(after("a **‸**", toggle("**")) == "a ‸")
        // Inside a bold word: the bold goes.
        #expect(after("a **bo‸ld** b", toggle("**")) == "a bo‸ld b")
        #expect(after("a *it‸al* b", toggle("*")) == "a it‸al b")
        #expect(after("```\n‸\n```", toggle("**")) == "```\n**‸**\n```")
        #expect(after("`co‸de`", toggle("**")) == "`**co‸de**`")
    }

    // MARK: Cmd-K

    @Test func linkKey() {
        // Select, Cmd-K: `[word ]()` with the caret between the parentheses.
        #expect(after("«word »x", link) == "[word ](‸)x")
        // No selection: `[]()` with the caret inside the brackets.
        #expect(after("a ‸", link) == "a [‸]()")
        #expect(after("```\n‸\n```", link) == nil)
    }

    // MARK: Cmd-L

    @Test func taskKeyCycles() {
        // Cmd-L on a line gives `- [ ] buy milk`; again ticks it.
        #expect(after("buy milk‸", task) == "- [ ] buy milk‸")
        #expect(after("- [ ] buy milk‸", task) == "- [x] buy milk‸")
        #expect(after("- [x] buy milk‸", task) == "- [ ] buy milk‸")
        #expect(after("- item‸", task) == "- [ ] item‸")
        #expect(after("1. item‸", task) == "1. [ ] item‸")
        #expect(after("> quoted‸", task) == "> - [ ] quoted‸")
        #expect(after("‸", task) == "- [ ] ‸")
        #expect(after("‸buy", task) == "- [ ] ‸buy")
        #expect(after("# Head‸", task) == "- [ ] # Head‸")
        #expect(after("```\nx‸\n```", task) == "```\n- [ ] x‸\n```")
        #expect(after("«a\nb»", task) == "- [ ] «a\n- [ ] b»")
    }

    // MARK: Edge cases

    @Test func tabNeverReplacesAMultiLineSelection() {
        #expect(after("«---\na: b\n---\n- x\n- y»", tab) == "«---\na: b\n---\n- x\n- y»")
        #expect(after("```\n«a\nb»\n```", tab) == "```\n\t«a\n\tb»\n```")
        // The menu's Increase Indent indents the line even in code.
        #expect(after("```\nlet‸\n```", { MarkdownEditing.tab($0, selection: $1, menu: true) }) == "```\n\tlet‸\n```")
        // Shift-Tab in code works at the line start, never after a `>` inside the code.
        #expect(after("```\n>   x‸\n```", shiftTab) == "```\n>   x‸\n```")
        #expect(after("```\n    > x‸\n```", shiftTab) == "```\n> x‸\n```")
    }

    @Test func renumberingStaysInItsList() {
        // A line of spaces is a blank line: the list below is another list.
        #expect(after("1. a‸\n   \n2. b", ret) == "1. a\n2. ‸\n   \n2. b")
        #expect(after("1. a‸\n\t\n2. b", ret) == "1. a\n2. ‸\n\t\n2. b")
        // Numbers that did not run on keep theirs.
        #expect(after("1. a‸\n1. b\n1. c", ret) == "1. a\n2. ‸\n3. b\n4. c")
        #expect(after("1. a‸\n2. b\n7. c", ret) == "1. a\n2. ‸\n3. b\n4. c")
        #expect(after("1. a\n1. b‸", ret) == "1. a\n2. b\n3. ‸")
        // Nine digits is the most a marker holds.
        #expect(after("999999999. a‸", ret) == nil)
        #expect(after("999999998. a‸\n999999999. b", ret) == "999999998. a\n999999999. ‸\n999999999. b")
    }

    @Test func tabAndShiftTabWithMixedLines() {
        #expect(after("- p\n«    1. b\n    xx\n    yy\n    2. c»\n    3. d\n    4. e", shiftTab)
            == "- p\n«1. b\nxx\nyy\n2. c»\n    1. d\n    2. e")
        #expect(after("1. a\n«2. b\n  xx\n3. c»\n4. d", tab) == "1. a\n\t«1. b\n\t  xx\n\t2. c»\n2. d")
        // A first item at its new level keeps its own number.
        #expect(after("- a\n\t5. x‸", shiftTab) == "- a\n5. x‸")
    }

    @Test func rulesWorkBelowAClosedBlock() {
        #expect(after("---\na: b\n---\n‸", toggle("**")) == "---\na: b\n---\n**‸**")
        #expect(after("```\ncode\n```\n‸", type("[")) == "```\ncode\n```\n[‸]")
        #expect(after("```\ncode\n```\n‸", task) == "```\ncode\n```\n- [ ] ‸")
        // Inside code pairs work too (recorded); only the fence rule stays out of code.
        #expect(after("```\ncode\n‸", type("[")) == "```\ncode\n[‸]")
        #expect(after("```\ncode\n``‸", type("`")) == nil)
        #expect(after("$$\nx\n‸", type("(")) == "$$\nx\n(‸)")
    }

    @Test func smallerReviewCases() {
        #expect(after("> [!tip] Title‸", task) == "> - [ ] [!tip] Title‸")
        #expect(after("> [!tip] Title\n> body‸", task) == "> [!tip] Title\n> - [ ] body‸")
        // Two bold runs selected together: wrapped, never unwrapped across.
        #expect(after("«**a** b **c**»", toggle("**")) == "**«a b c»**")
        #expect(after("a\r``‸", type("`")) == "a\r```‸\r```")
        #expect(after("- a\r«b»\nc", ret) == nil)
        // An indented top-level item with no parent ends the list.
        #expect(after(" - a\n - ‸", ret) == " - a\n- ‸")
    }

    /// Tab and Shift-Tab over a 3,000-item numbered list stay well under a second (thread CPU, so a loaded Mac does
    /// not fail it). An earlier version took 3.6 s.
    @Test func longSelectionsIndentInLinearTime() {
        let text = (1...3000).map { "\($0). item" }.joined(separator: "\n")
        let doc = MarkdownDocument(text)
        let all = NSRange(location: 0, length: doc.length)
        func cpu() -> Double {
            var t = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t)
            return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
        }
        let t0 = cpu()
        let e = MarkdownEditing.tab(doc, selection: all)
        let t1 = cpu()
        let tabbed = MarkdownDocument(e.applied(to: text))
        let back = MarkdownEditing.shiftTab(tabbed, selection: e.selection)
        let t2 = cpu()
        #expect(back.applied(to: e.applied(to: text)) == text)
        #expect(t1 - t0 < 1.0, "Tab took \(t1 - t0) s")
        #expect(t2 - t1 < 1.0, "Shift-Tab took \(t2 - t1) s")
    }

    // MARK: Bytes

    /// Every rule changes only what it says: the text outside its changes is the same bytes, line endings included.
    @Test func rulesNeverTouchOtherBytes() {
        let corpus = MarkdownCorpus.hostile + [MarkdownCorpus.note(lines: 120)]
        var checked = 0
        for s in corpus {
            let doc = MarkdownDocument(s)
            let n = doc.length
            for p in stride(from: 0, through: n, by: max(1, n / 60)) {
                let sel = NSRange(location: p, length: 0)
                // Never between a CR and an LF, or inside a surrogate pair: a caret cannot be there.
                if p > 0, p < n, (doc.units[p - 1] == 13 && doc.units[p] == 10) || UTF16.isTrailSurrogate(doc.units[p]) { continue }
                let edits: [MDEdit?] = [
                    MarkdownEditing.returnKey(doc, selection: sel), MarkdownEditing.shiftReturn(doc, selection: sel),
                    MarkdownEditing.tab(doc, selection: sel), MarkdownEditing.shiftTab(doc, selection: sel),
                    MarkdownEditing.typed("(", doc, selection: sel, pairs: MarkdownEditing.notePairRule),
                    MarkdownEditing.typed("`", doc, selection: sel, pairs: MarkdownEditing.notePairRule),
                    MarkdownEditing.backspace(doc, selection: sel, deletes: MarkdownEditing.notePairDeleteRule), MarkdownEditing.toggle("**", doc, selection: sel),
                    MarkdownEditing.toggleTask(doc, selection: sel), MarkdownEditing.link(doc, selection: sel),
                ]
                for case let e? in edits {
                    var u = doc.units
                    for c in e.changes {
                        #expect(c.range.location >= 0 && c.range.end <= u.count)
                        let before = Array(u[..<c.range.location]), afterPart = Array(u[c.range.end...])
                        u.replaceSubrange(c.range.location..<c.range.end, with: Array(c.text.utf16))
                        #expect(Array(u[..<c.range.location]) == before)
                        #expect(Array(u[(c.range.location + c.text.utf16.count)...]) == afterPart)
                    }
                    #expect(e.selection.location >= 0 && e.selection.end <= u.count)
                    // The result is still valid UTF-16 (no split surrogate pair).
                    #expect(String(decoding: u, as: UTF16.self).utf16.count == u.count)
                    checked += 1
                }
            }
        }
        #expect(checked > 100)
    }
}

/// `MarkdownEditing.changed`: the units a text storage edit really changed.
@Suite struct MarkdownChangedTests {
    @Test func aWideStorageEditCountsOnlyWhatChanged() {
        // UIKit reports typing `q` before a closer over both characters.
        let c = MarkdownEditing.changed(NSRange(location: 4, length: 1), old: Array("_".utf16), new: Array("q_".utf16))
        #expect(c.range == NSRange(location: 4, length: 0) && c.newLength == 1)
    }
}
