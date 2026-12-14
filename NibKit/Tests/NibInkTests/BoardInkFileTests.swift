import CoreGraphics
import Foundation
import Testing
import NibFormat
@testable import NibInkFile
import NibStore
import NibStroke
@testable import NibInk

/// Whiteboard tiles (`boards/<id>/ink/<tx>_<ty>.nibink`) and study card ink
/// (`cards/ink/<sha256>.nibink`) are Nib's ink file (FORMAT.md sections 10, 13 and 15), through the real store
/// (`WhiteboardPackage`, `StudySetPackage`) and the board's tile codec (`BoardInkTiles`), as the app's seams
/// (`BoardInkStore`, `CardInk`) use them. Written against APIs that exist in PencilKit-era builds too: on that code tiles and
/// card ink are PencilKit data, and these fail (file names, the `NIBI` magic, old `.pkdrawing` tiles still read,
/// PencilKit strokes still stored).
@Suite(.serialized) struct BoardInkFileTests {
    static let base = Date(timeIntervalSince1970: 1_790_000_000)
    static let tileSize: CGFloat = 2048
    /// The board editor's shift (`BoardCanvasView.extent`): in memory a board's ink is moved by it, and a save moves it
    /// back (`WhiteboardViewController.saveNow`).
    static let extent: CGFloat = 40_000

    init() { _ = InkHost.ready }

    typealias RT = PageInkRoundTripTests

    /// A temp library root, removed by `done`.
    struct Root {
        let base: URL
        let root: StorageRoot
        init() throws {
            base = FileManager.default.temporaryDirectory.appending(path: "nib-boardink-\(UUID().uuidString)")
            root = .local(documents: base.appending(path: "Documents"), applicationSupport: base.appending(path: "Support"))
            try root.prepareLocalFolders()
        }
        func done() { try? FileManager.default.removeItem(at: base) }
        func write(_ data: Data, _ package: URL, _ rel: String) throws {
            let url = package.appending(path: rel)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
        func inkFiles(_ package: URL, board: String) -> [String] {
            let dir = package.appending(path: BoardPaths.folder(board) + "/" + BoardPaths.inkFolder)
            return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        }
    }

    /// The editor's in-memory drawing of `strokes` (each created one second after the one before, so the reader's
    /// strokes pair up by creation date), shifted by the extent and back as an open board and its save do.
    static func boardDrawing(_ strokes: [EngineStroke]) -> NibDrawing {
        let d = NibDrawing(strokes: strokes, dates: strokes.indices.map { base.addingTimeInterval(Double($0)) })
        return d.transformed(using: CGAffineTransform(translationX: extent, y: extent))
            .transformed(using: CGAffineTransform(translationX: -extent, y: -extent))
    }

    static func tiles(_ cache: inout BoardInkTiles.Cache, _ d: NibDrawing) -> [BoardTile: Data] {
        var out: [BoardTile: Data] = [:]
        for (k, v) in cache.encode(d, tileSize: tileSize) { out[BoardTile(x: k.x, y: k.y)] = v }
        return out
    }

    /// Every kind of stroke a board holds, spread over tiles on both sides of the centre.
    static func everyKind() throws -> [EngineStroke] {
        var out: [EngineStroke] = []
        let spots: [(Double, Double)] = [(100, 100), (-1500, 300), (400, -1800), (7000, 5000), (-7300, -5200)]
        for (k, tool) in EngineTool.allCases.enumerated() {
            let (x, y) = spots[k % spots.count]
            out.append(RT.drawn(tool, seed: UInt64(k + 1)) { u in (x + 400 * u, y + 30 * sin(6 * u)) })
        }
        var dashed = RT.drawn(.ballPen, seed: 11) { u in (100 + 400 * u, 600) }
        dashed.dash = StrokeDash.Pattern(.dashed, step: 40)
        var dotted = RT.drawn(.fountainPen, seed: 12) { u in (-3000 + 300 * u, 900) }
        dotted.dash = StrokeDash.Pattern(.dotted, step: 20)
        var shape = RT.drawn(.ballPen, seed: 13) { u in (2500 + 200 * u, 2600 + 200 * u) }
        shape.shape = true
        let line = RT.drawn(.ballPen, seed: 14) { u in (-600 + 400 * u, -900) }
        let fountain = RT.drawn(.fountainPen, seed: 15) { u in (-600 + 400 * u, -700) }
        let eraser = StrokeErasing.Eraser(points: [CGPoint(x: -400, y: -1000), CGPoint(x: -398, y: -600)], radius: 6)
        let masked = try #require(StrokeErasing.mask(line, eraser: eraser))
        let pieces = try #require(StrokeErasing.removeSegments(fountain, eraser: eraser))
        // A lasso move, turn and resize (its transform is baked into the file's points and mask).
        var moved = RT.drawn(.brushPen, seed: 16) { u in (300 + 300 * u, 3000 + 40 * sin(5 * u)) }
        moved.transform = CGAffineTransform(translationX: 5000, y: -9000).rotated(by: 0.3).scaledBy(x: 1.5, y: 1.5)
        let pencilLine = RT.drawn(.pencil, seed: 17) { u in (300 + 300 * u, 3300) }
        let pencilEraser = StrokeErasing.Eraser(points: [CGPoint(x: 450, y: 3250), CGPoint(x: 452, y: 3350)], radius: 5)
        let pencilPieces = try #require(StrokeErasing.mask(pencilLine, eraser: pencilEraser))
        var movedMasked = try #require(pencilPieces.first)
        movedMasked.transform = CGAffineTransform(translationX: -2500, y: 1200)
        return out + [dashed, dotted, shape] + masked + pieces + [moved, movedMasked]
    }

    // MARK: Tiles

    @Test func tilesAreNibInkFilesAndKeepEveryStrokeKind() async throws {
        let r = try Root()
        defer { r.done() }
        let strokes = try Self.everyKind()
        let drawing = Self.boardDrawing(strokes)
        var cache = BoardInkTiles.Cache()
        let ink = Self.tiles(&cache, drawing)
        let keys = Set(drawing.strokes.map { BoardInkTiles.key(of: $0, tileSize: Self.tileSize) })
        #expect(ink.count == keys.count && ink.count >= 6, "one file per tile with strokes: \(ink.count) of \(keys.count)")

        let wb = try await WhiteboardPackage.create(in: r.root.documents, title: "Tiles", root: r.root)
        let id = await wb.boardList[0].id
        let url = await wb.url
        _ = try await wb.loadBoard(id)
        let report = try await wb.saveBoard(id, ink: ink, objects: [:])
        #expect(report.written.count == ink.count && report.conflicts.isEmpty)
        let names = r.inkFiles(url, board: id)
        #expect(names.count == ink.count)
        #expect(names.allSatisfy { $0.hasSuffix(".nibink") }, "tile files: \(names)")
        for t in ink.keys {
            #expect(BoardPaths.ink(id, t).hasSuffix("/\(t.x)_\(t.y).nibink"))
            let bytes = try Data(contentsOf: url.appending(path: BoardPaths.ink(id, t)))
            #expect(NibInkFile.isNibInk(bytes), "tile \(t.name) is not a Nib ink file")
            #expect(try NibInkFile.header(bytes).formatVersion == NibInkFile.formatVersion)
        }

        let again = try await WhiteboardPackage.open(url, root: r.root)
        let content = try await again.loadBoard(id)
        #expect(content.isWritable && content.damaged.isEmpty && !content.hadConflictCopies)
        let joined = BoardInkTiles.join(content.ink.map(\.data))
        #expect(joined.failed.isEmpty)
        #expect(joined.drawing.count == strokes.count)
        let byDate = Dictionary(zip(joined.drawing.dates, joined.drawing.strokes).map { ($0, $1) }, uniquingKeysWith: { a, _ in a })
        for (i, a) in strokes.enumerated() {
            guard let s = byDate[Self.base.addingTimeInterval(Double(i))] else {
                Issue.record("stroke \(i) (\(a.tool)) lost")
                continue
            }
            #expect(s.transform == .identity, "stroke \(i): the transform is baked into the file")
            RT.expectStored(a, s, "tile stroke \(i) \(a.tool)")
            // The stroke stays in its tile across the round trip (its render bounds' centre).
            let original = drawing.strokes[i]
            #expect(BoardInkTiles.key(of: s, tileSize: Self.tileSize) == BoardInkTiles.key(of: original, tileSize: Self.tileSize),
                    "stroke \(i) moved to another tile")
        }

        // The board opened again and saved without an edit rewrites nothing.
        var seeded = BoardInkTiles.Cache()
        for t in content.ink { seeded.seed(.init(x: t.tile.x, y: t.tile.y), data: t.data, tileSize: Self.tileSize) }
        let shifted = joined.drawing.transformed(using: CGAffineTransform(translationX: Self.extent, y: Self.extent))
            .transformed(using: CGAffineTransform(translationX: -Self.extent, y: -Self.extent))
        let resaved = Self.tiles(&seeded, shifted)
        #expect(seeded.lastEncoded == 0, "an untouched board re-encoded \(seeded.lastEncoded) tiles")
        #expect(resaved == Dictionary(uniqueKeysWithValues: content.ink.map { ($0.tile, $0.data) }))
        let none = try await again.saveBoard(id, ink: resaved, objects: [:])
        #expect(none.written.isEmpty && none.removed.isEmpty)
    }

    @Test func emptiedTileIsRemoved() async throws {
        let r = try Root()
        defer { r.done() }
        let a = RT.drawn(.ballPen, seed: 21) { u in (100 + 200 * u, 100) }
        let b = RT.drawn(.pencil, seed: 22) { u in (5000 + 200 * u, 100) }
        var cache = BoardInkTiles.Cache()
        let first = Self.tiles(&cache, Self.boardDrawing([a, b]))
        #expect(Set(first.keys) == [BoardTile(x: 0, y: 0), BoardTile(x: 2, y: 0)], "tiles: \(first.keys)")
        #expect(first.values.allSatisfy(NibInkFile.isNibInk))
        #expect(try first.values.map { try NibInkFile.decode($0).count } == [1, 1])

        let wb = try await WhiteboardPackage.create(in: r.root.documents, title: "Empty", root: r.root)
        let id = await wb.boardList[0].id
        let url = await wb.url
        _ = try await wb.loadBoard(id)
        try await wb.saveBoard(id, ink: first, objects: [:])
        #expect(r.inkFiles(url, board: id) == ["0_0.nibink", "2_0.nibink"])
        // Erase the stroke of tile (2, 0): its file goes away, the other is not rewritten.
        let second = Self.tiles(&cache, Self.boardDrawing([a]))
        #expect(cache.lastEncoded == 0)
        let report = try await wb.saveBoard(id, ink: second, objects: [:])
        #expect(report.removed == [BoardPaths.ink(id, BoardTile(x: 2, y: 0))] && report.written.isEmpty)
        #expect(r.inkFiles(url, board: id) == ["0_0.nibink"])
    }

    @Test func conflictCopiesAreNibInkAndFoldBackIntoTheirTile() async throws {
        let r = try Root()
        defer { r.done() }
        let t = BoardTile(x: 0, y: 0)
        func file(_ strokes: [EngineStroke]) -> Data {
            var c = BoardInkTiles.Cache()
            return Self.tiles(&c, Self.boardDrawing(strokes))[t]!
        }
        let mine1 = RT.drawn(.ballPen, seed: 31) { u in (100 + 200 * u, 100) }
        let mine2 = RT.drawn(.ballPen, seed: 32) { u in (100 + 200 * u, 200) }
        let theirs = RT.drawn(.highlighter, seed: 33) { u in (100 + 200 * u, 300) }
        let wb = try await WhiteboardPackage.create(in: r.root.documents, title: "Shared", root: r.root)
        let id = await wb.boardList[0].id
        let url = await wb.url
        _ = try await wb.loadBoard(id)
        try await wb.saveBoard(id, ink: [t: file([mine1])], objects: [:])
        try r.write(file([theirs]), url, BoardPaths.ink(id, t))
        let report = try await wb.saveBoard(id, ink: [t: file([mine1, mine2])], objects: [:])
        #expect(report.conflicts.count == 1)
        let copy = try #require(report.conflicts.first)
        #expect(copy.contains("/0_0.conflict-") && copy.hasSuffix(".nibink"), "conflict copy: \(copy)")
        #expect(BoardPaths.tile(ofFile: (copy as NSString).lastPathComponent)! == (t, true))

        let other = try await WhiteboardPackage.open(url, root: r.root)
        let content = try await other.loadBoard(id)
        #expect(content.hadConflictCopies && content.isWritable)
        let joined = BoardInkTiles.join(content.ink.map(\.data))
        #expect(joined.failed.isEmpty && joined.drawing.count == 3, "both versions show")
        // The next save (no seed: conflict copies were read) files everything into the tile and removes the copy.
        var cache = BoardInkTiles.Cache()
        let merged = Self.tiles(&cache, joined.drawing)
        let done = try await other.saveBoard(id, ink: merged, objects: [:])
        #expect(done.removed == [copy])
        #expect(r.inkFiles(url, board: id) == ["0_0.nibink"])
        #expect(try NibInkFile.decode(Data(contentsOf: url.appending(path: BoardPaths.ink(id, t)))).count == 3)
    }

    /// The hash check of section 10 rule 2 for a tile removal: a tile someone else changed is never removed.
    @Test func changedTileIsNotRemoved() async throws {
        let r = try Root()
        defer { r.done() }
        let t = BoardTile(x: 0, y: 0)
        var cache = BoardInkTiles.Cache()
        let mine = Self.tiles(&cache, Self.boardDrawing([RT.drawn(.ballPen, seed: 41) { u in (100 + 200 * u, 100) }]))
        let wb = try await WhiteboardPackage.create(in: r.root.documents, title: "Hash", root: r.root)
        let id = await wb.boardList[0].id
        let url = await wb.url
        _ = try await wb.loadBoard(id)
        try await wb.saveBoard(id, ink: mine, objects: [:])
        var other = BoardInkTiles.Cache()
        let theirs = Self.tiles(&other, Self.boardDrawing([RT.drawn(.pencil, seed: 42) { u in (100 + 200 * u, 300) }]))[t]!
        try r.write(theirs, url, BoardPaths.ink(id, t))
        let report = try await wb.saveBoard(id, ink: [:], objects: [:])
        #expect(report.removed.isEmpty)
        #expect(try Data(contentsOf: url.appending(path: BoardPaths.ink(id, t))) == theirs)
    }

    /// Tiles that fail the store's check (FORMAT.md section 15's refusals) keep the board read-only and are never
    /// written over: truncated, a changed byte (CRC32C), a newer minimum reader, PencilKit data under the tile's name.
    /// A sound tile whose strokes carry extension blocks passes the store and is refused by the tile reader.
    @Test func damagedTilesKeepTheBoardReadOnly() async throws {
        let stroke = RT.drawn(.ballPen, seed: 51) { u in (100 + 200 * u, 100) }
        var c = BoardInkTiles.Cache()
        let good = Self.tiles(&c, Self.boardDrawing([stroke]))[BoardTile(x: 0, y: 0)]!
        var flipped = good
        flipped[flipped.count / 2] ^= 0x40
        var newer = good
        newer[5] = NibInkFile.formatVersion + 1   // minReaderVersion
        // Old PencilKit data (`PKDrawing.dataRepresentation()` of earlier builds): any bytes that are not a `.nibink`.
        let pencilKit = Data("wrd\u{0}PencilKit drawing written by an older build".utf8)
        let cases: [(String, Data)] = [("truncated", good.prefix(good.count - 7)), ("checksum", flipped),
                                       ("newer", newer), ("pencilkit", pencilKit)]
        for (label, data) in cases {
            let r = try Root()
            defer { r.done() }
            let wb = try await WhiteboardPackage.create(in: r.root.documents, title: "Damaged", root: r.root)
            let id = await wb.boardList[0].id
            let url = await wb.url
            let rel = BoardPaths.ink(id, BoardTile(x: 0, y: 0))
            try r.write(data, url, rel)
            let pkg = try await WhiteboardPackage.open(url, root: r.root)
            let content = try await pkg.loadBoard(id)
            #expect(!content.isWritable, "\(label): the board is writable")
            #expect(content.damaged == [rel], "\(label): \(content.damaged)")
            #expect(content.ink.isEmpty, "\(label): a damaged tile was handed to the reader")
            #expect(try Data(contentsOf: url.appending(path: rel)) == data, "\(label): the file changed")
        }
        let ext = NibInkFile.encode([NibInkFile.Stroke(stroke: stroke, createdAt: Self.base, extensions: [Data([7, 7])])])
        #expect(BoardInkTiles.join([ext]).failed == [0], "a tile with extension blocks would lose them on a save")
        #expect(BoardInkTiles.join([pencilKit]).failed == [0], "PencilKit data read as a tile")
        #expect(BoardInkTiles.join([good]).failed.isEmpty)
    }

    /// A tile that passes the file checks (magic, versions, lengths, CRC32C) but cannot be kept, because
    /// its strokes carry extension blocks a save would lose or its body does not decode, is `damaged` for the store as
    /// well, so the board says why it is read-only (before the fix only the app's decode failed, silently).
    @Test func tilesTheBoardCannotKeepAreDamagedForTheStore() async throws {
        let stroke = RT.drawn(.ballPen, seed: 81, n: 3) { u in (100 + 200 * u, 100) }
        let ext = NibInkFile.encode([NibInkFile.Stroke(stroke: stroke, createdAt: Self.base, extensions: [Data([7, 7])])])
        // The body's first stored byte changed, with the CRC32C written again over the changed bytes: sound to the
        // header check, but the body (LZFSE or plain) no longer decodes.
        var badBody = NibInkFile.encode([NibInkFile.Stroke(stroke: stroke, createdAt: Self.base)])
        let header = try NibInkFile.header(badBody)
        badBody[badBody.count - 4 - header.storedLength] = 0x7F
        let crc = badBody.prefix(badBody.count - 4).withUnsafeBytes { CRC32C.checksum($0) }
        for i in 0..<4 { badBody[badBody.count - 4 + i] = UInt8((crc >> (8 * UInt32(i))) & 0xFF) }
        #expect((try? NibInkFile.header(badBody)) != nil, "the header check passes the changed body")
        for (label, data) in [("extensions", ext), ("body", badBody)] {
            let r = try Root()
            defer { r.done() }
            let wb = try await WhiteboardPackage.create(in: r.root.documents, title: "Kept", root: r.root)
            let id = await wb.boardList[0].id
            let url = await wb.url
            let rel = BoardPaths.ink(id, BoardTile(x: 0, y: 0))
            try r.write(data, url, rel)
            let content = try await WhiteboardPackage.open(url, root: r.root).loadBoard(id)
            #expect(content.damaged == [rel] && !content.isWritable, "\(label): \(content.damaged)")
            #expect(content.ink.isEmpty, "\(label): handed to the reader")
            #expect(try Data(contentsOf: url.appending(path: rel)) == data, "\(label): the file changed")
        }
    }

    /// With the app's kind of validator (`BoardInkStore.validator`) the decoded strokes come back in `inkDecoded`,
    /// parallel to `ink`, so the board decodes each tile once; without one, `inkDecoded` is empty.
    @Test func validatorValuesComeBackPerTile() async throws {
        let stroke = RT.drawn(.ballPen, seed: 81, n: 3) { u in (100 + 200 * u, 100) }
        let r = try Root()
        defer { r.done() }
        let wb = try await WhiteboardPackage.create(in: r.root.documents, title: "Decoded", root: r.root)
        let id = await wb.boardList[0].id
        let url = await wb.url
        var cache = BoardInkTiles.Cache()
        let ink = Self.tiles(&cache, Self.boardDrawing([stroke, RT.drawn(.pencil, seed: 82) { u in (5000 + 100 * u, 100) }]))
        _ = try await wb.loadBoard(id)
        try await wb.saveBoard(id, ink: ink, objects: [:])
        let validator = InkValidator.decoding { data in
            let strokes = try BoardInkTiles.decode(data)
            return (strokes.count, strokes.count)
        }
        let content = try await WhiteboardPackage.open(url, root: r.root).loadBoard(id, inkValidator: validator)
        #expect(content.damaged.isEmpty && content.ink.count == 2)
        #expect(content.inkDecoded.compactMap { $0 as? Int } == [1, 1])
        let plain = try await WhiteboardPackage.open(url, root: r.root).loadBoard(id)
        #expect(plain.inkDecoded.isEmpty, "no values without the caller's validator")
    }

    /// Tiles a board stored in a PencilKit-era build (`.pkdrawing`, PencilKit data) are not read and never touched: the board
    /// opens blank and writable, and new ink is saved beside them (no converter).
    @Test func oldPencilKitTilesAreNotReadAndStayAsTheyWere() async throws {
        let r = try Root()
        defer { r.done() }
        let wb = try await WhiteboardPackage.create(in: r.root.documents, title: "Old", root: r.root)
        let id = await wb.boardList[0].id
        let url = await wb.url
        // The bytes of an old `.pkdrawing` tile; the store never reads them, so a stand-in will do (no PencilKit here).
        let old = Data("wrd\u{0}PencilKit drawing written by an older build".utf8)
        let folder = BoardPaths.folder(id) + "/" + BoardPaths.inkFolder
        try r.write(old, url, folder + "/0_0.pkdrawing")
        try r.write(old, url, folder + "/0_0.conflict-0a1b2c3d.pkdrawing")
        let pkg = try await WhiteboardPackage.open(url, root: r.root)
        let content = try await pkg.loadBoard(id)
        #expect(content.ink.isEmpty, "old PencilKit tiles were read")
        #expect(content.damaged.isEmpty && content.isWritable && !content.hadConflictCopies)
        var cache = BoardInkTiles.Cache()
        let ink = Self.tiles(&cache, Self.boardDrawing([RT.drawn(.pencil, seed: 62) { u in (100 + 200 * u, 300) }]))
        let report = try await pkg.saveBoard(id, ink: ink, objects: [:])
        #expect(report.removed.isEmpty && report.conflicts.isEmpty)
        #expect(r.inkFiles(url, board: id) == ["0_0.conflict-0a1b2c3d.pkdrawing", "0_0.nibink", "0_0.pkdrawing"])
        #expect(try Data(contentsOf: url.appending(path: folder + "/0_0.pkdrawing")) == old)
    }

    // MARK: Study cards

    /// A card side's handwriting through the study set's store: a `.nibink` file, content-addressed, that reads back as
    /// the same strokes in card face points.
    @Test func cardInkIsANibInkFileAndRoundTrips() async throws {
        let r = try Root()
        defer { r.done() }
        let strokes = [RT.drawn(.ballPen, seed: 71) { u in (60 + 300 * u, 100 + 20 * sin(5 * u)) },
                       RT.drawn(.ballPen, seed: 72) { u in (60 + 300 * u, 200) }]
        let drawing = NibDrawing(strokes: strokes, dates: strokes.indices.map { Self.base.addingTimeInterval(Double($0)) })
        let data = PageInk.encode(drawing).data
        let pkg = try await StudySetPackage.create(in: r.root.documents, title: "Cards")
        let path = try await pkg.addInk(data)
        #expect(path.hasPrefix(StudySet.inkFolder + "/") && path.hasSuffix(".nibink"), "card ink path: \(path)")
        #expect(try await pkg.addInk(data) == path, "content-addressed")
        var set = await pkg.set
        set.cards = [StudyCard(id: "A", front: CardSide(ink: path))]
        _ = try await pkg.save(set)
        let url = await pkg.url
        let again = try await StudySetPackage.open(url)
        let read = try await again.readFile(path)
        #expect(read == data && NibInkFile.isNibInk(read))
        let page = try PageInk.decode(read)
        #expect(page.engine.count == 2)
        for (i, (a, b)) in zip(strokes, page.engine).enumerated() { RT.expectStored(a, b, "card stroke \(i)") }
    }

}
