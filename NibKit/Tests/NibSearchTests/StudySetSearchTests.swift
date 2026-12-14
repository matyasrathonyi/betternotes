import Foundation
import NibFormat
@testable import NibSearch
import NibStore
import Testing

/// Library search covers study sets (FORMAT.md section 13): each card's text is an entry on the
/// set's preview page, and an edit is found on the next search.
@Suite struct StudySetSearchTests {
    @Test func cardsAreSearchedAndEditsAreSeen() async throws {
        let fixture = try SearchFixture()
        defer { fixture.cleanup() }
        let set = StudySet(cards: [
            StudyCard(id: "A", front: CardSide(text: "Mitochondrion"), back: CardSide(text: "Makes ATP")),
            StudyCard(id: "B", front: CardSide(text: "Ribosome"), back: CardSide(text: "Builds proteins")),
        ])
        let pkg = try await StudySetPackage.create(in: fixture.library, title: "Organelles", set: set)
        let url = await pkg.url
        let engine = LibrarySearchEngine(cacheDirectory: fixture.cache, stampReuse: .zero)

        let atp = await engine.search(SearchQuery("ATP"), in: [url])
        #expect(atp.count == 1)
        #expect(atp.first?.hits.count == 1)
        #expect(atp.first?.hits.first?.source == .text)
        #expect(atp.first?.hits.first?.pageIndex == 0)
        #expect(await engine.search(SearchQuery("ribosome"), in: [url]).first?.hits.count == 1)

        // Written by the package (as the editor saves) and found on the next search.
        var edited = await pkg.set
        edited.cards[1].back.text = "Translates mRNA"
        try await pkg.save(edited)
        #expect(await engine.search(SearchQuery("mRNA"), in: [url]).first?.hits.count == 1)
        #expect(await engine.search(SearchQuery("proteins"), in: [url]).isEmpty)
    }
}
