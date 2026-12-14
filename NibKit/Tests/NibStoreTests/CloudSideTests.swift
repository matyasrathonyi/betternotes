import Foundation
import NibFormat
import Synchronization
import Testing
@testable import NibStore

final class EventLog: Sendable {
    private let events = Mutex<[NotebookPresenter.Event]>([])
    func add(_ e: NotebookPresenter.Event) { events.withLock { $0.append(e) } }
    var all: [NotebookPresenter.Event] { events.withLock { $0 } }
}

/// Waits up to ~3 s for a condition without blocking a thread.
func eventually(_ condition: @Sendable () -> Bool) async -> Bool {
    for _ in 0..<150 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

@Suite(.serialized) struct PresenterTests {
    @Test func foreignCoordinatedWriteInsidePackageIsReported() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let log = EventLog()
        let presenter = NotebookPresenter(url: url, onEvent: { log.add($0) })
        await pkg.attach(presenter)

        // Another writer, with its own coordinator and no presenter.
        let other = PackageIO(label: "other-writer")
        try await other.write(url.appending(path: "ink/x.nibink")) { u in
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("theirs".utf8).write(to: u)
        }
        let seen = await eventually {
            log.all.contains { if case .remoteChange(let u) = $0 { u.lastPathComponent == "x.nibink" } else { false } }
        }
        #expect(seen)
        try await pkg.close()
    }

    @Test func ownWritesDoNotNotifyItself() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let log = EventLog()
        let presenter = NotebookPresenter(url: url, onEvent: { log.add($0) })
        await pkg.attach(presenter)
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        try await pkg.stage(page: p1, data: ink("mine"), contentVersion: 1, editGeneration: 1)
        try await pkg.flush()
        try await Task.sleep(for: .milliseconds(300))
        // Only the flush's own files are checked: macOS can deliver the manifest written by create()
        // (before the presenter existed) late, including its atomic temp name `manifest.json.sb-...`.
        let ownInk = "\(p1).nibink"
        #expect(!log.all.contains { if case .remoteChange(let u) = $0 { u.lastPathComponent.hasPrefix(ownInk) } else { false } })
        try await pkg.close()
    }

    @Test func coordinatedMoveUpdatesPresentedURL() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        let log = EventLog()
        let presenter = NotebookPresenter(url: url, onEvent: { log.add($0) })
        presenter.register()
        defer { presenter.unregister() }
        let dest = lib.root.documents.appending(path: "Moved.nibnote", directoryHint: .isDirectory)
        try await PackageIO(label: "mover").move(from: url, to: dest)
        let moved = await eventually { presenter.presentedItemURL?.lastPathComponent == "Moved.nibnote" }
        #expect(moved)
        #expect(log.all.contains { if case .moved = $0 { true } else { false } })
    }

    @Test func saveRequestRunsTheFlushCallback() async throws {
        let flushed = Mutex(false)
        let presenter = NotebookPresenter(url: URL(filePath: "/tmp/none.nibnote"), onEvent: { _ in },
                                          onSave: { flushed.withLock { $0 = true } })
        let done = Mutex(false)
        presenter.savePresentedItemChanges { error in
            #expect(error == nil)
            done.withLock { $0 = true }
        }
        #expect(await eventually { done.withLock { $0 } })
        #expect(flushed.withLock { $0 })
        let refused = Mutex<(any Error)?>(nil)
        presenter.accommodatePresentedItemEviction { e in refused.withLock { $0 = e } }
        #expect(refused.withLock { $0 } is NotebookPresenter.EvictionRefused)
    }
}

@Suite struct LibraryListingTests {
    let docs = URL(filePath: "/c/Documents", directoryHint: .isDirectory)

    @Test func downloadStates() {
        #expect(DownloadState.from(status: NSMetadataUbiquitousItemDownloadingStatusCurrent, isDownloading: false, hasError: false) == .current)
        #expect(DownloadState.from(status: NSMetadataUbiquitousItemDownloadingStatusDownloaded, isDownloading: false, hasError: false) == .stale)
        #expect(DownloadState.from(status: NSMetadataUbiquitousItemDownloadingStatusNotDownloaded, isDownloading: false, hasError: false) == .notDownloaded)
        #expect(DownloadState.from(status: NSMetadataUbiquitousItemDownloadingStatusNotDownloaded, isDownloading: true, hasError: false) == .downloading)
        #expect(DownloadState.from(status: nil, isDownloading: false, hasError: true) == .error)
    }

    @Test func entriesAndImpliedFolders() {
        let items = [
            MetadataSnapshot(url: docs.appending(path: "A/B/Physics.nibnote"), downloadingStatus: NSMetadataUbiquitousItemDownloadingStatusCurrent),
            MetadataSnapshot(url: docs.appending(path: "Bio.nibnote"), downloadingStatus: NSMetadataUbiquitousItemDownloadingStatusNotDownloaded,
                             hasUnresolvedConflicts: true),
            MetadataSnapshot(url: URL(filePath: "/c/Recently Deleted/Old 1234abcd.nibnote"), downloadingStatus: nil),
            MetadataSnapshot(url: docs.appending(path: "Bio.nibnote/inner.nibnote"), downloadingStatus: nil),
        ]
        let entries = LibraryListing.entries(from: items, documents: docs)
        #expect(entries.map(\.relativePath) == ["A", "A/B", "A/B/Physics.nibnote", "Bio.nibnote"])
        #expect(entries[0].kind == .folder)
        #expect(entries[1].parentPath == "A")
        #expect(entries[2].displayName == "Physics")
        #expect(entries[2].parentPath == "A/B")
        #expect(entries[3].downloadState == .notDownloaded)
        #expect(entries[3].hasConflicts)
    }
}

@Suite struct LaunchPlanTests {
    let url = URL(filePath: "/c")

    @Test func firstLaunchWithICloudPersistsModeAndToken() {
        let r = LaunchPlan.evaluate(saved: nil, availability: .available(url), tokenHash: "t1")
        #expect(r.decision == .useICloud(container: url))
        #expect(r.notice == nil)
        #expect(r.state.storageMode == .iCloud)
        #expect(r.state.tokenHash == "t1")
    }

    @Test func signedOutAfterICloudShowsNoticeAndKeepsMode() {
        let saved = StoreState(storageMode: .iCloud, deviceID: "d", tokenHash: "t1")
        let r = LaunchPlan.evaluate(saved: saved, availability: .signedOut, tokenHash: nil)
        #expect(r.decision == .iCloudUnavailable(.signedOut))
        #expect(r.notice == .iCloudUnavailable(.signedOut))
        #expect(r.state.storageMode == .iCloud)
        #expect(r.state.deviceID == "d")
    }

    @Test func accountChangeIsFlaggedAndNotAdopted() {
        let saved = StoreState(storageMode: .iCloud, deviceID: "d", tokenHash: "t1")
        let r = LaunchPlan.evaluate(saved: saved, availability: .available(url), tokenHash: "t2")
        #expect(r.notice == .accountChanged)
        #expect(r.state.tokenHash == "t1")
    }

    @Test func localBuildAndMigrationOffer() {
        #expect(LaunchPlan.evaluate(saved: nil, availability: .buildHasNoICloud, tokenHash: nil).notice == .buildHasNoICloud)
        let saved = StoreState(storageMode: .local, deviceID: "d")
        #expect(LaunchPlan.evaluate(saved: saved, availability: .available(url), tokenHash: "t").notice == .offerICloudMigration)
    }

    @Test func stateFileRoundTrip() throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let s = StoreState(storageMode: .local, deviceID: "dev", tokenHash: "abc")
        try s.save(to: lib.root.stateFile)
        #expect(StoreState.load(from: lib.root.stateFile) == s)
    }
}

@Suite @MainActor struct LocatorAndMonitorTests {
    @Test func locatorWithFakeICloud() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let container = lib.base.appending(path: "Container", directoryHint: .isDirectory)
        let env = StorageLocator.Environment(tokenData: { Data("token".utf8) }, containerURL: { _ in container })
        let locator = StorageLocator(containerID: "iCloud.test", documents: lib.root.documents,
                                     applicationSupport: lib.base.appending(path: "Support"), environment: env)
        await locator.resolve()
        #expect(locator.root?.mode == .iCloud)
        #expect(locator.root?.documents.path == container.appending(path: "Documents").path)
        #expect(locator.notice == nil)

        // Next launch signed out: no silent switch to a local library.
        let signedOut = StorageLocator(containerID: "iCloud.test", documents: lib.root.documents,
                                       applicationSupport: lib.base.appending(path: "Support"),
                                       environment: .init(tokenData: { nil }, containerURL: { _ in container }))
        await signedOut.resolve()
        #expect(signedOut.root == nil)
        #expect(signedOut.notice == .iCloudUnavailable(.signedOut))
        signedOut.switchToLocal()
        #expect(signedOut.root?.mode == .local)
    }

    @Test func locatorWithoutContainerIsLocal() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let locator = StorageLocator(containerID: "", documents: lib.root.documents,
                                     applicationSupport: lib.base.appending(path: "Support"),
                                     environment: .init(tokenData: { Data("t".utf8) }, containerURL: { _ in nil }))
        await locator.resolve()
        #expect(locator.root?.mode == .local)
        #expect(locator.notice == .buildHasNoICloud)
        #expect(locator.deviceID != nil)
    }

    @Test func monitorLocalMode() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        _ = try await NotebookPackage.create(in: lib.root.documents, title: "One")
        let monitor = LibraryMonitor()
        monitor.start(root: lib.root)
        #expect(await monitor.waitForGather() == .gathered)
        await monitor.refresh()
        #expect(monitor.entries.map(\.displayName) == ["One"])
        monitor.stop()
    }
}

/// Plan C1: remote changes in an open notebook. The package's presenter on local temp folders stands in for
/// another device; `PackageIO(label:)` without a presenter is the other writer.
@Suite(.serialized) struct RemoteChangeStreamTests {
    final class Batches: Sendable {
        private let list = Mutex<[(RemoteChangeBatch, ContinuousClock.Instant)]>([])
        func add(_ b: RemoteChangeBatch) { list.withLock { $0.append((b, .now)) } }
        var all: [RemoteChangeBatch] { list.withLock { $0.map(\.0) } }
        var times: [ContinuousClock.Instant] { list.withLock { $0.map(\.1) } }
    }

    private func watched(_ lib: TempLibrary) async throws -> (NotebookPackage, PageID, Batches, Task<Void, Never>) {
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        try await pkg.stage(page: p1, data: ink("mine"), contentVersion: 1, editGeneration: 1)
        try await pkg.flush()
        // Messages from create() and the flush can arrive late (Mac host): let them settle before watching.
        try await Task.sleep(for: .milliseconds(600))
        await pkg.watchRemoteChanges()
        let batches = Batches()
        let task = Task { for await b in pkg.remoteChanges { batches.add(b) } }
        return (pkg, p1, batches, task)
    }

    @Test func foreignCoordinatedWriteReachesTheStreamOnceAfterTheDelay() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, p1, batches, task) = try await watched(lib)
        let url = await pkg.url
        let path = await pkg.manifest.page(p1)!.ink
        let other = PackageIO(label: "other-device")
        let wrote = ContinuousClock.now
        try await other.write(url.appending(path: path)) { u in try ink("theirs").write(to: u, options: .atomic) }
        #expect(await eventually { !batches.all.isEmpty })
        // Late or repeated presenter messages of the same write are one batch.
        try await Task.sleep(for: .seconds(1.5))
        #expect(batches.all.count == 1)
        #expect(batches.all.first?.actions == [.reloadInk(p1)])
        if let t = batches.times.first { #expect(t - wrote >= NotebookPackage.remoteChangeDelay) }
        task.cancel()
        try await pkg.close()
    }

    @Test func ownWritesDoNotReachTheStream() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, p1, batches, task) = try await watched(lib)
        try await pkg.stage(page: p1, data: ink("mine 2"), contentVersion: 1, editGeneration: 2)
        try await pkg.flush()
        _ = try await pkg.addPage()
        try await pkg.flush()
        try await Task.sleep(for: .seconds(1.5))
        #expect(batches.all.isEmpty)
        task.cancel()
        try await pkg.close()
    }

    @Test func foreignManifestWriteAsksForAManifestReload() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, _, batches, task) = try await watched(lib)
        let url = await pkg.url
        var m = try lib.manifestOnDisk(url)
        m.pages.append(m.makePage())
        let data = try NibJSON.encode(m)
        try await PackageIO(label: "other-device").write(url.appending(path: NibFormat.manifestFileName)) { u in
            try data.write(to: u, options: .atomic)
        }
        #expect(await eventually { batches.all.contains { $0.manifest } })
        #expect(await pkg.reloadManifest())
        #expect(await pkg.manifest.pages.count == 2)
        // Read once: the same file again is not a change.
        #expect(await !pkg.reloadManifest())
        task.cancel()
        try await pkg.close()
    }

    /// Why the UI test's "other device" never reads through a coordinator: a coordinated read by anyone else makes
    /// this package save first (`savePresentedItemChanges`, the presenter contract), so an unsaved edit is on disk
    /// before the other side reads. A coordinated write (what iCloud's download is) does not: the edit stays unsaved
    /// and the next save keeps both versions.
    @Test func aForeignReadSavesFirstAForeignWriteDoesNot() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let slow = AutosavePolicy(debounce: .seconds(60), maxDelay: .seconds(60))
        let a = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root, autosave: slow)
        let pa = await a.manifest.pages[0].id
        _ = try await a.loadPage(pa)
        try await a.stage(page: pa, data: ink("mine"), contentVersion: 1, editGeneration: 1)
        let ua = await a.url
        _ = try await PackageIO(label: "other").read(ua) { u in try? Data(contentsOf: u.appending(path: "manifest.json")) }
        #expect(await eventually { lib.exists(ua, "ink/\(pa).nibink") })
        #expect(await !a.hasUnsavedChanges)
        try await a.close()

        let b = try await NotebookPackage.create(in: lib.root.documents, title: "B", root: lib.root, autosave: slow)
        let pb = await b.manifest.pages[0].id
        _ = try await b.loadPage(pb)
        try await b.stage(page: pb, data: ink("mine"), contentVersion: 1, editGeneration: 1)
        let ub = await b.url
        try await PackageIO(label: "other").write(ub.appending(path: "ink/\(pb).nibink")) { u in
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try ink("theirs").write(to: u)
        }
        #expect(await b.hasUnsavedChanges)
        #expect(inkLabel(try lib.read(ub, "ink/\(pb).nibink")) == "theirs")
        #expect(try await b.flush().conflicts.count == 1)
        try await b.close()
    }

    @Test func nothingIsPublishedWithoutWatching() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        let batches = Batches()
        let task = Task { for await b in pkg.remoteChanges { batches.add(b) } }
        let url = await pkg.url
        let path = await pkg.manifest.page(p1)!.ink
        try await PackageIO(label: "other-device").write(url.appending(path: path)) { u in
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try ink("theirs").write(to: u)
        }
        try await Task.sleep(for: .seconds(1.5))
        #expect(batches.all.isEmpty)
        task.cancel()
        try await pkg.close()
    }
}

/// Plan C1: reading a page again after a remote change, and what later saves compare against.
@Suite struct RemotePageReadTests {
    private func opened(_ lib: TempLibrary) async throws -> (NotebookPackage, PageID, URL, String) {
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root,
                                                   attachPresenter: false)
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        try await pkg.stage(page: p1, data: ink("mine"), contentVersion: 1, editGeneration: 1)
        try await pkg.flush()
        return (pkg, p1, await pkg.url, await pkg.manifest.page(p1)!.ink)
    }

    @Test func readReturnsTheirInkAndAdoptingMakesItTheBase() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, p1, url, path) = try await opened(lib)
        try lib.foreignWrite(ink("theirs"), url, path)
        let read = try #require(await pkg.readRemotePage(p1))
        guard case .ink(let data)? = read.ink?.page else { Issue.record("no ink"); return }
        #expect(inkLabel(data) == "theirs")
        #expect(read.objects == nil)
        #expect(await pkg.adoptRemotePage(read))
        // An edit made on top of their ink saves over it: no conflict page.
        try await pkg.stage(page: p1, data: ink("mine on theirs"), contentVersion: 1, editGeneration: 2)
        let report = try await pkg.flush()
        #expect(report.conflicts.isEmpty)
        #expect(inkLabel(try lib.read(url, path)) == "mine on theirs")
        // Nothing new on disk: nothing to read.
        #expect(await pkg.readRemotePage(p1) == nil)
        try await pkg.close()
    }

    @Test func aReadThatWasNotShownKeepsBothVersions() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, p1, url, path) = try await opened(lib)
        try lib.foreignWrite(ink("theirs"), url, path)
        _ = try #require(await pkg.readRemotePage(p1))
        // The editor did not take it (the page was edited meanwhile): the old base stays.
        try await pkg.stage(page: p1, data: ink("mine 2"), contentVersion: 1, editGeneration: 2)
        let report = try await pkg.flush()
        #expect(report.conflicts.count == 1)
        #expect(inkLabel(try lib.read(url, path)) == "theirs")
        let copy = try #require(report.conflicts.first)
        #expect(inkLabel(try lib.read(url, copy.path)) == "mine 2")
        try await pkg.close()
    }

    @Test func unsavedEditsAreNeverReadOver() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, p1, url, path) = try await opened(lib)
        try await pkg.stage(page: p1, data: ink("unsaved"), contentVersion: 1, editGeneration: 2)
        try lib.foreignWrite(ink("theirs"), url, path)
        #expect(await pkg.readRemotePage(p1) == nil)
        // A read taken before a stage cannot be adopted after it.
        try await pkg.flush()  // conflict: both kept
        try lib.foreignWrite(ink("theirs 2"), url, path)
        let read = try #require(await pkg.readRemotePage(p1))
        try await pkg.stage(page: p1, data: ink("later"), contentVersion: 1, editGeneration: 3)
        #expect(await !pkg.adoptRemotePage(read))
        try await pkg.close()
    }

    @Test func manifestReloadWaitsForUnsavedWork() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, _, url, _) = try await opened(lib)
        var m = try lib.manifestOnDisk(url)
        m.title = "Renamed elsewhere"
        try lib.foreignWrite(try NibJSON.encode(m), url, NibFormat.manifestFileName)
        _ = try await pkg.addPage()
        #expect(await !pkg.reloadManifest())
        // The save merges it instead.
        let report = try await pkg.flush()
        #expect(report.mergedRemoteManifest)
        #expect(await pkg.manifest.title == "Renamed elsewhere")
        try await pkg.close()
    }

    @Test func manifestReloadKeepsChecksumsNotWrittenYet() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, p1, url, _) = try await opened(lib)
        // The second ink save within 30 s leaves its checksum in memory only.
        try await pkg.stage(page: p1, data: ink("mine 2"), contentVersion: 1, editGeneration: 2)
        try await pkg.flush()
        var m = try lib.manifestOnDisk(url)
        #expect(m.page(p1)?.inkSHA256 == sha256Hex(ink("mine")))
        m.title = "Renamed elsewhere"
        try lib.foreignWrite(try NibJSON.encode(m), url, NibFormat.manifestFileName)
        #expect(await pkg.reloadManifest())
        #expect(await pkg.manifest.title == "Renamed elsewhere")
        #expect(await pkg.manifest.page(p1)?.inkSHA256 == sha256Hex(ink("mine 2")))
        try await pkg.close()
        #expect(try lib.manifestOnDisk(url).page(p1)?.inkSHA256 == sha256Hex(ink("mine 2")))
    }

    @Test func aManifestReadIsNotTakenAfterAnEditOrASave() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, _, url, _) = try await opened(lib)
        var m = try lib.manifestOnDisk(url)
        m.title = "Renamed elsewhere"
        try lib.foreignWrite(try NibJSON.encode(m), url, NibFormat.manifestFileName)
        // A page list edit after the read: refused, the save merges it.
        let read = try #require(await pkg.readRemoteManifest())
        let added = try await pkg.addPage()
        #expect(await pkg.adoptRemoteManifest(read) == nil)
        // That save wrote a merged manifest: the old read is refused even with nothing unsaved now.
        #expect(try await pkg.flush().mergedRemoteManifest)
        #expect(await !pkg.hasUnsavedChanges)
        #expect(await pkg.adoptRemoteManifest(read) == nil)
        #expect(await pkg.manifest.title == "Renamed elsewhere")
        #expect(await pkg.manifest.page(added) != nil)
        try await pkg.close()
    }

    @Test func showingAPageFromElsewhereLeavesNothingUnsaved() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root,
                                                   attachPresenter: false)
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)  // blank: no ink file, `inked` false
        let url = await pkg.url
        let path = await pkg.manifest.page(p1)!.ink
        try lib.foreignWrite(ink("theirs"), url, path)
        let read = try #require(await pkg.readRemotePage(p1))
        #expect(await pkg.adoptRemotePage(read))
        #expect(await pkg.manifest.page(p1)?.inked == true)
        // A reload never writes: no manifest save is pending.
        #expect(await !pkg.hasUnsavedChanges)
        try await pkg.close()
    }

    @Test func manifestReloadDropsPagesRemovedElsewhere() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (pkg, p1, url, _) = try await opened(lib)
        let p2 = try await pkg.addPage()
        try await pkg.flush()
        var m = try lib.manifestOnDisk(url)
        m.pages.removeAll { $0.id == p2 }
        try lib.foreignWrite(try NibJSON.encode(m), url, NibFormat.manifestFileName)
        #expect(await pkg.reloadManifest())
        #expect(await pkg.manifest.pages.map(\.id) == [p1])
        #expect(await pkg.pageState(p2) == .notLoaded)
        try await pkg.close()
    }
}
