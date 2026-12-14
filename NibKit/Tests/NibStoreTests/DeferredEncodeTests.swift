import Foundation
import NibFormat
import Synchronization
import Testing
@testable import NibStore

/// A deferred stage holds a producer of the
/// page's bytes, which runs once, when a flush, a read of staged data, or a salvage first needs them.
/// What a crash can lose is unchanged: nothing staged is on disk before a flush, then or now.

/// Counts how often the producers of a test ran.
private final class Calls: Sendable {
    private let n = Mutex(0)
    func hit() { n.withLock { $0 += 1 } }
    var count: Int { n.withLock { $0 } }
}

private func producer(_ calls: Calls, _ data: Data, delay: Double = 0) -> @Sendable () -> Data {
    {
        calls.hit()
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        return data
    }
}

/// A package with one loaded page and no autosave (unless given), the page's ink path and its id.
private func onePage(_ lib: TempLibrary, faults: FaultInjector? = nil,
                     autosave: AutosavePolicy? = nil) async throws -> (NotebookPackage, URL, PageID) {
    let io = faults.map { PackageIO(faults: $0) } ?? PackageIO()
    let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root, io: io,
                                               autosave: autosave)
    let page = await pkg.manifest.pages[0].id
    _ = try await pkg.loadPage(page)
    return (pkg, await pkg.url, page)
}

/// Stages generations `from...to` as deferred producers of `ink("v<gen>")`.
private func stageDeferred(_ pkg: NotebookPackage, _ page: PageID, _ gens: ClosedRange<UInt64>, _ calls: Calls) async throws {
    for g in gens {
        try await pkg.stage(page: page, contentVersion: 1, editGeneration: g, encode: producer(calls, ink("v\(g)")))
    }
}

@Suite struct DeferredEncodeOncePerSave {
    /// (1) N stages of one page, one flush: one encode, the newest content on disk.
    @Test func manyStagesOneFlushEncodeOnce() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, url, page) = try await onePage(lib)
        let calls = Calls()
        try await stageDeferred(pkg, page, 1...12, calls)
        #expect(calls.count == 0)
        let report = try await pkg.flush()
        #expect(report.writtenPages == [page])
        #expect(calls.count == 1)
        #expect(await pkg.inkEncodes == 1)
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("v12"))
        #expect(!(await pkg.hasUnsavedChanges))
        // The manifest's checksum is the newest file's.
        try await pkg.close()
        #expect(try lib.manifestOnDisk(url).page(page)?.inkSHA256 == sha256Hex(ink("v12")))
    }

    /// Stale generations are refused before anything runs; the producer of a refused stage never runs.
    @Test func staleDeferredStageIsRefusedAndNeverEncoded() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, url, page) = try await onePage(lib)
        let calls = Calls(), stale = Calls()
        try await pkg.stage(page: page, contentVersion: 1, editGeneration: 5, encode: producer(calls, ink("v5")))
        let accepted = try await pkg.stage(page: page, contentVersion: 1, editGeneration: 3,
                                           encode: producer(stale, ink("v3")))
        #expect(!accepted)
        _ = try await pkg.flush()
        #expect(stale.count == 0)
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("v5"))
    }

    /// The deferred `stagePage` keeps both halves in one step, like the bytes form.
    @Test func deferredStagePageWritesInkAndObjects() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, url, page) = try await onePage(lib)
        _ = try await pkg.loadObjects(page)
        let calls = Calls()
        let objects = PageObjects.empty(pageId: page, inkPath: "ink/\(page).nibink")
        for g in UInt64(1)...4 {
            try await pkg.stagePage(page, deferredInk: (encode: producer(calls, ink("p\(g)")), contentVersion: 1),
                                    objects: objects, editGeneration: g)
        }
        _ = try await pkg.flush()
        #expect(calls.count == 1)
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("p4"))
        #expect(lib.exists(url, "objects/\(page).json"))
    }
}

@Suite struct DeferredEncodeEveryWriterGetsTheNewest {
    /// (2) close writes the newest staged content, with one encode.
    @Test func closeWritesNewest() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, url, page) = try await onePage(lib)
        let calls = Calls()
        try await stageDeferred(pkg, page, 1...6, calls)
        try await pkg.close()
        #expect(calls.count == 1)
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("v6"))
    }

    /// (2) The app's background flush is a plain `flush()` followed by unregistering the presenter.
    @Test func backgroundStyleFlushWritesNewest() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, url, page) = try await onePage(lib)
        let calls = Calls()
        try await stageDeferred(pkg, page, 1...3, calls)
        _ = try await pkg.flush()
        await pkg.setPresenterRegistered(false)
        #expect(calls.count == 1)
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("v3"))
        try await pkg.close()
    }

    /// (2) Autosave (the real timer path) writes the newest content with one encode per save.
    @Test func autosaveWritesNewest() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let policy = AutosavePolicy(debounce: .milliseconds(300), maxDelay: .seconds(3))
        let (pkg, url, page) = try await onePage(lib, autosave: policy)
        let calls = Calls()
        try await stageDeferred(pkg, page, 1...8, calls)
        #expect(await eventually { (try? lib.read(url, "ink/\(page).nibink")) == ink("v8") })
        #expect(await eventuallyAsync { !(await pkg.hasUnsavedChanges) })
        #expect(calls.count == 1)
        try await pkg.close()
    }

    /// (2) A failed close salvages the newest content to Recovered; discard then has nothing new to copy.
    @Test func failedCloseSalvagesNewest() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let faults = FaultInjector(failFromWrite: 2)
        let (pkg, url, page) = try await onePage(lib, faults: faults)
        let calls = Calls()
        try await stageDeferred(pkg, page, 1...5, calls)
        var failure: CloseFailure?
        do { try await pkg.close(attempts: 1) } catch let f as CloseFailure { failure = f }
        let report = try #require(failure).report
        #expect(report.unsavedPages == [page])
        #expect(report.salvaged.count == 1)
        #expect(try Data(contentsOf: report.salvaged[0]) == ink("v5"))
        // The flush encoded once; salvage reused those bytes.
        #expect(calls.count == 1)
        #expect(await pkg.discardAndClose().isEmpty)
        #expect(!lib.exists(url, "ink/\(page).nibink"))
    }

    /// (2) Salvage of a stage nobody encoded yet (the presenter's deletion path calls `salvage()`).
    @Test func salvageEncodesAStageNotYetEncoded() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, _, page) = try await onePage(lib)
        let calls = Calls()
        try await stageDeferred(pkg, page, 1...4, calls)
        let files = await pkg.salvage()
        #expect(files.count == 1)
        #expect(try Data(contentsOf: files[0]) == ink("v4"))
        #expect(calls.count == 1)
        #expect(await pkg.salvage().isEmpty)
        _ = await pkg.discardAndClose()
    }

    /// (2) A package released with unsaved deferred work (no autosave) salvages it in `deinit`.
    @Test func deinitSalvagesDeferredStage() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        var pkg: NotebookPackage? = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let id = await pkg!.manifest.id
        let page = await pkg!.manifest.pages[0].id
        _ = try await pkg!.loadPage(page)
        let calls = Calls()
        try await stageDeferred(pkg!, page, 1...3, calls)
        pkg = nil
        let file = lib.root.recovered.appending(path: NameRules.sanitize(id)).appending(path: "\(page).nibink")
        #expect(await eventually { FileManager.default.fileExists(atPath: file.path) })
        #expect(try Data(contentsOf: file) == ink("v3"))
        #expect(calls.count == 1)
    }
}

@Suite struct DeferredEncodeReadsAndCrashWindow {
    /// (3) A staged page read back before a flush returns the newest content; the flush reuses those bytes.
    @Test func loadPageBeforeFlushReturnsNewest() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, url, page) = try await onePage(lib)
        let calls = Calls()
        try await stageDeferred(pkg, page, 1...7, calls)
        #expect(try await pkg.loadPage(page) == .ink(ink("v7")))
        #expect(try await pkg.loadPage(page) == .ink(ink("v7")))
        #expect(calls.count == 1)
        _ = try await pkg.flush()
        #expect(calls.count == 1)
        #expect(await pkg.inkEncodes == 1)
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("v7"))
    }

    /// (4) The crash window is as before: after stages and before a flush nothing new is on disk, the
    /// previous ink file and manifest are intact, and nothing was encoded.
    @Test func stagesBeforeAFlushLeaveTheDiskAsItWas() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, url, page) = try await onePage(lib)
        try await pkg.stage(page: page, data: ink("saved"), contentVersion: 1, editGeneration: 1)
        _ = try await pkg.flush()
        let inkBefore = try lib.read(url, "ink/\(page).nibink")
        let manifestBefore = try lib.read(url, NibFormat.manifestFileName)
        let filesBefore = lib.inkFiles(url)
        let calls = Calls()
        try await stageDeferred(pkg, page, 2...9, calls)
        // A crash here loses generations 2 to 9, exactly as when they were staged as bytes.
        #expect(try lib.read(url, "ink/\(page).nibink") == inkBefore)
        #expect(try lib.read(url, NibFormat.manifestFileName) == manifestBefore)
        #expect(lib.inkFiles(url) == filesBefore)
        #expect(calls.count == 0)
        #expect(await pkg.hasUnsavedChanges)
        _ = try await pkg.flush()
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("v9"))
    }

    /// A stage that arrives while the flush encodes stays staged; that flush writes what it encoded, the next
    /// flush writes the newer stage.
    @Test func stageDuringTheEncodeWaitsForTheNextFlush() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, url, page) = try await onePage(lib)
        let calls = Calls()
        try await pkg.stage(page: page, contentVersion: 1, editGeneration: 1,
                            encode: producer(calls, ink("slow"), delay: 0.4))
        let flushing = Task { try await pkg.flush() }
        #expect(await eventually { calls.count == 1 })
        try await pkg.stage(page: page, contentVersion: 1, editGeneration: 2, encode: producer(calls, ink("late")))
        _ = try await flushing.value
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("slow"))
        #expect(await pkg.hasUnsavedChanges)
        _ = try await pkg.flush()
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("late"))
        #expect(calls.count == 2)
        #expect(!(await pkg.hasUnsavedChanges))
    }
}

@Suite struct DeferredEncodeFailure {
    /// A producer that returns no bytes cannot drop the older good staged generation: it is written, and the
    /// flush reports `emptyWrite`.
    @Test func emptyEncodeFallsBackToThePreviousStagedGeneration() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, url, page) = try await onePage(lib)
        let calls = Calls()
        try await pkg.stage(page: page, contentVersion: 1, editGeneration: 1, encode: producer(calls, ink("good")))
        try await pkg.stage(page: page, contentVersion: 1, editGeneration: 2, encode: producer(calls, Data()))
        await #expect(throws: StoreError.emptyWrite("ink/\(page).nibink")) { try await pkg.flush() }
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("good"))
        #expect(!(await pkg.hasUnsavedChanges))
        // Older generations stay refused after the fallback.
        #expect(try await pkg.stage(page: page, data: ink("old"), contentVersion: 1, editGeneration: 2) == false)
        // Reported once.
        #expect(try await pkg.flush() == .empty)
        try await pkg.close()
    }

    /// Bytes staged with the old API are a fallback too.
    @Test func emptyEncodeFallsBackToStagedBytes() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, url, page) = try await onePage(lib)
        try await pkg.stage(page: page, data: ink("bytes"), contentVersion: 1, editGeneration: 1)
        try await pkg.stage(page: page, contentVersion: 1, editGeneration: 2, encode: { Data() })
        await #expect(throws: StoreError.emptyWrite("ink/\(page).nibink")) { try await pkg.flush() }
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("bytes"))
        try await pkg.close()
    }

    /// With nothing older staged, a failed encode leaves the last saved file as it is and is reported.
    @Test func emptyEncodeWithoutFallbackKeepsTheFileOnDisk() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, url, page) = try await onePage(lib)
        try await pkg.stage(page: page, data: ink("saved"), contentVersion: 1, editGeneration: 1)
        _ = try await pkg.flush()
        try await pkg.stage(page: page, contentVersion: 1, editGeneration: 2, encode: { Data() })
        await #expect(throws: StoreError.emptyWrite("ink/\(page).nibink")) { try await pkg.flush() }
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("saved"))
        #expect(!(await pkg.hasUnsavedChanges))
        try await pkg.close()
    }

    /// A failed encode found by a read before any flush: the read returns the fallback and the next flush
    /// reports the failure.
    @Test func emptyEncodeOnLoadReturnsTheFallback() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, url, page) = try await onePage(lib)
        try await pkg.stage(page: page, contentVersion: 1, editGeneration: 1, encode: { ink("good") })
        try await pkg.stage(page: page, contentVersion: 1, editGeneration: 2, encode: { Data() })
        #expect(try await pkg.loadPage(page) == .ink(ink("good")))
        await #expect(throws: StoreError.emptyWrite("ink/\(page).nibink")) { try await pkg.flush() }
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("good"))
        try await pkg.close()
    }

    /// The bytes API still refuses empty data at once, as before.
    @Test func bytesStageStillRefusesEmptyData() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, _, page) = try await onePage(lib)
        await #expect(throws: StoreError.emptyWrite("ink/\(page).nibink")) {
            try await pkg.stage(page: page, data: Data(), contentVersion: 1, editGeneration: 1)
        }
        try await pkg.close()
    }
}

/// Checks on deferred encoding.
@Suite struct DeferredEncodeReviewChecks {
    /// (1) Nonstop writing cannot starve saving: a stage lands during every flush's encode, yet every flush
    /// writes the generation it encoded, so the file on disk advances flush after flush.
    @Test func continuousStagingDuringEncodesStillAdvancesTheFile() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, url, page) = try await onePage(lib)
        let calls = Calls()
        let stagedUpTo = Mutex<UInt64>(1)
        try await pkg.stage(page: page, contentVersion: 1, editGeneration: 1,
                            encode: producer(calls, ink("1"), delay: 0.05))
        let writer = Task {
            var g: UInt64 = 1
            while !Task.isCancelled {
                g += 1
                // Each encode takes 50 ms; a new stroke every 5 ms lands inside every encode.
                try await pkg.stage(page: page, contentVersion: 1, editGeneration: g,
                                    encode: producer(calls, ink("\(g)"), delay: 0.05))
                stagedUpTo.withLock { $0 = g }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        var previous: UInt64 = 0
        for _ in 0..<5 {
            let before = stagedUpTo.withLock { $0 }
            let report = try await pkg.flush()
            let after = stagedUpTo.withLock { $0 }
            #expect(report.writtenPages == [page])
            let onDisk = try lib.read(url, "ink/\(page).nibink")
            let gen = try #require(inkLabel(onDisk).flatMap { UInt64($0) })
            // Written: a generation newer than the last flush's, at least as new as when this flush began.
            #expect(gen > previous)
            #expect(gen >= before)
            // And newer stages did arrive during the flush (the case under test).
            #expect(after > before)
            previous = gen
        }
        writer.cancel()
        _ = try? await writer.value
        #expect(await pkg.hasUnsavedChanges)
        _ = try await pkg.flush()
        try await pkg.close()
    }

    /// (2) An empty encode of one page neither stops other pages from saving nor drops that page's older good
    /// staged generation; the failure is reported after everything else is written.
    @Test func emptyEncodeOfOnePageSavesTheOthersAndKeepsItsOlderGeneration() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, url, a) = try await onePage(lib)
        let b = try await pkg.addPage(after: a)
        let c = try await pkg.addPage(after: b)
        _ = try await pkg.loadPage(b)
        _ = try await pkg.loadPage(c)
        try await pkg.stage(page: a, contentVersion: 1, editGeneration: 1, encode: { ink("a1") })
        try await pkg.stage(page: b, contentVersion: 1, editGeneration: 2, encode: { ink("b-good") })
        try await pkg.stage(page: b, contentVersion: 1, editGeneration: 3, encode: { Data() })
        try await pkg.stage(page: c, data: ink("c-bytes"), contentVersion: 1, editGeneration: 4)
        await #expect(throws: StoreError.emptyWrite("ink/\(b).nibink")) { try await pkg.flush() }
        #expect(try lib.read(url, "ink/\(a).nibink") == ink("a1"))
        #expect(try lib.read(url, "ink/\(b).nibink") == ink("b-good"))
        #expect(try lib.read(url, "ink/\(c).nibink") == ink("c-bytes"))
        #expect(!(await pkg.hasUnsavedChanges))
        try await pkg.close()
        let m = try lib.manifestOnDisk(url)
        #expect(m.page(a)?.inked == true && m.page(b)?.inked == true && m.page(c)?.inked == true)
    }

    /// (3) Every flush somebody waits for (close, the app's background flush, a presenter's save request:
    /// all `flush()`) encodes at user-initiated priority; an autosave encodes at medium, as the session's
    /// save chain encoded before deferred encoding (not lower: a utility encode under load stretched to seconds on the host).
    @Test func encodePriorityFollowsTheFlushReason() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let policy = AutosavePolicy(debounce: .milliseconds(100), maxDelay: .seconds(2))
        let (pkg, url, page) = try await onePage(lib, autosave: policy)
        let seen = Mutex<[TaskPriority]>([])
        func probe(_ tag: String) -> @Sendable () -> Data {
            { seen.withLock { $0.append(Task.currentPriority) }; return ink(tag) }
        }
        // Explicit flush (what the background flush, quit and presenter saves call).
        try await pkg.stage(page: page, contentVersion: 1, editGeneration: 1, encode: probe("explicit"))
        _ = try await pkg.flush()
        // Idle autosave.
        try await pkg.stage(page: page, contentVersion: 1, editGeneration: 2, encode: probe("autosave"))
        #expect(await eventually { (try? lib.read(url, "ink/\(page).nibink")) == ink("autosave") })
        // Close.
        try await pkg.stage(page: page, contentVersion: 1, editGeneration: 3, encode: probe("close"))
        try await pkg.close()
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("close"))
        let order = seen.withLock { $0 }
        #expect(order == [.userInitiated, .medium, .userInitiated], "seen: \(order.map(\.rawValue))")
    }
}
