import Foundation
import NibFormat
import Testing
@testable import NibStore

/// Whiteboards and text documents (FORMAT.md sections 8 to 10): round trips, incremental saves,
/// conflicts, recovery, and old notebooks opening unchanged.
@Suite struct DocumentKindsTests {
    let lib: TempLibrary
    init() throws { lib = try TempLibrary() }

    func text(_ s: String) -> PageItem {
        // A fixed date: the same object must encode to the same bytes in every call.
        .text(TextObject(header: ObjectHeader(id: "T-\(s)", z: "a1", frame: Rect(x: 10, y: 10, w: 100, h: 40),
                                              createdAt: Date(timeIntervalSince1970: 1_800_000_000)), text: s))
    }

    /// A write that fails part-way leaves no half-made package under the title:
    /// the new package is taken away again, and a package already there is never touched.
    @Test func failedCreateLeavesNoPackage() async throws {
        defer { lib.cleanup() }
        let folder = lib.root.documents
        let kept = try await WhiteboardPackage.create(in: folder, title: "Kept")
        let keptURL = await kept.url
        let before = try FileManager.default.contentsOfDirectory(atPath: keptURL.path).sorted()
        // "a" is written as a file, so "a/b" cannot be: the second write fails inside the new package.
        let manifest = KindFiles.newManifest(kind: .textDocument, title: "Kept", createdBy: nil, pages: [])
        await #expect(throws: (any Error).self) {
            _ = try await KindFiles.createPackage(in: folder, manifest: manifest, files: [("a", Data("x".utf8)), ("a/b", Data("y".utf8))],
                                                  gather: .gathered, knownNames: [], io: PackageIO(label: "test"))
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") }
        #expect(names == [keptURL.lastPathComponent], "\(names)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: keptURL.path).sorted() == before)
    }

    // MARK: Whiteboards

    @Test func newWhiteboardHasOneBoardAndPreviewPage() async throws {
        defer { lib.cleanup() }
        let wb = try await WhiteboardPackage.create(in: lib.root.documents, title: "Ideas")
        let url = await wb.url
        #expect(url.pathExtension == "nibnote")
        let m = try lib.manifestOnDisk(url)
        #expect(m.kind == .whiteboard)
        #expect(m.pages.count == 1)
        #expect(m.pages[0].size == .boardPreview)
        #expect(m.pages[0].paper.template == .dotted)
        let boards = await wb.boardList
        #expect(boards.map(\.title) == ["Board 1"])
        #expect(boards[0].id == m.pages[0].id.rawValue)
        #expect(lib.exists(url, BoardPaths.meta(boards[0].id)))
        // The notebook orphan rules never see board files.
        #expect(lib.inkFiles(url).isEmpty)
        #expect(DocumentKind.of(package: url) == .whiteboard)
    }

    @Test func boardTilesRoundTripAndSaveIncrementally() async throws {
        defer { lib.cleanup() }
        let wb = try await WhiteboardPackage.create(in: lib.root.documents, title: "Board")
        let id = await wb.boardList[0].id
        _ = try await wb.loadBoard(id)
        let a = BoardTile(x: 0, y: 0), b = BoardTile(x: -1, y: 2)
        let first = try await wb.saveBoard(id, ink: [a: boardInk("a"), b: boardInk("b")], objects: [a: [text("one")]])
        #expect(Set(first.written) == [BoardPaths.ink(id, a), BoardPaths.ink(id, b), BoardPaths.objects(id, a)])

        // Only the changed tile is written.
        let second = try await wb.saveBoard(id, ink: [a: boardInk("a"), b: boardInk("b2")], objects: [a: [text("one")]])
        #expect(second.written == [BoardPaths.ink(id, b)])
        // Nothing changed: nothing written.
        let third = try await wb.saveBoard(id, ink: [a: boardInk("a"), b: boardInk("b2")], objects: [a: [text("one")]])
        #expect(!third.didWrite)

        let url = await wb.url
        let reopened = try await WhiteboardPackage.open(url)
        let content = try await reopened.loadBoard(id)
        #expect(Set(content.ink.map(\.tile)) == [a, b])
        #expect(content.ink.first { $0.tile == b }?.data == boardInk("b2"))
        #expect(content.objects == [text("one")])
        #expect(content.isWritable)
        #expect(!content.hadConflictCopies)

        // An emptied tile's file goes away.
        let fourth = try await reopened.saveBoard(id, ink: [a: boardInk("a")], objects: [:])
        #expect(Set(fourth.removed) == [BoardPaths.ink(id, b), BoardPaths.objects(id, a)])
        #expect(!lib.exists(url, BoardPaths.ink(id, b)))
    }

    @Test func tileChangedElsewhereKeepsBothVersions() async throws {
        defer { lib.cleanup() }
        let wb = try await WhiteboardPackage.create(in: lib.root.documents, title: "Shared")
        let id = await wb.boardList[0].id
        let url = await wb.url
        let t = BoardTile(x: 0, y: 0)
        _ = try await wb.loadBoard(id)
        try await wb.saveBoard(id, ink: [t: boardInk("mine-1")], objects: [:])
        try lib.foreignWrite(boardInk("theirs"), url, BoardPaths.ink(id, t))
        let report = try await wb.saveBoard(id, ink: [t: boardInk("mine-2")], objects: [:])
        #expect(report.conflicts.count == 1)
        #expect(try lib.read(url, BoardPaths.ink(id, t)) == boardInk("theirs"))

        let other = try await WhiteboardPackage.open(url)
        let content = try await other.loadBoard(id)
        #expect(content.hadConflictCopies)
        #expect(Set(content.ink.map(\.data)) == [boardInk("theirs"), boardInk("mine-2")])
        // The next save files everything into the tile and removes the copy.
        let merged = try await other.saveBoard(id, ink: [t: boardInk("both")], objects: [:])
        #expect(merged.removed == report.conflicts)
        let files = try FileManager.default.contentsOfDirectory(atPath: url.appending(path: BoardPaths.folder(id) + "/ink").path)
        #expect(files == ["0_0.nibink"])
    }

    @Test func damagedTileMakesBoardReadOnly() async throws {
        defer { lib.cleanup() }
        let wb = try await WhiteboardPackage.create(in: lib.root.documents, title: "Damaged")
        let id = await wb.boardList[0].id
        let url = await wb.url
        try lib.foreignWrite(Data("not a drawing".utf8), url, BoardPaths.ink(id, BoardTile(x: 3, y: 3)))
        let content = try await WhiteboardPackage.open(url).loadBoard(id)
        #expect(!content.isWritable)
        #expect(content.damaged == [BoardPaths.ink(id, BoardTile(x: 3, y: 3))])
    }

    @Test func boardOperationsAndRecovery() async throws {
        defer { lib.cleanup() }
        let wb = try await WhiteboardPackage.create(in: lib.root.documents, title: "Ops")
        let first = await wb.boardList[0]
        let second = try await wb.addBoard()
        #expect(second.title == "Board 2")
        _ = try await wb.loadBoard(first.id)
        try await wb.saveBoard(first.id, ink: [BoardTile(x: 0, y: 0): boardInk("x")], objects: [BoardTile(x: 0, y: 0): [text("hi")]])
        let copy = try await wb.duplicateBoard(first.id)
        #expect(await wb.boardList.map(\.id) == [first.id, copy.id, second.id])
        let copyContent = try await wb.loadBoard(copy.id)
        #expect(copyContent.ink.map(\.data) == [boardInk("x")])
        #expect(copyContent.objects == [text("hi")])

        var meta = await wb.boards[second.id]!
        meta.title = "Plans"
        meta.background = BoardBackground(pattern: .grid, color: .yellow)
        try await wb.updateMeta(meta)
        try await wb.moveBoard(second.id, to: 0)
        try await wb.deleteBoard(copy.id)
        let url = await wb.url
        #expect(lib.exists(url, BoardPaths.removed(copy.id) + "/" + BoardMeta.fileName))

        let m = try lib.manifestOnDisk(url)
        #expect(m.pages.map(\.id.rawValue) == [second.id, first.id])
        #expect(m.pages[0].paper.template == .grid)

        // A board folder the manifest does not list (crash between board.json and manifest) comes back.
        let orphan = BoardMeta(title: "Board 9")
        try lib.foreignWrite(try NibJSON.encode(orphan), url, BoardPaths.meta(orphan.id))
        let reopened = try await WhiteboardPackage.open(url)
        #expect(await reopened.boardList.map(\.title) == ["Plans", "Board 1", "Board 9"])
        #expect(await reopened.boards[second.id]?.background == BoardBackground(pattern: .grid, color: .yellow))
    }

    @Test func notebookWriterKeepsKindAndBoards() async throws {
        defer { lib.cleanup() }
        let wb = try await WhiteboardPackage.create(in: lib.root.documents, title: "Library ops")
        let url = await wb.url
        // The library renames through the notebook writer: the kind and preview pages survive.
        let nb = try await NotebookPackage.open(url, root: lib.root)
        #expect(await !nb.isReadOnly)
        try await nb.setTitle("Renamed")
        _ = try await nb.close()
        let m = try lib.manifestOnDisk(url)
        #expect(m.title == "Renamed")
        #expect(m.kind == .whiteboard)
        let reopened = try await WhiteboardPackage.open(url)
        #expect(await reopened.boardList.count == 1)
        #expect(await reopened.manifest.title == "Renamed")
    }

    @Test func oldNotebooksOpenUnchanged() async throws {
        defer { lib.cleanup() }
        let nb = try await NotebookPackage.create(in: lib.root.documents, title: "Biology", root: lib.root)
        let url = await nb.url
        _ = try await nb.close()
        let before = try lib.read(url, NibFormat.manifestFileName)
        #expect(DocumentKind.of(package: url) == .notebook)
        #expect(await NotebookPackage.documentKind(of: url) == .notebook)
        let m = try lib.manifestOnDisk(url)
        #expect(m.kind == .notebook)
        #expect(m.extra["kind"] == nil)
        // Re-encoding an old manifest writes no kind field.
        #expect(try NibJSON.decode(JSONValue.self, from: NibJSON.encode(m))["kind"] == nil)
        #expect(try lib.read(url, NibFormat.manifestFileName) == before)
        // A whiteboard store refuses to write a notebook.
        let wrong = try await WhiteboardPackage.open(url)
        #expect(await wrong.isReadOnly)
    }

    // MARK: Text documents

    @Test func textDocumentRoundTrip() async throws {
        defer { lib.cleanup() }
        let doc = try await TextDocumentPackage.create(in: lib.root.documents)
        let url = await doc.url
        #expect(try lib.manifestOnDisk(url).kind == .textDocument)
        #expect(try lib.manifestOnDisk(url).title == "Untitled Text Doc")
        var d = await doc.document
        d.blocks[0].text = "Cell biology"
        d.blocks[1].text = "Lipids form a bilayer."
        d.blocks[1].runs = [TextRun(start: 0, length: 6, bold: true)]
        d.blocks.append(TextBlock(type: .check, text: "Read chapter 4", checked: true))
        d.blocks.append(TextBlock(type: .bullet, text: "Phospholipids", indent: 1))
        d.blocks.append(TextBlock(type: .table, rows: [["A", "B"], ["C", "D"]]))
        d.blocks.append(TextBlock(type: .divider))
        d.blocks.append(TextBlock(type: .other("mindmap"), text: "kept", extra: ["nodes": .number(3)]))
        #expect(try await doc.save(d))
        #expect(try await !doc.save(d))
        #expect(try lib.manifestOnDisk(url).title == "Cell biology")

        let reopened = try await TextDocumentPackage.open(url)
        // Saved with a merge stamp on every block (`sync`), otherwise as given.
        let read = await reopened.document
        #expect(read.blocks.allSatisfy { $0.sync != nil })
        #expect(read.blocks.count == d.blocks.count && zip(read.blocks, d.blocks).allSatisfy { TextMerge.same($0, $1) })
        #expect(await reopened.document == doc.document)
        #expect(await !reopened.isReadOnly)
        #expect(d.plainText.contains("A\tB\nC\tD"))
        let raw = String(decoding: try lib.read(url, TextDocument.path), as: UTF8.self)
        #expect(raw.contains("\"mindmap\"") && raw.contains("\"nodes\""))
    }

    @Test func textDocumentConflictAndDamage() async throws {
        defer { lib.cleanup() }
        let doc = try await TextDocumentPackage.create(in: lib.root.documents, title: "Notes")
        let url = await doc.url
        var d = await doc.document
        d.blocks[1].text = "v1"
        try await doc.save(d)
        d.blocks[1].text = "v2"
        try await doc.save(d)
        #expect(lib.exists(url, TextDocument.previousPath))

        // Someone else changed the same block: both versions are kept in the document, theirs marked.
        var theirs = d
        theirs.blocks[1].text = "theirs"
        try lib.foreignWrite(try NibJSON.encode(theirs), url, TextDocument.path)
        d.blocks[1].text = "mine"
        let outcome = try await doc.saveMerging(d)
        #expect(await doc.conflictCopies.isEmpty)
        let onDisk = try NibJSON.decode(TextDocument.self, from: lib.read(url, TextDocument.path))
        // The file was not made from our last save (no usable base): which version keeps the id comes from the content.
        #expect(onDisk.blocks.first?.text == "" && Set(onDisk.blocks.dropFirst().map(\.text)) == ["mine", "theirs"])
        #expect(onDisk.blocks[1].id == d.blocks[1].id && onDisk.blocks[2].conflict?.of == d.blocks[1].id)
        #expect(outcome.merged?.document == onDisk)
        #expect(await doc.document == onDisk)

        // A file that does not decode is never written over: ours goes beside it.
        try lib.foreignWrite(Data("{".utf8), url, TextDocument.path)
        d.blocks[1].text = "mine again"
        try await doc.save(d)
        #expect(await doc.conflictCopies.count == 1)

        // A damaged document opens read-only from the previous version.
        try lib.foreignWrite(Data("{".utf8), url, TextDocument.path)
        let damaged = try await TextDocumentPackage.open(url)
        #expect(await damaged.isReadOnly)
        #expect(await damaged.document.blocks.count == 2)
    }

    @Test func boardMetaKeepsUnknownFields() throws {
        let json = """
        {"format":"nib.board","formatVersion":3,"minReaderFormatVersion":0,"id":"B","title":"Board 1",
         "background":{"pattern":"hexagons","color":"#112233FF","shade":2},"tileSize":1024,"extent":5000,
         "createdAt":"2026-11-06T21:00:00Z","layers":[1,2]}
        """
        let meta = try NibJSON.decode(BoardMeta.self, from: Data(json.utf8))
        #expect(meta.background.pattern == .other("hexagons"))
        #expect(meta.tileSize == 1024)
        let back = try NibJSON.decode(JSONValue.self, from: NibJSON.encode(meta))
        #expect(back["layers"] == .array([.number(1), .number(2)]))
        #expect(back["background"]?["shade"] == .number(2))
        #expect(BoardTile(name: "-3_12") == BoardTile(x: -3, y: 12))
        #expect(BoardTile(containing: -0.5, 2048, tileSize: 2048) == BoardTile(x: -1, y: 1))
        #expect(BoardPaths.tile(ofFile: "-1_0.conflict-0a1b2c3d.nibink")! == (BoardTile(x: -1, y: 0), true))
    }
}
