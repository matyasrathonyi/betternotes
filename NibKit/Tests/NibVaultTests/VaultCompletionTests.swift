import Foundation
import Testing
@testable import NibVault

@Suite struct VaultCompletionTests {
    private func ctx(_ s: String) -> VaultCompletion.Context? {
        // `‸` marks the caret.
        let caret = (s as NSString).range(of: "‸").location
        let text = s.replacingOccurrences(of: "‸", with: "")
        return VaultCompletion.context(Array(text.utf16), caret: caret)
    }

    @Test func contexts() {
        #expect(ctx("See [[sec‸")?.kind == .note)
        #expect(ctx("See [[sec‸")?.query == "sec")
        #expect(ctx("See [[sec‸")?.range == NSRange(location: 6, length: 3))
        #expect(ctx("See [[Second note#Par‸")?.kind == .heading(note: "Second note"))
        #expect(ctx("See [[Second note#Par‸")?.query == "Par")
        #expect(ctx("See [[Second note#^ab‸")?.kind == .block(note: "Second note"))
        #expect(ctx("See [[Second note#^ab‸")?.range == NSRange(location: 19, length: 2))
        #expect(ctx("See [[Second note|Disp‸")?.kind == .alias(note: "Second note"))
        #expect(ctx("See [[#Loc‸")?.kind == .heading(note: ""))
        #expect(ctx("![[ima‸")?.embed == true)
        #expect(ctx("[[done]] after‸") == nil)
        #expect(ctx("[[a\nb‸") == nil)
        #expect(ctx("Text #pro‸")?.kind == .tag)
        #expect(ctx("Text #pro‸")?.query == "pro")
        #expect(ctx("#project/al‸")?.query == "project/al")
        #expect(ctx("a#pro‸") == nil)
        #expect(ctx("# ‸") == nil)
        #expect(ctx("Issue #12‸") == nil)
        #expect(ctx("[[東京‸")?.query == "東京")
    }

    let index = VaultIndex(notes: [
        VaultNote(path: "Second note.md", text: "---\naliases: [Two, Deuxième]\n---\n# Intro\n## Part two\nitem ^abc\n#project/alpha"),
        VaultNote(path: "Projects/Second note.md", text: ""),
        VaultNote(path: "Seasonal.md", text: "#project"),
        VaultNote(path: "Other.md", text: ""),
    ], attachments: ["sample.png"])

    @Test func notesFuzzyWithLinkTextAndAliases() {
        let c = ctx("[[sec‸")!
        let s = VaultCompletion.suggestions(c, index: index, source: "Other.md")
        #expect(s.first?.title == "Second note")
        // The note in the source's folder needs no path; the other one does.
        #expect(s.prefix(2).map(\.insert).sorted() == ["Projects/Second note", "Second note"])
        let alias = VaultCompletion.suggestions(ctx("[[two‸")!, index: index, source: "Other.md")
        #expect(alias.contains { $0.insert == "Second note|Two" && $0.detail == "Second note" })
        // Attachments only after `![[`.
        #expect(!VaultCompletion.suggestions(ctx("[[sam‸")!, index: index, source: "Other.md").contains { $0.title == "sample.png" })
        #expect(VaultCompletion.suggestions(ctx("![[sam‸")!, index: index, source: "Other.md").first?.insert == "sample.png")
    }

    @Test func headingsBlocksAliasesAndTags() {
        let h = VaultCompletion.suggestions(ctx("[[Second note#‸")!, index: index, source: "Other.md")
        #expect(h.map(\.title) == ["Intro", "Part two"])
        #expect(h.map(\.detail) == ["H1", "H2"])
        #expect(VaultCompletion.suggestions(ctx("[[Second note#pt‸")!, index: index, source: "Other.md").map(\.insert) == ["Part two"])
        #expect(VaultCompletion.suggestions(ctx("[[Second note#^‸")!, index: index, source: "Other.md").map(\.insert) == ["abc"])
        #expect(VaultCompletion.suggestions(ctx("[[Second note|‸")!, index: index, source: "Other.md").map(\.insert) == ["Two", "Deuxième"])
        let tags = VaultCompletion.suggestions(ctx("x #pro‸")!, index: index, source: "Other.md")
        #expect(tags.map(\.title) == ["#project", "#project/alpha"])
        #expect(tags.first?.closes == false)
    }

    @Test func fuzzy() {
        #expect(VaultCompletion.fuzzyScore("sn", "Second note") != nil)
        #expect(VaultCompletion.fuzzyScore("xz", "Second note") == nil)
        #expect(VaultCompletion.fuzzyScore("sec", "Second note")! > VaultCompletion.fuzzyScore("sec", "Insecure")!)
        #expect(VaultCompletion.fuzzyScore("CAFE\u{301}", "café")! > 0)
    }
}
