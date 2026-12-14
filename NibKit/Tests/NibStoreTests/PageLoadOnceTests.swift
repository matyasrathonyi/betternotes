import CryptoKit
import Foundation
import NibFormat
import Synchronization
import Testing
import NibInkFile
@testable import NibStore

// Read and decode a page once: the validator's decode is handed
// back with the bytes it decoded (`loadPageDecoded`), and ink plus objects come from one coordinated read
// (`loadPageContent`) with the same states, baselines, quarantine copies and staged-first rule as `loadPage`
// followed by `loadObjects`.

/// Counts validator calls; the payload is the exact `Data` the validator was given.
final class CountingValidator: Sendable {
    let calls = Mutex(0)
    let strokes: Int
    init(strokes: Int = 2) { self.strokes = strokes }
    var count: Int { calls.withLock { $0 } }
    var validator: InkValidator {
        InkValidator.decoding({ [self] data in
            calls.withLock { $0 += 1 }
            return (strokes, data)
        })
    }
}

/// Counts coordinated reads of a package or of anything inside it (a presenter on the package folder is asked
/// to relinquish for each; the package's own coordinators are created without it in these tests).
final class ReadCounter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let reads = Mutex(0)
    init(_ url: URL) {
        presentedItemURL = url
        super.init()
        NSFileCoordinator.addFilePresenter(self)
    }
    func stop() { NSFileCoordinator.removeFilePresenter(self) }
    var count: Int { reads.withLock { $0 } }
    func relinquishPresentedItem(toReader reader: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
        reads.withLock { $0 += 1 }
        reader(nil)
    }
}

/// A notebook with one page: ink and objects written as the app writes them, then closed.
private func notebook(_ lib: TempLibrary, objects: Bool = true) async throws -> (url: URL, page: PageID, id: String) {
    let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "P1", root: lib.root, attachPresenter: false)
    let page = await pkg.manifest.pages[0].id
    _ = try await pkg.loadPage(page)
    _ = try await pkg.loadObjects(page)
    try await pkg.stage(page: page, data: ink("good page"), contentVersion: 1, editGeneration: 1)
    if objects {
        let o = PageObjects.empty(pageId: page, inkPath: await pkg.manifest.pages[0].ink)
        try await pkg.stageObjects(page: page, objects: o, editGeneration: 1)
    }
    try await pkg.close()
    return (await pkg.url, page, await pkg.manifest.id)
}

private func quarantineCount(_ lib: TempLibrary, _ notebookID: String) -> Int {
    let folder = lib.root.quarantine.appending(path: NameRules.sanitize(notebookID))
    return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).count
}

/// Everything a load leaves behind that the editor or a later save can see.
private struct Observation: Equatable {
    var ink: String
    var objects: String
    var pageState: PageState
    var objectsState: ObjectsState
    var damage: InkDamage?
    var mismatch: Bool
    var quarantined: Int
}

private func describe<T>(_ r: Result<T, any Error>) -> String {
    switch r {
    case .success(let o as PageObjects): "ok objects \(o.pageId) layers \(o.layers.count) \(o.access())"
    case .success(let v): "ok \(v)"
    case .failure(let e): "error \(e)"
    }
}

private func observe(_ pkg: NotebookPackage, _ page: PageID, _ lib: TempLibrary, _ id: String,
                     ink: Result<LoadedPage, any Error>, objects: Result<PageObjects, any Error>,
                     objectsState: ObjectsState) async -> Observation {
    Observation(ink: describe(ink), objects: describe(objects), pageState: await pkg.pageState(page),
                objectsState: objectsState, damage: await pkg.damage(of: page),
                mismatch: await pkg.checksumMismatches.contains(page), quarantined: quarantineCount(lib, id))
}

/// The editor's two reads before P1: objects, its state, then the ink.
private func oldPath(_ pkg: NotebookPackage, _ page: PageID, _ lib: TempLibrary, _ id: String) async -> Observation {
    var objects: Result<PageObjects, any Error>
    do { objects = .success(try await pkg.loadObjects(page)) } catch { objects = .failure(error) }
    let state = await pkg.objectsState(page)
    var ink: Result<LoadedPage, any Error>
    do { ink = .success(try await pkg.loadPage(page)) } catch { ink = .failure(error) }
    return await observe(pkg, page, lib, id, ink: ink, objects: objects, objectsState: state)
}

private func newPath(_ pkg: NotebookPackage, _ page: PageID, _ lib: TempLibrary, _ id: String) async throws -> Observation {
    let c = try await pkg.loadPageContent(page)
    return await observe(pkg, page, lib, id, ink: c.ink.map(\.page), objects: c.objects, objectsState: c.objectsState)
}

/// Each case damages or removes files of a fresh notebook in its own library.
enum Scenario: String, CaseIterable, Sendable {
    case sound, noObjectsFile, blankPage, inkMissingHeader, inkBadChecksum, inkEmptyFile, inkValidatorThrows,
         inkPlaceholder, inkMissingWhileInked, objectsBadJSON, objectsEmptyFile, objectsPlaceholder, objectsPointerMissing,
         bothDamaged, checksumMismatch, emptyNibInk
}

private struct Thrower: Error, CustomStringConvertible { var description: String { "thrower" } }

private func setUp(_ s: Scenario, _ lib: TempLibrary) async throws -> (url: URL, page: PageID, id: String, validator: InkValidator) {
    if s == .blankPage {
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Blank", root: lib.root, attachPresenter: false)
        try await pkg.close()
        return (await pkg.url, await pkg.manifest.pages[0].id, await pkg.manifest.id, CountingValidator().validator)
    }
    let nb = try await notebook(lib, objects: s != .noObjectsFile)
    let inkPath = "ink/\(nb.page).nibink", objPath = "objects/\(nb.page).json"
    let fm = FileManager.default
    var validator = CountingValidator().validator
    switch s {
    case .sound, .noObjectsFile, .blankPage: break
    case .inkMissingHeader: try lib.foreignWrite(Data("no header here, long enough".utf8), nb.url, inkPath)
    case .inkBadChecksum:
        var bad = ink("good page")
        bad[bad.count / 2] ^= 0x5A
        try lib.foreignWrite(bad, nb.url, inkPath)
    case .emptyNibInk:
        try lib.foreignWrite(NibInkFile.encode([]), nb.url, inkPath)
        validator = CountingValidator(strokes: 0).validator
    case .inkEmptyFile: try lib.foreignWrite(Data(), nb.url, inkPath)
    case .inkValidatorThrows: validator = InkValidator.decoding({ _ in throw Thrower() })
    case .inkPlaceholder:
        try fm.moveItem(at: nb.url.appending(path: inkPath), to: nb.url.appending(path: "ink/.\(nb.page).nibink.icloud"))
    case .inkMissingWhileInked: try fm.removeItem(at: nb.url.appending(path: inkPath))
    case .objectsBadJSON: try lib.foreignWrite(Data("{ not json".utf8), nb.url, objPath)
    case .objectsEmptyFile: try lib.foreignWrite(Data(), nb.url, objPath)
    case .objectsPlaceholder:
        try fm.moveItem(at: nb.url.appending(path: objPath), to: nb.url.appending(path: "objects/.\(nb.page).json.icloud"))
    case .objectsPointerMissing: try fm.removeItem(at: nb.url.appending(path: objPath))
    case .bothDamaged:
        try lib.foreignWrite(Data("no header here, long enough".utf8), nb.url, inkPath)
        try lib.foreignWrite(Data("{ not json".utf8), nb.url, objPath)
    case .checksumMismatch: try lib.foreignWrite(ink("changed elsewhere"), nb.url, inkPath)
    }
    return (nb.url, nb.page, nb.id, validator)
}

@Suite struct PageLoadOnceStoreTests {
    @Test func payloadIsTheDecodeOfExactlyTheBytesItValidated() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let nb = try await notebook(lib)
        let counter = CountingValidator()
        let pkg = try await NotebookPackage.open(nb.url, root: lib.root, inkValidator: counter.validator,
                                                 attachPresenter: false)
        let loaded = try await pkg.loadPageDecoded(nb.page)
        guard case .ink(let bytes) = loaded.page else { Issue.record("no ink"); return }
        #expect(loaded.decoded as? Data == bytes)
        #expect(bytes == (try lib.read(nb.url, "ink/\(nb.page).nibink")))
        #expect(counter.count == 1)
        // The baseline is the hash of those bytes: the manifest checksum matches and a save is no conflict.
        #expect(await pkg.checksumMismatches.isEmpty)
        try await pkg.stage(page: nb.page, data: ink("next"), contentVersion: 1, editGeneration: 2)
        let report = try await pkg.flush()
        #expect(report.conflicts.isEmpty && report.writtenPages == [nb.page])
        try await pkg.close()

        // loadPageContent hands back the same decode.
        let counter2 = CountingValidator()
        let again = try await NotebookPackage.open(nb.url, root: lib.root, inkValidator: counter2.validator,
                                                   attachPresenter: false)
        let c = try await again.loadPageContent(nb.page)
        let decoded = try c.ink.get()
        #expect(decoded.page == .ink(ink("next")))
        #expect(decoded.decoded as? Data == ink("next"))
        #expect(counter2.count == 1)
        try await again.close()
    }

    @Test func validatorWithoutPayloadAndNoValidatorHandBackNothing() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let nb = try await notebook(lib)
        let a = try await NotebookPackage.open(nb.url, root: lib.root, inkValidator: InkValidator { _ in 3 },
                                               attachPresenter: false)
        #expect(try await a.loadPageDecoded(nb.page).decoded == nil)
        try await a.close()
        let b = try await NotebookPackage.open(nb.url, root: lib.root, attachPresenter: false)
        #expect(try await b.loadPageContent(nb.page).ink.get().decoded == nil)
        try await b.close()
    }

    /// The one-read path leaves exactly what the two reads left: values, errors, states, damage, checksum
    /// mismatches and quarantine copies, for sound, empty, zero-stroke, damaged, placeholder and missing files.
    @Test(arguments: Scenario.allCases)
    func oneReadMatchesTheTwoReads(_ s: Scenario) async throws {
        let libA = try TempLibrary(); defer { libA.cleanup() }
        let libB = try TempLibrary(); defer { libB.cleanup() }
        let a = try await setUp(s, libA)
        let b = try await setUp(s, libB)
        let pa = try await NotebookPackage.open(a.url, root: libA.root, inkValidator: a.validator, attachPresenter: false)
        let pb = try await NotebookPackage.open(b.url, root: libB.root, inkValidator: b.validator, attachPresenter: false)
        var old = await oldPath(pa, a.page, libA, a.id)
        var new = try await newPath(pb, b.page, libB, b.id)
        // Page ids and paths differ between the two libraries; compare with the ids taken out.
        for i in [\Observation.ink, \Observation.objects] {
            old[keyPath: i] = old[keyPath: i].replacingOccurrences(of: a.page.description, with: "ID")
            new[keyPath: i] = new[keyPath: i].replacingOccurrences(of: b.page.description, with: "ID")
        }
        #expect(old == new, "\(s.rawValue)")
        // Both are writable or read-only alike afterwards.
        let wa = (try? await pa.stage(page: a.page, data: ink("w"), contentVersion: 1, editGeneration: 9)) != nil
        let wb = (try? await pb.stage(page: b.page, data: ink("w"), contentVersion: 1, editGeneration: 9)) != nil
        #expect(wa == wb, "\(s.rawValue)")
        if wa {
            let ra = try await pa.flush(), rb = try await pb.flush()
            #expect(ra.conflicts.count == rb.conflicts.count && ra.writtenPages.count == rb.writtenPages.count,
                    "\(s.rawValue)")
        }
        await pa.abandon()
        await pb.abandon()
    }

    @Test func expectedOutcomesOfTheOneRead() async throws {
        func run(_ s: Scenario) async throws -> (LoadedPageContent, NotebookPackage, PageID, Int) {
            let lib = try TempLibrary(); defer { lib.cleanup() }
            let n = try await setUp(s, lib)
            let pkg = try await NotebookPackage.open(n.url, root: lib.root, inkValidator: n.validator, attachPresenter: false)
            let c = try await pkg.loadPageContent(n.page)
            return (c, pkg, n.page, quarantineCount(lib, n.id))
        }
        // A `.nibink` whose CRC32C does not match: damage, inside the store.
        var (c, pkg, page, q) = try await run(.inkBadChecksum)
        #expect(throws: StoreError.pageUnreadable(page)) { try c.ink.get() }
        #expect(await pkg.damage(of: page) == .checksum)
        #expect(await pkg.pageState(page) == .unreadable && q == 1)
        #expect(try c.objects.get().pageId == page)
        await pkg.abandon()
        // A sound file with zero strokes (an erased page) stays a writable page.
        (c, pkg, page, q) = try await run(.emptyNibInk)
        #expect(try c.ink.get().page == .ink(NibInkFile.encode([])))
        #expect(await pkg.pageState(page) == .loaded && q == 0)
        await pkg.abandon()
        // An empty file: damaged, not quarantined.
        (c, pkg, page, q) = try await run(.inkEmptyFile)
        #expect(throws: StoreError.pageUnreadable(page)) { try c.ink.get() }
        #expect(await pkg.damage(of: page) == .empty && q == 0)
        await pkg.abandon()
        // Damaged objects do not hide good ink.
        (c, pkg, page, q) = try await run(.objectsBadJSON)
        #expect(throws: StoreError.objectsUnreadable(page)) { try c.objects.get() }
        #expect(c.objectsState == .unreadable && q == 1)
        #expect(try c.ink.get().page == .ink(ink("good page")))
        await pkg.abandon()
        // Placeholder ink: downloading, objects still loaded.
        (c, pkg, page, q) = try await run(.inkPlaceholder)
        #expect(throws: StoreError.pageNotDownloaded(page)) { try c.ink.get() }
        #expect(await pkg.pageState(page) == .downloading && c.objectsState == .loaded)
        await pkg.abandon()
    }

    /// Staged data wins over the disk copy, with no decoded value (it is not the validator's decode of those
    /// bytes): a deferred stage is encoded and its newest bytes come back.
    @Test func stagedDataWinsAndHandsBackNoDecode() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let nb = try await notebook(lib)
        let counter = CountingValidator()
        let pkg = try await NotebookPackage.open(nb.url, root: lib.root, inkValidator: counter.validator,
                                                 attachPresenter: false)
        _ = try await pkg.loadPageContent(nb.page)
        #expect(counter.count == 1)
        try await pkg.stage(page: nb.page, contentVersion: 1, editGeneration: 5) { ink("deferred newest") }
        let edited = PageObjects.empty(pageId: nb.page, inkPath: "ink/\(nb.page).nibink")
        try await pkg.stageObjects(page: nb.page, objects: edited, editGeneration: 5)
        let reads = ReadCounter(await pkg.url); defer { reads.stop() }
        let c = try await pkg.loadPageContent(nb.page)
        let loaded = try c.ink.get()
        #expect(loaded.page == .ink(ink("deferred newest")))
        #expect(loaded.decoded == nil)
        #expect(try c.objects.get() == edited)
        #expect(counter.count == 1)
        #expect(reads.count == 0)
        #expect(await pkg.inkEncodes == 1)
        // The same through loadPageDecoded and loadPage.
        #expect(try await pkg.loadPageDecoded(nb.page).decoded == nil)
        #expect(try await pkg.loadPage(nb.page) == .ink(ink("deferred newest")))
        try await pkg.close()
    }

    /// Only the objects are staged: the ink is still read (and decoded once), the staged objects come back.
    @Test func stagedObjectsOnlyStillReadsTheInk() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let nb = try await notebook(lib)
        let counter = CountingValidator()
        let pkg = try await NotebookPackage.open(nb.url, root: lib.root, inkValidator: counter.validator,
                                                 attachPresenter: false)
        _ = try await pkg.loadObjects(nb.page)
        let o = PageObjects.empty(pageId: nb.page, inkPath: "ink/\(nb.page).nibink")
        try await pkg.stageObjects(page: nb.page, objects: o, editGeneration: 3)
        let c = try await pkg.loadPageContent(nb.page)
        #expect(try c.ink.get().decoded as? Data == ink("good page"))
        #expect(try c.objects.get() == o)
        #expect(counter.count == 1)
        try await pkg.close()
    }

    @Test func oneCoordinatedReadPerLoadInsteadOfTwo() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let nb = try await notebook(lib)
        let pkg = try await NotebookPackage.open(nb.url, root: lib.root, inkValidator: CountingValidator().validator,
                                                 attachPresenter: false)
        let reads = ReadCounter(nb.url); defer { reads.stop() }
        _ = try await pkg.loadObjects(nb.page)
        _ = try await pkg.loadPage(nb.page)
        let old = reads.count
        _ = try await pkg.loadPageContent(nb.page)
        #expect(old == 2)
        #expect(reads.count - old == 1)
        try await pkg.close()
    }

    @Test func unknownPageAndClosedPackageThrowAsBefore() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let nb = try await notebook(lib)
        let pkg = try await NotebookPackage.open(nb.url, root: lib.root, attachPresenter: false)
        let other = PageID()
        await #expect(throws: StoreError.pageNotFound(other)) { try await pkg.loadPageContent(other) }
        try await pkg.close()
        await #expect(throws: (any Error).self) { try await pkg.loadPageContent(nb.page) }
    }

    /// A locked (sealed) notebook: the one read opens both files through the lock layer, the decode is of the
    /// plaintext; with the key gone, both parts fail with `locked`, as the two reads did.
    @Test func lockedNotebookLoadsAsBefore() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let nb = try await notebook(lib)
        let r = try DocumentLock.setUp(password: "test-password-1", hint: "test", useBiometrics: false,
                                       store: MemoryLockStore(), iterations: 1_000)
        let info = try await DocumentLock.lock(nb.url, libraryKey: r.libraryKey, master: r.master)
        defer { PackageKeyRing.shared.remove(info.lockID) }
        #expect(PackageLock.isSealed(try lib.read(nb.url, "ink/\(nb.page).nibink")))

        let counter = CountingValidator()
        let pkg = try await NotebookPackage.open(nb.url, root: lib.root, inkValidator: counter.validator,
                                                 attachPresenter: false)
        let c = try await pkg.loadPageContent(nb.page)
        let loaded = try c.ink.get()
        #expect(loaded.page == .ink(ink("good page")))
        #expect(loaded.decoded as? Data == ink("good page"))
        #expect(try c.objects.get().pageId == nb.page)
        #expect(c.objectsState == .loaded)
        #expect(await pkg.checksumMismatches.isEmpty)
        #expect(counter.count == 1)

        // Key gone while open: both reads fail with `locked` in the old path and in the one read.
        PackageKeyRing.shared.remove(info.lockID)
        let old = await oldPath(pkg, nb.page, lib, nb.id)
        let c2 = try await pkg.loadPageContent(nb.page)
        #expect(throws: PackageLockError.locked) { try c2.ink.get() }
        #expect(throws: PackageLockError.locked) { try c2.objects.get() }
        #expect(old.ink.contains("locked") && old.objects.contains("locked"))
        await pkg.abandon()
    }

    /// What `NotebookSession.load` does with the result (App/Editor/NotebookSession.swift, not host-testable):
    /// use the validator's decode, else decode the staged bytes once. One decode per load on both paths.
    @Test func sessionPathDecodesOncePerLoad() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let nb = try await notebook(lib)
        let counter = CountingValidator()
        let appDecodes = Mutex(0)
        func sessionLoad(_ pkg: NotebookPackage) async throws -> Data? {
            let loaded = try await pkg.loadPageContent(nb.page).ink.get()
            guard case .ink(let data) = loaded.page else { return nil }
            if let decoded = loaded.decoded as? Data { return decoded }
            appDecodes.withLock { $0 += 1 }
            return data
        }
        let pkg = try await NotebookPackage.open(nb.url, root: lib.root, inkValidator: counter.validator,
                                                 attachPresenter: false)
        #expect(try await sessionLoad(pkg) == ink("good page"))
        #expect(counter.count + appDecodes.withLock { $0 } == 1)
        try await pkg.stage(page: nb.page, contentVersion: 1, editGeneration: 2) { ink("staged") }
        #expect(try await sessionLoad(pkg) == ink("staged"))
        #expect(counter.count + appDecodes.withLock { $0 } == 2)
        try await pkg.close()
    }
}
