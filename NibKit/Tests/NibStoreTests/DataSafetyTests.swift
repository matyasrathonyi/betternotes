import Foundation
import NibFormat
import Synchronization
import Testing
import NibInkFile
@testable import NibStore

/// Data safety regression tests. Each test is named after the problem it covers; several are probes
/// with the expectations turned around.

/// `PKDrawing().dataRepresentation()` on macOS 27.2 (42 bytes), captured by the header probe.
let realEmptyDrawing = Data(hex: "777264f0010008003a0e080010ffffffffffffffff7f1800421010211a6ea247469cad38cebe9072af71")

extension Data {
    init(hex: String) {
        var bytes: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            bytes.append(UInt8(hex[i..<j], radix: 16)!)
            i = j
        }
        self.init(bytes)
    }
}

/// A notebook with one inked page whose file the test then replaces.
private func inkedNotebook(_ lib: TempLibrary) async throws -> (url: URL, page: PageID, id: String) {
    let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
    let url = await pkg.url
    let page = await pkg.manifest.pages[0].id
    _ = try await pkg.loadPage(page)
    try await pkg.stage(page: page, data: ink("good"), contentVersion: 1, editGeneration: 1)
    try await pkg.close()
    return (url, page, await pkg.manifest.id)
}

private func quarantined(_ lib: TempLibrary, _ notebookID: String) -> [String] {
    let folder = lib.root.quarantine.appending(path: NameRules.sanitize(notebookID))
    return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
}

@Suite struct Finding5DamagedInk {
    @Test func realEmptyDrawingHasTheHeader() {
        #expect(realEmptyDrawing.count == 42)
        #expect(InkFile.hasHeader(realEmptyDrawing))
        #expect(InkFile.damage(of: realEmptyDrawing, validator: InkValidator { _ in 0 }) == nil)
    }

    /// Text and zero-filled files are not page ink (no `NIBI` magic).
    @Test(arguments: [Data("hello garbage bytes, not a drawing".utf8), Data(repeating: 0, count: 4096)])
    func fileWithoutHeaderIsUnreadableQuarantinedAndNeverOverwritten(_ garbage: Data) async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, page, id) = try await inkedNotebook(lib)
        try lib.foreignWrite(garbage, url, "ink/\(page).nibink")

        let pkg = try await NotebookPackage.open(url, root: lib.root)
        await #expect(throws: StoreError.pageUnreadable(page)) { try await pkg.loadPage(page) }
        #expect(await pkg.pageState(page) == .unreadable)
        #expect(await pkg.damage(of: page) == .missingHeader)
        #expect(quarantined(lib, id).count == 1)
        await #expect(throws: StoreError.pageReadOnly(page)) {
            try await pkg.stage(page: page, data: ink("one stroke"), contentVersion: 1, editGeneration: 1)
        }
        try await pkg.close()
        #expect(try lib.read(url, "ink/\(page).nibink") == garbage)
    }

    /// FORMAT.md section 6 rule 7 for `.nibink` pages: a file whose CRC32C does not match, that ends early or that
    /// needs a newer reader is damaged: read-only, a copy in Quarantine, never written over. Fails on the PencilKit
    /// rule (no `wrd` header: `missingHeader` for all three, and a newer file was not told apart).
    @Test(arguments: [DamagedPageInk.flippedByte, .cutShort, .newerReader])
    func damagedNibInkIsReadOnlyQuarantinedAndNeverOverwritten(_ kind: DamagedPageInk) async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, page, id) = try await inkedNotebook(lib)
        let damaged = kind.bytes(from: ink("a page of writing"))
        try lib.foreignWrite(damaged, url, "ink/\(page).nibink")
        let pkg = try await NotebookPackage.open(url, root: lib.root, autosave: fastAutosave,
                                                 inkValidator: .decoding({ d in (try NibInkFile.decode(d).count, nil) }))
        await #expect(throws: StoreError.pageUnreadable(page)) { try await pkg.loadPage(page) }
        #expect(await pkg.damage(of: page) == kind.damage)
        #expect(await pkg.pageState(page) == (kind == .newerReader ? .newerInk : .unreadable))
        #expect(quarantined(lib, id).count == 1)
        await #expect(throws: StoreError.pageReadOnly(page)) {
            try await pkg.stage(page: page, data: ink("over it"), contentVersion: 1, editGeneration: 1)
        }
        try await pkg.close()
        #expect(try lib.read(url, "ink/\(page).nibink") == damaged)
    }

    /// A sound `.nibink` that decodes to zero strokes is a real, writable page (an erased page): the CRC, not the
    /// file's size, says whether bytes were lost.
    @Test func emptyNibInkAndGoodInkStayWritable() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, page, id) = try await inkedNotebook(lib)
        let pkg = try await NotebookPackage.open(url, root: lib.root, inkValidator: InkValidator { _ in 3 })
        #expect(try await pkg.loadPage(page) == .ink(ink("good")))
        try await pkg.close()

        let empty = NibInkFile.encode([])
        try lib.foreignWrite(empty, url, "ink/\(page).nibink")
        let again = try await NotebookPackage.open(url, root: lib.root,
                                                   inkValidator: .decoding({ d in (try NibInkFile.decode(d).count, nil) }))
        #expect(try await again.loadPage(page) == .ink(empty))
        #expect(await again.pageState(page) == .loaded)
        #expect(quarantined(lib, id).isEmpty)
        try await again.stage(page: page, data: ink("new"), contentVersion: 1, editGeneration: 1)
        try await again.close()
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("new"))
    }

    @Test func validatorErrorIsUnreadable() async throws {
        struct Bad: Error {}
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, page, _) = try await inkedNotebook(lib)
        let pkg = try await NotebookPackage.open(url, root: lib.root, inkValidator: InkValidator { _ in throw Bad() })
        await #expect(throws: StoreError.pageUnreadable(page)) { try await pkg.loadPage(page) }
        if case .undecodable = await pkg.damage(of: page) {} else { Issue.record("expected undecodable") }
    }
}

/// Ways a page's `.nibink` file can be damaged on disk.
enum DamagedPageInk: CaseIterable, Sendable, CustomTestStringConvertible {
    /// One byte of the compressed body changed (bit rot, a bad sync).
    case flippedByte
    /// The last 10 bytes are gone (a copy cut short).
    case cutShort
    /// A file from a newer Nib (`minReaderVersion` 9).
    case newerReader

    func bytes(from good: Data) -> Data {
        var d = good
        switch self {
        case .flippedByte: d[d.count / 2] ^= 0x5A
        case .cutShort: d = Data(d.dropLast(10))
        case .newerReader: d[5] = 9
        }
        return d
    }

    var damage: InkDamage {
        switch self {
        case .flippedByte: .checksum
        case .cutShort: .truncated
        case .newerReader: .newerVersion(9)
        }
    }

    var testDescription: String { "\(self)" }
}

/// Collects a package's status updates in the background.
final class StatusLog: Sendable {
    private final class Store: Sendable { let states = Mutex<[SaveStatus]>([]) }
    private let store = Store()
    private let task: Mutex<Task<Void, Never>?> = Mutex(nil)

    init(_ pkg: NotebookPackage) {
        let store = self.store
        let t = Task {
            for await s in pkg.statusUpdates { store.states.withLock { $0.append(s) } }
        }
        task.withLock { $0 = t }
    }

    var all: [SaveStatus] { store.states.withLock { $0 } }
    func contains(_ match: @Sendable (SaveStatus.State) -> Bool) -> Bool { all.contains { match($0.state) } }
    func stop() { task.withLock { $0?.cancel() } }
}

let fastAutosave = AutosavePolicy(debounce: .milliseconds(50), maxDelay: .milliseconds(200),
                                  retryDelays: [.milliseconds(100), .milliseconds(200)])

@Suite struct Finding2AutosaveRetry {
    /// Review probe `autosaveIsNotRetriedAfterAFailure`, turned around.
    @Test func failedAutosaveIsRetriedAndReported() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let faults = FaultInjector(failFromWrite: 2) // write 1 = create's manifest
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root,
                                                   io: PackageIO(faults: faults), autosave: fastAutosave)
        let log = StatusLog(pkg); defer { log.stop() }
        let url = await pkg.url
        let page = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(page)
        try await pkg.stage(page: page, data: ink("one"), contentVersion: 1, editGeneration: 1)

        #expect(await eventually { log.contains { if case .failed(_, retrying: true) = $0 { true } else { false } } })
        #expect(await pkg.lastSaveError != nil)
        #expect(await pkg.saveStatus.needsAttention)
        faults.disarm() // disk space came back
        #expect(await eventually { lib.exists(url, "ink/\(page).nibink") })
        #expect(await eventually { log.all.last?.state == .saved })
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("one"))
        #expect(await pkg.hasUnsavedChanges == false)
        #expect(await pkg.lastSaveError == nil)
        try await pkg.close()
    }

    @Test func failedManualFlushAlsoSchedulesARetry() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let faults = FaultInjector(failFromWrite: 2)
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root,
                                                   io: PackageIO(faults: faults),
                                                   autosave: AutosavePolicy(debounce: .seconds(60), maxDelay: .seconds(60),
                                                                            retryDelays: [.milliseconds(100)]))
        let url = await pkg.url
        let page = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(page)
        try await pkg.stage(page: page, data: ink("one"), contentVersion: 1, editGeneration: 1)
        await #expect(throws: StoreError.self) { try await pkg.flush() }
        #expect(await pkg.saveStatus.state == .failed(.faultInjected("\(page).nibink"), retrying: true))
        faults.disarm()
        #expect(await eventually { lib.exists(url, "ink/\(page).nibink") })
        try await pkg.close()
    }

    @Test func statusGoesPendingSavingSaved() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root, autosave: fastAutosave)
        let log = StatusLog(pkg); defer { log.stop() }
        let page = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(page)
        try await pkg.stage(page: page, data: ink("one"), contentVersion: 1, editGeneration: 1)
        #expect(await pkg.saveStatus.state == .pending)
        #expect(await eventually { log.all.last?.state == .saved })
        #expect(log.contains { $0 == .saving })
        try await pkg.close()
        #expect(await pkg.saveStatus.state == .closed)
    }
}

/// `eventually` for conditions that need an actor hop.
func eventuallyAsync(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<150 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
}

/// Occupies a package's serial IO queue so the next coordinated write waits behind it.
private func blockQueue(_ io: PackageIO, _ lib: TempLibrary, for seconds: Double) -> Task<Void, any Error> {
    Task.detached { try await io.read(lib.base) { _ in Thread.sleep(forTimeInterval: seconds) } }
}

@Suite struct Finding3CloseFlush {
    /// Review probe `stageDuringCloseFlushIsDropped`, turned around.
    @Test func stageAfterCloseBeganIsRefusedAndNothingIsLeftUnsaved() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let io = PackageIO()
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root, io: io)
        let url = await pkg.url
        let page = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(page)
        try await pkg.stage(page: page, data: ink("v1"), contentVersion: 1, editGeneration: 1)
        let blocker = blockQueue(io, lib, for: 0.4)
        try await Task.sleep(for: .milliseconds(50))
        let closing = Task { try await pkg.close() }
        #expect(await eventuallyAsync { await pkg.saveStatus.state == .closing })
        await #expect(throws: StoreError.closing) {
            try await pkg.stage(page: page, data: ink("late"), contentVersion: 1, editGeneration: 2)
        }
        await #expect(throws: StoreError.closing) { try await pkg.addPage() }
        let report = try await closing.value
        try await blocker.value
        #expect(report.isClean)
        #expect(report.writtenPages == [page])
        #expect(await pkg.hasUnsavedChanges == false)
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("v1"))
    }

    /// Edits staged while a flush is running are written by close before it reports success.
    @Test func closeFlushesUntilNothingIsDirty() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let io = PackageIO()
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root, io: io)
        let url = await pkg.url
        let page = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(page)
        try await pkg.stage(page: page, data: ink("v1"), contentVersion: 1, editGeneration: 1)
        let blocker = blockQueue(io, lib, for: 0.3)
        try await Task.sleep(for: .milliseconds(50))
        let flushing = Task { try await pkg.flush() }
        try await Task.sleep(for: .milliseconds(50))
        try await pkg.stage(page: page, data: ink("v2"), contentVersion: 1, editGeneration: 2)
        try await pkg.close()
        _ = try await flushing.value
        try await blocker.value
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("v2"))
    }

    /// Review probe `closeFailureKeepsDataOnlyInMemory`, turned around: the failure is reported with
    /// what is unsaved, a copy is salvaged, and close can be retried.
    @Test func failedCloseReportsSalvagesAndCanBeRetried() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let faults = FaultInjector(failFromWrite: 2)
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root,
                                                   io: PackageIO(faults: faults), autosave: .standard)
        let url = await pkg.url
        let page = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(page)
        try await pkg.stage(page: page, data: ink("x"), contentVersion: 1, editGeneration: 1)

        var failure: CloseFailure?
        do { try await pkg.close(attempts: 2) } catch let f as CloseFailure { failure = f }
        let report = try #require(failure).report
        #expect(report.attempts == 2)
        #expect(report.unsavedPages == [page])
        #expect(report.lastError == .faultInjected("\(page).nibink"))
        #expect(report.salvaged.count == 1)
        #expect(try Data(contentsOf: report.salvaged[0]) == ink("x"))
        #expect(report.salvaged[0].deletingLastPathComponent().deletingLastPathComponent() == lib.root.recovered)
        #expect(await pkg.hasUnsavedChanges)
        #expect(await pkg.saveStatus.state == .closing)
        await #expect(throws: StoreError.closing) {
            try await pkg.stage(page: page, data: ink("y"), contentVersion: 1, editGeneration: 2)
        }

        faults.disarm()
        let retry = try await pkg.close()
        #expect(retry.isClean)
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("x"))
        #expect(await pkg.saveStatus.state == .closed)
    }

    @Test func cancelCloseResumesEditingAndDiscardSalvages() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let faults = FaultInjector(failFromWrite: 2)
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root,
                                                   io: PackageIO(faults: faults))
        let url = await pkg.url
        let page = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(page)
        try await pkg.stage(page: page, data: ink("x"), contentVersion: 1, editGeneration: 1)
        await #expect(throws: CloseFailure.self) { try await pkg.close(attempts: 1) }
        await pkg.cancelClose()
        try await pkg.stage(page: page, data: ink("y"), contentVersion: 1, editGeneration: 2)
        await #expect(throws: CloseFailure.self) { try await pkg.close(attempts: 1) }
        let salvaged = await pkg.discardAndClose()
        #expect(salvaged.isEmpty) // generation 2 was already salvaged by the failed close
        #expect(await pkg.saveStatus.state == .closed)
        #expect(!lib.exists(url, "ink/\(page).nibink"))
        let recovered = lib.root.recovered.appending(path: NameRules.sanitize(await pkg.manifest.id))
        let files = try FileManager.default.contentsOfDirectory(atPath: recovered.path).sorted()
        #expect(files.count == 2)
    }
}

@Suite struct Finding4KeepAlive {
    /// Review probe `droppedPackageLosesStagedInk`, turned around.
    @Test func droppedPackageStillSavesItsStagedInk() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        var pkg: NotebookPackage? = try await NotebookPackage.create(
            in: lib.root.documents, title: "A", root: lib.root,
            autosave: AutosavePolicy(debounce: .milliseconds(100), maxDelay: .milliseconds(300)))
        let url = await pkg!.url
        let page = await pkg!.manifest.pages[0].id
        _ = try await pkg!.loadPage(page)
        try await pkg!.stage(page: page, data: ink("unsaved"), contentVersion: 1, editGeneration: 1)
        weak let weakPkg = pkg
        pkg = nil
        #expect(await eventually { lib.exists(url, "ink/\(page).nibink") })
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("unsaved"))
        // Once saved, nothing keeps it alive any more.
        #expect(await eventually { weakPkg == nil })
    }

    @Test func droppedPackageWithoutAutosaveSalvagesToRecovered() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        var pkg: NotebookPackage? = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let id = await pkg!.manifest.id
        let page = await pkg!.manifest.pages[0].id
        _ = try await pkg!.loadPage(page)
        try await pkg!.stage(page: page, data: ink("unsaved"), contentVersion: 1, editGeneration: 1)
        pkg = nil
        let file = lib.root.recovered.appending(path: NameRules.sanitize(id)).appending(path: "\(page).nibink")
        #expect(await eventually { FileManager.default.fileExists(atPath: file.path) })
        #expect(try Data(contentsOf: file) == ink("unsaved"))
    }
}

@Suite(.serialized) struct Finding6MovedOrDeleted {
    /// Review probe `flushAfterMoveRecreatesGhostAtOldPath`, turned around.
    @Test func renameWhileOpenFollowsTheMoveAndLeavesNoGhost() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Bio", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        try await pkg.stage(page: p1, data: ink("v1"), contentVersion: 1, editGeneration: 1)
        try await pkg.flush()
        let p2 = try await pkg.addPage()
        try await pkg.flush()

        let moved = lib.root.documents.appending(path: "Renamed.nibnote", directoryHint: .isDirectory)
        try await LibraryScanner(root: lib.root).rename(url, to: "Renamed")
        #expect(await eventuallyAsync { await pkg.url.standardizedFileURL.path == moved.standardizedFileURL.path })
        #expect(await pkg.saveStatus.url.lastPathComponent == "Renamed.nibnote")

        try await pkg.stage(page: p1, data: ink("v2"), contentVersion: 1, editGeneration: 2)
        _ = try await pkg.loadPage(p2)
        try await pkg.stage(page: p2, data: ink("p2"), contentVersion: 1, editGeneration: 3)
        let report = try await pkg.flush()
        #expect(report.conflicts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(try lib.read(moved, "ink/\(p1).nibink") == ink("v2"))
        #expect(try lib.read(moved, "ink/\(p2).nibink") == ink("p2"))
        let names = try await LibraryScanner(root: lib.root).scan().filter { $0.kind == .notebook }.map(\.displayName)
        #expect(names == ["Renamed"])
        try await pkg.close()
    }

    /// Without a presenter message (an uncoordinated move), writes are refused instead of recreating
    /// the old folder, the status says so, and saving resumes after `didMove(to:)`.
    @Test func missingPackageIsNeverRecreated() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Bio", root: lib.root,
                                                   attachPresenter: false)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        let elsewhere = lib.base.appending(path: "Elsewhere.nibnote", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: url, to: elsewhere)

        try await pkg.stage(page: p1, data: ink("v1"), contentVersion: 1, editGeneration: 1)
        await #expect(throws: StoreError.packageMissing("Bio.nibnote")) { try await pkg.flush() }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(await pkg.saveStatus.state == .packageMissing)
        #expect(await pkg.saveStatus.needsAttention)
        #expect(await pkg.hasUnsavedChanges)

        await pkg.didMove(to: elsewhere)
        try await pkg.flush()
        #expect(try lib.read(elsewhere, "ink/\(p1).nibink") == ink("v1"))
        #expect(await pkg.saveStatus.state == .saved)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try await pkg.close()
    }

    @Test func deletionWhileOpenSalvagesUnsavedPages() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Bio", root: lib.root)
        let url = await pkg.url
        let id = await pkg.manifest.id
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        try await pkg.stage(page: p1, data: ink("unsaved"), contentVersion: 1, editGeneration: 1)

        // Another process deletes the package with a coordinated delete.
        try await PackageIO(label: "deleter").write(url, options: .forDeleting) { u in
            try FileManager.default.removeItem(at: u)
        }
        let file = lib.root.recovered.appending(path: NameRules.sanitize(id)).appending(path: "\(p1).nibink")
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try Data(contentsOf: file) == ink("unsaved"))
        #expect(await eventuallyAsync { await pkg.saveStatus.state == .packageMissing })
        await #expect(throws: CloseFailure.self) { try await pkg.close(attempts: 1) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        await pkg.discardAndClose()
    }

    /// Another process reads the package: the presenter is asked to save first, and the reader sees the ink.
    @Test func foreignReadGetsStagedInkFirst() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Bio", root: lib.root)
        let url = await pkg.url
        let p1 = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(p1)
        try await pkg.stage(page: p1, data: ink("staged"), contentVersion: 1, editGeneration: 1)
        let seen = try await PackageIO(label: "reader").read(url, timeout: .seconds(20)) { u in
            try? Data(contentsOf: u.appending(path: "ink/\(p1).nibink"))
        }
        #expect(seen == ink("staged"))
        #expect(await pkg.hasUnsavedChanges == false)
        try await pkg.close()
    }
}

@Suite struct Finding9Snapshots {
    @Test func snapshotFailureIsReportedOnceAndTheSaveGoesAhead() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, page, _) = try await inkedNotebook(lib)
        // A file where the Snapshots folder should be: every snapshot fails.
        try Data("x".utf8).write(to: lib.root.snapshots)
        let pkg = try await NotebookPackage.open(url, root: lib.root)
        _ = try await pkg.loadPage(page)
        try await pkg.stage(page: page, data: ink("v2"), contentVersion: 1, editGeneration: 1)
        try await pkg.flush()
        let status = await pkg.saveStatus
        #expect(status.snapshotError != nil)
        #expect(status.state == .saved)
        #expect(try lib.read(url, "ink/\(page).nibink") == ink("v2"))
        try await pkg.close()
    }

    @Test func libraryMaintenancePrunesSnapshotsOnlyAfterGather() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, _, id) = try await inkedNotebook(lib)
        let store = SnapshotStore(root: lib.root)
        let now = Date()
        for i in 0..<8 {
            try await store.take(url, notebookID: id, reason: .manual, now: now.addingTimeInterval(-Double(i) * 10 * 86_400))
        }
        #expect(await store.list(notebookID: id).count == 8)
        let trash = TrashStore(root: lib.root)
        let early = try await LibraryMaintenance.run(gather: .gathering, trash: trash, snapshots: store, now: now)
        #expect(early.prunedSnapshots.isEmpty)
        #expect(await store.list(notebookID: id).count == 8)
        let report = try await LibraryMaintenance.run(gather: .gathered, trash: trash, snapshots: store, now: now)
        #expect(report.prunedSnapshots.count == 3)
        #expect(await store.list(notebookID: id).count == SnapshotPolicy.keepLatest)
    }
}

@Suite struct Finding15TrashClock {
    private func trashed(_ lib: TempLibrary, count: Int, at date: (Int) -> Date) async throws -> [TrashItem] {
        let store = TrashStore(root: lib.root)
        var out: [TrashItem] = []
        for i in 0..<count {
            let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "N\(i)", attachPresenter: false)
            out.append(try await store.trash(await pkg.url, now: date(i)))
        }
        return out
    }

    /// A clock that jumped forward a month used to delete everything at once.
    @Test func purgeIsCappedPerRun() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let realNow = Date.nibNow()
        let items = try await trashed(lib, count: 5) { i in realNow.addingTimeInterval(-Double(i) * 60) }
        let store = TrashStore(root: lib.root)
        let jumped = realNow.addingTimeInterval(31 * 86_400)
        let result = try await store.purge(now: jumped, gather: .gathered)
        #expect(result.purged.count == TrashPolicy.automaticPurgeLimit)
        #expect(result.deferred == 5 - TrashPolicy.automaticPurgeLimit)
        // Oldest first.
        #expect(Set(result.purged.map(\.url)) == Set(items.suffix(3).map(\.url)))
        #expect(try await store.items().count == 2)
    }

    @Test func purgeRefusesWhenAnItemWasTrashedInTheFuture() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let now = Date.nibNow()
        _ = try await trashed(lib, count: 2) { i in
            i == 0 ? now.addingTimeInterval(-40 * 86_400) : now.addingTimeInterval(2 * 86_400)
        }
        let store = TrashStore(root: lib.root)
        let result = try await store.purge(now: now, gather: .gathered)
        #expect(result.refusedClockLooksWrong)
        #expect(result.purged.isEmpty)
        #expect(try await store.items().count == 2)
        let report = try await LibraryMaintenance.run(gather: .gathered, trash: store,
                                                      snapshots: SnapshotStore(root: lib.root), now: now)
        #expect(report.purgeRefusedClockLooksWrong)
    }
}

@Suite struct Finding8Duplicate {
    private func staged(_ lib: TempLibrary) -> [String] {
        let folder = lib.root.support.appending(path: "Staging")
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }
    }

    @Test func duplicateGetsANewIdAndDropsTheBackupManifest() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, page, id) = try await inkedNotebook(lib)
        #expect(lib.exists(url, NibFormat.previousManifestFileName))
        let dest = lib.root.documents.appending(path: "A 2.nibnote", directoryHint: .isDirectory)
        try await NotebookCopy.duplicate(url, to: dest, title: "A 2", root: lib.root)
        let copy = try lib.manifestOnDisk(dest)
        #expect(copy.id != id)
        #expect(copy.title == "A 2")
        #expect(!lib.exists(dest, NibFormat.previousManifestFileName))
        #expect(try lib.read(dest, "ink/\(page).nibink") == ink("good"))
        #expect(staged(lib).isEmpty)
    }

    /// A failed rewrite used to leave a copy with the original's id in the library.
    @Test func failedRewriteLeavesNothingInTheLibrary() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, _, _) = try await inkedNotebook(lib)
        let dest = lib.root.documents.appending(path: "A 2.nibnote", directoryHint: .isDirectory)
        let io = PackageIO(faults: FaultInjector(failFromWrite: 1))
        await #expect(throws: StoreError.faultInjected(NibFormat.manifestFileName)) {
            try await NotebookCopy.duplicate(url, to: dest, title: "A 2", root: lib.root, io: io)
        }
        #expect(!FileManager.default.fileExists(atPath: dest.path))
        #expect(staged(lib).isEmpty)
        let names = try await LibraryScanner(root: lib.root).scan().filter { $0.kind == .notebook }.map(\.displayName)
        #expect(names == ["A"])
    }

    @Test func unreadableManifestLeavesNothingInTheLibrary() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, _, _) = try await inkedNotebook(lib)
        try lib.foreignWrite(Data("{not json".utf8), url, NibFormat.manifestFileName)
        let dest = lib.root.documents.appending(path: "A 2.nibnote", directoryHint: .isDirectory)
        await #expect(throws: (any Error).self) {
            try await NotebookCopy.duplicate(url, to: dest, title: "A 2", root: lib.root)
        }
        #expect(!FileManager.default.fileExists(atPath: dest.path))
        #expect(staged(lib).isEmpty)
    }
}

@Suite struct Finding10ConfirmRecovery {
    @Test func confirmedRecoveryIsSavedAfterASnapshot() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, page, id) = try await inkedNotebook(lib)
        try lib.foreignWrite(Data("{not json".utf8), url, NibFormat.manifestFileName)
        let pkg = try await NotebookPackage.open(url, root: lib.root, autosave: fastAutosave)
        #expect(await pkg.saveStatus.state == .readOnly(.recoveredManifest))
        await #expect(throws: StoreError.readOnly(.recoveredManifest)) {
            try await pkg.stage(page: page, data: ink("x"), contentVersion: 1, editGeneration: 1)
        }
        await pkg.confirmRecovery()
        #expect(await pkg.isReadOnly == false)
        #expect(await eventuallyAsync { await pkg.saveStatus.state == .saved })
        #expect(try lib.manifestOnDisk(url).pages.map(\.id) == [page])
        // The snapshot kept the broken manifest as it was.
        let snaps = await SnapshotStore(root: lib.root).list(notebookID: id)
        #expect(snaps.count == 1)
        #expect(try Data(contentsOf: snaps[0].package.appending(path: NibFormat.manifestFileName)) == Data("{not json".utf8))
        try await pkg.close()
    }
}
