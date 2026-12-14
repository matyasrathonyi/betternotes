import Foundation
import Testing
import NibFormat
@testable import NibStore

@Suite struct LibraryBackupTests {
    /// Backup of a library with a folder, then restore into the same library: everything comes back in
    /// `Restored <day>`, with new manifest ids and the same titles and ink.
    @Test func backupAndRestoreRoundTrip() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let docs = lib.root.documents
        let a = try await NotebookPackage.create(in: docs, title: "Biology", root: lib.root, attachPresenter: false)
        let page = await a.manifest.pages[0].id
        _ = try await a.loadPage(page)
        try await a.stage(page: page, data: ink("cell"), contentVersion: 1, editGeneration: 1)
        _ = try await a.close()
        let folder = docs.appending(path: "School", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{\"rgba\":\"#FF0000FF\"}".utf8).write(to: folder.appending(path: ".nibfolder.json"))
        let b = try await NotebookPackage.create(in: folder, title: "Math", root: lib.root, attachPresenter: false)
        _ = try await b.close()
        let originalID = try lib.manifestOnDisk(await a.url).id

        let archive = lib.base.appending(path: "out/\(LibraryBackup.archiveName()).zip")
        try await LibraryBackup.makeArchive(of: docs, to: archive)
        #expect(FileManager.default.fileExists(atPath: archive.path))
        let reader = try ZipReader(url: archive)
        #expect(reader.entries.contains { $0.path.hasSuffix("manifest.json") })

        let day = Date(timeIntervalSince1970: 1_793_000_000)
        let report = try await LibraryBackup.restore(archive, root: lib.root, now: day)
        #expect(report.notebooks == 2 && report.folders == 1)
        let restored = docs.appending(path: report.folder, directoryHint: .isDirectory)
        #expect(report.folder.hasPrefix("Restored "))
        let bio = restored.appending(path: "Biology.nibnote")
        let manifest = try lib.manifestOnDisk(bio)
        #expect(manifest.title == "Biology" && manifest.id != originalID)
        #expect(try lib.read(bio, "ink/\(page.rawValue).nibink") == ink("cell"))
        #expect(FileManager.default.fileExists(atPath: restored.appending(path: "School/Math.nibnote/manifest.json").path))
        #expect(FileManager.default.fileExists(atPath: restored.appending(path: "School/.nibfolder.json").path))
        // Nothing is left in staging.
        let staging = lib.root.support.appending(path: "Staging")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []).isEmpty)

        // A second restore the same day gets its own folder.
        let again = try await LibraryBackup.restore(archive, root: lib.root, now: day)
        #expect(again.folder != report.folder)
    }

    /// Every kind comes back from a backup (restore used to skip Markdown notes): a notebook, a whiteboard,
    /// a Document, a Hybrid Document, a study set and Markdown notes, with a Markdown note's picture beside it. Packages
    /// keep their content; Markdown notes and their files keep their exact bytes and names.
    @Test func restoreBringsBackEveryKind() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let docs = lib.root.documents
        let fm = FileManager.default
        let notebook = try await NotebookPackage.create(in: docs, title: "Ink", root: lib.root, attachPresenter: false)
        let page = await notebook.manifest.pages[0].id
        _ = try await notebook.loadPage(page)
        try await notebook.stage(page: page, data: ink("line"), contentVersion: 1, editGeneration: 1)
        _ = try await notebook.close()
        let notebookURL = await notebook.url
        let board = try await WhiteboardPackage.create(in: docs, title: "Board", root: lib.root)
        let boardURL = await board.url
        var text = TextDocument.empty()
        text.blocks[0].text = "Plain doc"
        let document = try await TextDocumentPackage.create(in: docs, title: "Plain doc", document: text, root: lib.root)
        let documentURL = await document.url
        var hybridText = TextDocument.empty()
        hybridText.blocks[0].text = "Hybrid doc"
        hybridText.markdownTyping = true
        let hybrid = try await TextDocumentPackage.create(in: docs, title: "Hybrid doc", document: hybridText, root: lib.root)
        let hybridURL = await hybrid.url
        let study = try await StudySetPackage.create(in: docs, title: "Cards", root: lib.root)
        let studyURL = await study.url

        // Markdown notes: one at the top with a picture beside it, one in a folder, one with a byte order mark and
        // Windows line endings (the bytes must survive as they are).
        let io = PackageIO(label: "test")
        let top = try await MarkdownNotes.create(in: docs, title: "Plan", text: "# Plan\n\n![[sketch.png]]\n", io: io)
        let picture = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        try picture.write(to: docs.appending(path: "sketch.png"))
        let folder = docs.appending(path: "Work", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let nested = try await MarkdownNotes.create(in: folder, title: "Inside", text: "nested\n", io: io)
        let odd = folder.appending(path: "Odd.MD")
        let oddBytes = Data([0xEF, 0xBB, 0xBF]) + Data("first\r\nsecond\r\n".utf8)
        try oddBytes.write(to: odd)
        let topBytes = try Data(contentsOf: top)
        let nestedBytes = try Data(contentsOf: nested)

        let archive = lib.base.appending(path: "out/kinds.zip")
        try await LibraryBackup.makeArchive(of: docs, to: archive)
        let report = try await LibraryBackup.restore(archive, root: lib.root, now: Date(timeIntervalSince1970: 1_793_000_000))
        #expect(report.notebooks == 5)
        #expect(report.markdownNotes == 3)
        #expect(report.files == 1)
        #expect(report.folders == 1)
        #expect(report.notes == 8)

        let restored = docs.appending(path: report.folder, directoryHint: .isDirectory)
        func restoredURL(_ original: URL) -> URL {
            restored.appending(path: relativePath(of: original, in: docs)!)
        }
        // Packages: each kind with its content and a new id.
        let kinds: [(URL, DocumentKind)] = [(notebookURL, .notebook), (boardURL, .whiteboard), (documentURL, .textDocument),
                                            (hybridURL, .textDocument), (studyURL, .studySet)]
        for (original, kind) in kinds {
            let copy = try lib.manifestOnDisk(restoredURL(original))
            let source = try lib.manifestOnDisk(original)
            #expect(copy.kind == kind)
            #expect(copy.title == source.title)
            #expect(copy.id != source.id)
        }
        #expect(try lib.read(restoredURL(notebookURL), "ink/\(page.rawValue).nibink") == ink("line"))
        #expect(try lib.read(restoredURL(documentURL), TextDocument.path) == lib.read(documentURL, TextDocument.path))
        let hybridBack = try NibJSON.decode(TextDocument.self, from: lib.read(restoredURL(hybridURL), TextDocument.path))
        #expect(hybridBack.markdownTyping == true && hybridBack.blocks[0].text == "Hybrid doc")
        #expect(try lib.read(restoredURL(studyURL), StudySet.path) == lib.read(studyURL, StudySet.path))
        // Markdown notes and the picture: same names, same bytes.
        #expect(try Data(contentsOf: restoredURL(top)) == topBytes)
        #expect(try Data(contentsOf: restoredURL(nested)) == nestedBytes)
        #expect(try Data(contentsOf: restored.appending(path: "Work/Odd.MD")) == oddBytes)
        #expect(try Data(contentsOf: restored.appending(path: "sketch.png")) == picture)
        // The originals are untouched.
        #expect(try Data(contentsOf: top) == topBytes)
        #expect(try Data(contentsOf: odd) == oddBytes)
        // The library lists the restored Markdown notes.
        let listed = try await LibraryScanner(root: lib.root).scan().filter { $0.relativePath.hasPrefix(report.folder + "/") }
        #expect(listed.filter(\.isMarkdown).count == 3)
        // Nothing is left in staging.
        let staging = lib.root.support.appending(path: "Staging")
        #expect(((try? fm.contentsOfDirectory(atPath: staging.path)) ?? []).isEmpty)
    }

    /// A backup of a library that holds only Markdown notes restores them (it used to answer "nothing to restore").
    @Test func markdownOnlyBackupRestores() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let docs = lib.root.documents
        let note = try await MarkdownNotes.create(in: docs, title: "Only", text: "just text\n", io: PackageIO(label: "test"))
        let archive = lib.base.appending(path: "out/md.zip")
        try await LibraryBackup.makeArchive(of: docs, to: archive)
        let report = try await LibraryBackup.restore(archive, root: lib.root)
        #expect(report.notebooks == 0 && report.markdownNotes == 1 && report.notes == 1)
        let back = docs.appending(path: report.folder).appending(path: note.lastPathComponent)
        #expect(try Data(contentsOf: back) == Data(contentsOf: note))
    }

    /// A damaged notebook in the backup is skipped and counted; everything else comes back. A library made of one
    /// folder keeps that folder. Hidden files and `__MACOSX` beside notes stay out.
    @Test func damagedItemIsSkippedAndOneFolderLibraryKeepsItsFolder() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let docs = lib.root.documents
        let fm = FileManager.default
        let folder = docs.appending(path: "Vault", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let note = try await MarkdownNotes.create(in: folder, title: "Kept", text: "fine\n", io: PackageIO(label: "test"))
        let pictures = folder.appending(path: "attachments", directoryHint: .isDirectory)
        try fm.createDirectory(at: pictures, withIntermediateDirectories: true)
        try Data([7, 7]).write(to: pictures.appending(path: "a.png"))
        try Data("x".utf8).write(to: folder.appending(path: ".hidden"))
        let broken = folder.appending(path: "Broken.NIBNOTE", directoryHint: .isDirectory)
        try fm.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: broken.appending(path: NibFormat.manifestFileName))

        let archive = lib.base.appending(path: "out/damaged.zip")
        try await LibraryBackup.makeArchive(of: docs, to: archive)
        let report = try await LibraryBackup.restore(archive, root: lib.root)
        #expect(report.markdownNotes == 1 && report.notebooks == 0 && report.skipped == 1 && report.files == 1)
        let restored = docs.appending(path: report.folder, directoryHint: .isDirectory)
        #expect(try Data(contentsOf: restored.appending(path: "Vault/\(note.lastPathComponent)")) == Data(contentsOf: note))
        #expect(try Data(contentsOf: restored.appending(path: "Vault/attachments/a.png")) == Data([7, 7]))
        #expect(!fm.fileExists(atPath: restored.appending(path: "Vault/.hidden").path))
        #expect(!fm.fileExists(atPath: restored.appending(path: "Vault/Broken.NIBNOTE").path))
    }

    /// A restore whose every item fails reports the failure and leaves the library as it was.
    @Test func failedRestoreLeavesNothingBehind() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let docs = lib.root.documents
        let broken = docs.appending(path: "Broken.nibnote", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: broken.appending(path: NibFormat.manifestFileName))
        let archive = lib.base.appending(path: "out/broken.zip")
        try await LibraryBackup.makeArchive(of: docs, to: archive)
        let before = Set(try FileManager.default.contentsOfDirectory(atPath: docs.path))
        await #expect(throws: (any Error).self) { try await LibraryBackup.restore(archive, root: lib.root) }
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: docs.path)) == before)
    }

    /// A backup with files but no note of any kind is refused, and leaves no folder behind.
    @Test func backupWithoutNotesIsRefused() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let docs = lib.root.documents
        try Data([1, 2, 3]).write(to: docs.appending(path: "photo.png"))
        let archive = lib.base.appending(path: "out/none.zip")
        try await LibraryBackup.makeArchive(of: docs, to: archive)
        let before = Set(try FileManager.default.contentsOfDirectory(atPath: docs.path))
        await #expect(throws: LibraryBackup.BackupError.nothingToRestore) {
            try await LibraryBackup.restore(archive, root: lib.root)
        }
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: docs.path)) == before)
    }

    @Test func refusesWithoutSpace() async throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let archive = lib.base.appending(path: "x.zip")
        await #expect(throws: LibraryBackup.BackupError.self) {
            try await LibraryBackup.makeArchive(of: lib.root.documents, to: archive, space: { _ in 1 })
        }
        #expect(!FileManager.default.fileExists(atPath: archive.path))
    }

    @Test func rejectsNonArchivesAndUnsafePaths() throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let junk = lib.base.appending(path: "junk.zip")
        try Data(repeating: 7, count: 100).write(to: junk)
        #expect(throws: LibraryBackup.BackupError.notAnArchive) { try ZipReader(url: junk) }
        #expect(ZipReader.safePath("a/b.json") == "a/b.json")
        #expect(ZipReader.safePath("../evil") == nil)
        #expect(ZipReader.safePath("/etc/passwd") == nil)
        #expect(ZipReader.safePath("a/../../b") == nil)
    }

    @Test func storedEntriesAndChecksum() throws {
        let lib = try TempLibrary()
        defer { lib.cleanup() }
        let payload = Data("hello backup".utf8)
        let zip = lib.base.appending(path: "stored.zip")
        try Self.storedZip(name: "Doc.nibnote/manifest.json", payload: payload).write(to: zip)
        let out = lib.base.appending(path: "out", directoryHint: .isDirectory)
        try ZipReader(url: zip).extractAll(to: out)
        #expect(try Data(contentsOf: out.appending(path: "Doc.nibnote/manifest.json")) == payload)

        var damaged = try Self.storedZip(name: "a.txt", payload: payload)
        damaged[30 + 5] ^= 0xFF // flip a payload byte
        try damaged.write(to: zip)
        #expect(throws: LibraryBackup.BackupError.self) { try ZipReader(url: zip).extractAll(to: out) }
    }

    @Test func pruneKeepsNewest() {
        let names = ["Betternotes Backup 2026-10-01.zip", "Betternotes Backup 2026-10-08.zip", "notes.pdf",
                     "Betternotes Backup 2026-10-15.zip", "Betternotes Backup 2026-10-22.zip", "Betternotes Backup 2026-10-29.zip"]
        #expect(LibraryBackup.archivesToPrune(in: names, keep: 4) == ["Betternotes Backup 2026-10-01.zip"])
        #expect(LibraryBackup.archivesToPrune(in: names, keep: 10).isEmpty)
    }

    /// A one-entry ZIP with a stored (uncompressed) file.
    static func storedZip(name: String, payload: Data) -> Data {
        var crc = CRC32()
        crc.update(payload)
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
        func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(v >> (8 * $0) & 0xFF) } }
        let n = Array(name.utf8)
        var d = Data()
        d += le32(0x04034b50) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0)
        d += le32(crc.value) + le32(UInt32(payload.count)) + le32(UInt32(payload.count)) + le16(n.count) + le16(0)
        d += n
        d += payload
        let cdStart = d.count
        d += le32(0x02014b50) + le16(20) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0)
        d += le32(crc.value) + le32(UInt32(payload.count)) + le32(UInt32(payload.count))
        d += le16(n.count) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(0)
        d += n
        let cdSize = d.count - cdStart
        d += le32(0x06054b50) + le16(0) + le16(0) + le16(1) + le16(1)
        d += le32(UInt32(cdSize)) + le32(UInt32(cdStart)) + le16(0)
        return d
    }
}
