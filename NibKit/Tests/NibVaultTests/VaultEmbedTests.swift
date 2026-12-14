import Foundation
import NibMarkdown
import Testing
@testable import NibVault

/// The part of a note an embed shows (Obsidian's embed rules: `![[Second note#Details]]` shows the heading and its
/// paragraph).
@Suite struct VaultEmbedTests {
    static let note = """
    ---
    tags: [x]
    ---
    Intro line.

    # Details
    A detail paragraph that the first note embeds.

    ## Sub
    Under sub.

    # Next
    Other text. ^para1

    - item one ^item1
      - child
    - item two

    | a | b |
    |---|---|
    | 1 | 2 |
    """

    func part(_ sub: String?) -> String? {
        let doc = MarkdownDocument(Self.note)
        return VaultEmbed.section(doc, subpath: sub).map { (Self.note as NSString).substring(with: $0) }
    }

    @Test func wholeNoteWithoutFrontmatter() {
        #expect(part(nil)?.hasPrefix("Intro line.") == true)
        #expect(part(nil)?.hasSuffix("| 1 | 2 |") == true)
    }

    @Test func headingToTheNextOfItsLevel() {
        #expect(part("Details") == "# Details\nA detail paragraph that the first note embeds.\n\n## Sub\nUnder sub.")
        #expect(part("details") == part("Details"))
        #expect(part("Details#Sub") == "## Sub\nUnder sub.")
        #expect(part("Missing") == nil)
    }

    @Test func blocks() {
        #expect(part("^para1") == "Other text. ^para1")
        #expect(part("^item1") == "- item one ^item1\n  - child")
        #expect(part("^nope") == nil)
    }
}
