import Foundation
import NibEditing
import Testing

/// Markdown typing (MarkdownTyping): every typing shortcut the text document takes, and the cases that must stay
/// literal.
@Suite struct MarkdownTypingBlockTests {
    /// Types `typed` with the caret after `before` in a paragraph reading `before + after`.
    func shortcut(_ before: String, _ typed: String = " ", after: String = "",
                  in context: MarkdownTyping.Context = .paragraph) -> MarkdownTyping.BlockMatch? {
        MarkdownTyping.blockShortcut(typed: typed, paragraph: before + after, caret: before.utf16.count, context: context)
    }

    @Test func headingsOneToSix() {
        for level in 1 ... 6 {
            let marker = String(repeating: "#", count: level)
            #expect(shortcut(marker) == .init(block: .heading(level), markerLength: level))
        }
        #expect(shortcut("#######") == nil)
        #expect(MarkdownTyping.editorHeadingLevel(1) == 1)
        #expect(MarkdownTyping.editorHeadingLevel(3) == 3)
        #expect(MarkdownTyping.editorHeadingLevel(4) == 3)
        #expect(MarkdownTyping.editorHeadingLevel(6) == 3)
    }

    @Test func hashtagWithoutSpaceStaysText() {
        // `#hashtag` has no space after the marker: the space after the word is not at the marker.
        #expect(shortcut("#hashtag") == nil)
        #expect(shortcut("#", "h") == nil)
        #expect(shortcut("#1") == nil)
    }

    @Test func bullets() {
        for m in ["-", "*", "+"] { #expect(shortcut(m) == .init(block: .bullet, markerLength: 1)) }
        #expect(shortcut("--") == nil)
        #expect(shortcut("x-") == nil)
    }

    @Test func numberedAnyStart() {
        #expect(shortcut("1.") == .init(block: .number(1), markerLength: 2))
        #expect(shortcut("7)") == .init(block: .number(7), markerLength: 2))
        #expect(shortcut("12.") == .init(block: .number(12), markerLength: 3))
        #expect(shortcut("1") == nil)
        #expect(shortcut("a.") == nil)
        #expect(shortcut("1.5") == nil)
        #expect(shortcut("\u{0661}.") == nil)
    }

    @Test func checkItems() {
        #expect(shortcut("- [ ]") == .init(block: .check(checked: false), markerLength: 5))
        #expect(shortcut("- [x]") == .init(block: .check(checked: true), markerLength: 5))
        #expect(shortcut("* [X]") == .init(block: .check(checked: true), markerLength: 5))
        // `- ` became a bullet first; `[ ] ` at the bullet's start makes it a check item.
        #expect(shortcut("[ ]", in: .bullet) == .init(block: .check(checked: false), markerLength: 3))
        #expect(shortcut("[x]", in: .bullet) == .init(block: .check(checked: true), markerLength: 3))
        #expect(shortcut("-", in: .bullet) == nil)
        #expect(shortcut("[]") == nil)
        #expect(shortcut("[ ]") == nil)
    }

    @Test func quote() {
        #expect(shortcut(">") == .init(block: .quote, markerLength: 1))
        #expect(shortcut(">>") == nil)
    }

    @Test func textAfterTheCaretStays() {
        // `# ` typed in front of existing words: the marker goes, the words become the heading.
        #expect(shortcut("#", after: "Hello") == .init(block: .heading(1), markerLength: 1))
        // Only when everything before the caret is the marker.
        #expect(shortcut("a #") == nil)
        #expect(shortcut(" #") == nil)
    }

    @Test func fencesAndRulesOnReturn() {
        #expect(shortcut("```", "\n") == .init(block: .code(language: nil), markerLength: 3))
        #expect(shortcut("```swift", "\n") == .init(block: .code(language: "swift"), markerLength: 8))
        #expect(shortcut("```c++", "\n") == .init(block: .code(language: "c++"), markerLength: 6))
        #expect(shortcut("```", "\n", after: "x") == nil)
        #expect(shortcut("```a b", "\n") == nil)
        #expect(shortcut("``", "\n") == nil)
        #expect(shortcut("```", " ") == nil)
        for rule in ["---", "***", "___", "-----"] {
            #expect(shortcut(rule, "\n") == .init(block: .divider, markerLength: rule.utf16.count))
        }
        #expect(shortcut("--", "\n") == nil)
        #expect(shortcut("-*-", "\n") == nil)
        #expect(shortcut("---", " ") == nil)
        // Return in a bullet ends or continues the list; it never makes a fence or rule.
        #expect(shortcut("---", "\n", in: .bullet) == nil)
    }

    @Test func otherContextsAndKeysConvertNothing() {
        for m in ["#", "-", "1.", ">", "- [ ]"] { #expect(shortcut(m, in: .other) == nil) }
        #expect(shortcut("```", "\n", in: .other) == nil)
        #expect(shortcut("#", "x") == nil)
        #expect(shortcut("#", "  ") == nil)
    }
}
