import Foundation
import CoreGraphics
import NibFormat
import Testing
@testable import NibStore

/// Free-space checks, per-page checksums, versions listing and restore (store side).
@Suite struct StoreReliabilityTests {
    // MARK: Checksums

    @Test func checksumFieldIsOptionalAndRoundTrips() throws {
        let plain = try NibJSON.encode(Page(id: PageID("P")))
        #expect(!String(decoding: plain, as: UTF8.self).contains("inkSHA256"))
        let hashed = Page(id: PageID("P"), inkSHA256: "ab12")
        let back = try NibJSON.decode(Page.self, from: NibJSON.encode(hashed))
        #expect(back.inkSHA256 == "ab12")
        // A wrong type from another writer is ignored, never a decoding failure.
        let odd = #"{"id":"P","inkSHA256":7}"#
        #expect(try NibJSON.decode(Page.self, from: Data(odd.utf8)).inkSHA256 == nil)
        #expect(!PageChecksum.isMismatch(expected: nil, actual: "x"))
        #expect(!PageChecksum.isMismatch(expected: "ABC", actual: "abc"))
        #expect(PageChecksum.isMismatch(expected: "abc", actual: "abd"))
    }

    @Test func closeWritesTheChecksumOfEachInkFile() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Sums", root: lib.root)
        let url = await pkg.url
        let id = await pkg.manifest.pages[0].id
        _ = try await pkg.stage(page: id, data: ink("one"), contentVersion: 1, editGeneration: 1)
        _ = try await pkg.close()
        let page = try lib.manifestOnDisk(url).page(id)
        #expect(page?.inkSHA256 == PageChecksum.sha256(ink("one")))
        #expect(page?.inkSHA256 == PageChecksum.sha256(try lib.read(url, page!.ink)))
    }

    @Test func inkSavedByAutosaveGetsItsChecksumOnClose() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Later", root: lib.root)
        let url = await pkg.url
        let id = await pkg.manifest.pages[0].id
        _ = try await pkg.stage(page: id, data: ink("first"), contentVersion: 1, editGeneration: 1)
        _ = try await pkg.flush()   // first ink: the manifest is written with its checksum
        _ = try await pkg.stage(page: id, data: ink("second"), contentVersion: 1, editGeneration: 2)
        let report = try await pkg.flush()   // within 30 s: ink only, the manifest waits
        #expect(!report.manifestWritten)
        #expect(try lib.manifestOnDisk(url).page(id)?.inkSHA256 == PageChecksum.sha256(ink("first")))
        _ = try await pkg.close()   // nothing staged, but the pending checksum is written
        #expect(try lib.manifestOnDisk(url).page(id)?.inkSHA256 == PageChecksum.sha256(ink("second")))
    }

    @Test func aChangedInkFileIsFlaggedButStillLoads() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Flag", root: lib.root)
        let url = await pkg.url
        let id = await pkg.manifest.pages[0].id
        _ = try await pkg.stage(page: id, data: ink("mine"), contentVersion: 1, editGeneration: 1)
        _ = try await pkg.close()
        let path = try #require(try lib.manifestOnDisk(url).page(id)).ink
        // Written by something else (a partial sync, another app) without a manifest update.
        try lib.foreignWrite(ink("theirs"), url, path)

        let again = try await NotebookPackage.open(url, root: lib.root)
        guard case .ink(let data) = try await again.loadPage(id) else { Issue.record("no ink"); return }
        #expect(data == ink("theirs"))
        #expect(await again.checksumMismatches == [id])
        #expect(await again.pageState(id) == .loaded)
        // The file is never moved or rewritten because of the mismatch.
        #expect(try lib.read(url, path) == ink("theirs"))
        _ = try await again.close()
    }

    @Test func matchingChecksumIsNotFlagged() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Clean", root: lib.root)
        let url = await pkg.url
        let id = await pkg.manifest.pages[0].id
        _ = try await pkg.stage(page: id, data: ink("ok"), contentVersion: 1, editGeneration: 1)
        _ = try await pkg.close()
        let again = try await NotebookPackage.open(url, root: lib.root)
        _ = try await again.loadPage(id)
        #expect(await again.checksumMismatches.isEmpty)
        _ = try await again.close()
    }

    // MARK: Free space

    @Test func pdfImportRefusesWhenStorageIsFull() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Full", root: lib.root)
        let before = await pkg.manifest.pages.count
        let pdf = makePDF([(CGSize(width: 200, height: 300), nil)])
        await #expect(throws: StoreError.storageFull(available: 1_000, needed: Int64(pdf.count) + FreeSpace.reserve)) {
            try await FreeSpace.$simulatedAvailable.withValue(1_000) {
                _ = try await pkg.insertPDF(pdf, at: nil)
            }
        }
        #expect(await pkg.manifest.pages.count == before)
        #expect(!lib.exists(await pkg.url, NotebookPackage.assetPath(for: pdf, ext: "pdf")))
        // With room, the same import works.
        let ids = try await FreeSpace.$simulatedAvailable.withValue(10 * 1_073_741_824) {
            try await pkg.insertPDF(pdf, at: nil)
        }
        #expect(ids.count == 1)
        _ = try await pkg.close()
    }

    @Test func newNotebookFromPDFIsNotCreatedWhenStorageIsFull() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pdf = makePDF([(CGSize(width: 200, height: 300), nil)])
        await #expect(throws: StoreError.self) {
            try await FreeSpace.$simulatedAvailable.withValue(10) {
                _ = try await NotebookPackage.create(fromPDF: pdf, in: lib.root.documents, title: "No Room", root: lib.root)
            }
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: lib.root.documents.path)
        #expect(!names.contains { $0.hasPrefix("No Room") })
    }

    @Test func snapshotIsSkippedWhenStorageIsFullAndTheSaveStillHappens() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let store = SnapshotStore(root: lib.root)
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Snap", root: lib.root)
        let url = await pkg.url
        await #expect(throws: StoreError.self) {
            try await FreeSpace.$simulatedAvailable.withValue(5) {
                _ = try await store.take(url, notebookID: "N", reason: .manual)
            }
        }
        #expect(await store.list(notebookID: "N").isEmpty)
        let taken = try await FreeSpace.$simulatedAvailable.withValue(1 << 40) {
            try await store.take(url, notebookID: "N", reason: .manual)
        }
        #expect(taken != nil)
        // The package's own session snapshot fails quietly under the reserve; the ink is saved anyway.
        let id = await pkg.manifest.pages[0].id
        try await FreeSpace.$simulatedAvailable.withValue(5) {
            _ = try await pkg.stage(page: id, data: ink("kept"), contentVersion: 1, editGeneration: 1)
            _ = try await pkg.flush()
        }
        #expect(try lib.read(url, try #require(await pkg.manifest.page(id)).ink) == ink("kept"))
        _ = try await pkg.close()
    }

    @Test func storageFullCheckLetsUnknownSpaceThrough() throws {
        try FreeSpace.$simulatedAvailable.withValue(FreeSpace.reserve + 10) {
            try FreeSpace.check(10, at: URL(filePath: "/nowhere"))
            #expect(throws: StoreError.storageFull(available: FreeSpace.reserve + 10, needed: FreeSpace.reserve + 11)) {
                try FreeSpace.check(11, at: URL(filePath: "/nowhere"))
            }
        }
        // The real volume of the temp folder answers with a number.
        #expect(FreeSpace.available(at: FileManager.default.temporaryDirectory.appending(path: "missing/deeper")) != nil)
    }

    // MARK: Safety copies (RecoveryBrowser with the store's guarantees)

    @Test func restoresCheckFreeSpaceAndSkipInkThisBuildCannotWrite() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Bio", root: lib.root)
        let url = await pkg.url
        let notebookID = await pkg.manifest.id
        let id = await pkg.manifest.pages[0].id
        _ = try await pkg.stage(page: id, data: ink("v1"), contentVersion: 1, editGeneration: 1)
        _ = try await pkg.close()
        let snapshot = try #require(try await SnapshotStore(root: lib.root).take(url, notebookID: notebookID, reason: .manual))

        await #expect(throws: StoreError.self) {
            try await FreeSpace.$simulatedAvailable.withValue(1) {
                _ = try await RecoveryBrowser.restore(snapshot, title: "Bio", root: lib.root)
            }
        }
        let restored = try await RecoveryBrowser.restore(snapshot, title: "Bio", root: lib.root)
        #expect(try lib.manifestOnDisk(restored).id != notebookID)
        #expect(try lib.manifestOnDisk(url).id == notebookID)

        _ = NotebookPackage.writeRecovered([(PageID("R1"), ink("lost")), (PageID("R2"), Data("no header".utf8))],
                                           notebookID: notebookID, root: lib.root)
        let group = try #require(RecoveryBrowser.recoveredGroups(root: lib.root).first)
        await #expect(throws: StoreError.self) {
            try await FreeSpace.$simulatedAvailable.withValue(1) {
                _ = try await RecoveryBrowser.restore(group, title: "Bio", root: lib.root)
            }
        }
        // A file that is not a sound `.nibink` is left out.
        let fromPages = try await RecoveryBrowser.restore(group, title: "Bio", root: lib.root)
        let m = try lib.manifestOnDisk(fromPages)
        #expect(m.pages.count == 1)
        #expect(try lib.read(fromPages, m.pages[0].ink) == ink("lost"))
    }

    @Test func quarantinedFilesAreListed() throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let bad = lib.base.appending(path: "bad.nibink")
        try Data("not ink".utf8).write(to: bad)
        _ = try Quarantine.keepCopy(of: bad, notebookID: "NB", support: lib.root.support)
        let files = RecoveryBrowser.quarantinedFiles(root: lib.root)
        #expect(files.count == 1)
        #expect(files.first?.notebookID == "NB")
        #expect(files.first?.bytes == 7)
    }
}

/// The background work scheduler's rules and gate.
@Suite struct WorkSchedulerTests {
    typealias C = WorkScheduler.Conditions

    @Test func policyPausesForPenAndScrollAndBacksOffWhenHot() {
        #expect(WorkScheduler.Policy.isPaused(C(penDown: true)))
        #expect(WorkScheduler.Policy.isPaused(C(scrolling: true)))
        #expect(!WorkScheduler.Policy.isPaused(C()))
        #expect(WorkScheduler.Policy.limit(C()) == 1)
        #expect(WorkScheduler.Policy.limit(C(manyCores: true)) == 2)
        #expect(WorkScheduler.Policy.limit(C(lowPower: true, manyCores: true)) == 1)
        #expect(WorkScheduler.Policy.limit(C(thermal: .serious, manyCores: true)) == 1)
        #expect(WorkScheduler.Policy.spacing(C()) == .zero)
        #expect(WorkScheduler.Policy.spacing(C(thermal: .serious)) == .seconds(1))
        #expect(WorkScheduler.Policy.spacing(C(thermal: .critical)) == .seconds(5))
        #expect(WorkScheduler.Policy.spacing(C(lowPower: true)) == .milliseconds(500))
    }

    @Test func nothingStartsWhileThePenIsDown() async throws {
        let scheduler = WorkScheduler(poll: .milliseconds(5), environment: { (.nominal, false, false) })
        await scheduler.setPenDown(true)
        let ran = Counter()
        let task = Task { try await scheduler.run(.indexing) { await ran.add() } }
        try await Task.sleep(for: .milliseconds(80))
        #expect(await ran.value == 0)
        await scheduler.setPenDown(false)
        try await task.value
        #expect(await ran.value == 1)
        #expect(await scheduler.started[.indexing] == 1)
    }

    @Test func oneItemAtATimeOnASmallDevice() async throws {
        let scheduler = WorkScheduler(poll: .milliseconds(2), environment: { (.nominal, false, false) })
        let peak = Counter()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    try await scheduler.run(.indexing) {
                        await peak.enter()
                        try? await Task.sleep(for: .milliseconds(10))
                        await peak.leave()
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(await peak.peak == 1)
        #expect(await scheduler.runningCount == 0)
    }

    /// A sidebar thumbnail does not wait for background indexing to finish, but it
    /// still waits for the pen.
    @Test func thumbnailsHaveTheirOwnTurns() async throws {
        let scheduler = WorkScheduler(poll: .milliseconds(2), environment: { (.nominal, false, false) })
        let gate = Counter()
        let indexing = Task {
            try await scheduler.run(.indexing) {
                while await gate.value == 0 { try? await Task.sleep(for: .milliseconds(2)) }
            }
        }
        while await scheduler.runningCount == 0 { try await Task.sleep(for: .milliseconds(2)) }
        let thumbs = Counter()
        try await scheduler.run(.thumbnails) { await thumbs.add() }
        #expect(await thumbs.value == 1)
        await scheduler.setPenDown(true)
        let held = Task { try await scheduler.run(.thumbnails) { await thumbs.add() } }
        try await Task.sleep(for: .milliseconds(30))
        #expect(await thumbs.value == 1)
        await scheduler.setPenDown(false)
        try await held.value
        #expect(await thumbs.value == 2)
        await gate.add()
        try await indexing.value
        #expect(await scheduler.runningCount == 0)
    }

    @Test func cancelledWhileWaitingNeverRuns() async throws {
        let scheduler = WorkScheduler(poll: .milliseconds(5), environment: { (.nominal, false, false) })
        await scheduler.setScrolling(true)
        let ran = Counter()
        let task = Task { try await scheduler.run(.recognition) { await ran.add() } }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await ran.value == 0)
        #expect(await scheduler.runningCount == 0)
    }
}

actor Counter {
    var value = 0
    var current = 0
    var peak = 0
    func add() { value += 1 }
    func enter() { current += 1; peak = max(peak, current) }
    func leave() { current -= 1 }
}
