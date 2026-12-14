import Foundation
import Testing
@testable import NibVault

/// The target the editor checks against the index to draw an unresolved wikilink's faint underline.
@Suite struct VaultWikilinkTargetTests {
    private func target(_ s: String) -> String? {
        let u = Array(s.utf16)
        return VaultNote.wikilinkTarget(u, token: NSRange(location: 0, length: u.count))
    }

    @Test func targets() {
        #expect(target("[[Note]]") == "Note")
        #expect(target("[[Folder/Note#Heading|Shown]]") == "Folder/Note")
        #expect(target("[[Note\\|alias]]") == "Note")
        #expect(target("[[#Heading]]") == "")
        #expect(target("[[]]") == nil || target("[[]]") == "")
    }

    @Test func resolvesAgainstTheIndex() {
        var index = VaultIndex()
        index.upsert(VaultNote(path: "Here.md", text: "x"))
        let u = Array("[[Here]] [[Missing]]".utf16)
        let here = VaultNote.wikilinkTarget(u, token: NSRange(location: 0, length: 8))!
        let missing = VaultNote.wikilinkTarget(u, token: NSRange(location: 9, length: 11))!
        #expect(index.resolvePath(here, kind: .wikilink, from: "Other.md") == "Here.md")
        #expect(index.resolvePath(missing, kind: .wikilink, from: "Other.md") == nil)
    }
}
