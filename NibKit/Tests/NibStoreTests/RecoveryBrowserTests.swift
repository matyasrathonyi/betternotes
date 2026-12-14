import Foundation
import Testing
import NibFormat
@testable import NibStore

@Suite struct RecoveryBrowserTests {
    @Test func snapshotRestoresAsNewNotebook() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let a = try await NotebookPackage.create(in: lib.root.documents, title: "Chem", root: lib.root, attachPresenter: false)
        let url = await a.url
        let id = await a.manifest.id
        _ = try await a.close()
        let snaps = SnapshotStore(root: lib.root)
        let snap = try #require(try await snaps.take(url, notebookID: id, reason: .manual))
        #expect(RecoveryBrowser.title(of: snap) == "Chem")
        let restored = try await RecoveryBrowser.restore(snap, title: "Chem", root: lib.root)
        let m = try lib.manifestOnDisk(restored)
        #expect(m.id != id && m.title.hasPrefix("Chem (Snapshot "))
        #expect(try lib.manifestOnDisk(url).id == id)
    }

    @Test func recoveredPagesBecomeANotebook() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let folder = lib.root.recovered.appending(path: "abc", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try ink("one").write(to: folder.appending(path: "p1.nibink"))
        try ink("two").write(to: folder.appending(path: "p2.nibink"))
        try Data().write(to: folder.appending(path: "empty.nibink"))
        // A PencilKit page salvaged before Nib's own ink file is not listed and never restored (no converter).
        let legacy = Data("wrd-old-pencilkit".utf8)
        try legacy.write(to: folder.appending(path: "p0.pkdrawing"))
        let groups = RecoveryBrowser.recoveredGroups(root: lib.root)
        #expect(groups.count == 1 && groups[0].inkFiles.count == 3)
        let url = try await RecoveryBrowser.restore(groups[0], title: "Bio", root: lib.root)
        #expect(try Data(contentsOf: folder.appending(path: "p0.pkdrawing")) == legacy)
        let m = try lib.manifestOnDisk(url)
        #expect(m.title == "Recovered Pages, Bio" && m.pages.count == 2)
        let inks = Set(try m.pages.map { try lib.read(url, "ink/\($0.id.rawValue).nibink") })
        #expect(inks == [ink("one"), ink("two")])
        try RecoveryBrowser.delete(groups[0])
        #expect(RecoveryBrowser.recoveredGroups(root: lib.root).isEmpty)
    }
}
