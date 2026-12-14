import Foundation
import Testing
import NibFormat
@testable import NibStore

/// The open package keeps the notebook's original ink before page conversion.
@Suite struct InkConversionSnapshotTests {
    @Test func openPackageTakesAConversionSnapshotEvenRightAfterAnother() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let a = try await NotebookPackage.create(in: lib.root.documents, title: "Ink", root: lib.root, attachPresenter: false)
        let id = await a.manifest.id
        let url = await a.url
        let snaps = SnapshotStore(root: lib.root)
        _ = try await snaps.take(url, notebookID: id, reason: .sessionStart)
        let info = try #require(try await a.takeSnapshot(.beforeInkConversion))
        #expect(info.reason == .beforeInkConversion)
        let listed = await snaps.list(notebookID: id)
        #expect(listed.contains { $0.reason == .beforeInkConversion && $0.folder.lastPathComponent == info.folder.lastPathComponent })
        #expect(try lib.manifestOnDisk(info.package).id == id)
        _ = try await a.close()
    }
}
