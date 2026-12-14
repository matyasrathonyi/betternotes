import Foundation
import Testing
@testable import NibStore

@Suite struct MarkdownAutoNameTests {
    @Test func titleFromTheFirstLine() {
        #expect(MarkdownAutoName.title(fromText: "") == nil)
        #expect(MarkdownAutoName.title(fromText: "\n  \n") == nil)
        #expect(MarkdownAutoName.title(fromText: "Shopping list\nmilk") == "Shopping list")
        #expect(MarkdownAutoName.title(fromText: "\n\n# Trip to Rome  \nbody") == "Trip to Rome")
        #expect(MarkdownAutoName.title(fromText: "## Plan: May/June?") == "Plan May June")
        #expect(MarkdownAutoName.title(fromText: "- [ ] call the bank") == "call the bank")
        #expect(MarkdownAutoName.title(fromText: "> a quote") == "a quote")
        #expect(MarkdownAutoName.title(fromText: "1. first") == "first")
        #expect(MarkdownAutoName.title(fromText: "See [[Other note]] #tag") == "See Other note tag")
        #expect(MarkdownAutoName.title(fromText: "---\ntags: [a]\n---\n\nReal title\n") == "Real title")
        #expect(MarkdownAutoName.title(fromText: "...hidden") == "hidden")
        #expect(MarkdownAutoName.title(fromText: "Untitled") == nil)
        #expect(MarkdownAutoName.title(fromText: "###") == nil)
        #expect(MarkdownAutoName.title(fromText: "first\r\nsecond") == "first")
        // Fences, rules, embeds, links, callouts and a `.md` ending.
        #expect(MarkdownAutoName.title(fromText: "```swift\nlet x = 1\n```") == "let x = 1")
        #expect(MarkdownAutoName.title(fromText: "---\n\nBelow a rule") == "Below a rule")
        #expect(MarkdownAutoName.title(fromText: "___\nAfter") == "After")
        #expect(MarkdownAutoName.title(fromText: "![[Pasted image.png]]") == "Pasted image")
        #expect(MarkdownAutoName.title(fromText: "See [[Note|the alias]]") == "See the alias")
        #expect(MarkdownAutoName.mayFollow(stem: "Untitled 2", given: nil))
        #expect(MarkdownAutoName.mayFollow(stem: "Plan", given: "Plan"))
        #expect(!MarkdownAutoName.mayFollow(stem: "Plan", given: nil))
        #expect(MarkdownAutoName.title(fromText: "[Text](https://x.org)") == "Text")
        #expect(MarkdownAutoName.title(fromText: "> [!note] Title") == "Title")
        #expect(MarkdownAutoName.title(fromText: "notes.md") == "notes")
        let long = String(repeating: "word ", count: 30)
        let cut = MarkdownAutoName.title(fromText: long)!
        #expect(cut.count <= MarkdownAutoName.limit && !cut.hasSuffix(" ") && cut.hasPrefix("word word"))
    }

    @Test func onlyAutomaticNamesFollow() {
        #expect(MarkdownAutoName.followsFirstLine(stem: "Untitled", text: "x"))
        #expect(MarkdownAutoName.followsFirstLine(stem: "Untitled 3", text: "x"))
        #expect(!MarkdownAutoName.followsFirstLine(stem: "Untitled draft", text: "x"))
        #expect(!MarkdownAutoName.followsFirstLine(stem: "Untitled 1", text: "x"))
        #expect(!MarkdownAutoName.followsFirstLine(stem: "Untitled +3", text: "x"))
        #expect(!MarkdownAutoName.followsFirstLine(stem: "Untitled 03", text: "x"))
        // A name the user gave stays, whatever the first line says.
        #expect(!MarkdownAutoName.followsFirstLine(stem: "My name", text: "Something else"))
        // The name the editor gave follows further edits of the first line.
        #expect(MarkdownAutoName.followsFirstLine(stem: "Plan", text: "Plan for May", given: "Plan"))
        #expect(MarkdownAutoName.followsFirstLine(stem: "Plan 2", text: "Plan for May", given: "Plan"))
        // Reopened later: a name equal to its first line's still counts as automatic.
        #expect(MarkdownAutoName.followsFirstLine(stem: "Plan", text: "# Plan\nbody"))
    }

    @Test func renameDecision() {
        #expect(MarkdownAutoName.rename(stem: "Untitled", text: "") == nil)
        #expect(MarkdownAutoName.rename(stem: "Untitled", text: "Groceries\n") == "Groceries")
        #expect(MarkdownAutoName.rename(stem: "Untitled 2", text: "# Groceries") == "Groceries")
        #expect(MarkdownAutoName.rename(stem: "Groceries", text: "Groceries\nmore") == nil)
        #expect(MarkdownAutoName.rename(stem: "Groceries 2", text: "Groceries") == nil)
        #expect(MarkdownAutoName.rename(stem: "Groceries", text: "Groceries for Friday", given: "Groceries") == "Groceries for Friday")
        #expect(MarkdownAutoName.rename(stem: "Mine", text: "Groceries") == nil)
        #expect(MarkdownAutoName.rename(stem: "Untitled", text: "untitled") == nil)
        // A name with a number of its own, given here, follows its first line too.
        #expect(MarkdownAutoName.rename(stem: "Chapter 3", text: "Chapter", given: "Chapter 3") == "Chapter")
    }

    /// The line the name comes from, so the editor waits while the caret is on it (below properties or blank lines too).
    @Test func titleLineRange() {
        let text = "---\ntags: a\n---\n\n# Meeting notes\nbody"
        let line = MarkdownAutoName.titleLine(in: text)
        #expect(line?.title == "Meeting notes")
        #expect(line.map { (text as NSString).substring(with: $0.range) } == "# Meeting notes")
        #expect(MarkdownAutoName.titleLine(in: "\n\nTitle")?.range == NSRange(location: 2, length: 5))
    }
}
