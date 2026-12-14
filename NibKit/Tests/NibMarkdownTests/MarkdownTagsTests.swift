import Foundation
import Testing
@testable import NibMarkdown

/// A Markdown note's tags as Obsidian reads them, and the library's add and remove: only the frontmatter `tags` list
/// changes, every other byte stays.
@Suite struct MarkdownTagsTests {
    @Test func readsFrontmatterAndInlineTags() {
        let text = """
        ---
        title: Plan
        tags:
          - school
          - "#project/alpha"
        ---
        # Plan

        Some #idea and #2026 and `#code` and a url#frag.
        %% #hidden %%
        """
        let found = MarkdownTags.tags(in: text)
        #expect(found.frontmatter == ["school", "project/alpha"])
        #expect(found.inline == ["idea"])
        #expect(found.all == ["school", "project/alpha", "idea"])
    }

    @Test func readsScalarAndFlowTagsAndTheTagKey() {
        #expect(MarkdownTags.tags(in: "---\ntags: a, b c\n---\n").frontmatter == ["a", "b", "c"])
        #expect(MarkdownTags.tags(in: "---\ntags: [a, \"b\"]\n---\n").frontmatter == ["a", "b"])
        #expect(MarkdownTags.tags(in: "---\ntag: solo\n---\n").frontmatter == ["solo"])
        // A `tags` line in the text is not frontmatter.
        #expect(MarkdownTags.tags(in: "Intro\n---\ntags: x\n---\n").frontmatter.isEmpty)
    }

    @Test func caseFoldsAsOneTag() {
        let found = MarkdownTags.tags(in: "---\ntags: [Work]\n---\n#work and #WORK\n")
        #expect(found.all == ["Work"])
    }

    @Test func normalizesWhatPeopleType() {
        #expect(MarkdownTags.normalized("#School") == "School")
        #expect(MarkdownTags.normalized("  reading list ") == "reading-list")
        #expect(MarkdownTags.normalized("a//b/") == "a/b")
        #expect(MarkdownTags.normalized("what?!") == "what")
        #expect(MarkdownTags.normalized("2026") == nil)
        #expect(MarkdownTags.normalized("   ") == nil)
        #expect(MarkdownTags.normalized("Ötlet") == "Ötlet")
        #expect(MarkdownTags.normalized("y2026") == "y2026")
    }

    @Test func nestedMatching() {
        #expect(MarkdownTags.matches("project/alpha", filter: "project"))
        #expect(MarkdownTags.matches("Project", filter: "project"))
        #expect(!MarkdownTags.matches("projects", filter: "project"))
        #expect(!MarkdownTags.matches("project", filter: "project/alpha"))
    }

    // MARK: Adding

    @Test func addingToABlockListAddsOneLineLikeTheOthers() throws {
        let text = "---\ntitle: Plan\ntags:\n    - school\nrating: 4\n---\nBody #x\n"
        let out = try MarkdownTags.adding("trip", to: text)
        #expect(out == "---\ntitle: Plan\ntags:\n    - school\n    - trip\nrating: 4\n---\nBody #x\n")
    }

    @Test func addingToAFlowListStaysFlow() throws {
        let text = "---\ntags: [school, 'b c']\n---\n"
        #expect(try MarkdownTags.adding("trip", to: text) == "---\ntags: [school, 'b c', trip]\n---\n")
    }

    @Test func addingToAScalarWritesAList() throws {
        let text = "---\ntags: school\n---\nBody\n"
        #expect(try MarkdownTags.adding("trip", to: text) == "---\ntags:\n  - school\n  - trip\n---\nBody\n")
    }

    @Test func addingWithoutTagsPropertyAddsItLast() throws {
        let text = "---\ntitle: Plan\n---\nBody\n"
        #expect(try MarkdownTags.adding("trip", to: text) == "---\ntitle: Plan\ntags:\n  - trip\n---\nBody\n")
    }

    @Test func addingWithoutFrontmatterCreatesOneAtTheStart() throws {
        let text = "# Plan\n\nBody\n"
        #expect(try MarkdownTags.adding("#trip", to: text) == "---\ntags:\n  - trip\n---\n# Plan\n\nBody\n")
        // An empty note too.
        #expect(try MarkdownTags.adding("trip", to: "") == "---\ntags:\n  - trip\n---\n")
    }

    @Test func addingKeepsTheNotesLineEndings() throws {
        let text = "---\r\ntitle: Plan\r\n---\r\nBody\r\n"
        #expect(try MarkdownTags.adding("trip", to: text) == "---\r\ntitle: Plan\r\ntags:\r\n  - trip\r\n---\r\nBody\r\n")
        let bare = "Body\r\nMore\r\n"
        #expect(try MarkdownTags.adding("trip", to: bare) == "---\r\ntags:\r\n  - trip\r\n---\r\nBody\r\nMore\r\n")
    }

    @Test func addingATagAlreadyThereChangesNothing() throws {
        let text = "---\ntags:\n  - Trip\n---\n"
        #expect(try MarkdownTags.adding("trip", to: text) == text)
    }

    @Test func addingATagWrittenOnlyInlinePutsItInTheFrontmatterAndKeepsTheText() throws {
        let text = "Body #trip\n"
        #expect(try MarkdownTags.adding("trip", to: text) == "---\ntags:\n  - trip\n---\nBody #trip\n")
    }

    @Test func frontmatterItCannotEditIsLeftAlone() {
        #expect(throws: MarkdownTags.EditError.frontmatterNotEditable) {
            try MarkdownTags.adding("x", to: "---\ntags: |\n  a\n---\n")
        }
        #expect(throws: MarkdownTags.EditError.invalidTag) { try MarkdownTags.adding("123", to: "") }
    }

    // MARK: Removing

    @Test func removingTakesOnlyThatLine() throws {
        let text = "---\ntitle: Plan\ntags:\n  - school # main\n  - Trip\n  - home\n---\nBody\n"
        let r = try MarkdownTags.removing("trip", from: text)
        #expect(r.text == "---\ntitle: Plan\ntags:\n  - school # main\n  - home\n---\nBody\n")
        #expect(!r.stillInline)
    }

    @Test func removingFromAFlowList() throws {
        let r = try MarkdownTags.removing("b", from: "---\ntags: [a, b, c]\n---\n")
        #expect(r.text == "---\ntags: [a, c]\n---\n")
    }

    @Test func removingTheLastTagLeavesTheEmptyKey() throws {
        let r = try MarkdownTags.removing("a", from: "---\ntags:\n  - a\ntitle: X\n---\n")
        #expect(r.text == "---\ntags:\ntitle: X\n---\n")
    }

    @Test func removingAnInlineTagLeavesTheTextAndSaysSo() throws {
        let text = "---\ntags: [trip]\n---\nOff on a #trip today.\n"
        let r = try MarkdownTags.removing("trip", from: text)
        #expect(r.text == "---\ntags: []\n---\nOff on a #trip today.\n" || r.text == "---\ntags:\n---\nOff on a #trip today.\n")
        #expect(r.stillInline)
        let onlyInline = try MarkdownTags.removing("trip", from: "Off on a #trip.\n")
        #expect(onlyInline.text == "Off on a #trip.\n")
        #expect(onlyInline.stillInline)
    }

    @Test func removingATagThatIsNotThereChangesNothing() throws {
        let text = "---\ntitle: A\n---\nBody\n"
        #expect(try MarkdownTags.removing("x", from: text).text == text)
        #expect(try MarkdownTags.removing("x", from: "Body\n").text == "Body\n")
    }

    /// Add then remove on a note with a tags list gives back the exact bytes.
    @Test func addThenRemoveRoundTripsByteForByte() throws {
        let notes = [
            "---\ntitle: \"Plan\"   # kept\ntags:\n    - school\n\nrating: 4\n---\n# Plan\r\nmixed\n",
            "---\ntags: [a,  b]\n---\n",
            "---\r\ntags:\r\n- a\r\n---\r\nWindows lines\r\n",
        ]
        for text in notes {
            let added = try MarkdownTags.adding("zeta", to: text)
            #expect(added != text)
            let back = try MarkdownTags.removing("zeta", from: added)
            #expect(Array(back.text.utf8) == Array(text.utf8), "\(text.debugDescription)")
        }
    }

    @Test func countsFoldCaseAndCountEachLevel() {
        let counts = TagCounts.count([["Project/alpha", "school"], ["project", "School"], ["project/beta"]])
        #expect(counts.map(\.name) == ["Project", "Project/alpha", "project/beta", "school"])
        #expect(counts.map(\.count) == [3, 1, 1, 2])
    }

    @Test func searchSplitsTagWords() {
        #expect(TagQuery.split("#school essay").tags == ["school"])
        #expect(TagQuery.split("#school essay").rest == "essay")
        #expect(TagQuery.split("#a/b #C").tags == ["a/b", "C"])
        // Not a tag: a lone `#`, `##`, digits only, a word with characters a tag cannot hold.
        #expect(TagQuery.split("# ## #2026 #what?").tags.isEmpty)
        #expect(TagQuery.split("# ## #2026 #what?").rest == "# ## #2026 #what?")
        #expect(TagQuery.split("plain words").rest == "plain words")
    }

    /// New tags go into `tags`, never the singular `tag` Obsidian 1.9 stopped reading.
    @Test func addingNextToTheOldTagKeyMakesATagsProperty() throws {
        let text = "---\ntag: work\n---\n"
        #expect(try MarkdownTags.adding("school", to: text) == "---\ntag: work\ntags:\n  - school\n---\n")
        // Already there under `tag`: nothing added.
        #expect(try MarkdownTags.adding("work", to: text) == text)
    }

    /// A tags value this reader does not edit is never a silent no-op.
    @Test func removingFromATagsValueItCannotEditSaysSo() {
        #expect(throws: MarkdownTags.EditError.frontmatterNotEditable) {
            try MarkdownTags.removing("work", from: "---\ntags:\n  - work\n  - {a: 1}\n---\n")
        }
    }

    @Test func removalSaysWhetherAListHeldTheTag() throws {
        #expect(try MarkdownTags.removing("a", from: "---\ntags: [a, b]\n---\n").removed)
        #expect(try !MarkdownTags.removing("main", from: "---\ntags:\n  - work # main\n---\n").removed)
    }

    @Test func controlAndFormatCharactersAreDropped() {
        #expect(MarkdownTags.normalized("a\u{80}b") == "ab")
        #expect(MarkdownTags.normalized("zero\u{200B}width") == "zerowidth")
    }
}
