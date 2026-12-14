import CryptoKit
import Foundation
import NibFormat
import Testing
@testable import NibStore

/// Move to...: pages written into another, closed notebook through the package API,
/// with their assets, verified on disk, and nothing left behind when the move fails.
@Suite(.serialized) struct PageTransferTests {
    func note(_ id: String, page: PageID) -> PageObjects {
        PageObjects(pageId: page, layers: [Layer(id: PageObjects.defaultLayerID, items: [
            .text(TextObject(header: ObjectHeader(id: id, z: "a1", frame: Rect(x: 10, y: 10, w: 100, h: 40),
                                                  createdAt: Date(timeIntervalSince1970: 1_800_000_000)), text: id)),
        ])])
    }

    @Test func appendsPagesWithInkObjectsAndAssets() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let source = try await NotebookPackage.create(in: lib.root.documents, title: "Source", root: lib.root)
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4])
        let asset = try await source.importAsset(png, ext: "png")
        let sourceURL = await source.url
        try await source.close()

        let target = try await NotebookPackage.create(in: lib.root.documents, title: "Target", root: lib.root)
        let targetURL = await target.url
        let existing = await target.manifest.pages.map(\.id)
        try await target.close()

        let a = PageID("MOVED-A"), b = PageID("MOVED-B")
        let pages = [
            PageTransfer(id: a, paper: .template(.grid, spacing: 20), size: .a4, rotation: 1,
                         ink: (ink("a"), 1), objects: note("T1", page: a), assets: [asset], sourcePackage: sourceURL),
            PageTransfer(id: b, paper: Paper(kind: .blank), size: .letter, rotation: 0,
                         ink: nil, objects: nil, assets: [], sourcePackage: sourceURL),
        ]
        try await NotebookPackage.appendPages(pages, toPackageAt: targetURL, root: lib.root)

        let disk = try lib.manifestOnDisk(targetURL)
        #expect(disk.pages.map(\.id) == existing + [a, b])
        #expect(disk.pages[1].size == .a4)
        #expect(disk.pages[1].rotation == 1)
        #expect(disk.pages[1].paper.template == .grid)
        #expect(try lib.read(targetURL, "ink/\(a).nibink") == ink("a"))
        #expect(try lib.read(targetURL, asset) == png)
        let reopened = try await NotebookPackage.open(targetURL, root: lib.root)
        _ = try await reopened.loadPage(a)
        #expect(try await reopened.loadObjects(a) == note("T1", page: a))
        try await reopened.close()
    }

    @Test func createNewDocumentHoldsOnlyTheMovedPages() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let source = try await NotebookPackage.create(in: lib.root.documents, title: "Source", root: lib.root)
        let sourceURL = await source.url
        try await source.close()
        let a = PageID("NEW-A")
        let url = try await NotebookPackage.createNotebook(
            with: [PageTransfer(id: a, paper: .template(.lined, spacing: 24), size: .letter, rotation: 0,
                                ink: (ink("x"), 1), objects: nil, assets: [], sourcePackage: sourceURL)],
            title: "Moved Pages", in: lib.root.documents, root: lib.root)
        let disk = try lib.manifestOnDisk(url)
        #expect(disk.title == "Moved Pages")
        #expect(disk.pages.map(\.id) == [a])
        #expect(try lib.read(url, "ink/\(a).nibink") == ink("x"))
    }

    @Test func aMissingAssetMovesNothing() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let source = try await NotebookPackage.create(in: lib.root.documents, title: "Source", root: lib.root)
        let sourceURL = await source.url
        try await source.close()
        let target = try await NotebookPackage.create(in: lib.root.documents, title: "Target", root: lib.root)
        let targetURL = await target.url
        let before = await target.manifest.pages.map(\.id)
        try await target.close()
        let gone = "assets/" + String(repeating: "0", count: 64) + ".png"
        await #expect(throws: PageTransferError.assetMissing(gone)) {
            try await NotebookPackage.appendPages(
                [PageTransfer(id: PageID("X"), paper: Paper(kind: .blank), size: .letter, rotation: 0,
                              ink: (ink("x"), 1), objects: nil, assets: [gone], sourcePackage: sourceURL)],
                toPackageAt: targetURL, root: lib.root)
        }
        #expect(try lib.manifestOnDisk(targetURL).pages.map(\.id) == before)
        #expect(lib.inkFiles(targetURL).isEmpty)
    }

    @Test func aLockedTargetIsRefusedUntilUnlockedAndStaysSealed() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let source = try await NotebookPackage.create(in: lib.root.documents, title: "Source", root: lib.root)
        let sourceURL = await source.url
        try await source.close()
        let target = try await NotebookPackage.create(in: lib.root.documents, title: "Locked", root: lib.root)
        let targetURL = await target.url
        try await target.close()
        let r = try DocumentLock.setUp(password: "test-password-3", hint: nil, useBiometrics: false,
                                       store: MemoryLockStore(), iterations: 1_000)
        let info = try await DocumentLock.lock(targetURL, libraryKey: r.libraryKey, master: r.master)
        defer { PackageKeyRing.shared.remove(info.lockID) }
        DocumentLock.relock(targetURL)

        let marker = "MOVE-PLAINTEXT-7d2a"
        let page = PageTransfer(id: PageID("L"), paper: Paper(kind: .blank), size: .letter, rotation: 0,
                                ink: (ink(marker), 1), objects: nil, assets: [], sourcePackage: sourceURL)
        await #expect(throws: PackageLockError.locked) {
            try await NotebookPackage.appendPages([page], toPackageAt: targetURL, root: lib.root)
        }
        _ = try DocumentLock.unlock(targetURL, password: "test-password-3")
        try await NotebookPackage.appendPages([page], toPackageAt: targetURL, root: lib.root)
        for rel in try DocumentLock.listing(targetURL).files {
            let data = try Data(contentsOf: targetURL.appending(path: rel))
            #expect(data.range(of: Data(marker.utf8)) == nil, "plaintext in \(rel)")
        }
        let reopened = try await NotebookPackage.open(targetURL, root: lib.root)
        #expect(try await reopened.loadPage(PageID("L")) == .ink(ink(marker)))
        try await reopened.close()
    }
}
