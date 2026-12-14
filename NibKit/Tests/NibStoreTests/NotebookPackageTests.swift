import Foundation
import NibFormat
import Testing
@testable import NibStore

@Suite struct CreateAndOpenTests {
    @Test func createWritesManifestOnly() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Biology", root: lib.root)
        let url = await pkg.url
        #expect(url.lastPathComponent == "Biology.nibnote")
        #expect(lib.exists(url, "manifest.json"))
        #expect(!lib.exists(url, "ink"))
        let m = try lib.manifestOnDisk(url)
        #expect(m.title == "Biology")
        #expect(m.pages.count == 1)
        #expect(m.pages[0].inked == false)
        #expect(await pkg.pageState(m.pages[0].id) == .blank)
        #expect(await pkg.hasUnsavedChanges == false)
    }

    @Test func createRefusesBeforeGather() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        await #expect(throws: StoreError.gatherPending) {
            _ = try await NotebookPackage.create(in: lib.root.documents, title: "X", gather: .gathering)
        }
        #expect(lib.inkFiles(lib.root.documents).isEmpty)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: lib.root.documents.path)) ?? []).isEmpty)
    }

    @Test func blankPageRoundTrip() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let first = await pkg.manifest.pages[0].id
        #expect(try await pkg.loadPage(first) == .blank)
        #expect(try await pkg.stage(page: first, data: ink("one"), contentVersion: 1, editGeneration: 1))
        let report = try await pkg.flush()
        #expect(report.writtenPages == [first])
        #expect(report.manifestWritten) // first ink flips `inked`
        #expect(try lib.read(url, "ink/\(first).nibink") == ink("one"))
        #expect(try lib.manifestOnDisk(url).pages[0].inked == true)
        #expect(try lib.manifestOnDisk(url).pages[0].inkContentVersion == 1)
        #expect(lib.exists(url, "manifest.prev.json"))

        // Second stroke: ink only, the manifest is not rewritten.
        #expect(try await pkg.stage(page: first, data: ink("two"), contentVersion: 1, editGeneration: 2))
        let manifestBefore = try lib.read(url, "manifest.json")
        let r2 = try await pkg.flush()
        #expect(r2.manifestWritten == false)
        #expect(try lib.read(url, "manifest.json") == manifestBefore)
        try await pkg.close()

        let reopened = try await NotebookPackage.open(url, root: lib.root)
        #expect(try await reopened.loadPage(first) == .ink(ink("two")))
        #expect(await reopened.isReadOnly == false)
    }

    @Test func nothingChangedMeansNoWrite() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let before = try FileManager.default.attributesOfItem(atPath: url.appending(path: "manifest.json").path)[.modificationDate] as? Date
        #expect(try await pkg.flush() == .empty)
        let after = try FileManager.default.attributesOfItem(atPath: url.appending(path: "manifest.json").path)[.modificationDate] as? Date
        #expect(before == after)
        #expect(!lib.exists(url, "manifest.prev.json"))
    }

    @Test func pageOperationsAndTitle() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        let p3 = try await pkg.addPage(after: p1, paper: .template(.grid, spacing: 20))
        let p2 = try await pkg.addPage(after: p1, paper: .template(.cornell))
        try await pkg.setTitle("Renamed")
        try await pkg.movePage(p3, to: 0)
        try await pkg.flush()
        let m = try lib.manifestOnDisk(url)
        #expect(m.pages.map(\.id) == [p3, p1, p2])
        #expect(m.title == "Renamed")
        #expect(m.pages[0].paper.template == .grid)
        #expect(url.lastPathComponent == "A.nibnote") // title is metadata; renaming the file is a library op
    }

    @Test func removePageMovesInkToRemoved() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        let p2 = try await pkg.addPage()
        _ = try await pkg.loadPage(p1)
        _ = try await pkg.loadPage(p2)
        try await pkg.stage(page: p1, data: ink("p1"), contentVersion: 1, editGeneration: 1)
        try await pkg.stage(page: p2, data: ink("p2"), contentVersion: 1, editGeneration: 1)
        try await pkg.flush()
        try await pkg.removePage(p1)
        let report = try await pkg.flush()
        #expect(report.removedPages == [p1])
        #expect(!lib.exists(url, "ink/\(p1).nibink"))
        #expect(try lib.read(url, "removed/\(p1).nibink") == ink("p1"))
        #expect(try lib.manifestOnDisk(url).pages.map(\.id) == [p2])

        // Reopen: the removed page does not come back.
        let reopened = try await NotebookPackage.open(url, root: lib.root)
        #expect(await reopened.manifest.pages.map(\.id) == [p2])
    }

    @Test func manifestFallsBackToPreviousThenRebuild() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        try await pkg.stage(page: p1, data: ink("x"), contentVersion: 1, editGeneration: 1)
        try await pkg.setTitle("Titled")
        try await pkg.close()

        // Garbage manifest: the previous copy is used, read-only until confirmed.
        try lib.foreignWrite(Data("{not json".utf8), url, "manifest.json")
        let fromPrev = try await NotebookPackage.open(url, root: lib.root)
        #expect(await fromPrev.readOnlyReason == .recoveredManifest)
        #expect(await fromPrev.manifest.pages.map(\.id) == [p1])
        await #expect(throws: StoreError.self) { try await fromPrev.addPage() }

        // Confirming writes a good manifest, and the garbage never overwrites manifest.prev.json.
        let goodPrev = try lib.read(url, "manifest.prev.json")
        await fromPrev.confirmRecovery()
        try await fromPrev.flush()
        #expect(try lib.manifestOnDisk(url).pages.map(\.id) == [p1])
        #expect(try lib.read(url, "manifest.prev.json") == goodPrev)

        // Both bad: rebuilt from ink/, read-only.
        try lib.foreignWrite(Data("x".utf8), url, "manifest.json")
        try lib.foreignWrite(Data("y".utf8), url, "manifest.prev.json")
        let rebuilt = try await NotebookPackage.open(url, root: lib.root)
        #expect(await rebuilt.readOnlyReason == .recoveredManifest)
        #expect(await rebuilt.manifest.pages.map(\.id) == [p1])
        #expect(await rebuilt.manifest.pages[0].origin == .recovered)
        #expect(try await rebuilt.loadPage(p1) == .ink(ink("x")))
    }

    @Test func newerFormatOpensReadOnly() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        var m = try lib.manifestOnDisk(url)
        // Nib's own ink file: this build reads and writes version 3, so "newer" is 4.
        m.formatVersion = 5
        m.minReaderFormatVersion = 4
        m.extra["futureThing"] = .bool(true)
        try lib.foreignWrite(NibJSON.encode(m), url, "manifest.json")
        let before = try lib.read(url, "manifest.json")

        let reopened = try await NotebookPackage.open(url, root: lib.root)
        #expect(await reopened.readOnlyReason == .newerFormat(required: 4, supported: NibFormat.currentVersion))
        let p = await reopened.manifest.pages[0].id
        #expect(try await reopened.loadPage(p) == .blank)
        await #expect(throws: StoreError.self) {
            try await reopened.stage(page: p, data: ink("x"), contentVersion: 1, editGeneration: 1)
        }
        try await reopened.close()
        #expect(try lib.read(url, "manifest.json") == before)
    }

    @Test func unknownManifestFieldsSurviveSaves() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        try await pkg.close()
        var m = try lib.manifestOnDisk(url)
        m.formatVersion = 1 // additive change from a newer writer, still writable
        m.extra["recordings"] = .array([.string("r1")])
        m.pages[0].extra["tags"] = .array([.string("exam")])
        try lib.foreignWrite(NibJSON.encode(m), url, "manifest.json")

        let reopened = try await NotebookPackage.open(url, root: lib.root)
        _ = try await reopened.addPage()
        try await reopened.close()
        let back = try lib.manifestOnDisk(url)
        #expect(back.extra["recordings"] == .array([.string("r1")]))
        #expect(back.pages[0].extra["tags"] == .array([.string("exam")]))
        #expect(back.pages.count == 2)
    }
}

@Suite struct LoadBeforeWriteTests {
    @Test func neverLoadedPageIsNeverWritten() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        try await pkg.stage(page: p1, data: ink("a"), contentVersion: 1, editGeneration: 1)
        try await pkg.close()

        let reopened = try await NotebookPackage.open(url, root: lib.root)
        #expect(await reopened.pageState(p1) == .notLoaded)
        await #expect(throws: StoreError.pageNotLoaded(p1)) {
            try await reopened.stage(page: p1, data: ink("b"), contentVersion: 1, editGeneration: 1)
        }
        try await reopened.flush()
        #expect(try lib.read(url, "ink/\(p1).nibink") == ink("a"))
    }

    @Test func inkedButMissingIsDownloadingAndReadOnly() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        try await pkg.stage(page: p1, data: ink("a"), contentVersion: 1, editGeneration: 1)
        try await pkg.close()
        try FileManager.default.removeItem(at: url.appending(path: "ink/\(p1).nibink"))

        let reopened = try await NotebookPackage.open(url, root: lib.root)
        await #expect(throws: StoreError.pageNotDownloaded(p1)) { _ = try await reopened.loadPage(p1) }
        #expect(await reopened.pageState(p1) == .downloading)
        await #expect(throws: StoreError.pageReadOnly(p1)) {
            try await reopened.stage(page: p1, data: ink("b"), contentVersion: 1, editGeneration: 1)
        }
        // Still listed: a missing file never means the page is gone.
        #expect(await reopened.manifest.pages.map(\.id) == [p1])
    }

    @Test func placeholderNameMapsToDownloadingPage() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        try await pkg.stage(page: p1, data: ink("a"), contentVersion: 1, editGeneration: 1)
        try await pkg.close()
        // Evicted: the file is replaced by `.name.icloud`.
        try FileManager.default.moveItem(at: url.appending(path: "ink/\(p1).nibink"),
                                         to: url.appending(path: "ink/.\(p1).nibink.icloud"))
        // And an unlisted page exists only as a placeholder: it is still recovered as a page.
        let orphan = PageID()
        try lib.foreignWrite(Data("x".utf8), url, "ink/.\(orphan).nibink.icloud")

        let reopened = try await NotebookPackage.open(url, root: lib.root)
        #expect(await reopened.manifest.pages.map(\.id) == [p1, orphan])
        await #expect(throws: StoreError.pageNotDownloaded(p1)) { _ = try await reopened.loadPage(p1) }
        await #expect(throws: StoreError.pageNotDownloaded(orphan)) { _ = try await reopened.loadPage(orphan) }
        #expect(await reopened.pageState(orphan) == .downloading)
    }

    @Test func emptyAndOversizedInputsAreRefused() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        await #expect(throws: StoreError.self) {
            try await pkg.stage(page: p1, data: Data(), contentVersion: 1, editGeneration: 1)
        }
        await #expect(throws: StoreError.contentVersionTooNew(5)) {
            try await pkg.stage(page: p1, data: ink("a"), contentVersion: 5, editGeneration: 1)
        }
        let file = FileManager.default.temporaryDirectory.appending(path: "nib-empty-\(UUID().uuidString)")
        #expect(throws: StoreError.emptyWrite(file.lastPathComponent)) { try writeChecked(Data(), to: file) }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}

@Suite struct QuarantineTests {
    @Test func unreadablePageIsCopiedNotTouched() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        let notebookID = await pkg.manifest.id
        _ = try await pkg.loadPage(p1)
        try await pkg.stage(page: p1, data: ink("good"), contentVersion: 1, editGeneration: 1)
        try await pkg.close()
        // A sound `.nibink`, so the store's own check passes and only the editor's decode fails.
        let garbage = ink("the editor cannot decode this")
        try lib.foreignWrite(garbage, url, "ink/\(p1).nibink")

        let reopened = try await NotebookPackage.open(url, root: lib.root)
        #expect(try await reopened.loadPage(p1) == .ink(garbage))
        // The editor fails to decode it and reports it.
        await reopened.markUnreadable(p1)
        #expect(await reopened.pageState(p1) == .unreadable)
        await #expect(throws: StoreError.pageReadOnly(p1)) {
            try await reopened.stage(page: p1, data: ink("new"), contentVersion: 1, editGeneration: 9)
        }
        _ = try await reopened.addPage()
        try await reopened.close()

        #expect(try lib.read(url, "ink/\(p1).nibink") == garbage)
        #expect(lib.inkFiles(url) == ["\(p1).nibink"]) // never renamed
        let qFolder = lib.root.quarantine.appending(path: notebookID)
        let copies = try FileManager.default.contentsOfDirectory(atPath: qFolder.path)
        #expect(copies.count == 1)
        #expect(try Data(contentsOf: qFolder.appending(path: copies[0])) == garbage)
    }

    @Test func zeroByteInkIsUnreadable() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        try await pkg.close()
        try lib.foreignWrite(Data(), url, "ink/\(p1).nibink")
        let reopened = try await NotebookPackage.open(url, root: lib.root)
        await #expect(throws: StoreError.pageUnreadable(p1)) { _ = try await reopened.loadPage(p1) }
        #expect(await reopened.pageState(p1) == .unreadable)
    }
}
