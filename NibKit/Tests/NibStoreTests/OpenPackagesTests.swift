import Foundation
import NibFormat
import Testing
@testable import NibStore

/// `OpenPackages`: every package open in the process (and every open in progress), by its canonical key, with its
/// holders. Each test looks only inside its own temporary library (other suites open packages in parallel).
struct OpenPackagesTests {
    private func make(_ lib: TempLibrary, _ title: String, in folder: URL? = nil) async throws -> NotebookPackage {
        try await NotebookPackage.create(in: folder ?? lib.root.documents, title: title, root: lib.root, attachPresenter: false)
    }

    // MARK: Registry

    @Test func createdPackageIsOpenUntilClosed() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let pkg = try await make(lib, "One")
        let url = await pkg.url
        #expect(OpenPackages.shared.count(inside: url) == 1)
        #expect(OpenPackages.shared.count(inside: lib.root.documents) == 1)
        try await pkg.close()
        #expect(OpenPackages.shared.count(inside: url) == 0)
    }

    @Test func discardAndFreeRemoveIt() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let made = try await make(lib, "Two")
        let url = await made.url
        try await made.close()
        let pkg = try await NotebookPackage.open(url, root: lib.root, attachPresenter: false)
        #expect(OpenPackages.shared.count(inside: url) == 1)
        _ = await pkg.discardAndClose()
        #expect(OpenPackages.shared.count(inside: url) == 0)
        do {
            let freed = try await NotebookPackage.open(url, root: lib.root, attachPresenter: false)
            #expect(await freed.manifest.pages.count >= 1)
            #expect(OpenPackages.shared.count(inside: url) == 1)
        }
        #expect(OpenPackages.shared.count(inside: url) == 0)
    }

    @Test func moveFollowsThePackageAndKeepsItsHolders() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let pkg = try await make(lib, "Moving")
        let holder = NSObject()
        OpenPackages.shared.hold(ObjectIdentifier(pkg), by: ObjectIdentifier(holder))
        let old = await pkg.url
        let folder = lib.root.documents.appending(path: "Folder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let new = folder.appending(path: old.lastPathComponent, directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: old, to: new)
        await pkg.didMove(to: new)
        #expect(OpenPackages.shared.count(inside: old) == 0)
        let moved = OpenPackages.shared.entries(inside: folder)
        #expect(moved.count == 1)
        #expect(moved.first?.holders == [ObjectIdentifier(holder)])
        try await pkg.close()
        #expect(OpenPackages.shared.count(inside: folder) == 0)
    }

    @Test func heldThenReleasedIsAnOrphanAndNeverHeldIsAReader() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let pkg = try await make(lib, "Held")
        let url = await pkg.url
        #expect(OpenPackages.shared.entries(inside: url).first?.isOrphan == false)
        let session = NSObject()
        OpenPackages.shared.hold(ObjectIdentifier(pkg), by: ObjectIdentifier(session))
        #expect(OpenPackages.shared.entries(inside: url).first?.isOrphan == false)
        OpenPackages.shared.release(ObjectIdentifier(pkg), by: ObjectIdentifier(session))
        #expect(OpenPackages.shared.entries(inside: url).first?.isOrphan == true)
        try await pkg.close()
    }

    @Test func insideMatchesFoldersNotPrefixes() {
        #expect(OpenPackages.isInside("/a/b.nibnote", item: "/a/b.nibnote"))
        #expect(OpenPackages.isInside("/a/f/b.nibnote", item: "/a/f"))
        #expect(OpenPackages.isInside("/a/f/b.nibnote", item: "/a/f/"))
        #expect(!OpenPackages.isInside("/a/fx/b.nibnote", item: "/a/f"))
        #expect(!OpenPackages.isInside("/a/b.nibnote2", item: "/a/b.nibnote"))
    }

    // MARK: One canonical key

    @Test func privateVarAndVarAreOneKey() {
        #expect(ClosingPackages.key(URL(filePath: "/private/var/mobile/Doc/A.nibnote/")) == "/var/mobile/Doc/A.nibnote")
        #expect(ClosingPackages.key(URL(filePath: "/var/mobile/Doc/A.nibnote")) == "/var/mobile/Doc/A.nibnote")
        #expect(ClosingPackages.key(URL(filePath: "/private/tmp/x")) == "/tmp/x")
        #expect(ClosingPackages.key(URL(filePath: "/private/etc/x")) == "/private/etc/x")
        #expect(ClosingPackages.key(URL(filePath: "/Users/a/../b/A.nibnote")) == "/Users/b/A.nibnote")
    }

    @Test func aPackageAtPrivateVarIsFoundUnderVar() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let pkg = try await make(lib, "Spelled")
        let url = await pkg.url
        let path = url.standardizedFileURL.path
        let other = path.hasPrefix("/private/var/") ? String(path.dropFirst("/private".count))
            : path.hasPrefix("/var/") ? "/private" + path : path
        #expect(OpenPackages.shared.count(inside: URL(filePath: other)) == 1)
        try await pkg.close()
    }

    // MARK: Opens in progress count; exclusive opens

    @Test func anExclusiveOpenRefusesWhileTheNotebookIsOpen() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let pkg = try await make(lib, "Busy")
        let url = await pkg.url
        await #expect(throws: PackageBusy.self) {
            _ = try await NotebookPackage.open(url, root: lib.root, attachPresenter: false, exclusive: true)
        }
        try await pkg.close()
        let alone = try await NotebookPackage.open(url, root: lib.root, attachPresenter: false, exclusive: true)
        #expect(OpenPackages.shared.count(inside: url) == 1)
        try await alone.close()
    }

    @Test func anOpenInProgressIsRegisteredAndRefusesExclusive() throws {
        let url = URL(filePath: "/tmp/open-in-progress-\(UUID().uuidString).nibnote")
        let reading = try OpenPackages.shared.reserve(url, exclusive: false)
        #expect(OpenPackages.shared.entries(inside: url).map(\.kind) == [.opening])
        #expect(throws: PackageBusy.self) { _ = try OpenPackages.shared.reserve(url, exclusive: true) }
        OpenPackages.shared.endReservation(reading)
        let mine = try OpenPackages.shared.reserve(url, exclusive: true)
        #expect(throws: PackageBusy.self) { _ = try OpenPackages.shared.reserve(url, exclusive: true) }
        OpenPackages.shared.endReservation(mine)
        #expect(OpenPackages.shared.count(inside: url) == 0)
    }

    @Test func aFailedOpenLeavesNothing() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let missing = lib.root.documents.appending(path: "Missing.nibnote", directoryHint: .isDirectory)
        await #expect(throws: (any Error).self) { _ = try await NotebookPackage.open(missing, root: lib.root, attachPresenter: false) }
        #expect(OpenPackages.shared.count(inside: missing) == 0)
    }

    // MARK: Identities, not window counts

    /// Folder F holds a whiteboard shown in a window (no package) and a kept notebook whose save fails (its package held
    /// by the kept, hidden session). The old rule subtracted one per window whose shown tab was inside F and let a
    /// trash of F go ahead.
    @Test func aShownWhiteboardDoesNotHideAKeptNotebookInTheSameFolder() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let folder = lib.root.documents.appending(path: "F", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let kept = try await make(lib, "Kept", in: folder)
        let keptSession = NSObject()
        OpenPackages.shared.hold(ObjectIdentifier(kept), by: ObjectIdentifier(keptSession))
        let blockers = OperationGate.blockers(OpenPackages.shared.entries(inside: folder), allowedHolders: [])
        #expect(blockers.map(\.id) == [ObjectIdentifier(kept)])
        try await kept.close()
    }

    /// A notebook whose session went while its package goes on saving (orphan), and an editor whose open of it was
    /// refused (no package): export or rename of it must not run beside the orphan.
    @Test func anOrphanBlocksOperationsAndExclusiveOpens() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let orphan = try await make(lib, "Orphan")
        let url = await orphan.url
        let gone = NSObject()
        OpenPackages.shared.hold(ObjectIdentifier(orphan), by: ObjectIdentifier(gone))
        OpenPackages.shared.release(ObjectIdentifier(orphan), by: ObjectIdentifier(gone))
        #expect(OperationGate.blockers(OpenPackages.shared.entries(inside: url), allowedHolders: []).count == 1)
        await #expect(throws: PackageBusy.self) {
            _ = try await NotebookPackage.open(url, root: lib.root, attachPresenter: false, exclusive: true)
        }
        try await orphan.close()
    }

    /// The shown editor's own package lets the operation through (rename and move of a shown notebook, as before);
    /// a second holder that is not shown (a kept session in another window) does not.
    @Test func onlyShownHoldersPass() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let pkg = try await make(lib, "Shown")
        let url = await pkg.url
        let shown = NSObject(), hidden = NSObject()
        OpenPackages.shared.hold(ObjectIdentifier(pkg), by: ObjectIdentifier(shown))
        #expect(OperationGate.blockers(OpenPackages.shared.entries(inside: url), allowedHolders: [ObjectIdentifier(shown)]).isEmpty)
        OpenPackages.shared.hold(ObjectIdentifier(pkg), by: ObjectIdentifier(hidden))
        #expect(OperationGate.blockers(OpenPackages.shared.entries(inside: url), allowedHolders: [ObjectIdentifier(shown)]).count == 1)
        try await pkg.close()
    }

    /// A notebook opened ahead that is not the shown tab yet, and a library job's own package (rename, bookmarks,
    /// convert: never held), both block: only shown sessions are allowed.
    @Test func opensInProgressAndReadersBlock() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let reader = try await make(lib, "Reader")
        let url = await reader.url
        #expect(OperationGate.blockers(OpenPackages.shared.entries(inside: url), allowedHolders: []).count == 1)
        try await reader.close()
        let opening = try OpenPackages.shared.reserve(url, exclusive: false)
        #expect(OperationGate.blockers(OpenPackages.shared.entries(inside: url), allowedHolders: []).map(\.kind) == [.opening])
        OpenPackages.shared.endReservation(opening)
    }

    /// Convert to Whiteboard's package is exclusive: it never opens beside a kept or orphaned one.
    @Test func convertStyleOpenRefusesBesideAKeptPackage() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let kept = try await make(lib, "Convert")
        let url = await kept.url
        let keptSession = NSObject()
        OpenPackages.shared.hold(ObjectIdentifier(kept), by: ObjectIdentifier(keptSession))
        await #expect(throws: PackageBusy.self) {
            _ = try await NotebookPackage.open(url, root: lib.root, attachPresenter: false, exclusive: true)
        }
        try await kept.close()
    }

    /// Convert from the editor reads beside the shown editor's own package (allowed), never beside a second holder or
    /// an orphan.
    @Test func anExclusiveOpenBesideTheShownEditorOnly() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let pkg = try await make(lib, "Beside")
        let url = await pkg.url
        let shown = NSObject(), kept = NSObject()
        OpenPackages.shared.hold(ObjectIdentifier(pkg), by: ObjectIdentifier(shown))
        let reader = try await NotebookPackage.open(url, root: lib.root, attachPresenter: false, exclusive: true,
                                                    allowing: [ObjectIdentifier(shown)])
        try await reader.close()
        OpenPackages.shared.hold(ObjectIdentifier(pkg), by: ObjectIdentifier(kept))
        await #expect(throws: PackageBusy.self) {
            _ = try await NotebookPackage.open(url, root: lib.root, attachPresenter: false, exclusive: true,
                                               allowing: [ObjectIdentifier(shown)])
        }
        try await pkg.close()
    }

    /// An orphan has a way out. It is found by its file, and the user's Stop Saving
    /// (`discardAndClose`) takes it out of the registry, so the notebook opens and operations run again.
    @Test func anOrphanIsFoundAndItsStopSavingFreesTheNotebook() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let pkg = try await make(lib, "Stuck")
        let url = await pkg.url
        let gone = NSObject()
        OpenPackages.shared.hold(ObjectIdentifier(pkg), by: ObjectIdentifier(gone))
        #expect(OpenPackages.shared.orphans(inside: lib.root.documents).isEmpty)
        OpenPackages.shared.release(ObjectIdentifier(pkg), by: ObjectIdentifier(gone))
        let found = OpenPackages.shared.orphans(inside: lib.root.documents)
        #expect(found.count == 1 && found.first === pkg)
        _ = await found[0].stopSaving()
        #expect(OpenPackages.shared.count(inside: url) == 0)
        let alone = try await NotebookPackage.open(url, root: lib.root, attachPresenter: false, exclusive: true)
        try await alone.close()
    }

    // MARK: Stop Saving never drops ink without a copy (salvage marked pages before writing)

    /// A close that failed salvaged a copy already (and marked it); Stop Saving writes a new one anyway, then closes.
    @Test func stopSavingWritesAFreshCopyThenCloses() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let faults = FaultInjector(failFromWrite: 2)
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Full", root: lib.root,
                                                   io: PackageIO(faults: faults), autosave: .standard)
        let url = await pkg.url
        let page = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(page)
        try await pkg.stage(page: page, data: ink("x"), contentVersion: 1, editGeneration: 1)
        await #expect(throws: CloseFailure.self) { try await pkg.close(attempts: 1) }
        await pkg.cancelClose()
        guard case .stopped(let copies, _) = await pkg.stopSaving() else {
            Issue.record("not stopped")
            return
        }
        #expect(copies.count == 1)
        #expect(try Data(contentsOf: copies[0]) == ink("x"))
        #expect(OpenPackages.shared.count(inside: url) == 0)
    }

    /// The copy cannot be written (a file where the Recovered folder goes, as a full disk refuses it): nothing is
    /// stopped, the package stays open with its work, and a later Stop Saving that can write the copy stops it.
    @Test func stopSavingRefusesWhenTheCopyCannotBeWritten() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let recovered = lib.root.recovered
        try FileManager.default.createDirectory(at: recovered.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: recovered)
        try Data("not a folder".utf8).write(to: recovered)
        let faults = FaultInjector(failFromWrite: 2)
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Stuck", root: lib.root,
                                                   io: PackageIO(faults: faults), autosave: .standard)
        let url = await pkg.url
        let page = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(page)
        try await pkg.stage(page: page, data: ink("x"), contentVersion: 1, editGeneration: 1)
        await #expect(throws: CloseFailure.self) { try await pkg.close(attempts: 1) }
        await pkg.cancelClose()
        #expect(await pkg.stopSaving() == .notCopied)
        #expect(OpenPackages.shared.count(inside: url) == 1)
        #expect(await pkg.hasUnsavedChanges)
        try FileManager.default.removeItem(at: recovered)
        guard case .stopped(let copies, _) = await pkg.stopSaving() else {
            Issue.record("not stopped once the copy could be written")
            return
        }
        #expect(copies.count == 1)
        #expect(OpenPackages.shared.count(inside: url) == 0)
    }

    // MARK: Library operations hold their items while they run

    @Test func anOperationHoldBlocksExclusiveOpensInsideAndOtherOperations() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let folder = lib.root.documents.appending(path: "Held", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let made = try await make(lib, "Inside", in: folder)
        let url = await made.url
        try await made.close()
        let hold = try OpenPackages.shared.holdForOperation(folder)
        #expect(OpenPackages.shared.count(inside: url) == 0)
        await #expect(throws: PackageBusy.self) {
            _ = try await NotebookPackage.open(url, root: lib.root, attachPresenter: false, exclusive: true)
        }
        #expect(throws: PackageBusy.self) { _ = try OpenPackages.shared.holdForOperation(url) }
        // The operation's own opens pass.
        let own = try await NotebookPackage.open(url, root: lib.root, attachPresenter: false, exclusive: true,
                                                 allowing: [hold.id])
        try await own.close()
        OpenPackages.shared.endReservation(hold)
        let after = try await NotebookPackage.open(url, root: lib.root, attachPresenter: false, exclusive: true)
        try await after.close()
    }

    /// Move Pages into a notebook whose orphan still autosaves: refused, nothing appended.
    @Test func movePagesRefusesBesideAnOrphan() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let target = try await make(lib, "Target")
        let url = await target.url
        let before = await target.manifest.pages.map(\.id)
        let gone = NSObject()
        OpenPackages.shared.hold(ObjectIdentifier(target), by: ObjectIdentifier(gone))
        OpenPackages.shared.release(ObjectIdentifier(target), by: ObjectIdentifier(gone))
        let moved = PageTransfer(id: PageID("MOVED"), paper: Paper(kind: .blank), size: .letter, rotation: 0,
                                 ink: nil, objects: nil, assets: [], sourcePackage: lib.root.documents)
        await #expect(throws: PackageBusy.self) {
            try await NotebookPackage.appendPages([moved], toPackageAt: url, root: lib.root, exclusive: true)
        }
        #expect(try lib.manifestOnDisk(url).pages.map(\.id) == before)
        try await target.close()
    }
}
