import Foundation
import NibFormat
@testable import NibSearch
import NibStore
import Testing

/// Library search covers text documents (FORMAT.md section 11): every block's text is
/// indexed on the document's preview page, and an edit is found on the next search.
@Suite struct TextDocumentSearchTests {
    /// A document 1.0.0 (build 5) wrote, version 0: searching and indexing it changes no byte of the package, so it
    /// stays editable on 1.0.0 (FORMAT.md section 11 "Versions").
    @Test func indexingABuild5DocumentWritesNothing() async throws {
        let fixture = try SearchFixture()
        defer { fixture.cleanup() }
        let pkg = try await TextDocumentPackage.create(in: fixture.library, title: "Old", document: .empty())
        let url = await pkg.url
        var old = TextDocument(blocks: [TextBlock(type: .title, text: "Old"), TextBlock(type: .paragraph, text: "Written on 1.0.0")])
        old.formatVersion = 0
        old.minReaderFormatVersion = 0
        try NibJSON.encode(old).write(to: url.appending(path: TextDocument.path), options: .atomic)
        func hashes() throws -> [String: Data] {
            var out: [String: Data] = [:]
            let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
            while let f = e?.nextObject() as? URL {
                if let d = try? Data(contentsOf: f) { out[f.lastPathComponent] = d }
            }
            return out
        }
        let before = try hashes()
        _ = try await NotebookIndexer.index(url)
        let engine = LibrarySearchEngine(cacheDirectory: fixture.cache, stampReuse: .zero)
        #expect(await engine.search(SearchQuery("written"), in: [url]).count == 1)
        #expect(try hashes() == before)
    }

    @Test func blocksAreSearchedAndEditsAreSeen() async throws {
        let fixture = try SearchFixture()
        defer { fixture.cleanup() }
        let document = TextDocument(blocks: [
            TextBlock(type: .title, text: "Cell biology"),
            TextBlock(type: .paragraph, text: "Lipids form a bilayer."),
            TextBlock(type: .table, rows: [["Organelle", "Role"], ["Mitochondria", "Energy"]]),
        ])
        let pkg = try await TextDocumentPackage.create(in: fixture.library, title: "Cell biology", document: document)
        let url = await pkg.url
        let engine = LibrarySearchEngine(cacheDirectory: fixture.cache, stampReuse: .zero)

        let lipids = await engine.search(SearchQuery("bilayer"), in: [url])
        #expect(lipids.count == 1)
        #expect(lipids.first?.hits.count == 1)
        #expect(lipids.first?.hits.first?.source == .text)
        #expect(lipids.first?.hits.first?.pageIndex == 0)

        let table = await engine.search(SearchQuery("mitochondria"), in: [url])
        #expect(table.first?.hits.count == 1)

        // The title is a title match, not a page hit.
        let title = await engine.search(SearchQuery("cell"), in: [url])
        #expect(title.first?.titleMatch != nil)
        #expect(title.first?.hits.isEmpty == true)

        // An edit (the whole file rewritten) is indexed again.
        var edited = document
        edited.blocks[1].text = "Proteins fold."
        try NibJSON.encode(edited).write(to: url.appending(path: TextDocument.path), options: .atomic)
        let after = await engine.search(SearchQuery("proteins"), in: [url])
        #expect(after.first?.hits.count == 1)
        let gone = await engine.search(SearchQuery("bilayer"), in: [url])
        #expect(gone.isEmpty)
    }
}
