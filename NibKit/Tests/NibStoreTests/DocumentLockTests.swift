import CryptoKit
import Foundation
import NibFormat
import Testing
@testable import NibStore

// Document lock. The password used here is an obvious test value. PBKDF2 runs
// with few rounds so the suite stays fast; the round count is stored per wrap, so this exercises
// the same code path as the real 600,000.

private let testPassword = "test-password-1"
private let fastRounds = 1_000
private let marker = "PLAINTEXT-MARKER-7f3a"

/// A notebook with two inked pages, an objects file and an image asset, all containing `marker`.
private func makeNotebook(_ lib: TempLibrary) async throws -> (url: URL, pages: [PageID], id: String, asset: String) {
    let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Secret \(marker)", root: lib.root)
    let first = await pkg.manifest.pages[0].id
    let second = try await pkg.addPage()
    _ = try await pkg.loadPage(first)
    _ = try await pkg.loadPage(second)
    try await pkg.stage(page: first, data: ink("one \(marker)"), contentVersion: 1, editGeneration: 1)
    try await pkg.stage(page: second, data: ink("two \(marker)"), contentVersion: 1, editGeneration: 1)
    let asset = try await pkg.importAsset(Data("image bytes \(marker)".utf8), ext: "png")
    try await pkg.writeThumbnail(Data("thumb \(marker)".utf8), for: first)
    try await pkg.close()
    return (await pkg.url, [first, second], await pkg.manifest.id, asset)
}

private func master(_ store: MemoryLockStore = MemoryLockStore()) throws -> (MasterLock, SymmetricKey, String, MemoryLockStore) {
    let r = try DocumentLock.setUp(password: testPassword, hint: "the test one", useBiometrics: true, store: store,
                                   iterations: fastRounds)
    return (r.master, r.libraryKey, r.recoveryKey, store)
}

/// Every file of the package with its bytes, by relative path.
private func snapshot(_ pkg: URL) throws -> [String: Data] {
    var out: [String: Data] = [:]
    for rel in try DocumentLock.listing(pkg).files { out[rel] = try Data(contentsOf: pkg.appending(path: rel)) }
    return out
}

private func containsMarker(_ data: Data) -> Bool { data.range(of: Data(marker.utf8)) != nil }

@Suite struct EnvelopeTests {
    @Test func roundTripAndTamper() throws {
        let key = PackageLock.newKey()
        let sealed = try PackageLock.seal(Data(marker.utf8), key: key, lockID: "L1")
        #expect(PackageLock.isSealed(sealed))
        #expect(!containsMarker(sealed))
        #expect(try PackageLock.open(sealed, key: key, lockID: "L1") == Data(marker.utf8))
        // Fresh nonce per write.
        #expect(try PackageLock.seal(Data(marker.utf8), key: key, lockID: "L1") != sealed)
        // Another notebook's lock id, another key, a flipped bit, a truncation: all refused.
        #expect(throws: PackageLockError.damaged("file")) { try PackageLock.open(sealed, key: key, lockID: "L2") }
        #expect(throws: PackageLockError.damaged("file")) { try PackageLock.open(sealed, key: PackageLock.newKey(), lockID: "L1") }
        var flipped = sealed
        flipped[flipped.count - 20] ^= 1
        #expect(throws: PackageLockError.damaged("file")) { try PackageLock.open(flipped, key: key, lockID: "L1") }
        #expect(throws: PackageLockError.damaged("file")) { try PackageLock.open(sealed.prefix(30), key: key, lockID: "L1") }
    }

    @Test func passwordAndRecoveryWraps() throws {
        let llk = PackageLock.newKey()
        let wrap = try PackageLock.passwordWrap(llk, libraryKeyID: "K", password: testPassword, iterations: fastRounds)
        #expect(wrap.iterations == fastRounds && wrap.salt.count == 16)
        let opened = try PackageLock.openPasswordWrap(wrap, libraryKeyID: "K", password: testPassword)
        #expect(opened == llk)
        #expect(throws: PackageLockError.wrongPassword) {
            try PackageLock.openPasswordWrap(wrap, libraryKeyID: "K", password: "test-password-2")
        }
        let recovery = PackageLock.newRecoveryKey()
        #expect(recovery.count == 39 && recovery.split(separator: "-").count == 8)
        let rwrap = try PackageLock.recoveryWrap(llk, libraryKeyID: "K", recoveryKey: recovery)
        // Typed in lower case, without dashes, with O for 0 and l for 1: still opens.
        let typed = recovery.lowercased().replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "0", with: "o").replacingOccurrences(of: "1", with: "l")
        #expect(try PackageLock.openRecoveryWrap(rwrap, libraryKeyID: "K", recoveryKey: typed) == llk)
        #expect(throws: PackageLockError.wrongPassword) {
            try PackageLock.openRecoveryWrap(rwrap, libraryKeyID: "K", recoveryKey: PackageLock.newRecoveryKey())
        }
    }

    @Test func pbkdf2KnownAnswer() throws {
        // RFC 7914 section 11 test vector for PBKDF2-HMAC-SHA256 ("passwd", "salt", 1 round), first 32 bytes.
        let key = try PackageLock.passwordKey("passwd", salt: Data("salt".utf8), iterations: 1)
        let hex = key.withUnsafeBytes { Data($0) }.map { String(format: "%02x", $0) }.joined()
        #expect(hex == "55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc")
    }
}

@Suite struct DocumentLockTests {
    @Test func lockLeavesNoPlaintextAndRoundTrips() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let nb = try await makeNotebook(lib)
        let before = try snapshot(nb.url)
        #expect(before.values.contains(where: containsMarker))
        let (m, llk, _, _) = try master()

        let info = try await DocumentLock.lock(nb.url, libraryKey: llk, master: m)
        defer { PackageKeyRing.shared.remove(info.lockID) }
        #expect(info.notebookID == nb.id)

        let after = try snapshot(nb.url)
        #expect(Set(after.keys) == Set(before.keys).union([LockInfo.fileName]))
        for (rel, data) in after {
            #expect(!containsMarker(data), "plaintext left in \(rel)")
            if rel != LockInfo.fileName { #expect(PackageLock.isSealed(data), "\(rel) not sealed") }
        }

        // Unlocked in memory right after locking: the package opens and reads the same content.
        let pkg = try await NotebookPackage.open(nb.url, root: lib.root)
        #expect(await pkg.manifest.title == "Secret \(marker)")
        #expect(try await pkg.loadPage(nb.pages[1]) == .ink(ink("two \(marker)")))
        // Page checksums (inkSHA256) are of the plaintext ink, so they still match after locking.
        #expect(await pkg.manifest.pages.allSatisfy { $0.inkSHA256 != nil })
        #expect(await pkg.checksumMismatches.isEmpty)
        #expect(try await NotebookPackage.readAsset(nb.asset, inPackageAt: nb.url) == Data("image bytes \(marker)".utf8))
        // Edits are saved sealed.
        _ = try await pkg.loadPage(nb.pages[0])
        try await pkg.stage(page: nb.pages[0], data: ink("edited \(marker)"), contentVersion: 1, editGeneration: 2)
        _ = try await pkg.flush()
        try await pkg.close()
        for (rel, data) in try snapshot(nb.url) { #expect(!containsMarker(data), "plaintext after save in \(rel)") }

        // Summary from lock.json only.
        let summary = try #require(NotebookSummary.read(package: nb.url))
        #expect(summary.locked && summary.id == nb.id && summary.title.isEmpty && summary.bookmarks.isEmpty)
    }

    @Test func survivesRestartAndNeedsThePassword() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let nb = try await makeNotebook(lib)
        let (m, llk, _, _) = try master()
        let info = try await DocumentLock.lock(nb.url, libraryKey: llk, master: m)

        // "Restart": the key is gone from memory.
        PackageKeyRing.shared.remove(info.lockID)
        #expect(PackageFiles.needsUnlock(nb.url))
        await #expect(throws: PackageLockError.locked) { try await NotebookPackage.open(nb.url, root: lib.root) }
        #expect(throws: PackageLockError.locked) { try PackageFiles.read(nb.url.appending(path: NibFormat.manifestFileName)) }
        // Nothing can be written into the locked package without the key.
        #expect(throws: PackageLockError.locked) {
            try PackageIO().writeFile(Data("x".utf8), to: nb.url.appending(path: "ink/new.nibink"))
        }
        #expect(!FileManager.default.fileExists(atPath: nb.url.appending(path: "ink/new.nibink").path))

        #expect(throws: PackageLockError.wrongPassword) { try DocumentLock.unlock(nb.url, password: "test-password-2") }
        #expect(PackageFiles.needsUnlock(nb.url))
        try DocumentLock.unlock(nb.url, password: testPassword)
        defer { PackageKeyRing.shared.remove(info.lockID) }
        let pkg = try await NotebookPackage.open(nb.url, root: lib.root)
        #expect(try await pkg.loadPage(nb.pages[0]) == .ink(ink("one \(marker)")))
        try await pkg.close()
        DocumentLock.relock(nb.url)
        #expect(PackageFiles.needsUnlock(nb.url))
    }

    @Test func faceIDAndRecoveryKeyUnlock() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let nb = try await makeNotebook(lib)
        let (m, llk, recovery, store) = try master()
        let info = try await DocumentLock.lock(nb.url, libraryKey: llk, master: m)
        PackageKeyRing.shared.remove(info.lockID)
        defer { PackageKeyRing.shared.remove(info.lockID) }

        let bio = try #require(try await DocumentLock.libraryKeyWithBiometrics(reason: "test", store: store))
        try DocumentLock.unlock(nb.url, libraryKey: bio)
        #expect(!PackageFiles.needsUnlock(nb.url))
        PackageKeyRing.shared.remove(info.lockID)

        try DocumentLock.unlock(nb.url, recoveryKey: recovery)
        #expect(!PackageFiles.needsUnlock(nb.url))
        PackageKeyRing.shared.remove(info.lockID)
        #expect(throws: PackageLockError.wrongPassword) {
            try DocumentLock.unlock(nb.url, recoveryKey: PackageLock.newRecoveryKey())
        }
        // Face ID turned off: no key without the password.
        _ = try DocumentLock.setBiometrics(false, libraryKey: nil, store: store)
        #expect(try await DocumentLock.libraryKeyWithBiometrics(reason: "test", store: store) == nil)
    }

    @Test func interruptedLockLeavesTheOriginal() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let nb = try await makeNotebook(lib)
        let before = try snapshot(nb.url)
        let (m, llk, _, _) = try master()
        // Fail at the 1st, 3rd and the very last write (the swap), as a crash would.
        let writes = before.count + 1
        for failAt in [1, 3, writes, writes + 1] {
            let faults = FaultInjector(failFromWrite: failAt)
            await #expect(throws: (any Error).self) {
                try await DocumentLock.lock(nb.url, libraryKey: llk, master: m, io: PackageIO(faults: faults))
            }
            #expect(try snapshot(nb.url) == before, "original changed after a failure at write \(failAt)")
            #expect(!PackageFiles.isLocked(nb.url))
        }
        // And the original still opens normally, then locks fine.
        let pkg = try await NotebookPackage.open(nb.url, root: lib.root)
        #expect(try await pkg.loadPage(nb.pages[0]) == .ink(ink("one \(marker)")))
        try await pkg.close()
        let info = try await DocumentLock.lock(nb.url, libraryKey: llk, master: m)
        PackageKeyRing.shared.remove(info.lockID)
        #expect(PackageFiles.isLocked(nb.url))
    }

    @Test func removeLockRestoresEveryFile() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let nb = try await makeNotebook(lib)
        let before = try snapshot(nb.url)
        let (m, llk, _, _) = try master()
        let info = try await DocumentLock.lock(nb.url, libraryKey: llk, master: m)
        PackageKeyRing.shared.remove(info.lockID)
        await #expect(throws: PackageLockError.locked) { try await DocumentLock.removeLock(nb.url) }

        try DocumentLock.unlock(nb.url, password: testPassword)
        // An interrupted removal leaves it locked and intact.
        let locked = try snapshot(nb.url)
        await #expect(throws: (any Error).self) {
            try await DocumentLock.removeLock(nb.url, io: PackageIO(faults: FaultInjector(failFromWrite: 2)))
        }
        #expect(try snapshot(nb.url) == locked)

        try await DocumentLock.removeLock(nb.url)
        #expect(!PackageFiles.isLocked(nb.url))
        #expect(!PackageKeyRing.shared.contains(info.lockID))
        #expect(try snapshot(nb.url) == before)
    }

    @Test func tamperedFileIsRefusedNotDecodedAsGarbage() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let nb = try await makeNotebook(lib)
        let (m, llk, _, _) = try master()
        let info = try await DocumentLock.lock(nb.url, libraryKey: llk, master: m)
        defer { PackageKeyRing.shared.remove(info.lockID) }
        let file = nb.url.appending(path: "ink/\(nb.pages[0]).nibink")
        var data = try Data(contentsOf: file)
        data[data.count / 2] ^= 0xFF
        try data.write(to: file)
        let pkg = try await NotebookPackage.open(nb.url, root: lib.root)
        await #expect(throws: PackageLockError.self) { try await pkg.loadPage(nb.pages[0]) }
        // The damaged page is not writable, so it is never overwritten by a blank one.
        #expect(await pkg.pageState(nb.pages[0]).isWritable == false)
        #expect(try await pkg.loadPage(nb.pages[1]) == .ink(ink("two \(marker)")))
        try await pkg.close()
        // A plaintext file dropped into a locked package is refused too.
        try Data("plain".utf8).write(to: file)
        #expect(throws: PackageLockError.self) { try PackageFiles.read(file) }
    }

    @Test func changePasswordRewrapsNotebooks() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let nb = try await makeNotebook(lib)
        let (m, llk, _, store) = try master()
        let info = try await DocumentLock.lock(nb.url, libraryKey: llk, master: m)
        PackageKeyRing.shared.remove(info.lockID)
        defer { PackageKeyRing.shared.remove(info.lockID) }

        let changed = try DocumentLock.changePassword(libraryKey: try DocumentLock.libraryKey(password: testPassword, store: store),
                                                      newPassword: "test-password-new", hint: nil, store: store,
                                                      iterations: fastRounds)
        try await DocumentLock.rewrap(nb.url, master: changed)
        #expect(throws: PackageLockError.wrongPassword) { try DocumentLock.libraryKey(password: testPassword, store: store) }
        #expect(throws: PackageLockError.wrongPassword) { try DocumentLock.unlock(nb.url, password: testPassword) }
        try DocumentLock.unlock(nb.url, password: "test-password-new")
        #expect(LockInfo.read(package: nb.url)?.hint == nil)
        // The files themselves were not rewritten (same document key).
        #expect(LockInfo.read(package: nb.url)?.wrappedDocumentKey == info.wrappedDocumentKey)
    }

    @Test func duplicateOfALockedNotebookStaysLocked() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let nb = try await makeNotebook(lib)
        let (m, llk, _, _) = try master()
        let info = try await DocumentLock.lock(nb.url, libraryKey: llk, master: m)
        defer { PackageKeyRing.shared.remove(info.lockID) }
        let dest = lib.root.documents.appending(path: "Copy.nibnote", directoryHint: .isDirectory)
        try await NotebookCopy.duplicate(nb.url, to: dest, title: "Copy", root: lib.root)
        let copyLock = try #require(LockInfo.read(package: dest))
        #expect(copyLock.notebookID != nb.id && copyLock.lockID == info.lockID)
        for (rel, data) in try snapshot(dest) { #expect(!containsMarker(data), "plaintext in copy \(rel)") }
        let pkg = try await NotebookPackage.open(dest, root: lib.root)
        #expect(await pkg.manifest.id == copyLock.notebookID)
        #expect(await pkg.manifest.title == "Copy")
        try await pkg.close()
    }

    @Test func derivedDataIsProtected() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let nb = try await makeNotebook(lib)
        let snaps = SnapshotStore(root: lib.root)
        let snap = try #require(try await snaps.take(nb.url, notebookID: nb.id, reason: .manual))
        let recovered = lib.root.recovered.appending(path: NameRules.sanitize(nb.id))
        try FileManager.default.createDirectory(at: recovered, withIntermediateDirectories: true)
        try Data(marker.utf8).write(to: recovered.appending(path: "p.nibink"))
        let index = lib.root.support.appending(path: "SearchIndex")
        try FileManager.default.createDirectory(at: index.appending(path: "pdf-text"), withIntermediateDirectories: true)
        try Data(marker.utf8).write(to: index.appending(path: nb.id + ".json"))
        let other = index.appending(path: "other.json")
        try Data("{}".utf8).write(to: other)
        let handwriting = lib.root.support.appending(path: "Handwriting")
        try FileManager.default.createDirectory(at: handwriting, withIntermediateDirectories: true)

        let (m, llk, _, _) = try master()
        let info = try await DocumentLock.lock(nb.url, libraryKey: llk, master: m)
        defer { PackageKeyRing.shared.remove(info.lockID) }
        DocumentLock.protectDerivedData(notebookID: nb.id, package: nb.url, root: lib.root,
                                        searchIndexFolders: [index], contentCaches: [handwriting])
        for (rel, data) in try snapshot(snap.package) { #expect(!containsMarker(data), "plaintext in snapshot \(rel)") }
        #expect(LockInfo.read(package: snap.package)?.lockID == info.lockID)
        #expect(!FileManager.default.fileExists(atPath: recovered.path))
        #expect(!FileManager.default.fileExists(atPath: index.appending(path: nb.id + ".json").path))
        #expect(FileManager.default.fileExists(atPath: other.path))
        #expect(!FileManager.default.fileExists(atPath: handwriting.path))
        // The sealed snapshot still opens with the key.
        let pkg = try await NotebookPackage.open(snap.package, root: lib.root, attachPresenter: false)
        #expect(try await pkg.loadPage(nb.pages[0]) == .ink(ink("one \(marker)")))
        try await pkg.close()
    }

    @Test func salvagedPagesOfALockedNotebookAreSealed() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let nb = try await makeNotebook(lib)
        let (m, llk, _, _) = try master()
        let info = try await DocumentLock.lock(nb.url, libraryKey: llk, master: m)
        defer { PackageKeyRing.shared.remove(info.lockID) }
        let pkg = try await NotebookPackage.open(nb.url, root: lib.root)
        _ = try await pkg.loadPage(nb.pages[0])
        try await pkg.stage(page: nb.pages[0], data: ink("unsaved \(marker)"), contentVersion: 1, editGeneration: 9)
        let files = await pkg.salvage()
        #expect(!files.isEmpty)
        for f in files { #expect(!containsMarker(try Data(contentsOf: f))) }
        try await pkg.close()
    }

    @Test func lockedSnapshotRestoresLockedWhileUnlocked() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let nb = try await makeNotebook(lib)
        let (m, llk, _, _) = try master()
        let info = try await DocumentLock.lock(nb.url, libraryKey: llk, master: m)
        defer { PackageKeyRing.shared.remove(info.lockID) }
        let snap = try #require(try await SnapshotStore(root: lib.root).take(nb.url, notebookID: nb.id, reason: .manual))
        #expect(LockInfo.read(package: snap.package)?.lockID == info.lockID)
        #expect(RecoveryBrowser.title(of: snap) == "Secret \(marker)")
        let restored = try await RecoveryBrowser.restore(snap, title: "Secret", root: lib.root)
        #expect(PackageFiles.isLocked(restored))
        for (rel, data) in try snapshot(restored) { #expect(!containsMarker(data), "plaintext in restored \(rel)") }
        // Locked again: no title, and restoring needs the key.
        PackageKeyRing.shared.remove(info.lockID)
        #expect(RecoveryBrowser.title(of: snap) == nil)
        await #expect(throws: PackageLockError.locked) {
            try await RecoveryBrowser.restore(snap, title: "Secret", root: lib.root)
        }
    }
}
