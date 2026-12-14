import Foundation
import NibFormat
import Testing
@testable import NibStore

/// `objects/<pageID>.json`: the same guards as ink (load before write, compare and swap, conflict
/// copies, unreadable means read-only), objects written after ink and before the manifest.
@Suite struct ObjectsStoreTests {
    static func sample(_ id: PageID, text: String = "Hello") throws -> PageObjects {
        var objects = PageObjects.empty(pageId: id)
        let layer = objects.layers[0]
        let zText = try layer.zForNewObject(.belowInk)
        let date = Date(timeIntervalSince1970: 1_793_000_000)
        let t = TextObject(header: ObjectHeader(id: "T1", z: zText, frame: Rect(x: 40, y: 50, w: 200, h: 40),
                                                createdAt: date),
                           text: text, style: TextStyle(font: "modern", size: 22),
                           runs: [TextRun(start: 0, length: 2, bold: true)])
        objects.layers[0].items.append(.text(t))
        let zImage = try objects.layers[0].zForNewObject(.belowInk)
        let i = ImageObject(header: ObjectHeader(id: "I1", z: zImage, frame: Rect(x: 10, y: 200, w: 300, h: 200),
                                                         createdAt: date),
                            asset: "assets/abc.png", pixelSize: Size(w: 600, h: 400))
        objects.layers[0].items.append(.image(i))
        return objects
    }

    @Test func roundTripTextAndImage() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id

        let empty = try await pkg.loadObjects(p1)
        #expect(empty == .empty(pageId: p1))
        #expect(await pkg.objectsState(p1) == .absent)

        let objects = try Self.sample(p1)
        #expect(try await pkg.stageObjects(page: p1, objects: objects, editGeneration: 1))
        #expect(await pkg.hasUnsavedChanges)
        let report = try await pkg.flush()
        #expect(report.writtenPages == [p1])
        #expect(lib.exists(url, "objects/\(p1).json"))
        #expect(try lib.manifestOnDisk(url).pages[0].objects == "objects/\(p1).json")
        #expect(await pkg.objectsState(p1) == .loaded)
        try await pkg.close()

        let reopened = try await NotebookPackage.open(url, root: lib.root)
        let back = try await reopened.loadObjects(p1)
        #expect(back == objects)
        // Below the ink by default.
        #expect(back.layers[0].itemsBelowInk.map(\.id) == ["T1", "I1"])
        #expect(back.layers[0].itemsAboveInk.isEmpty)
    }

    @Test func stagingNeedsALoadAndStaleGenerationsAreIgnored() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        try await pkg.close()

        let reopened = try await NotebookPackage.open(url, root: lib.root)
        await #expect(throws: StoreError.pageNotLoaded(p1)) {
            try await reopened.stageObjects(page: p1, objects: try Self.sample(p1), editGeneration: 1)
        }
        _ = try await reopened.loadObjects(p1)
        #expect(try await reopened.stageObjects(page: p1, objects: try Self.sample(p1, text: "new"), editGeneration: 5))
        #expect(try await reopened.stageObjects(page: p1, objects: try Self.sample(p1, text: "old"), editGeneration: 4) == false)
        // A staged version is what a second load returns.
        guard case .text(let t) = try await reopened.loadObjects(p1).layers[0].items[1] else {
            Issue.record("no text"); return
        }
        #expect(t.text == "new")
        // Objects for another page id are refused.
        await #expect(throws: StoreError.objectsUnreadable(p1)) {
            try await reopened.stageObjects(page: p1, objects: try Self.sample(PageID()), editGeneration: 9)
        }
    }

    @Test func objectsAreWrittenAfterInkAndBeforeTheManifest() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        try await pkg.close()

        // Writes in the flush: 1 = ink, 2 = objects, 3 = manifest.prev.json, 4 = manifest.json.
        let crashing = PackageIO(faults: FaultInjector(failFromWrite: 3))
        let pkg2 = try await NotebookPackage.open(url, root: lib.root, io: crashing)
        _ = try await pkg2.loadPage(p1)
        _ = try await pkg2.loadObjects(p1)
        try await pkg2.stage(page: p1, data: ink("a"), contentVersion: 1, editGeneration: 1)
        try await pkg2.stageObjects(page: p1, objects: try Self.sample(p1), editGeneration: 1)
        await #expect(throws: StoreError.faultInjected("manifest.prev.json")) { try await pkg2.flush() }
        #expect(lib.exists(url, "ink/\(p1).nibink"))
        #expect(lib.exists(url, "objects/\(p1).json"))
        #expect(try lib.manifestOnDisk(url).pages[0].objects == nil)

        // Relaunch: the file at the default path is read even without the manifest pointer.
        let reopened = try await NotebookPackage.open(url, root: lib.root)
        #expect(try await reopened.loadObjects(p1) == Self.sample(p1))
        #expect(await reopened.objectsState(p1) == .loaded)
    }

    @Test func changedOnDiskBecomesAConflictPageWithBothHalves() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        _ = try await pkg.loadObjects(p1)
        try await pkg.stage(page: p1, data: ink("base"), contentVersion: 1, editGeneration: 1)
        try await pkg.stageObjects(page: p1, objects: try Self.sample(p1, text: "base"), editGeneration: 1)
        try await pkg.flush()

        // Another device rewrites the objects file. We change only our objects.
        let theirs = try NibJSON.encode(try Self.sample(p1, text: "theirs"))
        try lib.foreignWrite(theirs, url, "objects/\(p1).json")
        try await pkg.stageObjects(page: p1, objects: try Self.sample(p1, text: "ours"), editGeneration: 2)
        let report = try await pkg.flush()
        #expect(report.conflicts.count == 1)
        let copy = report.conflicts[0].copy

        // Theirs is untouched; ours is a new page right after, with our objects and the page's ink.
        #expect(try lib.read(url, "objects/\(p1).json") == theirs)
        let manifest = try lib.manifestOnDisk(url)
        #expect(manifest.pages.map(\.id) == [p1, copy])
        #expect(manifest.pages[1].origin == .conflict)
        #expect(manifest.pages[1].inked)
        #expect(manifest.pages[1].objects == "objects/\(copy).json")
        #expect(try lib.read(url, manifest.pages[1].ink) == ink("base"))
        let copied = try NibJSON.decode(PageObjects.self, from: lib.read(url, "objects/\(copy).json"))
        #expect(copied.pageId == copy)
        #expect(copied.layers[0].inkItem?.src == manifest.pages[1].ink)
        guard case .text(let t) = copied.layers[0].items[1] else { Issue.record("no text"); return }
        #expect(t.text == "ours")
        #expect(await pkg.objectsState(p1) == .needsReload)
        #expect(await pkg.hasUnsavedChanges == false)

        // Reload, then saving the original works again.
        _ = try await pkg.loadObjects(p1)
        try await pkg.stageObjects(page: p1, objects: try Self.sample(p1, text: "after"), editGeneration: 3)
        #expect(try await pkg.flush().conflicts.isEmpty)
    }

    @Test func inkConflictCarriesOurObjectsToo() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        _ = try await pkg.loadObjects(p1)
        try await pkg.stage(page: p1, data: ink("base"), contentVersion: 1, editGeneration: 1)
        try await pkg.flush()

        try lib.foreignWrite(ink("theirs"), url, "ink/\(p1).nibink")
        try await pkg.stage(page: p1, data: ink("ours"), contentVersion: 1, editGeneration: 2)
        try await pkg.stageObjects(page: p1, objects: try Self.sample(p1), editGeneration: 1)
        let report = try await pkg.flush()
        #expect(report.conflicts.count == 1)
        let copy = report.conflicts[0].copy
        // The original kept their ink and got no objects file from us.
        #expect(try lib.read(url, "ink/\(p1).nibink") == ink("theirs"))
        #expect(!lib.exists(url, "objects/\(p1).json"))
        let manifest = try lib.manifestOnDisk(url)
        #expect(manifest.pages[0].objects == nil)
        #expect(try lib.read(url, manifest.pages[1].ink) == ink("ours"))
        #expect(manifest.pages[1].objects == "objects/\(copy).json")
    }

    @Test func unreadableObjectsAreQuarantinedAndNeverWritten() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        try await pkg.close()

        let garbage = Data("{ not json".utf8)
        try lib.foreignWrite(garbage, url, "objects/\(p1).json")
        let reopened = try await NotebookPackage.open(url, root: lib.root)
        await #expect(throws: StoreError.objectsUnreadable(p1)) { _ = try await reopened.loadObjects(p1) }
        #expect(await reopened.objectsState(p1) == .unreadable)
        await #expect(throws: StoreError.pageReadOnly(p1)) {
            try await reopened.stageObjects(page: p1, objects: .empty(pageId: p1), editGeneration: 1)
        }
        // The ink of the same page stays writable.
        _ = try await reopened.loadPage(p1)
        try await reopened.stage(page: p1, data: ink("a"), contentVersion: 1, editGeneration: 1)
        try await reopened.flush()
        #expect(try lib.read(url, "objects/\(p1).json") == garbage)
        let quarantine = lib.root.support.appending(path: "Quarantine")
            .appending(path: NameRules.sanitize(await reopened.manifest.id))
        let kept = try FileManager.default.contentsOfDirectory(atPath: quarantine.path)
        #expect(kept.count == 1)
        #expect(kept[0].hasPrefix("\(p1).json-"))

        // An empty file is unreadable too.
        try lib.foreignWrite(Data(), url, "objects/\(p1).json")
        let again = try await NotebookPackage.open(url, root: lib.root)
        await #expect(throws: StoreError.objectsUnreadable(p1)) { _ = try await again.loadObjects(p1) }
    }

    @Test func missingOrPlaceholderObjectsAreDownloading() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadObjects(p1)
        try await pkg.stageObjects(page: p1, objects: try Self.sample(p1), editGeneration: 1)
        try await pkg.close()

        // Evicted: only the placeholder is left.
        try FileManager.default.moveItem(at: url.appending(path: "objects/\(p1).json"),
                                         to: url.appending(path: "objects/.\(p1).json.icloud"))
        let reopened = try await NotebookPackage.open(url, root: lib.root)
        await #expect(throws: StoreError.pageNotDownloaded(p1)) { _ = try await reopened.loadObjects(p1) }
        #expect(await reopened.objectsState(p1) == .downloading)
        await #expect(throws: StoreError.pageReadOnly(p1)) {
            try await reopened.stageObjects(page: p1, objects: .empty(pageId: p1), editGeneration: 1)
        }

        // The manifest points at a file that is not there at all: not "blank", still downloading.
        try FileManager.default.removeItem(at: url.appending(path: "objects/.\(p1).json.icloud"))
        let third = try await NotebookPackage.open(url, root: lib.root)
        await #expect(throws: StoreError.pageNotDownloaded(p1)) { _ = try await third.loadObjects(p1) }
    }

    @Test func newerObjectsFormatIsShownButNotWritten() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        try await pkg.close()

        var newer = try Self.sample(p1)
        newer.formatVersion = 7
        newer.minReaderFormatVersion = 7
        let data = try NibJSON.encode(newer)
        try lib.foreignWrite(data, url, "objects/\(p1).json")
        let reopened = try await NotebookPackage.open(url, root: lib.root)
        #expect(try await reopened.loadObjects(p1) == newer)
        #expect(await reopened.objectsState(p1) == .newerFormat)
        await #expect(throws: StoreError.pageReadOnly(p1)) {
            try await reopened.stageObjects(page: p1, objects: newer, editGeneration: 1)
        }
    }

    @Test func removedPageMovesItsObjectsToRemoved() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        let p2 = try await pkg.addPage()
        _ = try await pkg.loadObjects(p2)
        try await pkg.stageObjects(page: p2, objects: try Self.sample(p2), editGeneration: 1)
        try await pkg.flush()
        #expect(lib.exists(url, "objects/\(p2).json"))

        try await pkg.removePage(p2)
        try await pkg.flush()
        #expect(!lib.exists(url, "objects/\(p2).json"))
        #expect(lib.exists(url, "removed/\(p2).json"))
        #expect(try lib.manifestOnDisk(url).pages.map(\.id) == [p1])
    }

    @Test func failedCloseSalvagesUnsavedObjects() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let faults = FaultInjector(failFromWrite: 2) // write 1 = create's manifest
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root,
                                                   io: PackageIO(faults: faults))
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadObjects(p1)
        try await pkg.stageObjects(page: p1, objects: try Self.sample(p1), editGeneration: 1)
        var failure: CloseFailure?
        do { try await pkg.close(attempts: 1) } catch let f as CloseFailure { failure = f }
        let report = try #require(failure).report
        #expect(report.unsavedPages == [p1])
        #expect(report.salvaged.map(\.lastPathComponent) == ["\(p1).json"])
        let saved = try NibJSON.decode(PageObjects.self, from: Data(contentsOf: report.salvaged[0]))
        #expect(saved == (try Self.sample(p1)))
        _ = await pkg.discardAndClose()
    }
}

/// An objects file whose manifest entry was never
/// written (crash between the two writes) comes back as a page on open.
@Suite struct OrphanObjectsTests {
    @Test func orphanObjectsFileIsRecovered() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        try await pkg.close()
        let lost = PageID("DEADBEEF-0000-4000-8000-000000000001")
        var o = PageObjects.empty(pageId: lost)
        let z = try o.layers[0].zForNewObject(.belowInk)
        o.layers[0].items.append(.text(TextObject(header: ObjectHeader(z: z, frame: Rect(x: 1, y: 1, w: 100, h: 30)),
                                                  text: "only copy of my text")))
        try lib.foreignWrite(try NibJSON.encode(o), url, "objects/\(lost).json")
        let reopened = try await NotebookPackage.open(url, root: lib.root)
        #expect(await reopened.manifest.pages.map(\.id).contains(lost))
        #expect(try await reopened.loadPage(lost) == .blank)
        let back = try await reopened.loadObjects(lost)
        #expect(back.layers[0].items.contains { if case .text(let t) = $0 { t.text == "only copy of my text" } else { false } })
        #expect(await reopened.objectsState(lost) == .loaded)
        // Written to the manifest with the next real save (an edit of that page).
        try await reopened.stageObjects(page: lost, objects: back, editGeneration: 1)
        try await reopened.flush()
        let m = try lib.manifestOnDisk(url)
        #expect(m.page(lost)?.objects == "objects/\(lost).json")
        #expect(m.page(lost)?.inked == false)
        #expect(m.page(lost)?.origin == .recovered)
    }
}

/// The objects of a removed page can be read back for Undo of Delete Page, before
/// and after the removal was flushed to `removed/`.
@Suite struct RemovedObjectsTests {
    @Test func removedPageObjectsReadBack() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "R", root: lib.root)
        let id = await pkg.manifest.pages[0].id
        _ = try await pkg.addPage()
        var o = try await pkg.loadObjects(id)
        let z = try o.layers[0].zForNewObject(.belowInk)
        o.layers[0].items.append(.text(TextObject(header: ObjectHeader(id: "T1", z: z, frame: Rect(x: 1, y: 1, w: 50, h: 20)),
                                                  text: "keep me")))
        try await pkg.stageObjects(page: id, objects: o, editGeneration: 1)
        try await pkg.flush()

        try await pkg.removePage(id)
        #expect(await pkg.removedObjects(of: id) == o)        // not flushed yet: still at its old path
        try await pkg.flush()
        let url = await pkg.url
        #expect(!lib.exists(url, "objects/\(id).json"))
        #expect(await pkg.removedObjects(of: id) == o)        // read from removed/
        #expect(await pkg.removedObjects(of: PageID("NOPE")) == nil)
    }
}

/// One lasso step stages its ink and objects in one call, both or neither.
@Suite struct StagePageTests {
    @Test func bothHalvesStageTogetherOrNotAtAll() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "S", root: lib.root)
        let url = await pkg.url
        let id = await pkg.manifest.pages[0].id
        var o = try await pkg.loadObjects(id)
        let z = try o.layers[0].zForNewObject(.belowInk)
        o.layers[0].items.append(.text(TextObject(header: ObjectHeader(z: z, frame: Rect(x: 1, y: 1, w: 50, h: 20)),
                                                  text: "moved with the ink")))
        let ink = Data("ink bytes".utf8)

        // A bad objects half: the ink half is not staged either.
        var wrong = o
        wrong.pageId = PageID("SOMEONE-ELSE")
        await #expect(throws: StoreError.objectsUnreadable(id)) {
            try await pkg.stagePage(id, ink: (ink, 1), objects: wrong, editGeneration: 1)
        }
        #expect(await !pkg.hasUnsavedChanges)
        // A bad ink half (too new): the objects half is not staged either.
        await #expect(throws: StoreError.contentVersionTooNew(9)) {
            try await pkg.stagePage(id, ink: (ink, 9), objects: o, editGeneration: 2)
        }
        #expect(await !pkg.hasUnsavedChanges)

        let staged = try await pkg.stagePage(id, ink: (ink, 1), objects: o, editGeneration: 3)
        #expect(staged.ink && staged.objects)
        // Stale for both halves now.
        let stale = try await pkg.stagePage(id, ink: (ink, 1), objects: o, editGeneration: 3)
        #expect(!stale.ink && !stale.objects)
        try await pkg.flush()
        #expect(lib.exists(url, "ink/\(id).nibink"))
        #expect(lib.exists(url, "objects/\(id).json"))
        // One half only.
        let objectsOnly = try await pkg.stagePage(id, ink: nil, objects: o, editGeneration: 4)
        #expect(!objectsOnly.ink && objectsOnly.objects)
    }
}
