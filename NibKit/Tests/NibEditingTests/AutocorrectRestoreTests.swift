import Foundation
import Testing
import NibEditing

@Suite struct AutocorrectRestoreTests {
    private let type = NSAttributedString.Key("nib.blockType")
    private let id = NSAttributedString.Key("nib.blockID")
    private let code = NSAttributedString.Key("nib.inlineCode")
    private let checked = NSAttributedString.Key("NSTextChecked")
    private let color = NSAttributedString.Key("NSColor")
    private let underline = NSAttributedString.Key("NSUnderline")

    private func nib(_ s: String, _ extra: [NSAttributedString.Key: Any] = [:]) -> NSMutableAttributedString {
        var a: [NSAttributedString.Key: Any] = [type: "heading1", id: "B1", color: "ink"]
        a.merge(extra) { $1 }
        return NSMutableAttributedString(string: s, attributes: a)
    }

    private func system(_ s: String) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [color: "system", checked: true])
    }

    @Test func correctionTakesTheWordsBlockAndFormatting() throws {
        let out = try #require(AutocorrectRestore.attributes(old: nib("teh"), new: system("the")))
        #expect(out.count == 3)
        for a in out {
            #expect(a[type] as? String == "heading1")
            #expect(a[id] as? String == "B1")
            #expect(a[color] as? String == "ink")
            // The checker's own marks stay.
            #expect(a[checked] as? Bool == true)
        }
    }

    @Test func eachCharacterTakesTheOldOneInItsPlace() throws {
        // "Teh" with only the T in inline code: "The" keeps only the T in code.
        let old = nib("Teh")
        old.addAttribute(code, value: true, range: NSRange(location: 0, length: 1))
        let out = try #require(AutocorrectRestore.attributes(old: old, new: system("The")))
        #expect(out.map { $0[code] != nil } == [true, false, false])
        // A longer correction: the extra characters take the last of the old middle.
        let longer = try #require(AutocorrectRestore.attributes(old: nib("abt"), new: system("about")))
        #expect(longer.count == 5)
        #expect(longer.allSatisfy { $0[id] as? String == "B1" })
    }

    @Test func formattingTheOldWordLackedIsDropped() throws {
        let out = try #require(AutocorrectRestore.attributes(
            old: nib("teh"), new: NSAttributedString(string: "the", attributes: [underline: 1])))
        #expect(out.allSatisfy { $0[underline] == nil })
    }

    @Test func typedCharactersKeepTheirOwn() throws {
        // The correction and the typed space in one edit: the space carries the typing attributes, the word none.
        let new = NSMutableAttributedString(attributedString: system("the"))
        new.append(nib(" ", [type: "heading1", id: "B1", color: "typed"]))
        let out = try #require(AutocorrectRestore.attributes(old: nib("teh"), new: new))
        #expect(out.map { $0[color] as? String } == ["ink", "ink", "ink", "typed"])
    }

    @Test func aLinkStaysOverTheCorrectedWord() throws {
        let link = NSAttributedString.Key("NSLink")
        let out = try #require(AutocorrectRestore.attributes(old: nib("teh", [link: "https://example.com"]),
                                                             new: system("the")))
        #expect(out.allSatisfy { $0[link] as? String == "https://example.com" })
    }

    @Test func notACorrection() {
        // New text that already has Nib's attributes (typing, Find and Replace).
        #expect(AutocorrectRestore.attributes(old: nib("teh"), new: nib("the")) == nil)
        // Old text without them (a Markdown note, plain text).
        #expect(AutocorrectRestore.attributes(old: NSAttributedString(string: "teh"), new: system("the")) == nil)
        // Line or paragraph breaks or attachments: a rewrite of several paragraphs, not a word.
        #expect(AutocorrectRestore.attributes(old: nib("one\ntwo"), new: system("one two")) == nil)
        #expect(AutocorrectRestore.attributes(old: nib("one two"), new: system("One\nTwo")) == nil)
        #expect(AutocorrectRestore.attributes(old: nib("a\u{2029}b"), new: system("ab")) == nil)
        #expect(AutocorrectRestore.attributes(old: nib("a\u{FFFC}"), new: system("a")) == nil)
        // Longer than a paragraph.
        let long = String(repeating: "x", count: AutocorrectRestore.maxLength + 1)
        #expect(AutocorrectRestore.attributes(old: nib(long), new: system(long + "y")) == nil)
        // Nothing replaced, or everything deleted.
        #expect(AutocorrectRestore.attributes(old: NSAttributedString(), new: system("the")) == nil)
        #expect(AutocorrectRestore.attributes(old: nib("teh"), new: NSAttributedString()) == nil)
        // Part of the old word without Nib's attributes.
        let mixed = nib("teh")
        mixed.setAttributes([:], range: NSRange(location: 2, length: 1))
        #expect(AutocorrectRestore.attributes(old: mixed, new: system("the")) == nil)
    }

    @Test func codeAndEquationsAreCode() {
        #expect(AutocorrectRestore.isCode([type: "code"]))
        #expect(AutocorrectRestore.isCode([type: "equation"]))
        #expect(AutocorrectRestore.isCode([type: "paragraph", code: true]))
        #expect(AutocorrectRestore.isCode([NSAttributedString.Key("nib.inlineEquation"): "x"]))
        #expect(!AutocorrectRestore.isCode([type: "heading1"]))
        #expect(!AutocorrectRestore.isCode([:]))
    }

    @Test func onlyADocumentsBodyCorrects() {
        #expect(AutocorrectRule.corrects(.documentBody))
        #expect(!AutocorrectRule.corrects(.documentCell))
        #expect(!AutocorrectRule.corrects(.markdownNote))
    }
}
