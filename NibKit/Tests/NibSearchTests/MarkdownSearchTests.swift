import Foundation
import NibFormat
@testable import NibSearch
import Testing

/// Library search covers Markdown notes: each non-empty line is a hit numbered by line, the file name is the title,
/// and an edit made by another app is found on the next search. Nothing is cached on disk for a note.
@Suite struct MarkdownSearchTests {
    @Test func linesAreSearchedAndEditsAreSeen() async throws {
        let fixture = try SearchFixture()
        defer { fixture.cleanup() }
        let url = fixture.library.appending(path: "Field notes.md")
        try Data("---\ntags: [moss]\n---\n# Mosses\r\n\r\nSphagnum holds water.\n".utf8).write(to: url)
        let engine = LibrarySearchEngine(cacheDirectory: fixture.cache, stampReuse: .zero)

        let water = await engine.search(SearchQuery("water"), in: [url])
        #expect(water.count == 1)
        let hit = try #require(water.first?.hits.first)
        #expect(hit.source == .text && hit.itemId == "6" && hit.pageIndex == 0)
        #expect(water.first?.title == "Field notes")

        let title = await engine.search(SearchQuery("field"), in: [url])
        #expect(title.first?.titleMatch != nil && title.first?.hits.isEmpty == true)

        try Data("Peat bogs.\n".utf8).write(to: url, options: .atomic)
        #expect(await engine.search(SearchQuery("water"), in: [url]).isEmpty)
        #expect(await engine.search(SearchQuery("peat"), in: [url]).first?.hits.first?.itemId == "1")
        let cached = (try? FileManager.default.contentsOfDirectory(atPath: fixture.cache.path)) ?? []
        #expect(cached.isEmpty)
    }
}
