import Foundation
import NibFormat
import NibMarkdown
import Synchronization
import Testing
@testable import NibStore

/// Markdown notes in the library: plain `.md` files listed, renamed, moved, trashed and saved without ever writing
/// over bytes someone else wrote.
@Suite struct MarkdownNoteStoreTests {
    private func write(_ s: String, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(s.utf8).write(to: url)
    }

    private func read(_ url: URL) throws -> String { String(decoding: try Data(contentsOf: url), as: UTF8.self) }

    @Test func scannerListsNotesNotOtherFiles() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let docs = lib.root.documents
        try write("# A\n", docs.appending(path: "Plans.md"))
        try write("x", docs.appending(path: "Folder/Inner.MD"))
        try write("png", docs.appending(path: "Folder/sample.png"))
        try write("{}", docs.appending(path: ".obsidian/app.json"))
        try write("# hidden\n", docs.appending(path: ".trash/Old.md"))
        try FileManager.default.createDirectory(at: docs.appending(path: "Dir.md"), withIntermediateDirectories: true)
        let entries = try await LibraryScanner(root: lib.root).scan()
        #expect(entries.map(\.relativePath) == ["Dir.md", "Folder", "Folder/Inner.MD", "Plans.md"])
        let plans = try #require(entries.first { $0.relativePath == "Plans.md" })
        #expect(plans.kind == .notebook && plans.isMarkdown && plans.displayName == "Plans")
        #expect(entries.first { $0.relativePath == "Dir.md" }?.kind == .folder)
        #expect(DocumentKind.of(package: plans.url) == .markdown)
        let s = try #require(NotebookSummary.read(package: plans.url))
        #expect(s.title == "Plans" && s.id == NotebookSummary.markdownID(plans.url))
    }

    @Test func iCloudListingIncludesNotes() {
        let docs = URL(filePath: "/c/Documents", directoryHint: .isDirectory)
        let items = [
            MetadataSnapshot(url: docs.appending(path: "A/Note.md"), downloadingStatus: NSMetadataUbiquitousItemDownloadingStatusCurrent),
            MetadataSnapshot(url: docs.appending(path: ".obsidian/x.md"), downloadingStatus: nil),
            MetadataSnapshot(url: docs.appending(path: "Bio.nibnote/inner.md"), downloadingStatus: nil),
        ]
        let entries = LibraryListing.entries(from: items, documents: docs)
        #expect(entries.map(\.relativePath) == ["A", "A/Note.md"])
        #expect(entries[1].displayName == "Note" && entries[1].isMarkdown)
    }

    @Test func renameKeepsExtensionAndMoveWorks() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let scanner = LibraryScanner(root: lib.root)
        let note = lib.root.documents.appending(path: "Old.md")
        try write("body\n", note)
        let renamed = try await scanner.rename(note, to: "New name")
        #expect(renamed.lastPathComponent == "New name.md")
        let folder = try await scanner.createFolder(named: "F")
        let moved = try await scanner.move(renamed, to: folder)
        #expect(moved.path.hasSuffix("F/New name.md"))
        #expect(try read(moved) == "body\n")
    }

    @Test func trashAndRestoreKeepTheBytes() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let note = lib.root.documents.appending(path: "Sub/Note.md")
        let bytes = "---\ntitle: x\n---\n# Note\r\nbody without newline"
        try write(bytes, note)
        let store = TrashStore(root: lib.root)
        let item = try await store.trash(note)
        #expect(!FileManager.default.fileExists(atPath: note.path))
        let listed = try await store.items()
        #expect(listed.count == 1 && listed[0].kind == .markdown && listed[0].displayName == "Note.md")
        let back = try await store.restore(listed[0])
        #expect(back.path.hasSuffix("Sub/Note.md"))
        #expect(try read(back) == bytes)
        #expect(!FileManager.default.fileExists(atPath: item.url.path))
    }

    @Test func createAndDuplicate() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let io = PackageIO()
        let a = try await MarkdownNotes.create(in: lib.root.documents, title: "Untitled", io: io)
        let b = try await MarkdownNotes.create(in: lib.root.documents, title: "Untitled", text: "x", io: io)
        #expect(a.lastPathComponent == "Untitled.md" && b.lastPathComponent == "Untitled 2.md")
        #expect(try Data(contentsOf: a).isEmpty)
        let c = try await MarkdownNotes.duplicate(b, title: "Untitled 2", io: io)
        #expect(c.lastPathComponent == "Untitled 2 2.md")
        #expect(try read(c) == "x")
    }

    // MARK: Saving

    @Test func saveWithoutChangeWritesNothing() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let url = lib.root.documents.appending(path: "N.md")
        try write("a\r\nb", url)
        let before = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let file = MarkdownNoteFile(url: url, base: nil, io: PackageIO())
        guard case .editable(let text) = try await file.open() else { Issue.record("not editable"); return }
        try await Task.sleep(for: .milliseconds(20))
        let r = try await file.save(text)
        #expect(r.merged == false)
        let after = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        #expect(before == after)
        #expect(try Data(contentsOf: url) == Data("a\r\nb".utf8))
    }

    /// A save keeps what the note carries besides its bytes: extended attributes (Finder tags) and the creation date
    /// (the atomic write made a new file without them).
    @Test func saveKeepsExtendedAttributesAndCreationDate() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let url = lib.root.documents.appending(path: "Tagged.md")
        try write("a\r\n", url)
        let created = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: url.path)
        let tag = Array("nib-test-tag".utf8)
        #expect(setxattr(url.path, "com.matyasrathonyi.nibtest", tag, tag.count, 0, 0) == 0)
        let file = MarkdownNoteFile(url: url, base: nil, io: PackageIO())
        guard case .editable = try await file.open() else { Issue.record("not editable"); return }
        let r = try await file.save(MarkdownFileText(text: "a\r\nb\r\n", hasBOM: false))
        #expect(r.merged == false)
        #expect(try Data(contentsOf: url) == Data("a\r\nb\r\n".utf8))
        var buffer = [UInt8](repeating: 0, count: 64)
        let n = getxattr(url.path, "com.matyasrathonyi.nibtest", &buffer, buffer.count, 0, 0)
        #expect(n == tag.count && Array(buffer.prefix(max(0, n))) == tag, "the extended attribute was lost")
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.creationDate] as? Date == created)
        // Nothing is left beside the note.
        #expect(try FileManager.default.contentsOfDirectory(atPath: lib.root.documents.path).filter { !$0.hasPrefix(".") } == ["Tagged.md"])
    }

    @Test func replaceKeepsExtendedAttributesAndCreationDate() throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let url = lib.root.documents.appending(path: "Note.md")
        try write("[[Old]]\r\n", url)
        let created = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: url.path)
        let tag = Array("nib-test-tag".utf8)
        #expect(setxattr(url.path, "com.matyasrathonyi.nibtest", tag, tag.count, 0, 0) == 0)
        try FileReplace.replace(url, with: Data("[[New]]\r\n".utf8))
        #expect(try Data(contentsOf: url) == Data("[[New]]\r\n".utf8))
        var buffer = [UInt8](repeating: 0, count: 64)
        let n = getxattr(url.path, "com.matyasrathonyi.nibtest", &buffer, buffer.count, 0, 0)
        #expect(n == tag.count && Array(buffer.prefix(max(0, n))) == tag, "the extended attribute was lost")
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.creationDate] as? Date == created)
    }

    /// A read-only note (mode 444, from a git checkout or an archive) still saves, as it did with the atomic write,
    /// and keeps its mode.
    @Test func readOnlyNoteStillSaves() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let url = lib.root.documents.appending(path: "Locked.md")
        try write("a\n", url)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
        let file = MarkdownNoteFile(url: url, base: nil, io: PackageIO())
        guard case .editable = try await file.open() else { Issue.record("not editable"); return }
        _ = try await file.save(MarkdownFileText(text: "a\nb\n", hasBOM: false))
        #expect(try Data(contentsOf: url) == Data("a\nb\n".utf8))
        #expect((try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue == 0o444)
        #expect(try FileManager.default.contentsOfDirectory(atPath: lib.root.documents.path).filter { !$0.hasPrefix(".") } == ["Locked.md"])
    }

    @Test func outsideChangeIsMergedNotOverwritten() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let url = lib.root.documents.appending(path: "N.md")
        try write("one\ntwo\nthree\n", url)
        let file = MarkdownNoteFile(url: url, base: nil, io: PackageIO())
        _ = try await file.open()
        try write("one\ntwo\nthree\nfour from Obsidian\n", url)
        let r = try await file.save(MarkdownFileText(text: "ONE\ntwo\nthree\n"))
        #expect(r.merged && r.conflictCopy == nil)
        #expect(try read(url) == "ONE\ntwo\nthree\nfour from Obsidian\n")
        #expect(r.onDisk.text == "ONE\ntwo\nthree\nfour from Obsidian\n")
    }

    @Test func trueConflictKeepsBoth() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let url = lib.root.documents.appending(path: "N.md")
        try write("a\nb\nc\n", url)
        let file = MarkdownNoteFile(url: url, base: nil, io: PackageIO())
        _ = try await file.open()
        try write("a\nTHEIRS\nc\n", url)
        let r = try await file.save(MarkdownFileText(text: "a\nOURS\nc\n"))
        #expect(try read(url) == "a\nOURS\nc\n")
        let copy = try #require(r.conflictCopy)
        #expect(copy.lastPathComponent.hasPrefix("N (conflict "))
        #expect(try read(copy) == "a\nTHEIRS\nc\n")
    }

    @Test func deletedFileIsNotRecreated() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let url = lib.root.documents.appending(path: "N.md")
        try write("a\n", url)
        let file = MarkdownNoteFile(url: url, base: nil, io: PackageIO())
        _ = try await file.open()
        try FileManager.default.removeItem(at: url)
        #expect(try await file.readRemote() == .missing)
        await #expect(throws: MarkdownNoteFile.SaveError.missing) {
            _ = try await file.save(MarkdownFileText(text: "a\nb\n"))
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(file.base == Data("a\n".utf8))
    }

    @Test func savesQueueAndEachSeesTheLastWrite() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let url = lib.root.documents.appending(path: "N.md")
        try write("a\n", url)
        let file = MarkdownNoteFile(url: url, base: nil, io: PackageIO())
        _ = try await file.open()
        // Two saves at once (the editor's and the Mac's blocking one): the second sees the first's bytes as its base,
        // so it writes without a merge or a conflict copy.
        async let one = file.save(MarkdownFileText(text: "a\nb\n"))
        async let two = file.save(MarkdownFileText(text: "a\nb\nc\n"))
        let (r1, r2) = try await (one, two)
        #expect(r1.conflictCopy == nil && r2.conflictCopy == nil)
        let names = try FileManager.default.contentsOfDirectory(atPath: lib.root.documents.path)
        #expect(names == ["N.md"])
        let final = try read(url)
        #expect(final == "a\nb\n" || final == "a\nb\nc\n")
        #expect(file.base == Data(final.utf8))
    }

    @Test func notUTF8OpensReadOnlyAndIsNeverWritten() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let url = lib.root.documents.appending(path: "Latin1.md")
        try Data([0x63, 0x61, 0x66, 0xE9, 0x0A]).write(to: url)
        let file = MarkdownNoteFile(url: url, base: nil, io: PackageIO())
        guard case .readOnly = try await file.open() else { Issue.record("should be read only"); return }
        #expect(try Data(contentsOf: url) == Data([0x63, 0x61, 0x66, 0xE9, 0x0A]))
    }

    @Test func remoteReadsCompareWithTheBase() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let url = lib.root.documents.appending(path: "N.md")
        try write("a\n", url)
        let file = MarkdownNoteFile(url: url, base: nil, io: PackageIO())
        _ = try await file.open()
        #expect(try await file.readRemote() == .unchanged)
        try write("a\nb\n", url)
        guard case .changed(let t?, let data) = try await file.readRemote() else { Issue.record("no change"); return }
        #expect(t.text == "a\nb\n")
        file.accept(data)
        #expect(try await file.readRemote() == .unchanged)
    }

    @Test func conflictCopyNames() {
        let url = URL(filePath: "/x/Plan.md")
        let d = ISO8601DateFormatter().date(from: "2026-12-08T09:12:00Z")!
        let n = MarkdownNotes.conflictCopyName(for: url, date: d, existing: [])
        #expect(n.hasPrefix("Plan (conflict 2026-12-08 ") && n.hasSuffix(").md"))
        #expect(MarkdownNotes.conflictCopyName(for: url, date: d, existing: [n]) != n)
    }

    // MARK: Watching

    /// Counts changes; `next` waits (without blocking a thread) until the count passes `n`.
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func bump() { lock.lock(); n += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
        func wait(past old: Int, seconds: Double = 5) async -> Bool {
            let end = ContinuousClock.now + .seconds(seconds)
            while ContinuousClock.now < end {
                if value > old { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return value > old
        }
    }

    @Test func watcherSeesPlainWritesAndAtomicReplaces() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let url = lib.root.documents.appending(path: "W.md")
        try write("a\n", url)
        let count = Counter()
        let watcher = FileChangeWatcher(url: url) { count.bump() }
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(100))
        // An in-place write (no coordination, as a text editor or a script does).
        var c = count.value
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd(); try h.write(contentsOf: Data("b\n".utf8)); try h.close()
        #expect(await count.wait(past: c))
        // An atomic replace (a temporary file renamed over), then an in-place write to the new file.
        c = count.value
        try Data("x\n".utf8).write(to: url, options: .atomic)
        #expect(await count.wait(past: c))
        try await Task.sleep(for: .milliseconds(100))
        c = count.value
        let h2 = try FileHandle(forWritingTo: url)
        try h2.seekToEnd(); try h2.write(contentsOf: Data("y\n".utf8)); try h2.close()
        #expect(await count.wait(past: c))
        // Moved: the new path is watched.
        let moved = lib.root.documents.appending(path: "Moved.md")
        try FileManager.default.moveItem(at: url, to: moved)
        watcher.move(to: moved)
        try await Task.sleep(for: .milliseconds(100))
        c = count.value
        let h3 = try FileHandle(forWritingTo: moved)
        try h3.seekToEnd(); try h3.write(contentsOf: Data("z\n".utf8)); try h3.close()
        #expect(await count.wait(past: c))
    }

    @Test func watcherFollowsARenameButNotASaveByRename() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let url = lib.root.documents.appending(path: "R.md")
        try write("a\n", url)
        let moves = Mutex<[String]>([])
        let count = Counter()
        let watcher = FileChangeWatcher(url: url, onMove: { u in moves.withLock { $0.append(u.lastPathComponent) } }) {
            count.bump()
        }
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(100))
        // An editor saving by renaming the original away and writing a new file: a change, not a move.
        var c = count.value
        try FileManager.default.moveItem(at: url, to: lib.root.documents.appending(path: "R.md~"))
        try write("b\n", url)
        #expect(await count.wait(past: c))
        try await Task.sleep(for: .milliseconds(500))
        #expect(moves.withLock { $0 }.isEmpty)
        // Renamed in Finder or Obsidian: followed.
        let renamed = lib.root.documents.appending(path: "Renamed.md")
        try FileManager.default.moveItem(at: url, to: renamed)
        let end = ContinuousClock.now + .seconds(5)
        while moves.withLock({ $0.isEmpty }), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
        #expect(moves.withLock { $0 } == ["Renamed.md"])
        c = count.value
        let h = try FileHandle(forWritingTo: renamed)
        try h.seekToEnd(); try h.write(contentsOf: Data("c\n".utf8)); try h.close()
        #expect(await count.wait(past: c))
    }

    @Test func watcherKnowsWhereAFolderMoveTookTheFile() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let url = lib.root.documents.appending(path: "A/Deep.md")
        try write("a\n", url)
        let watcher = FileChangeWatcher(url: url) {}
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(100))
        try FileManager.default.moveItem(at: lib.root.documents.appending(path: "A"), to: lib.root.documents.appending(path: "B"))
        let now = try #require(watcher.currentURL())
        #expect(now.resolvingSymlinksInPath().path == lib.root.documents.appending(path: "B/Deep.md").resolvingSymlinksInPath().path)
    }

    @Test func theSameTheirsIsCopiedOnce() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let url = lib.root.documents.appending(path: "N.md")
        try write("a\n", url)
        let file = MarkdownNoteFile(url: url, base: nil, io: PackageIO())
        _ = try await file.open()
        let first = try await file.keepConflictCopy(Data("theirs\n".utf8))
        let again = try await file.keepConflictCopy(Data("theirs\n".utf8))
        #expect(first != nil && again == nil)
        let other = try await file.keepConflictCopy(Data("other\n".utf8))
        #expect(other != nil && other != first)
    }
}
