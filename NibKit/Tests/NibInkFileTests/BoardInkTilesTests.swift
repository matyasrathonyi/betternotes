import CoreGraphics
import Foundation
import Testing
@testable import NibInkFile
import NibStroke

/// Whiteboard tiles on Nib's own model: `BoardInkTiles` splits a board's `NibDrawing` into
/// `.nibink` tile files and joins them back, with no PencilKit step.
@Suite struct BoardInkTilesTests {
    static let date = Date(timeIntervalSince1970: 1_790_000_000)

    /// A Nib Ink ball pen stroke at `p`.
    func stroke(at p: CGPoint, color: InkColor = InkColor(r: 0, g: 0, b: 0)) -> EngineStroke {
        let points = (0..<8).map { i in StrokePoint(x: p.x + Double(i) * 3, y: p.y + Double(i % 2) * 2, t: Double(i) / 120, r: 1.5) }
        return EngineStroke(tool: .ballPen, color: color, width: 3, points: points)
    }

    func drawing(_ strokes: [EngineStroke]) -> NibDrawing { NibDrawing(strokes: strokes, createdAt: Self.date) }

    @Test func partitionsByStrokeCentreAndJoinsBack() throws {
        let d = drawing([stroke(at: CGPoint(x: 10, y: 10)), stroke(at: CGPoint(x: -500, y: 3000)),
                         stroke(at: CGPoint(x: 2100, y: -5)), stroke(at: CGPoint(x: 20, y: 30))])
        let parts = BoardInkTiles.partition(d, tileSize: 2048)
        #expect(Set(parts.keys) == [.init(x: 0, y: 0), .init(x: -1, y: 1), .init(x: 1, y: -1)])
        #expect(parts[.init(x: 0, y: 0)]?.count == 2)
        let files = parts.keys.sorted().map { BoardInkTiles.encode(parts[$0]!).data }
        #expect(files.allSatisfy(NibInkFile.isNibInk))
        let joined = BoardInkTiles.join(files)
        #expect(joined.failed.isEmpty)
        #expect(joined.drawing.count == 4)
        // Board coordinates and dates survive.
        #expect(joined.drawing.bounds.integral == d.bounds.integral)
        #expect(joined.drawing.dates.allSatisfy { $0 == Self.date })
        #expect(BoardInkTiles.join([Data("junk".utf8)]).drawing.isEmpty)
        // `read` hands back each file's strokes for the cache, an empty drawing for a failed file.
        let read = BoardInkTiles.read(files + [Data("junk".utf8)])
        #expect(read.tiles.map(\.count) == parts.keys.sorted().map { parts[$0]!.count } + [0] && read.failed == [files.count])
    }

    @Test func cacheEncodesOnlyChangedTiles() {
        var cache = BoardInkTiles.Cache()
        var d = drawing([stroke(at: CGPoint(x: 10, y: 10)), stroke(at: CGPoint(x: 5000, y: 10))])
        let first = cache.encode(d, tileSize: 2048)
        #expect(first.count == 2 && cache.lastEncoded == 2)
        _ = cache.encode(d, tileSize: 2048)
        #expect(cache.lastEncoded == 0)
        // A recolour in one tile changes only that tile.
        d.replace(1, with: stroke(at: CGPoint(x: 5000, y: 10), color: InkColor(r: 1, g: 0, b: 0)))
        let third = cache.encode(d, tileSize: 2048)
        #expect(cache.lastEncoded == 1)
        #expect(third[.init(x: 0, y: 0)] == first[.init(x: 0, y: 0)])
        // A moved stroke changes its tile; an emptied tile disappears.
        d = d.transformed(IndexSet(integer: 1), using: CGAffineTransform(translationX: -4990, y: 0))
        let fourth = cache.encode(d, tileSize: 2048)
        #expect(Set(fourth.keys) == [.init(x: 0, y: 0)])
        // An eraser cut (a stroke split in two) changes its tile.
        let cut = d
        d.splice(0, with: [stroke(at: CGPoint(x: 10, y: 10)), stroke(at: CGPoint(x: 40, y: 10))])
        _ = cache.encode(d, tileSize: 2048)
        #expect(cache.lastEncoded == 1)
        _ = cache.encode(cut, tileSize: 2048)
        #expect(cache.lastEncoded == 1)
    }

    @Test func seededTilesAreNotRewritten() throws {
        let d = drawing([stroke(at: CGPoint(x: 10, y: 10))])
        let data = BoardInkTiles.encode(d).data
        var cache = BoardInkTiles.Cache()
        cache.seed(.init(x: 0, y: 0), data: data, tileSize: 2048)
        let out = cache.encode(try BoardInkTiles.decode(data), tileSize: 2048)
        #expect(cache.lastEncoded == 0)
        #expect(out[.init(x: 0, y: 0)] == data)
        // Seeded from the strokes the read already decoded: the same.
        var again = BoardInkTiles.Cache()
        again.seed(.init(x: 0, y: 0), data: data, tile: try BoardInkTiles.decode(data), tileSize: 2048)
        #expect(again.encode(try BoardInkTiles.decode(data), tileSize: 2048)[.init(x: 0, y: 0)] == data)
        #expect(again.lastEncoded == 0)
        // The board's in-memory shift (content points, `BoardCanvasView.extent`) and back, as an open and a save do:
        // nothing is re-encoded.
        let e: CGFloat = 40_000
        let shifted = try BoardInkTiles.decode(data).transformed(using: CGAffineTransform(translationX: e, y: e))
            .transformed(using: CGAffineTransform(translationX: -e, y: -e))
        _ = again.encode(shifted, tileSize: 2048)
        #expect(again.lastEncoded == 0)
        // A file that is not a tile is never seeded (it would be kept as a tile's bytes).
        var old = BoardInkTiles.Cache()
        old.seed(.init(x: 0, y: 0), data: Data("junk".utf8), tileSize: 2048)
        _ = old.encode(d, tileSize: 2048)
        #expect(old.lastEncoded == 1)
    }

    /// Review risk of the page-space fingerprint: a second Precision hole inside an already masked stroke changes neither
    /// its bounds nor its end points, and must still re-encode its tile.
    @Test func secondMaskHoleChangesTheTile() throws {
        let points = (0..<100).map { i in StrokePoint(x: 10 + Double(i) * 3, y: 10, t: Double(i) / 120, r: 1.5) }
        let line = EngineStroke(tool: .ballPen, color: InkColor(r: 0, g: 0, b: 0), width: 3, points: points)
        func hole(_ s: EngineStroke, at x: Double) throws -> EngineStroke {
            let e = StrokeErasing.Eraser(points: [CGPoint(x: x, y: 0), CGPoint(x: x + 1, y: 20)], radius: 4)
            return try #require(StrokeErasing.mask(s, eraser: e)?.first)
        }
        let once = try hole(line, at: 100)
        let twice = try hole(once, at: 200)
        #expect(once.bounds == twice.bounds)
        var cache = BoardInkTiles.Cache()
        _ = cache.encode(drawing([once]), tileSize: 2048)
        _ = cache.encode(drawing([twice]), tileSize: 2048)
        #expect(cache.lastEncoded == 1, "a second hole was not saved")
    }

    /// A tile whose strokes carry extension blocks is refused (a save would lose them).
    @Test func extensionBlocksAreRefused() {
        let ext = NibInkFile.encode([NibInkFile.Stroke(stroke: stroke(at: CGPoint(x: 1, y: 1)), createdAt: Self.date,
                                                       extensions: [Data([7, 7])])])
        #expect(throws: BoardInkTiles.NeedsNewerReader.self) { try BoardInkTiles.decode(ext) }
        #expect(BoardInkTiles.join([ext]).failed == [0])
    }

    /// Thousands of strokes: partition and fingerprint stay cheap; a one-stroke edit re-encodes one tile.
    @Test func largeBoardSaveIsIncremental() {
        var strokes: [EngineStroke] = []
        for i in 0..<3000 { strokes.append(stroke(at: CGPoint(x: Double(i % 60) * 300 - 9000, y: Double(i / 60) * 300 - 7500))) }
        var d = drawing(strokes)
        var cache = BoardInkTiles.Cache()
        _ = cache.encode(d, tileSize: 2048)
        let tiles = cache.lastEncoded
        #expect(tiles > 20)
        d.append(stroke(at: CGPoint(x: 1, y: 1)))
        let start = ContinuousClock.now
        _ = cache.encode(d, tileSize: 2048)
        let elapsed = ContinuousClock.now - start
        #expect(cache.lastEncoded == 1)
        print("[NibPerf] boardSave.incremental 3001 strokes, \(tiles) tiles: \(elapsed)")
        #expect(elapsed < .seconds(1))
    }
}
