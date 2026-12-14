import Foundation
import NibFormat
import Testing
@testable import NibStore

/// 1.0.0 (build 5, on the App Store) and 1.1.0 sharing one library (FORMAT.md section 11 "Versions").
/// Build 5 reads `nib.text` version 0 only and opens a document whose `minReaderFormatVersion` is above 0
/// read-only. 1.1.0 stamps version 1 on what it writes, and only on a write of new or changed content: a document build 5
/// wrote that 1.1.0 only opened, read, merged without change or indexed keeps its bytes, so it stays editable there.
@Suite struct Build5CompatTests {
    /// `text/document.json` exactly as build 5 wrote it (a document seeded through build 5's own UI).
    static let build5JSON = """
    {
      "blocks" : [
        {
          "id" : "BA710DA6-0BA3-4CAF-856A-7B94BFF65804",
          "text" : "Upgrade check heading",
          "type" : "title"
        },
        {
          "id" : "0E8DFAEE-56B8-4146-9E7A-418834E50636",
          "text" : "A first paragraph written in build five.",
          "type" : "paragraph"
        },
        {
          "id" : "63493A06-71F7-4398-8D37-AFD75EB6CF30",
          "text" : "Second line with more words.",
          "type" : "paragraph"
        },
        {
          "id" : "27E5E176-A4D0-4F6D-A9BC-B03FA5393E54",
          "text" : "",
          "type" : "paragraph"
        }
      ],
      "format" : "nib.text",
      "formatVersion" : 0,
      "minReaderFormatVersion" : 0
    }
    """

    /// Build 5's gate (TextDocumentPackage.swift): read-only when the file needs a reader above 0.
    static func build5CanEdit(_ data: Data) throws -> Bool {
        try NibJSON.decode(TextDocument.self, from: data).access(readerVersion: 0) == .readWrite
    }

    /// Every file in the package with its SHA-256, by relative path.
    static func hashes(_ package: URL) throws -> [String: String] {
        var out: [String: String] = [:]
        let base = package.standardizedFileURL.path
        let e = try #require(FileManager.default.enumerator(at: package, includingPropertiesForKeys: [.isRegularFileKey]))
        for case let url as URL in e where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            out[String(url.standardizedFileURL.path.dropFirst(base.count))] = sha256Hex(try Data(contentsOf: url))
        }
        return out
    }

    /// A package whose `document.json` is build 5's bytes, and nothing 1.1.0 wrote into it.
    static func build5Package(_ lib: TempLibrary) async throws -> URL {
        let made = try await TextDocumentPackage.create(in: lib.root.documents, title: "Upgrade check heading",
                                                       document: TextDocument.empty())
        let url = await made.url
        try lib.foreignWrite(Data(build5JSON.utf8), url, TextDocument.path)
        #expect(try build5CanEdit(lib.read(url, TextDocument.path)))
        return url
    }

    // MARK: 1.1.0 writes

    @Test func aNewDocumentIsWrittenAsVersionOne() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await TextDocumentPackage.create(in: lib.root.documents, document: .empty())
        let data = try lib.read(await pkg.url, TextDocument.path)
        let doc = try NibJSON.decode(TextDocument.self, from: data)
        #expect(doc.formatVersion == 1 && doc.minReaderFormatVersion == 1)
        #expect(try !Self.build5CanEdit(data))
        // 1.1.0 opens its own document for editing.
        let reopened = try await TextDocumentPackage.open(await pkg.url)
        #expect(await !reopened.isReadOnly)
    }

    @Test func aSaveOfChangesToABuild5DocumentStampsVersionOne() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let url = try await Self.build5Package(lib)
        let pkg = try await TextDocumentPackage.open(url)
        #expect(await !pkg.isReadOnly)
        var doc = await pkg.document
        doc.blocks[1].text += " Edited in 1.1.0."
        #expect(try await pkg.save(doc))
        let data = try lib.read(url, TextDocument.path)
        let saved = try NibJSON.decode(TextDocument.self, from: data)
        #expect(saved.minReaderFormatVersion == 1 && saved.formatVersion == 1)
        #expect(saved.blocks[1].text.hasSuffix("Edited in 1.1.0."))
        #expect(try !Self.build5CanEdit(data))
        // The editor's copy (opened at version 0) saved again with more changes: still version 1.
        doc.blocks[2].text = "More."
        #expect(try await pkg.save(doc))
        #expect(try NibJSON.decode(TextDocument.self, from: lib.read(url, TextDocument.path)).minReaderFormatVersion == 1)
    }

    // MARK: Looking at a build 5 document changes nothing

    @Test func openingReadingAndAnUnchangedSaveLeaveABuild5DocumentAlone() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let url = try await Self.build5Package(lib)
        let before = try Self.hashes(url)
        let pkg = try await TextDocumentPackage.open(url)
        let opened = await pkg.document
        _ = try await pkg.versions()
        // The editor saves what it shows, unchanged (`sync` stamps would be the only difference).
        #expect(try await !pkg.save(opened))
        // Typing and undoing it: the same content again, saved twice over.
        var typed = opened
        typed.blocks[1].text += "x"
        typed.blocks[1].text.removeLast()
        #expect(try await !pkg.save(typed))
        // A remote read of the same file: nothing to merge, nothing to save.
        let remote = try await pkg.takeRemote(ours: opened)
        #expect(remote == nil || remote?.needsSave == false)
        #expect(try Self.hashes(url) == before)
        #expect(try Self.build5CanEdit(lib.read(url, TextDocument.path)))
    }

    @Test func aBuild5EditArrivingWhile110IsOpenIsTakenInWithoutAWrite() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let url = try await Self.build5Package(lib)
        let pkg = try await TextDocumentPackage.open(url)
        let opened = await pkg.document
        // Build 5 on another device changes a paragraph and saves (no stamps, version 0).
        var theirs = try NibJSON.decode(TextDocument.self, from: lib.read(url, TextDocument.path))
        theirs.blocks[2].text = "Changed on build 5."
        try lib.foreignWrite(try NibJSON.encode(theirs), url, TextDocument.path)
        let before = try Self.hashes(url)
        let merged = try #require(try await pkg.takeRemote(ours: opened))
        #expect(!merged.needsSave)
        #expect(merged.result.document.blocks[2].text == "Changed on build 5.")
        // The editor shows the merge; an unchanged save of it writes nothing.
        #expect(try await !pkg.save(merged.result.document))
        // Nor does a save of the editor's older copy when it holds no change of its own against what was read.
        #expect(try Self.hashes(url) == before)
        #expect(try Self.build5CanEdit(lib.read(url, TextDocument.path)))
    }

    @Test func aMergeOfTwoBuild5ConflictVersionsStaysVersionZero() throws {
        let current = try NibJSON.decode(TextDocument.self, from: Data(Self.build5JSON.utf8))
        // The same file from another build 5 device: nothing to write.
        #expect(ConflictMerge.textDocument(current: current, loser: current, device: "iPad") == current)
        // Two build 5 versions that differ: merged, still at version 0 (no 1.1.0 content in it).
        var loser = current
        loser.blocks[2].text = "From the other iPad."
        let merged = ConflictMerge.textDocument(current: current, loser: loser, device: "iPad")
        #expect(merged.minReaderFormatVersion == 0 && merged.formatVersion == 0)
        // One side from 1.1.0: the larger versions win, so build 5 cannot strip the 1.1.0 side's formatting.
        let stamped = loser.stampedForWrite
        #expect(ConflictMerge.textDocument(current: current, loser: stamped, device: "iPad").minReaderFormatVersion == 1)
        #expect(TextMerge.merge(base: nil, ours: current, theirs: stamped).document.minReaderFormatVersion == 1)
    }

    @Test func aDocumentBuild5OpensReadOnlyStillOpensFor110() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let url = try await Self.build5Package(lib)
        var doc = try NibJSON.decode(TextDocument.self, from: lib.read(url, TextDocument.path))
        doc.formatVersion = 1
        doc.minReaderFormatVersion = 1
        try lib.foreignWrite(try NibJSON.encode(doc), url, TextDocument.path)
        let pkg = try await TextDocumentPackage.open(url)
        #expect(await !pkg.isReadOnly)
        // A newer format than 1.1.0 knows still opens read-only here.
        doc.minReaderFormatVersion = 2
        try lib.foreignWrite(try NibJSON.encode(doc), url, TextDocument.path)
        #expect(await (try TextDocumentPackage.open(url)).isReadOnly)
    }

    // MARK: Favourites of 1.0.0 (`favorites.json`)

    @Test func theOldFavouritesFileIsCopiedNotMovedAndReadOnce() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let support = lib.base.appending(path: "Support/Nib", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let old = support.appending(path: "favorites.json")
        let bytes = Data(#"{"notebooks":["NB-1","NB-2"],"folders":["School"]}"#.utf8)
        try bytes.write(to: old)
        let fileDate = Date(timeIntervalSince1970: 1_765_000_000)
        let folder = lib.root.favorites, io = PackageIO(label: "test.favorites")

        /// One launch of 1.1.0: read the files, take the old one in when pending, write, mark it read.
        func launch(_ book: inout FavoritesBook) async throws {
            let read = await FavoritesFiles.readAll(folder: folder, device: "IPAD", io: io)
            var extra: [FavoritesLog] = []
            if OldFavorites.isPending(old),
               let log = OldFavorites.log(notebooks: ["NB-1", "NB-2"], folders: ["School"], date: fileDate,
                                          device: "IPAD", markdownPrefix: "md:/lib/") {
                extra.append(log)
            }
            book.absorb(ownFromDisk: read.own + extra, others: read.others)
            try await FavoritesFiles.write(book.own, folder: folder, io: io)
            if !extra.isEmpty { try OldFavorites.markDone(old) }
        }

        #expect(OldFavorites.isPending(old))
        var book = FavoritesBook(own: FavoritesLog(device: "IPAD"))
        try await launch(&book)
        #expect(book.starred.map(\.raw).sorted() == ["folder:School", "id:NB-1", "id:NB-2"])
        // Build 5's file is still there, byte for byte; the copy beside it marks the import.
        #expect(try Data(contentsOf: old) == bytes)
        #expect(try Data(contentsOf: OldFavorites.doneURL(for: old)) == bytes)
        #expect(!OldFavorites.isPending(old))

        // A star removed in 1.1.0 stays removed after the next launches (the old file is not read again).
        _ = book.set(.document("NB-2"), on: false, now: fileDate.addingTimeInterval(3600))
        try await FavoritesFiles.write(book.own, folder: folder, io: io)
        var next = FavoritesBook(own: FavoritesLog(device: "IPAD"))
        try await launch(&next)
        try await launch(&next)
        #expect(next.starred.map(\.raw).sorted() == ["folder:School", "id:NB-1"])
        #expect(try Data(contentsOf: old) == bytes)
    }

    @Test func anImportDoneByARenameIsNotRepeated() throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let old = lib.base.appending(path: "favorites.json")
        // Builds of 1.1.0 before its release renamed the file.
        try Data("{}".utf8).write(to: OldFavorites.doneURL(for: old))
        #expect(!OldFavorites.isPending(old))
        // Back from 1.0.0 with its own file again: still done (the import runs once per device).
        try Data(#"{"notebooks":["X"]}"#.utf8).write(to: old)
        #expect(!OldFavorites.isPending(old))
        #expect(OldFavorites.doneURL(for: old).lastPathComponent == "favorites.imported.json")
        #expect(OldFavorites.log(notebooks: [], folders: [], date: Date(), device: "D", markdownPrefix: "md:/") == nil)
        #expect(OldFavorites.log(notebooks: ["md:/other/a.md", "md:/lib/b.md"], folders: [], date: Date(), device: "D",
                                 markdownPrefix: "md:/lib/")?.marks.keys.sorted() == ["note:b.md"])
    }
}
