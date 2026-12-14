import Foundation
import NibFormat
import Testing
@testable import NibStore

/// An image pasted into another notebook gets its asset
/// copied into that notebook, read from the source package even after the source was closed.
@Suite struct AssetCopyTests {
    @Test func assetReadFromClosedNotebookImportsIntoAnother() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let a = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let b = try await NotebookPackage.create(in: lib.root.documents, title: "B", root: lib.root)
        let bytes = Data((0..<500).map { UInt8($0 % 251) })
        let path = try await a.importAsset(bytes, ext: "png")
        let aURL = await a.url
        try await a.close()

        let read = try await NotebookPackage.readAsset(path, inPackageAt: aURL)
        #expect(read == bytes)
        let copied = try await b.importAsset(read, ext: (path as NSString).pathExtension)
        #expect(copied == path)
        let bURL = await b.url
        #expect(FileManager.default.contents(atPath: bURL.appending(path: copied).path) == bytes)
    }

    @Test func missingOrOutsideAssetIsRefused() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let a = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await a.url
        await #expect(throws: StoreError.notDownloaded("assets/nothing.png")) {
            _ = try await NotebookPackage.readAsset("assets/nothing.png", inPackageAt: url)
        }
        for bad in ["manifest.json", "assets/../manifest.json", "assets/", "ink/x.pkdrawing", "assets/a/b.png"] {
            #expect(!NotebookPackage.isAssetPath(bad), "\(bad)")
            await #expect(throws: StoreError.notAPackage(bad)) {
                _ = try await NotebookPackage.readAsset(bad, inPackageAt: url)
            }
        }
        #expect(NotebookPackage.isAssetPath("assets/abc.png"))
    }
}

/// Importing an asset after the package moved away fails and never recreates a
/// ghost package at the old path.
@Suite struct AssetGhostTests {
    @Test func importAssetAfterMoveRefusesAndLeavesNoGhost() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Bio", root: lib.root)
        let url = await pkg.url
        let moved = url.deletingLastPathComponent().appending(path: "Renamed.nibnote")
        try FileManager.default.moveItem(at: url, to: moved)
        await #expect(throws: StoreError.packageMissing(url.lastPathComponent)) {
            _ = try await pkg.importAsset(Data(repeating: 7, count: 64), ext: "png")
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(await pkg.saveStatus.state == .packageMissing)
        // Once the package learns where it went, imports work again.
        await pkg.didMove(to: moved)
        let path = try await pkg.importAsset(Data(repeating: 7, count: 64), ext: "png")
        #expect(FileManager.default.fileExists(atPath: moved.appending(path: path).path))
    }

    @Test func importAssetIntoFolderWithoutManifestIsRefused() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Gone", root: lib.root)
        let url = await pkg.url
        try FileManager.default.removeItem(at: url.appending(path: "manifest.json"))
        await #expect(throws: StoreError.packageMissing(url.lastPathComponent)) {
            _ = try await pkg.importAsset(Data(repeating: 1, count: 16), ext: "png")
        }
        #expect(!FileManager.default.fileExists(atPath: url.appending(path: "assets").path))
    }
}
