import Foundation
import NibFormat
import Testing
@testable import NibStore

@Suite struct WriteOrderTests {
    @Test func crashAfterInkBeforeManifestRecoversThePage() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        try await pkg.close()

        // Writes in the next flush: 1 = ink of p3, 2 = manifest.prev.json, 3 = manifest.json.
        // Fail from the 2nd: the ink lands, the manifest never does.
        let crashing = PackageIO(faults: FaultInjector(failFromWrite: 2))
        let pkg2 = try await NotebookPackage.open(url, root: lib.root, io: crashing)
        let p3 = try await pkg2.addPage()
        _ = try await pkg2.loadPage(p3)
        try await pkg2.stage(page: p3, data: ink("orphan to be"), contentVersion: 1, editGeneration: 1)
        await #expect(throws: StoreError.faultInjected("manifest.prev.json")) { try await pkg2.flush() }

        // On disk: ink of p3 exists, the manifest does not list p3.
        #expect(try lib.read(url, "ink/\(p3).nibink") == ink("orphan to be"))
        #expect(try !lib.manifestOnDisk(url).pages.map(\.id).contains(p3))

        // "Relaunch": the orphan comes back as a page, at the end, marked recovered.
        let reopened = try await NotebookPackage.open(url, root: lib.root)
        let pages = await reopened.manifest.pages
        #expect(pages.map(\.id) == [p1, p3])
        #expect(pages[1].origin == .recovered)
        #expect(pages[1].inked == true)
        #expect(try await reopened.loadPage(p3) == .ink(ink("orphan to be")))
        // Recovered pages are written with the next real flush, not on open.
        #expect(try !lib.manifestOnDisk(url).pages.map(\.id).contains(p3))
        #expect(try await reopened.flush() == .empty)
        _ = try await reopened.addPage()
        try await reopened.flush()
        #expect(try lib.manifestOnDisk(url).pages.map(\.id).contains(p3))
    }

    @Test func failedFlushKeepsDataDirtyAndRetrySucceeds() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let faults = FaultInjector(failFromWrite: .max)
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root,
                                                   io: PackageIO(faults: faults))
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        try await pkg.stage(page: p1, data: ink("v1"), contentVersion: 1, editGeneration: 1)
        try await pkg.flush()

        // Next flush fails on its first write (the ink). Nothing changes on disk.
        let failing = FaultInjector(failFromWrite: 1)
        let pkg2 = try await NotebookPackage.open(url, root: lib.root, io: PackageIO(faults: failing))
        _ = try await pkg2.loadPage(p1)
        try await pkg2.stage(page: p1, data: ink("v2"), contentVersion: 1, editGeneration: 1)
        await #expect(throws: StoreError.self) { try await pkg2.flush() }
        #expect(await pkg2.hasUnsavedChanges)
        #expect(await pkg2.lastSaveError != nil)
        #expect(try lib.read(url, "ink/\(p1).nibink") == ink("v1"))

        failing.disarm()
        let report = try await pkg2.flush()
        #expect(report.writtenPages == [p1])
        #expect(report.conflicts.isEmpty)
        #expect(try lib.read(url, "ink/\(p1).nibink") == ink("v2"))
        #expect(await pkg2.hasUnsavedChanges == false)
        #expect(await pkg2.lastSaveError == nil)
    }

    @Test func failureAfterInkDoesNotCreateSpuriousConflict() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let faults = FaultInjector(failFromWrite: 3) // 1 = create manifest, 2 = ink ok, 3 = manifest.prev fails
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root,
                                                   io: PackageIO(faults: faults))
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        try await pkg.stage(page: p1, data: ink("v1"), contentVersion: 1, editGeneration: 1)
        await #expect(throws: StoreError.self) { try await pkg.flush() }
        #expect(try lib.read(url, "ink/\(p1).nibink") == ink("v1"))
        // The manifest still says inked == false, since it was never written.
        #expect(try lib.manifestOnDisk(url).pages[0].inked == false)
        faults.disarm()
        let r = try await pkg.flush()
        #expect(r.conflicts.isEmpty)
        #expect(r.manifestWritten)
        #expect(try lib.manifestOnDisk(url).pages[0].inked == true)
        #expect(lib.inkFiles(url) == ["\(p1).nibink"])
    }

    @Test func interruptedRemovalIsFinishedOnOpen() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        let p2 = try await pkg.addPage()
        _ = try await pkg.loadPage(p1)
        try await pkg.stage(page: p1, data: ink("p1"), contentVersion: 1, editGeneration: 1)
        try await pkg.close()
        // Crash between moving the ink to removed/ and writing the manifest.
        try FileManager.default.createDirectory(at: url.appending(path: "removed"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url.appending(path: "ink/\(p1).nibink"),
                                         to: url.appending(path: "removed/\(p1).nibink"))
        let reopened = try await NotebookPackage.open(url, root: lib.root)
        #expect(await reopened.manifest.pages.map(\.id) == [p2])
    }
}

@Suite struct CompareAndSwapTests {
    @Test func foreignWriteGivesConflictPageAndKeepsTheirs() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        let p2 = try await pkg.addPage()
        _ = try await pkg.loadPage(p1)
        try await pkg.stage(page: p1, data: ink("mine v1"), contentVersion: 1, editGeneration: 1)
        try await pkg.flush()

        var updates = pkg.updates.makeAsyncIterator()

        // Another device changes page 1 behind our back.
        try lib.foreignWrite(ink("THEIRS"), url, "ink/\(p1).nibink")
        try await pkg.stage(page: p1, data: ink("mine v2"), contentVersion: 1, editGeneration: 2)
        let report = try await pkg.flush()

        #expect(report.writtenPages.isEmpty)
        #expect(report.conflicts.count == 1)
        let c = try #require(report.conflicts.first)
        #expect(c.original == p1)
        #expect(try lib.read(url, "ink/\(p1).nibink") == ink("THEIRS"))
        #expect(try lib.read(url, c.path) == ink("mine v2"))
        #expect(c.path.hasPrefix("ink/\(p1).conflict-") && c.path.hasSuffix(".nibink"))

        // The conflict page sits right after the original, in memory and on disk.
        let m = try lib.manifestOnDisk(url)
        #expect(m.pages.map(\.id) == [p1, c.copy, p2])
        #expect(m.pages[1].origin == .conflict)
        #expect(m.pages[1].inked)
        #expect(await pkg.manifest.pages.map(\.id) == [p1, c.copy, p2])
        #expect(await pkg.pageState(p1) == .needsReload)
        #expect(await updates.next() == .conflictCopy(original: p1, copy: c.copy))

        // Reload takes theirs; a later save of the reloaded page is a normal write.
        #expect(try await pkg.loadPage(p1) == .ink(ink("THEIRS")))
        try await pkg.stage(page: p1, data: ink("theirs plus mine"), contentVersion: 1, editGeneration: 3)
        let r2 = try await pkg.flush()
        #expect(r2.writtenPages == [p1])
        #expect(r2.conflicts.isEmpty)

        // Reopen shows both pages without recovering anything twice.
        let reopened = try await NotebookPackage.open(url, root: lib.root)
        #expect(await reopened.manifest.pages.map(\.id) == [p1, c.copy, p2])
    }

    @Test func foreignWriteToBlankPageIsAConflictToo() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        #expect(try await pkg.loadPage(p1) == .blank)
        try lib.foreignWrite(ink("other device first"), url, "ink/\(p1).nibink")
        try await pkg.stage(page: p1, data: ink("mine"), contentVersion: 1, editGeneration: 1)
        let report = try await pkg.flush()
        #expect(report.conflicts.count == 1)
        #expect(try lib.read(url, "ink/\(p1).nibink") == ink("other device first"))
    }

    @Test func foreignManifestEditIsMerged() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Mine", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id

        // Another device adds a page and renames the notebook.
        var theirs = try lib.manifestOnDisk(url)
        let remotePage = theirs.makePage()
        theirs.pages.append(remotePage)
        theirs.title = "Theirs"
        theirs.extra["remoteOnly"] = .string("kept")
        try lib.foreignWrite(NibJSON.encode(theirs), url, "manifest.json")

        let local = try await pkg.addPage(after: p1)
        let report = try await pkg.flush()
        #expect(report.mergedRemoteManifest)
        let m = try lib.manifestOnDisk(url)
        #expect(Set(m.pages.map(\.id)) == [p1, local, remotePage.id])
        #expect(m.pages.first?.id == p1)
        #expect(m.title == "Theirs") // we did not edit the title
        #expect(m.extra["remoteOnly"] == .string("kept"))
        #expect(await pkg.manifest.pages.count == 3)
    }

    @Test func stageDuringFlushStaysDirty() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        try await pkg.stage(page: p1, data: ink("g1"), contentVersion: 1, editGeneration: 1)
        async let first = pkg.flush()
        try await pkg.stage(page: p1, data: ink("g2"), contentVersion: 1, editGeneration: 2)
        _ = try await first
        // Whatever the interleaving, after one more flush the newest generation is on disk.
        try await pkg.flush()
        #expect(try lib.read(url, "ink/\(p1).nibink") == ink("g2"))
        #expect(await pkg.hasUnsavedChanges == false)
        #expect(lib.inkFiles(url) == ["\(p1).nibink"])
    }

    @Test func staleGenerationIsIgnored() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        #expect(try await pkg.stage(page: p1, data: ink("g5"), contentVersion: 1, editGeneration: 5))
        #expect(try await pkg.stage(page: p1, data: ink("g3"), contentVersion: 1, editGeneration: 3) == false)
        try await pkg.flush()
        // Even after the flush cleared the dirty entry, an older generation never overwrites.
        #expect(try await pkg.stage(page: p1, data: ink("g4"), contentVersion: 1, editGeneration: 4) == false)
        try await pkg.flush()
        #expect(try lib.read(url, "ink/\(p1).nibink") == ink("g5"))
    }

    @Test func concurrentFlushesAreSingleFlight() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        var ids = [await pkg.manifest.pages[0].id]
        for _ in 0..<5 { ids.append(try await pkg.addPage()) }
        for (i, id) in ids.enumerated() {
            _ = try await pkg.loadPage(id)
            try await pkg.stage(page: id, data: ink("p\(i)"), contentVersion: 1, editGeneration: 1)
        }
        let reports = try await withThrowingTaskGroup(of: FlushReport.self) { group in
            for _ in 0..<8 { group.addTask { try await pkg.flush() } }
            var all: [FlushReport] = []
            for try await r in group { all.append(r) }
            return all
        }
        // Every page written exactly once; no flush saw another's writes as a foreign change.
        #expect(reports.flatMap(\.writtenPages).count == ids.count)
        #expect(reports.flatMap(\.conflicts).isEmpty)
        #expect(lib.inkFiles(url).count == ids.count)
        #expect(try lib.manifestOnDisk(url).pages.map(\.id) == ids)
    }

    @Test func loadReturnsStagedDataBeforeFlush() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        try await pkg.stage(page: p1, data: ink("unsaved"), contentVersion: 1, editGeneration: 1)
        #expect(try await pkg.loadPage(p1) == .ink(ink("unsaved")))
    }
}

@Suite struct AutosaveTests {
    @Test func flushesAfterDebounce() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root,
                                                   autosave: AutosavePolicy(debounce: .milliseconds(50),
                                                                            maxDelay: .milliseconds(300)))
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        try await pkg.stage(page: p1, data: ink("auto"), contentVersion: 1, editGeneration: 1)
        #expect(!lib.exists(url, "ink/\(p1).nibink"))
        var saved = false
        for _ in 0..<100 where !saved {
            try await Task.sleep(for: .milliseconds(20))
            saved = await !pkg.hasUnsavedChanges
        }
        #expect(saved)
        #expect(try lib.read(url, "ink/\(p1).nibink") == ink("auto"))
        try await pkg.close()
        await #expect(throws: StoreError.closed) { _ = try await pkg.addPage() }
    }
}
