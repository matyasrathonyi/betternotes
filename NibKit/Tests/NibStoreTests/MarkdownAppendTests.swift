import Foundation
import NibMarkdown
import Testing
@testable import NibStore

/// Text added to the end of a Markdown note from outside its editor (the share sheet and Append to Note):
/// one coordinated write, the note's own line endings, and an open editor's next save keeps both sides.
@Suite struct MarkdownAppendTests {
    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "md-append-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func joinsWithOneEmptyLine() {
        #expect(MarkdownNotes.appending("new", to: "# A\n\nold\n") == "# A\n\nold\n\nnew\n")
        #expect(MarkdownNotes.appending("new", to: "old") == "old\n\nnew\n")
        #expect(MarkdownNotes.appending("new", to: "old\n\n\n") == "old\n\nnew\n")
        #expect(MarkdownNotes.appending("new", to: "") == "new\n")
        #expect(MarkdownNotes.appending("new", to: "\n\n") == "new\n")
    }

    @Test func keepsTheNotesLineEndingsAndTrailingSpaces() {
        #expect(MarkdownNotes.appending("a\nb", to: "x\r\ny\r\n") == "x\r\ny\r\n\r\na\r\nb\r\n")
        #expect(MarkdownNotes.appending("a\r\nb\rc", to: "x\n") == "x\n\na\nb\nc\n")
        // Two trailing spaces are a Markdown line break: kept.
        #expect(MarkdownNotes.appending("new", to: "line  \n") == "line  \n\nnew\n")
    }

    /// A NUL from the shared text would leave the note unreadable as text: it is dropped.
    @Test func aNulNeverReachesTheNote() {
        let joined = MarkdownNotes.appending("a\u{0}b", to: "x\n")
        #expect(joined == "x\n\nab\n")
        #expect(MarkdownFileText(data: Data(joined.utf8)) != nil)
    }

    @Test func emptyBlockChangesNothing() {
        #expect(MarkdownNotes.appending("  \n\n", to: "old") == "old")
    }

    @Test func appendsOnDiskAndKeepsTheByteOrderMark() async throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "Links.md")
        try Data([0xEF, 0xBB, 0xBF] + Array("# Links\n".utf8)).write(to: url)
        let io = PackageIO(label: "test.append")
        try await MarkdownNotes.append("[Example](https://example.com/)", to: url, io: io)
        let bytes = [UInt8](try Data(contentsOf: url))
        #expect(bytes.starts(with: [0xEF, 0xBB, 0xBF]))
        #expect(String(decoding: bytes.dropFirst(3), as: UTF8.self) == "# Links\n\n[Example](https://example.com/)\n")
        try await MarkdownNotes.append("second", to: url, io: io)
        #expect(String(decoding: [UInt8](try Data(contentsOf: url)).dropFirst(3), as: UTF8.self)
            == "# Links\n\n[Example](https://example.com/)\n\nsecond\n")
    }

    @Test func neverCreatesOrWritesANoteItCannotRead() async throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let io = PackageIO(label: "test.append")
        let gone = dir.appending(path: "Gone.md")
        await #expect(throws: MarkdownNotes.AppendError.missing) { try await MarkdownNotes.append("x", to: gone, io: io) }
        #expect(!FileManager.default.fileExists(atPath: gone.path))
        let binary = dir.appending(path: "Binary.md")
        let bytes = Data([0xFF, 0xFE, 0x41, 0x00])
        try bytes.write(to: binary)
        await #expect(throws: MarkdownNotes.AppendError.notText) { try await MarkdownNotes.append("x", to: binary, io: io) }
        #expect(try Data(contentsOf: binary) == bytes)
        let folderNote = dir.appending(path: "Folder.md", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folderNote, withIntermediateDirectories: true)
        await #expect(throws: MarkdownNotes.AppendError.missing) { try await MarkdownNotes.append("x", to: folderNote, io: io) }
    }

    @Test func aSymlinkIsNeverFollowed() async throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appending(path: "Outside.md")
        try Data("outside\n".utf8).write(to: target)
        let link = dir.appending(path: "Link.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let io = PackageIO(label: "test.append")
        await #expect(throws: MarkdownNotes.AppendError.missing) { try await MarkdownNotes.append("x", to: link, io: io) }
        #expect(try String(contentsOf: target, encoding: .utf8) == "outside\n")
    }

    /// The note is open: its editor's next save finds the appended text on disk and merges it, so both the typing and
    /// the shared text are in the file.
    @Test func anOpenEditorsNextSaveKeepsTheAppendedText() async throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "Open.md")
        try Data("# Open\n\nfirst\n".utf8).write(to: url)
        let io = PackageIO(label: "test.append")
        let editor = MarkdownNoteFile(url: url, base: nil, io: io)
        guard case .editable(let opened) = try await editor.open() else { Issue.record("not editable"); return }
        try await MarkdownNotes.append("shared", to: url, io: io)
        // The editor typed at the top while the share came in.
        let typed = MarkdownFileText(text: opened.text.replacingOccurrences(of: "# Open", with: "# Open today"))
        let result = try await editor.save(typed)
        #expect(result.merged && result.conflictCopy == nil)
        #expect(try String(contentsOf: url, encoding: .utf8) == "# Open today\n\nfirst\n\nshared\n")
    }

    /// Several appends at once (two shares imported while Append to Note runs) all land, in some order.
    @Test func concurrentAppendsAllLand() async throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "Busy.md")
        try Data("start\n".utf8).write(to: url)
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<8 {
                group.addTask { _ = try? await MarkdownNotes.append("item \(i)", to: url, io: PackageIO(label: "test.append.\(i)")) }
            }
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        for i in 0..<8 { #expect(text.contains("item \(i)\n")) }
        #expect(text.hasPrefix("start\n\n"))
    }
}
