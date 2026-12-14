import Foundation
import NibFormat
import Testing
@testable import NibStore

/// A notebook received from someone else (AirDrop, Files, a shared folder, a backup) is a folder whose manifest
/// names its own files. A hand-made one could name `../Diary.nib` or carry a symlink out of itself, so that deleting
/// a page, drawing or closing it moves or writes another notebook's files. None of that may leave the package.
@Suite struct CraftedPackageTests {
    /// A notebook "Diary" with ink on its first page, and a second notebook "Crafted", both closed.
    private func makeLibrary() async throws -> (TempLibrary, diary: URL, diaryInk: String, crafted: URL) {
        let lib = try TempLibrary()
        let diary = try await NotebookPackage.create(in: lib.root.documents, title: "Diary", root: lib.root)
        let page = await diary.manifest.pages[0].id
        _ = try await diary.loadPage(page)
        _ = try await diary.stage(page: page, data: ink("private"), contentVersion: 1, editGeneration: 1)
        try await diary.flush()
        let diaryInk = await diary.manifest.pages[0].ink
        let diaryURL = await diary.url
        _ = try await diary.close()
        let crafted = try await NotebookPackage.create(in: lib.root.documents, title: "Crafted", root: lib.root)
        let craftedURL = await crafted.url
        _ = try await crafted.close()
        return (lib, diaryURL, diaryInk, craftedURL)
    }

    /// Adds `page` to the package's manifest as a hand-made file would, with no previous copy beside it.
    private func addPage(_ page: [String: Any], to package: URL) throws {
        let file = package.appending(path: NibFormat.manifestFileName)
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var pages = json["pages"] as? [[String: Any]] ?? []
        pages.append(page)
        json["pages"] = pages
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        try? FileManager.default.removeItem(at: package.appending(path: NibFormat.previousManifestFileName))
    }

    /// Opens the package and runs `body`; any refusal along the way is fine, only what happens on disk counts.
    private func attempt(_ package: URL, root: StorageRoot, _ body: (NotebookPackage) async throws -> Void) async {
        guard let pkg = try? await NotebookPackage.open(package, root: root) else { return }
        try? await body(pkg)
        _ = try? await pkg.close()
    }

    private func diaryIsWhole(_ lib: TempLibrary, _ diary: URL, _ ink: String) throws {
        #expect(lib.exists(diary, NibFormat.manifestFileName))
        #expect(try lib.read(diary, ink) == NibStoreTests.ink("private"))
    }

    @Test func deletingAPageWhoseInkIsAnotherNotebookLeavesItAlone() async throws {
        let (lib, diary, diaryInk, crafted) = try await makeLibrary(); defer { lib.cleanup() }
        try addPage(["id": "EVIL", "inked": true, "ink": "../\(diary.lastPathComponent)"], to: crafted)
        await attempt(crafted, root: lib.root) { pkg in
            try await pkg.removePage(PageID("EVIL"))
            try await pkg.flush()
        }
        try diaryIsWhole(lib, diary, diaryInk)
        let removed = (try? FileManager.default.contentsOfDirectory(atPath: crafted.appending(path: "removed").path)) ?? []
        #expect(!removed.contains { $0.hasPrefix("Diary") })
    }

    @Test func aPagePathOutOfThePackageIsRefused() throws {
        for page in [#"{"id": "A", "ink": "../Diary.nib"}"#, #"{"id": "A", "ink": "/var/mobile/x.nibink"}"#,
                     #"{"id": "A", "objects": "objects/../../B.nib/objects/x.json"}"#,
                     #"{"id": "../../B.nib/thumbs/x"}"#] {
            #expect(throws: ContainedPath.Outside.self, "\(page)") { try JSONDecoder().decode(Page.self, from: Data(page.utf8)) }
        }
    }

    /// One bad entry costs only itself: the page is left out of the manifest, the recording out of the list, the
    /// picture stays as an unknown item, and a paper or card path reads as none.
    @Test func oneBadEntryKeepsTheRest() throws {
        let manifest = #"""
        {"format": "nib.notebook", "formatVersion": 3, "id": "N", "createdAt": "2026-01-01T00:00:00Z",
         "pages": [{"id": "GOOD"}, {"id": "BAD", "ink": "../Diary.nibnote"},
                   {"id": "PAPER", "paper": {"kind": "image", "asset": "../../x.png"}}]}
        """#
        let m = try NibJSON.decode(Manifest.self, from: Data(manifest.utf8))
        #expect(m.pages.map(\.id.rawValue) == ["GOOD", "PAPER"])
        #expect(m.pages[1].paper.asset == nil)

        let audio = #"{"recordings": [{"id": "a", "file": "audio/a.m4a"}, {"id": "b", "file": "../b.m4a"}]}"#
        let list = try NibJSON.decode(AudioIndex.self, from: Data(audio.utf8))
        #expect(list.recordings.map(\.id) == ["a"])

        let objects = #"""
        {"format": "nib.page.objects", "pageId": "GOOD", "layers": [{"id": "L", "items": [
          {"type": "image", "id": "i1", "z": "a", "frame": {"x": 0, "y": 0, "w": 1, "h": 1}, "asset": "assets/ok.png"},
          {"type": "image", "id": "i2", "z": "b", "frame": {"x": 0, "y": 0, "w": 1, "h": 1}, "asset": "../../x.png"}]}]}
        """#
        let o = try NibJSON.decode(PageObjects.self, from: Data(objects.utf8))
        let items = o.layers.flatMap(\.items)
        #expect(items.count == 2)
        if case .image = items[0] {} else { Issue.record("the good picture is kept") }
        if case .unknown = items[1] {} else { Issue.record("the bad picture is kept as an unknown item") }
    }

    /// A package that reached the library folder holding a symlink (not through an import) does not open.
    @Test func aPackageWithASymlinkDoesNotOpen() async throws {
        let (lib, diary, diaryInk, crafted) = try await makeLibrary(); defer { lib.cleanup() }
        let removed = crafted.appending(path: NibFormat.removedFolder)
        try? FileManager.default.removeItem(at: removed)
        try FileManager.default.createSymbolicLink(atPath: removed.path, withDestinationPath: diary.path)
        await #expect(throws: StoreError.self) {
            _ = try await NotebookPackage.open(crafted, root: lib.root)
        }
        try diaryIsWhole(lib, diary, diaryInk)
    }

    /// The library lists no symlink as an item (one to its own folder would make the walk endless).
    @Test func theLibraryListsNoSymlinks() async throws {
        let (lib, diary, _, _) = try await makeLibrary(); defer { lib.cleanup() }
        let docs = lib.root.documents
        try FileManager.default.createSymbolicLink(atPath: docs.appending(path: "Alias.nibnote").path, withDestinationPath: diary.path)
        try FileManager.default.createSymbolicLink(atPath: docs.appending(path: "Loop").path, withDestinationPath: ".")
        let entries = try await LibraryScanner(root: lib.root).scan()
        #expect(!entries.contains { $0.relativePath.hasPrefix("Alias") || $0.relativePath.hasPrefix("Loop") })
        #expect(entries.contains { $0.relativePath == diary.lastPathComponent })
    }

    @Test func deletingAPageThroughASymlinkLeavesTheOtherNotebookAlone() async throws {
        let (lib, diary, diaryInk, crafted) = try await makeLibrary(); defer { lib.cleanup() }
        let inkFolder = (diaryInk as NSString).deletingLastPathComponent
        try FileManager.default.createSymbolicLink(atPath: crafted.appending(path: "linked").path,
                                                   withDestinationPath: "../\(diary.lastPathComponent)/\(inkFolder)")
        let name = (diaryInk as NSString).lastPathComponent
        try addPage(["id": "EVIL", "inked": true, "ink": "linked/\(name)"], to: crafted)
        await attempt(crafted, root: lib.root) { pkg in
            try await pkg.removePage(PageID("EVIL"))
            try await pkg.flush()
        }
        try diaryIsWhole(lib, diary, diaryInk)
    }

    @Test func drawingOnAPageThroughASymlinkWritesNothingInTheOtherNotebook() async throws {
        let (lib, diary, diaryInk, crafted) = try await makeLibrary(); defer { lib.cleanup() }
        try FileManager.default.createSymbolicLink(atPath: crafted.appending(path: "linked").path,
                                                   withDestinationPath: "../\(diary.lastPathComponent)")
        try addPage(["id": "EVIL", "ink": "linked/planted.nibink", "objects": "linked/planted.json"], to: crafted)
        await attempt(crafted, root: lib.root) { pkg in
            _ = try await pkg.loadPage(PageID("EVIL"))
            _ = try await pkg.stage(page: PageID("EVIL"), data: ink("planted"), contentVersion: 1, editGeneration: 1)
            try await pkg.flush()
        }
        try diaryIsWhole(lib, diary, diaryInk)
        #expect(!lib.exists(diary, "planted.nibink"))
    }

    @Test func aThumbnailThroughASymlinkWritesNothingInTheOtherNotebook() async throws {
        let (lib, diary, diaryInk, crafted) = try await makeLibrary(); defer { lib.cleanup() }
        // The link appears after the notebook opened (a package with a link does not open at all), so the write's own
        // check is what stops it.
        let pkg = try await NotebookPackage.open(crafted, root: lib.root)
        let first = await pkg.manifest.pages[0].id
        let thumbs = crafted.appending(path: NibFormat.thumbsFolder)
        try? FileManager.default.removeItem(at: thumbs)
        try FileManager.default.createSymbolicLink(atPath: thumbs.path, withDestinationPath: "../\(diary.lastPathComponent)")
        await #expect(throws: StoreError.self) { try await pkg.writeThumbnail(Data("png".utf8), for: first) }
        _ = try? await pkg.close()
        try diaryIsWhole(lib, diary, diaryInk)
        #expect(!lib.exists(diary, "\(first.rawValue).png"))
    }

    /// The write and move checks themselves, reached by a link that appears after the notebook opened: deleting an
    /// inked page with `removed` leading out, and saving ink with `ink` leading out, touch nothing outside.
    @Test func savesAndRemovalsThroughALinkMadeAfterOpening() async throws {
        let (lib, diary, diaryInk, crafted) = try await makeLibrary(); defer { lib.cleanup() }
        let outside = lib.base.appending(path: "Outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let pkg = try await NotebookPackage.open(crafted, root: lib.root)
        let first = await pkg.manifest.pages[0].id
        _ = try await pkg.loadPage(first)
        _ = try await pkg.stage(page: first, data: ink("mine"), contentVersion: 1, editGeneration: 1)
        try await pkg.flush()

        let removed = crafted.appending(path: NibFormat.removedFolder)
        try? FileManager.default.removeItem(at: removed)
        try FileManager.default.createSymbolicLink(atPath: removed.path, withDestinationPath: outside.path)
        try await pkg.removePage(first)
        await #expect(throws: StoreError.self) { try await pkg.flush() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)

        let second = try await pkg.insertPage(at: 0)
        let inkFolder = crafted.appending(path: NibFormat.inkFolder)
        try FileManager.default.removeItem(at: inkFolder)
        try FileManager.default.createSymbolicLink(atPath: inkFolder.path, withDestinationPath: outside.path)
        _ = try await pkg.stage(page: second, data: ink("planted"), contentVersion: 1, editGeneration: 2)
        await #expect(throws: StoreError.self) { try await pkg.flush() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
        _ = try? await pkg.close()
        try diaryIsWhole(lib, diary, diaryInk)
    }

    /// Whiteboards, text documents, study sets and a notebook's recording list do not open with a symlink inside.
    @Test func otherKindsWithASymlinkDoNotOpen() async throws {
        let (lib, diary, diaryInk, crafted) = try await makeLibrary(); defer { lib.cleanup() }
        let docs = lib.root.documents
        let board = try await WhiteboardPackage.create(in: docs, title: "Board", root: lib.root)
        let text = try await TextDocumentPackage.create(in: docs, title: "Text", root: lib.root)
        let set = try await StudySetPackage.create(in: docs, title: "Set", root: lib.root)
        let urls = [await board.url, await text.url, await set.url, crafted]
        for url in urls {
            try FileManager.default.createSymbolicLink(atPath: url.appending(path: "linked").path, withDestinationPath: diary.path)
        }
        await #expect(throws: StoreError.self) { _ = try await WhiteboardPackage.open(urls[0], root: lib.root) }
        await #expect(throws: StoreError.self) { _ = try await TextDocumentPackage.open(urls[1], root: lib.root) }
        await #expect(throws: StoreError.self) { _ = try await StudySetPackage.open(urls[2], root: lib.root) }
        await #expect(throws: StoreError.self) { _ = try await NotebookAudio(url: crafted).load() }
        try diaryIsWhole(lib, diary, diaryInk)
    }

    /// A package brought in from outside loses symlinks someone put in it, and a page whose path leads out of it is
    /// left out.
    @Test func importingAPackageDropsSymlinksAndPagesThatLeadOut() async throws {
        let (lib, diary, diaryInk, crafted) = try await makeLibrary(); defer { lib.cleanup() }
        let outside = lib.base.appending(path: "Received", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let received = outside.appending(path: crafted.lastPathComponent, directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: crafted, to: received)
        try FileManager.default.createSymbolicLink(atPath: received.appending(path: "linked").path,
                                                   withDestinationPath: diary.path)
        let dest = lib.root.documents.appending(path: "Imported.nibnote", directoryHint: .isDirectory)
        try await NotebookCopy.importPackage(received, to: dest, existingIDs: [], root: lib.root)
        #expect(!FileManager.default.fileExists(atPath: dest.appending(path: "linked").path))
        #expect(lib.exists(dest, NibFormat.manifestFileName))

        try addPage(["id": "EVIL", "inked": true, "ink": "../\(diary.lastPathComponent)"], to: received)
        let second = lib.root.documents.appending(path: "Imported 2.nibnote", directoryHint: .isDirectory)
        try await NotebookCopy.importPackage(received, to: second, existingIDs: ["other"], root: lib.root)
        #expect(try !lib.manifestOnDisk(second).pages.contains { $0.id.rawValue == "EVIL" })
        let opened = try await NotebookPackage.open(second, root: lib.root)
        #expect(await opened.manifest.pages.allSatisfy { $0.id.rawValue != "EVIL" })
        _ = try? await opened.close()
        try diaryIsWhole(lib, diary, diaryInk)
    }

    /// `trash.json` travels inside the trashed item: an original path out of the library is refused on restore.
    @Test func restoringFromTheTrashStaysInTheLibrary() async throws {
        let (lib, diary, diaryInk, crafted) = try await makeLibrary(); defer { lib.cleanup() }
        let trash = TrashStore(root: lib.root)
        let item = try await trash.trash(crafted)
        let record = item.url.appending(path: TrashRecord.fileName)
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: record)) as? [String: Any])
        let escaped = "Escaped-\(UUID().uuidString).nibnote"
        json["originalPath"] = "../../\(escaped)"
        try JSONSerialization.data(withJSONObject: json).write(to: record)
        let listed = try #require(try await trash.items().first { $0.url == item.url })
        await #expect(throws: StoreError.self) { try await trash.restore(listed) }
        #expect(!FileManager.default.fileExists(atPath: lib.base.deletingLastPathComponent().appending(path: escaped).path))
        #expect(FileManager.default.fileExists(atPath: item.url.path))
        try diaryIsWhole(lib, diary, diaryInk)
    }

    /// Legal but unusual names keep working: spaces, Unicode in both normal forms, a leading dot, deep folders,
    /// and a page whose files sit under names a conflict copy would get.
    @Test func unusualLegalNamesStillOpenSaveAndDelete() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let folders = ["", "School Year 2026/Term 1/Week 3/Monday", "Über", "Cafe\u{301}", "Caf\u{E9}", ".hidden folder"]
        for (i, folder) in folders.enumerated() {
            let parent = folder.isEmpty ? lib.root.documents : lib.root.documents.appending(path: folder)
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let pkg = try await NotebookPackage.create(in: parent, title: ".Notes \(i) — ünïcødé 日本", root: lib.root)
            let url = await pkg.url
            let first = await pkg.manifest.pages[0].id
            _ = try await pkg.loadPage(first)
            _ = try await pkg.stage(page: first, data: ink("one"), contentVersion: 1, editGeneration: 1)
            let second = try await pkg.insertPage(at: 1)
            _ = try await pkg.stage(page: second, data: ink("two"), contentVersion: 1, editGeneration: 1)
            try await pkg.flush()
            try await pkg.writeThumbnail(Data("png".utf8), for: first)
            try await pkg.removePage(second)
            try await pkg.flush()
            _ = try await pkg.close()

            // A page whose files carry conflict-copy names, written by hand as another device would.
            let stem = "\(first.rawValue).conflict-0a1b2c3d"
            try lib.foreignWrite(ink("three"), url, "ink/\(stem).nibink")
            try addPage(["id": stem, "inked": true, "ink": "ink/\(stem).nibink"], to: url)

            let again = try await NotebookPackage.open(url, root: lib.root)
            #expect(await again.manifest.pages.count == 2, "\(folder)")
            #expect(await !again.isReadOnly, "\(folder)")
            _ = try await again.loadPage(PageID(stem))
            try await again.removePage(PageID(stem))
            try await again.flush()
            _ = try await again.close()
            #expect(try lib.read(url, "thumbs/\(first.rawValue).png") == Data("png".utf8))
            #expect(!lib.exists(url, "ink/\(stem).nibink"))
            #expect(lib.exists(url, "removed"))
        }
    }
}
