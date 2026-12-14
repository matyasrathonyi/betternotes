import Foundation
import NibFormat
import NibPerf
import NibStore
import Testing

/// `NIB_PERF=1 swift test --filter BackupPerfTests`: backup and restore of the `library-200` fixture
/// (with stand-in ink bytes), timed on the host. Skipped otherwise to keep `swift test` quick.
@Suite struct BackupPerfTests {
    @Test func backupAndRestoreLibrary200() async throws {
        guard ProcessInfo.processInfo.environment["NIB_PERF"] != nil else { return }
        let base = FileManager.default.temporaryDirectory.appending(path: "nibperf-backup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let root = StorageRoot.local(documents: base.appending(path: "Documents"), applicationSupport: base.appending(path: "Support"))
        try root.prepareLocalFolders()
        let spec = FixtureSpec.preset("library-200")!
        let report = try await FixtureGenerator.generate(spec, root: root) { seed, strokes, _ in
            (Data(repeating: UInt8(truncatingIfNeeded: seed), count: strokes * 120), 1)
        }
        let archive = base.appending(path: "out/backup.zip")
        var clock = ContinuousClock.now
        try await LibraryBackup.makeArchive(of: root.documents, to: archive)
        let backupMs = (ContinuousClock.now - clock) / .milliseconds(1)
        let zipBytes = (try? archive.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        clock = ContinuousClock.now
        let restored = try await LibraryBackup.restore(archive, root: root)
        let restoreMs = (ContinuousClock.now - clock) / .milliseconds(1)
        print("[NibPerf] library-200 (\(report.notebooks) notebooks, \(report.pages) pages): backup \(Int(backupMs)) ms, zip \(zipBytes / 1024) KB; restore \(Int(restoreMs)) ms, \(restored.notebooks) notebooks")
        #expect(restored.notebooks == report.notebooks)
    }
}
