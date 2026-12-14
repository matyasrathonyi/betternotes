import CryptoKit
import Foundation
import NibFormat
import Testing
@testable import NibStore

/// Locking whiteboards and text documents (FORMAT.md section 8 with sections 10 and 11): every file
/// sealed, content readable after unlocking, saves stay sealed and incremental, a locked package
/// refuses to open without its key, and removing the lock gives the plain package back.
@Suite(.serialized) struct DocumentKindsLockTests {
    let lib: TempLibrary
    init() throws { lib = try TempLibrary() }

    static let marker = "BOARD-PLAINTEXT-5c1e"

    func master() throws -> (MasterLock, SymmetricKey) {
        let r = try DocumentLock.setUp(password: "test-password-2", hint: nil, useBiometrics: false,
                                       store: MemoryLockStore(), iterations: 1_000)
        return (r.master, r.libraryKey)
    }

    func files(_ pkg: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        for rel in try DocumentLock.listing(pkg).files { out[rel] = try Data(contentsOf: pkg.appending(path: rel)) }
        return out
    }

    func hasMarker(_ d: Data) -> Bool { d.range(of: Data(Self.marker.utf8)) != nil }

    func note(_ s: String) -> PageItem {
        .text(TextObject(header: ObjectHeader(id: "T-\(s)", z: "a1", frame: Rect(x: 10, y: 10, w: 100, h: 40),
                                              createdAt: Date(timeIntervalSince1970: 1_800_000_000)), text: s))
    }

    @Test func whiteboardLocksSavesSealedAndUnlocks() async throws {
        defer { lib.cleanup() }
        let wb = try await WhiteboardPackage.create(in: lib.root.documents, title: "Plan")
        let id = await wb.boardList[0].id
        _ = try await wb.loadBoard(id)
        let a = BoardTile(x: 0, y: 0), b = BoardTile(x: 3, y: -2)
        try await wb.saveBoard(id, ink: [a: boardInk("a \(Self.marker)"), b: boardInk("b \(Self.marker)")],
                               objects: [a: [note("one \(Self.marker)")]])
        let url = await wb.url
        #expect(try files(url).values.contains(where: hasMarker))

        let (m, llk) = try master()
        let info = try await DocumentLock.lock(url, libraryKey: llk, master: m)
        defer { PackageKeyRing.shared.remove(info.lockID) }
        for (rel, data) in try files(url) {
            #expect(!hasMarker(data), "plaintext left in \(rel)")
            if rel != LockInfo.fileName && !data.isEmpty { #expect(PackageLock.isSealed(data), "\(rel) not sealed") }
        }
        #expect(DocumentKind.of(package: url) == .whiteboard)

        // Unlocked (key in the ring): same content, and a save writes only the changed tile, sealed,
        // with no conflict copy (baselines are of the plain bytes, not the envelopes).
        let opened = try await WhiteboardPackage.open(url)
        let content = try await opened.loadBoard(id)
        #expect(content.ink.first { $0.tile == b }?.data == boardInk("b \(Self.marker)"))
        #expect(content.objects == [note("one \(Self.marker)")])
        #expect(content.isWritable && !content.hadConflictCopies)
        let report = try await opened.saveBoard(id, ink: [a: boardInk("a \(Self.marker)"), b: boardInk("b2 \(Self.marker)")],
                                                objects: [a: [note("one \(Self.marker)")]])
        #expect(report.written == [BoardPaths.ink(id, b)])
        #expect(report.conflicts.isEmpty)
        try await opened.writeThumbnail(Data("thumb \(Self.marker)".utf8), board: id)
        for (rel, data) in try files(url) { #expect(!hasMarker(data), "plaintext after save in \(rel)") }

        // Locked again: refuses to open until unlocked with the password.
        DocumentLock.relock(url)
        await #expect(throws: PackageLockError.locked) { _ = try await WhiteboardPackage.open(url) }
        #expect(DocumentKind.of(package: url) == .whiteboard)
        _ = try DocumentLock.unlock(url, password: "test-password-2")
        let again = try await WhiteboardPackage.open(url)
        #expect(try await again.loadBoard(id).ink.first { $0.tile == b }?.data == boardInk("b2 \(Self.marker)"))

        // Remove Lock: plain files again, still the same board.
        try await DocumentLock.removeLock(url)
        #expect(!FileManager.default.fileExists(atPath: url.appending(path: LockInfo.fileName).path))
        #expect(try files(url).values.contains(where: hasMarker))
        let plain = try await WhiteboardPackage.open(url)
        #expect(try await plain.loadBoard(id).ink.count == 2)
    }

    @Test func textDocumentLocksSavesSealedAndUnlocks() async throws {
        defer { lib.cleanup() }
        let doc = TextDocument(blocks: [TextBlock(type: .title, text: "Notes"),
                                        TextBlock(type: .paragraph, text: "secret \(Self.marker)")])
        let td = try await TextDocumentPackage.create(in: lib.root.documents, title: "Notes", document: doc)
        let url = await td.url
        let (m, llk) = try master()
        let info = try await DocumentLock.lock(url, libraryKey: llk, master: m)
        defer { PackageKeyRing.shared.remove(info.lockID) }
        for (rel, data) in try files(url) { #expect(!hasMarker(data), "plaintext left in \(rel)") }
        #expect(DocumentKind.of(package: url) == .textDocument)

        let opened = try await TextDocumentPackage.open(url)
        var current = await opened.document
        #expect(current.plainText.contains(Self.marker))
        #expect(!(await opened.isReadOnly))
        current.blocks.append(TextBlock(type: .bullet, text: "more \(Self.marker)"))
        #expect(try await opened.save(current))
        #expect(await opened.conflictCopies.isEmpty)
        for (rel, data) in try files(url) { #expect(!hasMarker(data), "plaintext after save in \(rel)") }

        DocumentLock.relock(url)
        await #expect(throws: PackageLockError.locked) { _ = try await TextDocumentPackage.open(url) }
        _ = try DocumentLock.unlock(url, password: "test-password-2")
        let again = try await TextDocumentPackage.open(url)
        #expect(await again.document.blocks.count == 3)
    }
}
