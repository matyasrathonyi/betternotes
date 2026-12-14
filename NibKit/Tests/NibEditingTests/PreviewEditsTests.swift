import Foundation
import Testing
import NibEditing

@Suite struct PreviewEditsTests {
    /// A package-like folder: `thumb.png` (unless `preview` is nil) and `content/ink.bin`, with those dates.
    private func package(preview: Date?, content: Date) throws -> (thumb: URL, content: URL, root: URL) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "preview-\(UUID().uuidString)")
        let folder = root.appending(path: "content")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let ink = folder.appending(path: "ink.bin")
        try Data([1]).write(to: ink)
        try fm.setAttributes([.modificationDate: content], ofItemAtPath: ink.path)
        let thumb = root.appending(path: "thumb.png")
        if let preview {
            try Data([2]).write(to: thumb)
            try fm.setAttributes([.modificationDate: preview], ofItemAtPath: thumb.path)
        }
        return (thumb, folder, root)
    }

    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)

    @Test func unchangedWithCurrentPreviewSkips() throws {
        let p = try package(preview: t0, content: t0.addingTimeInterval(2)) // the save right after the preview
        defer { try? FileManager.default.removeItem(at: p.root) }
        #expect(!PreviewEdits().needsWrite(existing: p.thumb, content: [p.content], always: false))
    }

    @Test func missingPreviewIsWritten() throws {
        let p = try package(preview: nil, content: t0)
        defer { try? FileManager.default.removeItem(at: p.root) }
        #expect(PreviewEdits().needsWrite(existing: p.thumb, content: [p.content], always: false))
    }

    @Test func contentSavedWithoutPreviewIsRepaired() throws {
        // Saved by a window close or Quit, which write no preview: the next close writes it.
        let p = try package(preview: t0, content: t0.addingTimeInterval(600))
        defer { try? FileManager.default.removeItem(at: p.root) }
        #expect(PreviewEdits().needsWrite(existing: p.thumb, content: [p.content], always: false))
    }

    @Test func editAfterOpenIsWrittenOnce() throws {
        let p = try package(preview: t0, content: t0)
        defer { try? FileManager.default.removeItem(at: p.root) }
        var e = PreviewEdits()
        e.edited()
        #expect(e.needsWrite(existing: p.thumb, content: [p.content], always: false))
        e.wrote(e.mark)
        #expect(!e.needsWrite(existing: p.thumb, content: [p.content], always: false))
    }

    @Test func editDuringWriteKeepsItStale() throws {
        let p = try package(preview: t0, content: t0)
        defer { try? FileManager.default.removeItem(at: p.root) }
        var e = PreviewEdits()
        e.edited()
        let rendered = e.mark
        e.edited() // typed while the preview was being written
        e.wrote(rendered)
        #expect(e.needsWrite(existing: p.thumb, content: [p.content], always: false))
    }

    @Test func launchArgumentAlwaysWrites() throws {
        let p = try package(preview: t0, content: t0)
        defer { try? FileManager.default.removeItem(at: p.root) }
        #expect(PreviewEdits().needsWrite(existing: p.thumb, content: [p.content], always: true))
    }
}
