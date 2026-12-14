import Foundation
import NibFormat
import NibSearch
import NibStore
import Testing

/// Notebooks written by the real store (PDF import, text boxes saved through `stageObjects`), not
/// hand-made files: search must read what the editor writes.
@Suite("Store-written notebooks")
struct StoreIntegrationTests {
    @Test func findsTextBoxesAndPDFTextSavedByTheStore() async throws {
        let f = try SearchFixture()
        defer { f.cleanup() }
        let root = StorageRoot.local(documents: f.library, applicationSupport: f.base.appending(path: "Support"))
        try root.prepareLocalFolders()

        let pdf = try SearchFixture.makePDF(["Bevezető oldal", "A második világháború kezdete"])
        let pkg = try await NotebookPackage.create(fromPDF: pdf, in: root.documents, title: "Törékeny jegyzet",
                                                   root: root)
        let url = await pkg.url
        let pages = await pkg.manifest.pages.map(\.id)
        #expect(pages.count == 2)

        var objects = try await pkg.loadObjects(pages[0])
        let z = try objects.layers[0].zForNewObject(.belowInk)
        objects.layers[0].items.append(.text(TextObject(
            header: ObjectHeader(z: z, frame: Rect(x: 40, y: 50, w: 200, h: 40)),
            text: "Kérdések a vizsgára", style: TextStyle(font: "modern", size: 22),
            runs: [TextRun(start: 0, length: 8, bold: true)])))
        #expect(try await pkg.stageObjects(page: pages[0], objects: objects, editGeneration: 1))
        _ = try await pkg.flush()
        try await pkg.close()

        let engine = LibrarySearchEngine(cacheDirectory: f.cache)
        let text = try #require(await engine.search(SearchQuery("kerdesek"), in: [url]).first)
        #expect(text.title == "Törékeny jegyzet")
        #expect(text.hits.map(\.source) == [.text])
        #expect(text.hits.map(\.pageId) == [pages[0]])

        let pdfHit = try #require(await engine.search(SearchQuery("vilaghaboru"), in: [url]).first)
        #expect(pdfHit.hits.map(\.source) == [.pdf])
        #expect(pdfHit.hits.map(\.pageIndex) == [1])

        #expect(await engine.search(SearchQuery("torekeny"), in: [url]).first?.titleMatch != nil)

        // A later edit through the store is picked up.
        let reopened = try await NotebookPackage.open(url, root: root, attachPresenter: false)
        var edited = try await reopened.loadObjects(pages[0])
        if case .text(var box) = edited.layers[0].items.last {
            box.text = "Válaszok"
            edited.layers[0].items[edited.layers[0].items.count - 1] = .text(box)
        }
        #expect(try await reopened.stageObjects(page: pages[0], objects: edited, editGeneration: 2))
        _ = try await reopened.flush()
        try await reopened.close()
        await engine.libraryChanged()
        #expect(await engine.search(SearchQuery("kerdesek"), in: [url]).isEmpty)
        #expect(await engine.search(SearchQuery("valasz"), in: [url]).count == 1)
    }
}
