import Foundation
import NibFormat
import Synchronization
import Testing
@testable import NibStore

/// Reopening a notebook while an earlier close of the same notebook is still running:
/// two `NotebookPackage` handles on one package. Each test forces one interleaving of the closing handle (`old`, with an
/// unsaved stroke) and the new one (`new`) and records what the new handle shows and what reaches the disk.
///
/// The closing handle's flush is held between its start and its coordinated write by a deferred encode that waits for
/// `release()` (`EncodeGate`): that is the window in which the old handle's own file presenter does not save on request
/// (`saveForPresenter` skips while a flush runs), so a read by the new handle goes through before the write.
@Suite(.serialized) struct ReopenDuringCloseTests {
    /// Holds a deferred encode until released (at most 10 s, so a failing test cannot hang the suite). The wait occupies
    /// one pool thread for a few milliseconds; nothing in the test waits for that thread.
    final class EncodeGate: Sendable {
        private let state = Mutex<(started: Bool, released: Bool)>((false, false))
        let started: AsyncStream<Void>
        private let startedContinuation: AsyncStream<Void>.Continuation

        init() { (started, startedContinuation) = AsyncStream.makeStream(of: Void.self) }

        func encode(_ data: Data) -> @Sendable () -> Data {
            { [self] in
                state.withLock { $0.started = true }
                startedContinuation.yield()
                let end = Date().addingTimeInterval(10)
                while !state.withLock({ $0.released }), Date() < end { usleep(500) }
                return data
            }
        }

        func waitStarted() async {
            for await _ in started { return }
        }

        func release() { state.withLock { $0.released = true } }
    }

    /// A saved notebook with two pages; page 0 holds `ink("first")`. Returns the package URL and the page ids.
    private func notebook(_ lib: TempLibrary) async throws -> (url: URL, p0: PageID, p1: PageID) {
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Race", root: lib.root, attachPresenter: false)
        let p1 = try await pkg.addPage()
        let p0 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p0)
        try await pkg.stage(page: p0, data: ink("first"), contentVersion: 1, editGeneration: 1)
        try await pkg.close()
        return (await pkg.url, p0, p1)
    }

    private func label(_ page: LoadedPage) -> String? {
        if case .ink(let d) = page { return inkLabel(d) }
        return "blank"
    }

    /// Control: while the old handle is open with an unsaved stroke and no flush running, a new handle's open asks it
    /// (through the old handle's file presenter) to save first, so the new handle reads the stroke.
    @Test func openWhileTheOldHandleHoldsUnsavedInkReadsItThroughThePresenter() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, p0, _) = try await notebook(lib)
        let old = try await NotebookPackage.open(url, root: lib.root)
        _ = try await old.loadPage(p0)
        try await old.stage(page: p0, data: ink("stroke"), contentVersion: 1, editGeneration: 2)

        let new = try await NotebookPackage.open(url, root: lib.root)
        let shown = label(try await new.loadPage(p0))
        let onDisk = inkLabel(try lib.read(url, "ink/\(p0).nibink"))
        print("ReopenDuringClose presenter-save: new shows \(shown ?? "nil"), disk \(onDisk ?? "nil")")
        #expect(shown == "stroke", "the new handle read the page before the old handle saved")
        #expect(onDisk == "stroke")
        try await old.close()
        try await new.close()
    }

    /// The race: the new handle opens and reads the page while the old handle's close is between its start and its
    /// write. The new handle shows the page without the stroke (stale ink on screen); the stroke still reaches the disk.
    /// When the user then draws on that stale page, the save finds the file changed and keeps both: the old handle's
    /// stroke stays the page, the new version becomes a conflict copy next to it. Nothing is lost; the user sees a stale
    /// page and then an extra page.
    @Test func openAndPageReadDuringTheCloseShowStaleInkAndTheNextEditBecomesAConflictCopy() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, p0, _) = try await notebook(lib)
        let old = try await NotebookPackage.open(url, root: lib.root, autosave: .standard)
        _ = try await old.loadPage(p0)
        let gate = EncodeGate()
        try await old.stage(page: p0, contentVersion: 1, editGeneration: 2, encode: gate.encode(ink("stroke")))
        let closing = Task { try await old.close() }
        await gate.waitStarted()

        let new = try await NotebookPackage.open(url, root: lib.root, autosave: .standard)
        let shown = label(try await new.loadPage(p0))
        gate.release()
        _ = try await closing.value

        let onDisk = inkLabel(try lib.read(url, "ink/\(p0).nibink"))
        print("ReopenDuringClose race: new shows \(shown ?? "nil"), disk after close \(onDisk ?? "nil")")
        #expect(shown == "first", "stale: the new handle shows the page without the stroke")
        #expect(onDisk == "stroke", "the closing handle's stroke is on disk")

        // The user draws on the stale page in the new handle.
        try await new.stage(page: p0, data: ink("first+mine"), contentVersion: 1, editGeneration: 1)
        let report = try await new.flush()
        let copy = try #require(report.conflicts.first, "no conflict copy: the stale save overwrote the stroke")
        #expect(inkLabel(try lib.read(url, "ink/\(p0).nibink")) == "stroke", "the stroke was overwritten")
        #expect(inkLabel(try lib.read(url, copy.path)) == "first+mine")
        try await new.close()
        let pages = try lib.manifestOnDisk(url).pages.map(\.ink)
        print("ReopenDuringClose race: pages after the next edit \(pages)")
        #expect(pages.contains("ink/\(p0).nibink") && pages.contains(copy.path))
    }

    /// The other order: the new handle reads the manifest during the close and the page only after the close wrote it.
    /// The page shows the stroke; the next edit saves normally (no conflict copy), the manifest is merged.
    @Test func openDuringTheClosePageReadAfterItShowsTheStroke() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, p0, _) = try await notebook(lib)
        let old = try await NotebookPackage.open(url, root: lib.root, autosave: .standard)
        _ = try await old.loadPage(p0)
        let gate = EncodeGate()
        try await old.stage(page: p0, contentVersion: 1, editGeneration: 2, encode: gate.encode(ink("stroke")))
        let closing = Task { try await old.close() }
        await gate.waitStarted()

        let new = try await NotebookPackage.open(url, root: lib.root, autosave: .standard)
        gate.release()
        _ = try await closing.value
        let shown = label(try await new.loadPage(p0))
        print("ReopenDuringClose manifest-early: new shows \(shown ?? "nil"), mismatch \(await new.checksumMismatches)")
        #expect(shown == "stroke")

        try await new.stage(page: p0, data: ink("stroke+mine"), contentVersion: 1, editGeneration: 1)
        let report = try await new.flush()
        #expect(report.conflicts.isEmpty)
        try await new.close()
        #expect(inkLabel(try lib.read(url, "ink/\(p0).nibink")) == "stroke+mine")
        #expect(try lib.manifestOnDisk(url).pages.count == 2)
    }

    // MARK: The fix: `ClosingPackages`

    /// The same race as above, with the app's rule: the close is registered from its start and the new open waits for
    /// it (`NotebookSession.open`). The new handle shows the stroke and its next edit saves without a conflict copy.
    @Test func anOpenThatWaitsForTheCloseShowsTheStroke() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let gates = ClosingPackages()
        let (url, p0, _) = try await notebook(lib)
        let old = try await NotebookPackage.open(url, root: lib.root, autosave: .standard)
        _ = try await old.loadPage(p0)
        let gate = EncodeGate()
        try await old.stage(page: p0, contentVersion: 1, editGeneration: 2, encode: gate.encode(ink("stroke")))
        let ticket = gates.begin(url)
        let closing = Task { () async throws -> CloseReport in
            defer { gates.end(ticket) }
            return try await old.close()
        }
        await gate.waitStarted()

        let opening = Task { () async throws -> (NotebookPackage, Bool) in
            let waited = await gates.waitUntilClosed(url)
            let t0 = ContinuousClock.now
            let p = try await NotebookPackage.open(url, root: lib.root, autosave: .standard)
            print("ReopenDuringClose gated: open itself took \(ContinuousClock.now - t0)")
            return (p, waited)
        }
        // The open is held while the close's flush is held.
        try await Task.sleep(for: .milliseconds(50))
        #expect(gates.isClosing(url))
        let released = ContinuousClock.now
        gate.release()
        let report = try await closing.value
        print("ReopenDuringClose gated: close done \(ContinuousClock.now - released) after release")
        let (new, waited) = try await opening.value
        print("ReopenDuringClose gated: close attempts \(report.attempts), open \(ContinuousClock.now - released) after release")
        #expect(waited)
        #expect(label(try await new.loadPage(p0)) == "stroke")
        try await new.stage(page: p0, data: ink("stroke+mine"), contentVersion: 1, editGeneration: 1)
        #expect(try await new.flush().conflicts.isEmpty)
        try await new.close()
        #expect(inkLabel(try lib.read(url, "ink/\(p0).nibink")) == "stroke+mine")
        #expect(!gates.isClosing(url))
    }

    /// No close running: the wait returns at once, without waiting, for this path and any other.
    @Test func theGateIsFreeWithoutAClose() async {
        let gates = ClosingPackages()
        let a = URL(filePath: "/tmp/nib-gate/A.nibnote", directoryHint: .isDirectory)
        let b = URL(filePath: "/tmp/nib-gate/B.nibnote")
        #expect(await gates.waitUntilClosed(a) == false)
        let t = gates.begin(b)
        #expect(await gates.waitUntilClosed(a) == false, "a close of another notebook held this open")
        #expect(gates.isClosing(URL(filePath: "/tmp/nib-gate/./B.nibnote/", directoryHint: .isDirectory)),
                "the same package spelled another way is not the same key")
        gates.end(t)
        gates.end(t)
        #expect(!gates.isClosing(b))

        // The no-close check an open pays: a lock and a lookup. A bound that survives a loaded Mac.
        let n = 20_000
        let start = ContinuousClock.now
        for _ in 0..<n { _ = await gates.waitUntilClosed(a) }
        let perCall = (ContinuousClock.now - start) / n
        print("ReopenDuringClose gate fast path: \(perCall) per open")
        #expect(perCall < .microseconds(50))
    }

    /// Two closes of one notebook (a dropped prefetch and an editor's): the open waits for both.
    @Test func anOpenWaitsForEveryCloseOfItsNotebook() async throws {
        let gates = ClosingPackages()
        let url = URL(filePath: "/tmp/nib-gate/C.nibnote", directoryHint: .isDirectory)
        let first = gates.begin(url)
        let second = gates.begin(url)
        let done = Mutex(false)
        let opening = Task {
            await gates.waitUntilClosed(url)
            done.withLock { $0 = true }
        }
        gates.end(first)
        try await Task.sleep(for: .milliseconds(30))
        #expect(!done.withLock { $0 }, "the open went ahead while a close of its notebook still ran")
        gates.end(second)
        await opening.value
        #expect(done.withLock { $0 })
    }

    /// A page the closing handle added is missing from the new handle's page list (stale), and kept on disk when the new
    /// handle writes its manifest (merge).
    @Test func aPageAddedByTheClosingHandleIsMissingFromTheNewHandleButKeptOnDisk() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, p0, _) = try await notebook(lib)
        let old = try await NotebookPackage.open(url, root: lib.root, autosave: .standard)
        let added = try await old.addPage()
        let gate = EncodeGate()
        try await old.stage(page: added, contentVersion: 1, editGeneration: 1, encode: gate.encode(ink("new page")))
        let closing = Task { try await old.close() }
        await gate.waitStarted()

        let new = try await NotebookPackage.open(url, root: lib.root, autosave: .standard)
        let newPages = await new.manifest.pages.map(\.id)
        gate.release()
        _ = try await closing.value
        print("ReopenDuringClose added-page: new lists \(newPages.count) pages, disk \(try lib.manifestOnDisk(url).pages.count)")
        #expect(!newPages.contains(added), "stale page list in the new handle")

        _ = try await new.loadPage(p0)
        try await new.stage(page: p0, data: ink("first+mine"), contentVersion: 1, editGeneration: 1)
        _ = try await new.flush()
        try await new.close()
        let ids = try lib.manifestOnDisk(url).pages.map(\.id)
        #expect(ids.contains(added), "the page the closing handle added was dropped")
        #expect(inkLabel(try lib.read(url, "ink/\(added).nibink")) == "new page")
    }
}
