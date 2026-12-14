import Foundation
import NibImportModel
import Testing

/// The engine of a build without the importer: every picked file is refused, nothing is planned or written.
struct UnavailableImportEngineTests {
    @Test func everyPickedFileIsRefusedWithOneReason() async throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "no-importer-\(UUID().uuidString)",
                                                                  directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let urls = [tmp.appending(path: "a.zip"), tmp.appending(path: "b.notes")]
        let engine = UnavailableImportEngine()
        let plan = engine.plan(urls)
        #expect(plan.items.isEmpty)
        #expect(plan.sources.map(\.kind) == [.unsupported, .unsupported])
        #expect(plan.refused.map(\.name) == ["a.zip", "b.notes"])
        let report = await engine.run(plan, request: LibraryImportRequest(destination: tmp, library: tmp, staging: tmp),
                                      resuming: nil, progress: { _ in })
        #expect(report.notebooks.isEmpty)
        #expect(report.refused.allSatisfy { $0.reason == UnavailableImportEngine.reason })
        #expect(report.finishedAt != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: tmp.path).isEmpty)
    }
}
