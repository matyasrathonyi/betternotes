import Foundation
import NibFormat
import Testing
@testable import NibStore

/// Store operations behind the page sidebar: insert at an index with a chosen id, change paper,
/// duplicate (insert plus staged ink), and thumbnails outside the save path.
@Suite struct PageOperationTests {
    @Test func insertAtIndexWithChosenID() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Ops", root: lib.root)
        let url = await pkg.url
        let first = await pkg.manifest.pages[0].id
        let chosen = PageID("CHOSEN-1")
        let id = try await pkg.insertPage(id: chosen, at: 0, paper: .template(.dotted, spacing: 20), size: .a4)
        #expect(id == chosen)
        let tail = try await pkg.insertPage(at: 99)
        #expect(await pkg.manifest.pages.map(\.id) == [chosen, first, tail])
        #expect(await pkg.pageState(chosen) == .blank)
        await #expect(throws: StoreError.pageExists(chosen)) {
            try await pkg.insertPage(id: chosen, at: 1)
        }
        // addPage(after:) still inserts right after its anchor.
        let after = try await pkg.addPage(after: chosen)
        #expect(await pkg.manifest.pages.map(\.id) == [chosen, after, first, tail])
        try await pkg.flush()
        let disk = try lib.manifestOnDisk(url)
        #expect(disk.pages.map(\.id) == [chosen, after, first, tail])
        #expect(disk.pages[0].size == .a4)
        #expect(disk.pages[0].paper.template == .dotted)
        // Blank new pages write no ink.
        #expect(lib.inkFiles(url).isEmpty)
    }

    @Test func setPaperChangesOnlyTheManifest() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Paper", root: lib.root)
        let url = await pkg.url
        let p = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p)
        try await pkg.stage(page: p, data: ink("a"), contentVersion: 1, editGeneration: 1)
        try await pkg.flush()
        let grid = Paper.template(.grid, spacing: 20)
        try await pkg.setPaper(grid, for: p)
        #expect(await pkg.hasUnsavedChanges)
        let r = try await pkg.flush()
        #expect(r.manifestWritten)
        #expect(r.writtenPages.isEmpty)
        #expect(try lib.manifestOnDisk(url).pages[0].paper == grid)
        #expect(try lib.read(url, "ink/\(p).nibink") == ink("a"))
        // Same paper again: nothing to save.
        try await pkg.setPaper(grid, for: p)
        #expect(await pkg.hasUnsavedChanges == false)
        await #expect(throws: StoreError.pageNotFound(PageID("nope"))) {
            try await pkg.setPaper(grid, for: PageID("nope"))
        }
    }

    @Test func duplicateIsInsertPlusStagedInk() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Dup", root: lib.root)
        let url = await pkg.url
        let p = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p)
        try await pkg.stage(page: p, data: ink("orig"), contentVersion: 1, editGeneration: 1)
        let copy = try await pkg.insertPage(at: 1, paper: Paper.template(.lined, spacing: 20))
        try await pkg.stage(page: copy, data: ink("orig"), contentVersion: 1, editGeneration: 2)
        try await pkg.flush()
        let disk = try lib.manifestOnDisk(url)
        #expect(disk.pages.map(\.id) == [p, copy])
        #expect(disk.pages.allSatisfy { $0.inked })
        #expect(try lib.read(url, "ink/\(copy).nibink") == ink("orig"))
    }

    @Test func removeThenReinsertUnderANewID() async throws {
        // Undoing a delete brings the page back with a new id and its ink staged again; the old
        // ink stays in removed/.
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Undo", root: lib.root)
        let url = await pkg.url
        let p = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p)
        let second = try await pkg.insertPage(at: 1)
        try await pkg.stage(page: second, data: ink("two"), contentVersion: 1, editGeneration: 1)
        try await pkg.flush()
        try await pkg.removePage(second)
        try await pkg.flush()
        #expect(lib.exists(url, "removed/\(second).nibink"))
        await #expect(throws: StoreError.self) { try await pkg.stage(page: second, data: ink("x"), contentVersion: 1, editGeneration: 2) }
        let back = try await pkg.insertPage(at: 1)
        try await pkg.stage(page: back, data: ink("two"), contentVersion: 1, editGeneration: 3)
        try await pkg.flush()
        #expect(try lib.manifestOnDisk(url).pages.map(\.id) == [p, back])
        #expect(try lib.read(url, "ink/\(back).nibink") == ink("two"))
    }

    /// A package moved away while its handle is open (a library move during a drag's export) is not recreated
    /// at the old place by a thumbnail write.
    @Test func thumbnailNeverRecreatesAMovedPackage() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Moved", root: lib.root)
        let url = await pkg.url
        let p = await pkg.manifest.pages[0].id
        let folder = lib.root.documents.appending(path: "Folder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let moved = folder.appending(path: url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: moved)
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        await #expect(throws: StoreError.packageMissing(url.lastPathComponent)) { try await pkg.writeThumbnail(png, for: p) }
        #expect(FileManager.default.fileExists(atPath: url.path) == false)
        #expect(FileManager.default.fileExists(atPath: moved.appending(path: "thumbs/\(p).png").path) == false)
        #expect(FileManager.default.fileExists(atPath: moved.appending(path: "manifest.json").path))
    }

    @Test func thumbnailIsNotASave() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Thumb", root: lib.root)
        let url = await pkg.url
        let p = await pkg.manifest.pages[0].id
        let manifestBefore = try lib.read(url, "manifest.json")
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        try await pkg.writeThumbnail(png, for: p)
        #expect(try lib.read(url, "thumbs/\(p).png") == png)
        #expect(await pkg.hasUnsavedChanges == false)
        #expect(try lib.read(url, "manifest.json") == manifestBefore)
        await #expect(throws: StoreError.emptyWrite("thumbs/\(p).png")) { try await pkg.writeThumbnail(Data(), for: p) }
        try await pkg.close()
        await #expect(throws: StoreError.closed) { try await pkg.writeThumbnail(png, for: p) }
    }
}
