import Foundation
import NibFormat
import Testing
@testable import NibStore

/// Saving a study set's or a text doc's content moves the package's newest date, so
/// the library re-reads its summary and asks for a fresh cover ("0 Cards" stayed after cards were
/// added: the save only touched `cards/set.json`, which the date check did not look at).
@Suite(.serialized) struct KindNewestDateTests {
    let lib: TempLibrary
    init() throws { lib = try TempLibrary() }

    /// Backdates every date `newestDate` reads, so a later write is seen without sleeping.
    private func backdate(_ url: URL) throws {
        let old = Date(timeIntervalSinceNow: -600)
        let fm = FileManager.default
        for rel in ["", NibFormat.manifestFileName, DocumentKind.studySetFolder, DocumentKind.textFolder,
                    NibFormat.inkFolder, NibFormat.objectsFolder] {
            let p = url.appending(path: rel).path(percentEncoded: false)
            if fm.fileExists(atPath: p) { try fm.setAttributes([.modificationDate: old], ofItemAtPath: p) }
        }
    }

    @Test func studySetSaveMovesNewestDate() async throws {
        defer { lib.cleanup() }
        let pkg = try await StudySetPackage.create(in: lib.root.documents, title: "Cells")
        let url = await pkg.url
        try backdate(url)
        let before = try #require(NotebookSummary.newestDate(in: url))
        var set = await pkg.set
        set.cards = [StudyCard(id: "A", front: CardSide(text: "nucleus"))]
        _ = try await pkg.save(set)
        let after = try #require(NotebookSummary.newestDate(in: url))
        #expect(after.timeIntervalSince(before) > 60)
    }

    @Test func textDocumentSaveMovesNewestDate() async throws {
        defer { lib.cleanup() }
        let pkg = try await TextDocumentPackage.create(in: lib.root.documents, title: "Essay")
        let url = await pkg.url
        try backdate(url)
        let before = try #require(NotebookSummary.newestDate(in: url))
        let doc = TextDocument(blocks: [TextBlock(type: .paragraph, text: "A first line")])
        _ = try await pkg.save(doc)
        let after = try #require(NotebookSummary.newestDate(in: url))
        #expect(after.timeIntervalSince(before) > 60)
    }
}
