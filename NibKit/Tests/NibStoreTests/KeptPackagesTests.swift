import Foundation
import NibFormat
import Testing
@testable import NibStore

/// Switching a text document to a Markdown note keeps its package (`KeptPackages`); switching back restores it byte
/// for byte while the note is unedited. Every step that stops halfway leaves the document or the note plus its kept
/// package, never neither.
@Suite struct KeptPackagesTests {
    /// Every file of a package with its bytes, by package-relative path.
    private func snapshot(_ dir: URL) -> [String: Data] {
        var out: [String: Data] = [:]
        let fm = FileManager.default
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else { return out }
        let base = dir.standardizedFileURL.path
        for case let url as URL in e {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true else { continue }
            out[String(url.standardizedFileURL.path.dropFirst(base.count + 1))] = try? Data(contentsOf: url)
        }
        return out
    }

    private func same(_ a: URL, _ b: URL) -> Bool { a.standardizedFileURL.path == b.standardizedFileURL.path }

    private func restoredURL(_ o: KeptPackages.RestoreOutcome) -> URL? { if case .restored(let u) = o { u } else { nil } }

    private func richDocument() -> TextDocument {
        var doc = TextDocument(blocks: [TextBlock(type: .title, text: "Plan"), TextBlock(type: .paragraph, text: "Body")])
        doc.page = TextPageFormat(paper: .letter, orientation: .landscape, margins: TextPageMargins(all: 36))
        doc.markdownTyping = false
        return doc
    }

    /// A text document in the library, a note written for it, and the record a switch would keep.
    private func switched(_ lib: TempLibrary, note text: String = "# Plan\n\nBody\n") async throws
        -> (package: URL, before: [String: Data], note: URL, entry: KeptEntry) {
        let pkg = try await TextDocumentPackage.create(in: lib.root.documents, title: "Plan", document: richDocument(),
                                                       assets: ["assets/a.png": Data([1, 2, 3])])
        let url = await pkg.url
        let id = await pkg.manifest.id
        let before = snapshot(url)
        let note = lib.root.documents.appending(path: "Plan.md")
        let bytes = Data(text.utf8)
        try bytes.write(to: note)
        let record = KeptRecord(notebookID: id, packageName: url.lastPathComponent, markdownPath: "Plan.md",
                                markdownSHA256: KeptPackages.sha256(bytes), noteCreated: KeptPackages.creationDate(note))
        let entry = try await KeptPackages.keep(package: url, record: record, root: lib.root, io: PackageIO())
        return (url, before, note, entry)
    }

    @Test func keptFolderSitsBesideRecentlyDeletedOutsideTheLibrary() {
        let local = StorageRoot.local(documents: URL(filePath: "/a/Documents"), applicationSupport: URL(filePath: "/a/Support"))
        #expect(local.kept.path == "/a/Support/Nib/Kept")
        let cloud = StorageRoot.iCloud(container: URL(filePath: "/c"), applicationSupport: URL(filePath: "/s"))
        #expect(cloud.kept.path == "/c/Kept")
        let test = StorageRoot.iCloud(container: URL(filePath: "/c"), applicationSupport: URL(filePath: "/s"), testFolder: "T1")
        #expect(test.kept.path == "/c/T1 Kept")
        #expect(!cloud.kept.path.hasPrefix(cloud.documents.path))
    }

    @Test func richToMarkdownToRichRestoresTheSamePackageBytes() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let s = try await switched(lib)
        #expect(!FileManager.default.fileExists(atPath: s.package.path))
        #expect(snapshot(s.entry.package) == s.before)
        // The library lists the note only (the kept package is outside `Documents`).
        let listed = try await LibraryScanner(root: lib.root).scan().map(\.relativePath)
        #expect(listed == ["Plan.md"])
        let found = try #require(KeptPackages.find(markdown: try Data(contentsOf: s.note), path: "Plan.md", root: lib.root))
        #expect(found.unedited && same(found.entry.folder, s.entry.folder))
        let outcome = try await KeptPackages.restore(found.entry, into: lib.root.documents, markdown: s.note, root: lib.root,
                                                     io: PackageIO())
        #expect(restoredURL(outcome).map { same($0, s.package) } == true)
        #expect(snapshot(s.package) == s.before)
        #expect(!FileManager.default.fileExists(atPath: s.note.path))
        #expect(KeptPackages.entries(lib.root).isEmpty)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: lib.root.kept.path)) ?? []).isEmpty)
    }

    @Test func aRenamedUneditedNoteStillFindsItsDocumentByItsBytes() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let s = try await switched(lib)
        let renamed = lib.root.documents.appending(path: "Folder/Renamed.md")
        try FileManager.default.createDirectory(at: renamed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: s.note, to: renamed)
        let found = try #require(KeptPackages.find(markdown: try Data(contentsOf: renamed), path: "Folder/Renamed.md", root: lib.root))
        #expect(found.unedited)
        let folder = renamed.deletingLastPathComponent()
        let outcome = try await KeptPackages.restore(found.entry, into: folder, markdown: renamed, root: lib.root, io: PackageIO())
        let back = folder.appending(path: s.package.lastPathComponent, directoryHint: .isDirectory)
        #expect(restoredURL(outcome).map { same($0, back) } == true)
        #expect(snapshot(back) == s.before)
    }

    @Test func anEditedNoteFindsItsDocumentByPathAsEdited() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let s = try await switched(lib)
        try Data("# Plan\n\nBody, edited\n".utf8).write(to: s.note)
        let found = try #require(KeptPackages.find(markdown: try Data(contentsOf: s.note), path: "Plan.md", root: lib.root))
        #expect(!found.unedited && same(found.entry.folder, s.entry.folder))
        // Another note at another path with other bytes has none.
        #expect(KeptPackages.find(markdown: Data("x".utf8), path: "Other.md", root: lib.root) == nil)
    }

    /// The note changed between the check and the restore (another device's edit arrived): the document comes back
    /// and the note stays beside it, nothing is lost.
    @Test func aNoteThatChangedDuringTheRestoreStays() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let s = try await switched(lib)
        let found = try #require(KeptPackages.find(markdown: try Data(contentsOf: s.note), path: "Plan.md", root: lib.root))
        try Data("# Plan\n\nchanged meanwhile\n".utf8).write(to: s.note)
        let outcome = try await KeptPackages.restore(found.entry, into: lib.root.documents, markdown: s.note, root: lib.root,
                                                     io: PackageIO())
        guard case .restoredNoteKept(let kept) = outcome else { Issue.record("\(outcome)"); return }
        #expect(same(kept, s.package))
        #expect(snapshot(s.package) == s.before)
        #expect(String(decoding: try Data(contentsOf: s.note), as: UTF8.self) == "# Plan\n\nchanged meanwhile\n")
    }

    /// A name taken by then (a new document of the same name): the restored one takes ` 2`, nothing is replaced.
    @Test func aTakenNameIsNeverReplaced() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let s = try await switched(lib)
        let other = try await TextDocumentPackage.create(in: lib.root.documents, title: "Plan")
        let otherURL = await other.url
        #expect(same(otherURL, s.package))
        let otherBefore = snapshot(otherURL)
        let found = try #require(KeptPackages.find(markdown: try Data(contentsOf: s.note), path: "Plan.md", root: lib.root))
        let outcome = try await KeptPackages.restore(found.entry, into: lib.root.documents, markdown: s.note, root: lib.root,
                                                     io: PackageIO())
        guard case .restored(let back) = outcome else { Issue.record("not restored: \(outcome)"); return }
        #expect(!same(back, otherURL))
        #expect(snapshot(back) == s.before)
        #expect(snapshot(otherURL) == otherBefore)
    }

    /// A switch that stopped after writing the record (the app was killed): the package is still in the library, and
    /// the lone record is never offered for a restore.
    @Test func aRecordWithoutItsPackageIsIgnored() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let folder = lib.root.kept.appending(path: "x", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let record = KeptRecord(notebookID: "n", packageName: "Plan.nibnote", markdownPath: "Plan.md", markdownSHA256: "00")
        try NibJSON.encode(record).write(to: folder.appending(path: KeptRecord.fileName))
        #expect(KeptPackages.entries(lib.root).isEmpty)
        #expect(KeptPackages.find(markdown: Data(), path: "Plan.md", root: lib.root) == nil)
    }

    /// Keeping a package that is not there fails and leaves no record behind.
    @Test func aFailedKeepLeavesNothing() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let missing = lib.root.documents.appending(path: "Gone.nibnote", directoryHint: .isDirectory)
        let record = KeptRecord(notebookID: "n", packageName: "Gone.nibnote", markdownPath: "Gone.md", markdownSHA256: "00")
        await #expect(throws: (any Error).self) {
            try await KeptPackages.keep(package: missing, record: record, root: lib.root, io: PackageIO())
        }
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: lib.root.kept.path)) ?? []).isEmpty)
    }

    @Test func record_withUnsafePackageName_isIgnored() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let folder = lib.root.kept.appending(path: "y", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let record = KeptRecord(notebookID: "n", packageName: "../Documents", markdownPath: "Plan.md", markdownSHA256: "00")
        try NibJSON.encode(record).write(to: folder.appending(path: KeptRecord.fileName))
        #expect(KeptPackages.entries(lib.root).isEmpty)
    }

    /// Only a note deleted for good takes its kept document with it; in Recently Deleted it keeps it.
    @Test func deletingTheNoteForGoodForgetsItsDocument() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let s = try await switched(lib)
        let trash = TrashStore(root: lib.root)
        let item = try await trash.trash(s.note)
        #expect(KeptPackages.entries(lib.root).count == 1)
        // Restored from Recently Deleted and still unedited: found by its bytes.
        let back = try await trash.restore(item)
        #expect(KeptPackages.find(markdown: try Data(contentsOf: back), path: "Plan.md", root: lib.root)?.unedited == true)
        let again = try await trash.trash(back)
        try await trash.deletePermanently(again)
        #expect(KeptPackages.entries(lib.root).isEmpty)
        // Not deleted outright: the document is in Recently Deleted, as it was before the switch.
        let items = try await trash.items()
        let retired = try #require(items.first { $0.kind == .notebook })
        #expect(retired.record?.originalPath == s.package.lastPathComponent)
        #expect(snapshot(retired.url).filter { $0.key != TrashRecord.fileName } == s.before)
    }

    /// A note inside a folder in Recently Deleted still holds its document: purging a copy of it keeps it.
    @Test func aNoteInADeletedFolderStillHoldsItsDocument() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let folder = lib.root.documents.appending(path: "F", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pkg = try await TextDocumentPackage.create(in: folder, title: "Plan", document: richDocument())
        let url = await pkg.url
        let note = folder.appending(path: "Plan.md")
        let bytes = Data("# Plan\n\nBody\n".utf8)
        try bytes.write(to: note)
        let record = KeptRecord(notebookID: await pkg.manifest.id, packageName: url.lastPathComponent, markdownPath: "F/Plan.md",
                                markdownSHA256: KeptPackages.sha256(bytes), noteCreated: KeptPackages.creationDate(note))
        try await KeptPackages.keep(package: url, record: record, root: lib.root, io: PackageIO())
        let copy = lib.root.documents.appending(path: "Copy.md")
        try bytes.write(to: copy)
        let trash = TrashStore(root: lib.root)
        let deletedFolder = try await trash.trash(folder)
        try await trash.deletePermanently(try await trash.trash(copy))
        #expect(KeptPackages.entries(lib.root).count == 1)
        #expect(KeptPackages.liveNotes(lib.root).paths.contains("F/Plan.md"))
        // The folder deleted for good takes the document of its note with it (to Recently Deleted).
        try await trash.deletePermanently(deletedFolder)
        #expect(KeptPackages.entries(lib.root).isEmpty)
        #expect(try await trash.items().contains { $0.kind == .notebook })
    }

    /// The note copied, then edited and renamed: deleting the copy for good never takes the document (bytes alone
    /// never tell), and the renamed note, moved by the library, still finds it by path.
    @Test func purgingACopyNeverTakesTheDocumentOfARenamedEditedNote() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let s = try await switched(lib)
        let copy = lib.root.documents.appending(path: "Plan copy.md")
        try FileManager.default.copyItem(at: s.note, to: copy)
        try Data("# Plan\n\nBody, edited\n".utf8).write(to: s.note)
        let renamed = lib.root.documents.appending(path: "Q.md")
        try FileManager.default.moveItem(at: s.note, to: renamed)
        await KeptPackages.notesMoved(from: "Plan.md", to: "Q.md", root: lib.root, io: PackageIO())
        let trash = TrashStore(root: lib.root)
        try await trash.deletePermanently(try await trash.trash(copy))
        #expect(KeptPackages.entries(lib.root).count == 1)
        let found = try #require(KeptPackages.find(markdown: try Data(contentsOf: renamed), path: "Q.md", root: lib.root))
        #expect(!found.unedited && same(found.entry.folder, s.entry.folder))
    }

    /// A deleted note put back under another name (its name was taken meanwhile) keeps its document by path.
    @Test func aNoteRestoredUnderANewNameKeepsItsDocument() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let s = try await switched(lib)
        let trash = TrashStore(root: lib.root)
        let item = try await trash.trash(s.note)
        try Data("# New\n".utf8).write(to: s.note)
        let back = try await trash.restore(item)
        #expect(back.lastPathComponent == "Plan 2.md")
        try Data("# Plan\n\nBody, edited\n".utf8).write(to: back)
        let found = try #require(KeptPackages.find(markdown: try Data(contentsOf: back), path: "Plan 2.md", root: lib.root))
        #expect(!found.unedited && same(found.entry.folder, s.entry.folder))
    }

    /// An older note put at the switched note's path (renamed there, or restored) is not the switched note.
    @Test func anOlderNoteAtThePathIsNotTheSwitchedNote() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let s = try await switched(lib)
        try FileManager.default.moveItem(at: s.note, to: lib.root.documents.appending(path: "Q.md"))
        try Data("# Older\n".utf8).write(to: s.note)
        try FileManager.default.setAttributes([.creationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: s.note.path)
        #expect(KeptPackages.find(markdown: try Data(contentsOf: s.note), path: "Plan.md", root: lib.root) == nil)
    }

    /// A record still an iCloud placeholder (anyone's) starts its download but never blocks a switch.
    @Test func aRecordNotDownloadedDoesNotBlock() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let folder = lib.root.kept.appending(path: "x", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appending(path: ".kept.json.icloud"))
        #expect(!KeptPackages.pendingDownloads(markdown: Data("a".utf8), path: "A.md", root: lib.root))
    }

    /// The edited note itself is found at its path even while an unedited copy of it exists elsewhere.
    @Test func anEditedNoteKeepsItsDocumentBesideAnUneditedCopy() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let s = try await switched(lib)
        let copy = lib.root.documents.appending(path: "Plan copy.md")
        try FileManager.default.copyItem(at: s.note, to: copy)
        try Data("# Plan\n\nBody, edited\n".utf8).write(to: s.note)
        let found = try #require(KeptPackages.find(markdown: try Data(contentsOf: s.note), path: "Plan.md", root: lib.root))
        #expect(!found.unedited && same(found.entry.folder, s.entry.folder))
    }

    /// A kept document waits for its download only when it may be this note's.
    @Test func onlyThisNotesEntriesWaitForDownloads() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let s = try await switched(lib)
        // Its document file is still an iCloud placeholder.
        let doc = s.entry.package.appending(path: TextDocument.path)
        try FileManager.default.removeItem(at: doc)
        try Data().write(to: doc.deletingLastPathComponent().appending(path: ".document.json.icloud"))
        #expect(KeptPackages.pendingDownloads(markdown: try Data(contentsOf: s.note), path: "Plan.md", root: lib.root))
        #expect(!KeptPackages.pendingDownloads(markdown: Data("other".utf8), path: "Other.md", root: lib.root))
    }

    @Test func orphansAreCountedNotRemoved() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        _ = try await switched(lib)
        #expect(KeptPackages.orphanCount(lib.root, notes: [:]) == 1)
        #expect(KeptPackages.orphanCount(lib.root, notes: ["Plan.md": "different"]) == 0)
        #expect(KeptPackages.entries(lib.root).count == 1)
    }

    /// Restoring leaves out the image files the switch wrote only while they are unchanged.
    @Test func restoreRemovesOnlyUnchangedImagesItWrote() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await TextDocumentPackage.create(in: lib.root.documents, title: "Pics")
        let url = await pkg.url
        let images = lib.root.documents.appending(path: "Pics images", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        try Data([1]).write(to: images.appending(path: "image-1.png"))
        try Data([2]).write(to: images.appending(path: "image-2.png"))
        let note = lib.root.documents.appending(path: "Pics.md")
        let bytes = Data("![](Pics images/image-1.png)\n".utf8)
        try bytes.write(to: note)
        let record = KeptRecord(notebookID: await pkg.manifest.id, packageName: url.lastPathComponent, markdownPath: "Pics.md",
                                markdownSHA256: KeptPackages.sha256(bytes), imagesFolder: "Pics images",
                                images: ["image-1.png": KeptPackages.sha256(Data([1])), "image-2.png": KeptPackages.sha256(Data([2]))])
        let entry = try await KeptPackages.keep(package: url, record: record, root: lib.root, io: PackageIO())
        try Data([9]).write(to: images.appending(path: "image-2.png"))
        _ = try await KeptPackages.restore(entry, into: lib.root.documents, markdown: note, root: lib.root, io: PackageIO())
        #expect(!FileManager.default.fileExists(atPath: images.appending(path: "image-1.png").path))
        #expect(FileManager.default.fileExists(atPath: images.appending(path: "image-2.png").path))
    }

    /// A copy of the unedited note in another folder (a restored backup) takes the document back, but never removes the
    /// pictures beside the original note, which may still link to them.
    @Test func aCopyElsewhereKeepsTheOriginalsPictures() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await TextDocumentPackage.create(in: lib.root.documents, title: "Pics")
        let url = await pkg.url
        let images = lib.root.documents.appending(path: "Pics images", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        try Data([1]).write(to: images.appending(path: "image-1.png"))
        let note = lib.root.documents.appending(path: "Pics.md")
        let bytes = Data("![](Pics images/image-1.png)\n".utf8)
        try bytes.write(to: note)
        let record = KeptRecord(notebookID: await pkg.manifest.id, packageName: url.lastPathComponent, markdownPath: "Pics.md",
                                markdownSHA256: KeptPackages.sha256(bytes), imagesFolder: "Pics images",
                                images: ["image-1.png": KeptPackages.sha256(Data([1]))])
        let entry = try await KeptPackages.keep(package: url, record: record, root: lib.root, io: PackageIO())
        // The original is edited; an unedited copy sits in a restored folder.
        try Data("![](Pics images/image-1.png)\nEdited\n".utf8).write(to: note)
        let restored = lib.root.documents.appending(path: "Restored 2026-12-10", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: restored, withIntermediateDirectories: true)
        let copy = restored.appending(path: "Pics.md")
        try bytes.write(to: copy)
        let found = KeptPackages.find(markdown: bytes, path: "Restored 2026-12-10/Pics.md", note: copy, root: lib.root)
        #expect(found?.unedited == true)
        _ = try await KeptPackages.restore(entry, into: restored, markdown: copy, root: lib.root, io: PackageIO())
        #expect(FileManager.default.fileExists(atPath: images.appending(path: "image-1.png").path))
    }

    /// An image folder holding a picture not downloaded yet (an iCloud placeholder) is not empty: it stays.
    @Test func restoreKeepsAnImageFolderWithAPictureNotDownloaded() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await TextDocumentPackage.create(in: lib.root.documents, title: "Pics")
        let url = await pkg.url
        let images = lib.root.documents.appending(path: "Pics images", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        try Data([1]).write(to: images.appending(path: "image-1.png"))
        let note = lib.root.documents.appending(path: "Pics.md")
        let bytes = Data("![](Pics images/image-1.png)\n".utf8)
        try bytes.write(to: note)
        let record = KeptRecord(notebookID: await pkg.manifest.id, packageName: url.lastPathComponent, markdownPath: "Pics.md",
                                markdownSHA256: KeptPackages.sha256(bytes), imagesFolder: "Pics images",
                                images: ["image-1.png": KeptPackages.sha256(Data([1]))])
        let entry = try await KeptPackages.keep(package: url, record: record, root: lib.root, io: PackageIO())
        // Another device added a picture; here it is still a placeholder.
        try Data().write(to: images.appending(path: ".photo.png.icloud"))
        _ = try await KeptPackages.restore(entry, into: lib.root.documents, markdown: note, root: lib.root, io: PackageIO())
        #expect(FileManager.default.fileExists(atPath: images.appending(path: ".photo.png.icloud").path))
    }

    /// The note changed while the restore ran: it stays beside the document, and so do the pictures it links to.
    @Test func aNoteThatChangedKeepsItsPictures() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await TextDocumentPackage.create(in: lib.root.documents, title: "Pics")
        let url = await pkg.url
        let images = lib.root.documents.appending(path: "Pics images", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        try Data([1]).write(to: images.appending(path: "image-1.png"))
        let note = lib.root.documents.appending(path: "Pics.md")
        let bytes = Data("![](Pics images/image-1.png)\n".utf8)
        try bytes.write(to: note)
        let record = KeptRecord(notebookID: await pkg.manifest.id, packageName: url.lastPathComponent, markdownPath: "Pics.md",
                                markdownSHA256: KeptPackages.sha256(bytes), imagesFolder: "Pics images",
                                images: ["image-1.png": KeptPackages.sha256(Data([1]))])
        let entry = try await KeptPackages.keep(package: url, record: record, root: lib.root, io: PackageIO())
        try Data("![](Pics images/image-1.png)\nEdited\n".utf8).write(to: note)
        let outcome = try await KeptPackages.restore(entry, into: lib.root.documents, markdown: note, root: lib.root, io: PackageIO())
        guard case .restoredNoteKept = outcome else { Issue.record("the changed note was removed"); return }
        #expect(FileManager.default.fileExists(atPath: images.appending(path: "image-1.png").path))
    }

    /// The kept package of this note still a whole iCloud placeholder: the switch waits for it.
    @Test func aKeptPackageNotDownloadedWaits() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let s = try await switched(lib)
        try FileManager.default.removeItem(at: s.entry.package)
        try Data().write(to: s.entry.folder.appending(path: Placeholder.name(for: s.entry.record.packageName)))
        #expect(KeptPackages.pendingDownloads(markdown: try Data(contentsOf: s.note), path: "Plan.md", root: lib.root))
        #expect(!KeptPackages.pendingDownloads(markdown: Data("other".utf8), path: "Other.md", root: lib.root))
    }

    /// A duplicate of the note (same bytes, other path) is not the note: switching it gets no kept document, and
    /// deleting the duplicate for good keeps the document of the note that still exists.
    @Test func aDuplicateNoteNeitherTakesNorForgetsTheDocument() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let s = try await switched(lib)
        let copy = lib.root.documents.appending(path: "Plan copy.md")
        try FileManager.default.copyItem(at: s.note, to: copy)
        #expect(KeptPackages.find(markdown: try Data(contentsOf: copy), path: "Plan copy.md", root: lib.root) == nil)
        #expect(KeptPackages.find(markdown: try Data(contentsOf: s.note), path: "Plan.md", root: lib.root)?.unedited == true)
        let trash = TrashStore(root: lib.root)
        try await trash.deletePermanently(try await trash.trash(copy))
        #expect(KeptPackages.entries(lib.root).count == 1)
    }

    /// The note renamed away and a new note made at its old path: the new note does not take the document, and
    /// deleting the new note for good keeps it.
    @Test func aNewNoteAtARenamedNotesOldPathIsNotItsNote() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let s = try await switched(lib)
        let renamed = lib.root.documents.appending(path: "Renamed.md")
        try FileManager.default.moveItem(at: s.note, to: renamed)
        try Data("# Something else\n".utf8).write(to: s.note)
        // Made after the switch (a minute later than its record).
        try FileManager.default.setAttributes([.creationDate: Date().addingTimeInterval(60)], ofItemAtPath: s.note.path)
        #expect(KeptPackages.find(markdown: try Data(contentsOf: s.note), path: "Plan.md", root: lib.root) == nil)
        #expect(KeptPackages.find(markdown: try Data(contentsOf: renamed), path: "Renamed.md", root: lib.root)?.unedited == true)
        let trash = TrashStore(root: lib.root)
        try await trash.deletePermanently(try await trash.trash(s.note))
        #expect(KeptPackages.entries(lib.root).count == 1)
    }

    /// A note in Recently Deleted still holds its document: purging another note with the same bytes keeps it.
    @Test func aTrashedNoteStillHoldsItsDocument() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let s = try await switched(lib)
        let copy = lib.root.documents.appending(path: "Plan copy.md")
        try FileManager.default.copyItem(at: s.note, to: copy)
        let trash = TrashStore(root: lib.root)
        _ = try await trash.trash(s.note)
        try await trash.deletePermanently(try await trash.trash(copy))
        #expect(KeptPackages.entries(lib.root).count == 1)
    }

    @Test func markdownSourceKeepsTheNotesFileName() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let note = Data("# Heading not the name\n".utf8)
        let doc = TextDocument(blocks: [TextBlock(type: .title, text: "Heading not the name")])
        let pkg = try await TextDocumentPackage.create(in: lib.root.documents, title: "x", document: doc,
                                                       assets: try MarkdownSource.files(markdown: note, document: doc, fileName: "foo.md"))
        let original = MarkdownSource.originalNote(in: await pkg.url, document: await pkg.document)
        #expect(original?.bytes == note && original?.fileName == "foo.md")
    }

    // MARK: Markdown to rich to Markdown

    @Test func markdownSourceGivesBackTheNoteBytesWhileUnedited() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let note = Data("# Plan\r\n\r\n*Body*  \n- [ ] odd   spacing\n".utf8)
        var doc = TextDocument(blocks: [TextBlock(type: .title, text: "Plan"), TextBlock(type: .paragraph, text: "Body")])
        let pkg = try await TextDocumentPackage.create(in: lib.root.documents, title: "Plan", document: doc,
                                                       assets: try MarkdownSource.files(markdown: note, document: doc))
        let url = await pkg.url
        // Saved again unedited (merge stamps, write lineage) and switched Hybrid: still the note's bytes.
        doc.markdownTyping = true
        try await pkg.save(doc)
        let saved = await pkg.document
        #expect(MarkdownSource.original(in: url, document: saved) == note)
        // An edit: no original any more.
        var edited = saved
        edited.blocks[1].text = "Body!"
        #expect(MarkdownSource.original(in: url, document: edited) == nil)
        // A package not made from a note has none.
        let plain = try await TextDocumentPackage.create(in: lib.root.documents, title: "Other")
        #expect(MarkdownSource.original(in: await plain.url, document: await plain.document) == nil)
    }

    // MARK: Two stores

    /// Two devices on one library (two packages on the same folder): device B has the document open and keeps typing
    /// while device A switches it to a note. B's open package follows the coordinated move into Kept, so B's save lands
    /// in the kept package, and switching the unedited note back brings B's edit back with the document.
    @Test func anEditOnAnotherDeviceDuringTheSwitchIsKept() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let a = try await TextDocumentPackage.create(in: lib.root.documents, title: "Plan", document: richDocument())
        let url = await a.url
        let b = try await TextDocumentPackage.open(url, root: lib.root)
        await b.watchRemoteChanges()
        defer { Task { await b.closeWatching() } }
        let note = lib.root.documents.appending(path: "Plan.md")
        let bytes = Data("# Plan\n\nBody\n".utf8)
        try bytes.write(to: note)
        let record = KeptRecord(notebookID: await a.manifest.id, packageName: url.lastPathComponent, markdownPath: "Plan.md",
                                markdownSHA256: KeptPackages.sha256(bytes))
        let entry = try await KeptPackages.keep(package: url, record: record, root: lib.root, io: PackageIO())
        // The presenter's move message arrives on its own queue.
        for _ in 0..<100 where !same(await b.url, entry.package) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(same(await b.url, entry.package))
        var typed = await b.document
        typed.blocks[1].text = "Body typed on B"
        try await b.save(typed)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let found = try #require(KeptPackages.find(markdown: bytes, path: "Plan.md", root: lib.root))
        _ = try await KeptPackages.restore(found.entry, into: lib.root.documents, markdown: note, root: lib.root, io: PackageIO())
        let back = try await TextDocumentPackage.open(url, root: lib.root)
        #expect(await back.document.blocks[1].text == "Body typed on B")
    }

    /// Both devices switch the same document at once: one move wins, the other fails with the package gone, and
    /// nothing is lost (one kept package, one note per device at most).
    @Test func twoSwitchesAtOnceKeepOnePackage() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await TextDocumentPackage.create(in: lib.root.documents, title: "Plan", document: richDocument())
        let url = await pkg.url
        let before = snapshot(url)
        let id = await pkg.manifest.id
        let bytes = Data("# Plan\n\nBody\n".utf8)
        try bytes.write(to: lib.root.documents.appending(path: "Plan.md"))
        let record = KeptRecord(notebookID: id, packageName: url.lastPathComponent, markdownPath: "Plan.md",
                                markdownSHA256: KeptPackages.sha256(bytes))
        let root = lib.root
        async let one: KeptEntry? = try? KeptPackages.keep(package: url, record: record, root: root, io: PackageIO())
        async let two: KeptEntry? = try? KeptPackages.keep(package: url, record: record, root: root, io: PackageIO())
        let results = await [one, two].compactMap { $0 }
        let listing = (try? FileManager.default.contentsOfDirectory(atPath: lib.root.kept.path)) ?? []
        #expect(results.count == 1, "kept \(results.count), folders \(listing)")
        #expect(KeptPackages.entries(lib.root).count == 1)
        #expect(snapshot(KeptPackages.entries(lib.root)[0].package) == before)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: lib.root.kept.path)) ?? []).count == 1)
    }
}
