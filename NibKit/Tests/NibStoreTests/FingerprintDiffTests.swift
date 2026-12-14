import Foundation
import Testing
@testable import NibStore

@Suite struct FingerprintDiffTests {
    @Test func onlyChangedAndRemovedIdsComeOut() {
        let d = FingerprintDiff(old: ["a": "1", "b": "2", "c": "3"], new: ["a": "1", "b": "20", "d": "4"])
        #expect(d.changed == ["b", "d"] && d.removed == ["c"])
        #expect(FingerprintDiff(old: ["a": "1"], new: ["a": "1"]).isEmpty)
    }

    @Test func storedFingerprintsRoundTripAndDamageMeansRebuild() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "fp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "spotlight.json")
        #expect(FingerprintDiff.load(url) == nil)
        try FingerprintDiff.save(["a": "1"], to: url)
        #expect(FingerprintDiff.load(url) == ["a": "1"])
        try Data("not json".utf8).write(to: url)
        #expect(FingerprintDiff.load(url) == nil)
    }
}

/// Upload progress alone does not ask the library to rescan (a whole-library import's upload reloaded
/// the library about every second).
@MainActor @Suite struct MonitorStructureTests {
    static func entry(_ name: String, upload: UploadState?) -> LibraryEntry {
        LibraryEntry(id: URL(filePath: "/L/\(name).nibnote"), kind: .notebook, displayName: name, relativePath: "\(name).nibnote",
                     parentPath: "", downloadState: .current, hasConflicts: false, modified: Date(timeIntervalSince1970: 1),
                     uploadState: upload)
    }

    @Test func uploadStatesChangeEntriesButNotTheStructure() {
        let m = LibraryMonitor()
        m.publish([Self.entry("A", upload: .waiting)])
        #expect(m.structureRevision == 1)
        m.publish([Self.entry("A", upload: .uploading)])
        #expect(m.structureRevision == 1 && m.entries.first?.uploadState == .uploading)
        m.publish([Self.entry("A", upload: .uploading)])
        #expect(m.structureRevision == 1)
        m.publish([Self.entry("A", upload: .uploaded), Self.entry("B", upload: .waiting)])
        #expect(m.structureRevision == 2 && m.entries.count == 2)
    }
}
