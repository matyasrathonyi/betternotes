import CoreGraphics
import Foundation
import NibFormat
import NibStore
import NibInkFile

/// The one place board code reads and writes ink tile files (FORMAT.md section 10). A tile file is Nib's own ink file
/// (`boards/<id>/ink/<tx>_<ty>.nibink`, FORMAT.md section 15; codec in `BoardInkTiles`). Opening, saving, search,
/// export, Move to... and the debug seeds all go through this type. Ink in and out is Nib's own model (`NibDrawing`) in
/// board points: tiles decode straight into it and encode straight from it.
///
/// Old `.pkdrawing` tiles are never read, written or removed (no converter).
///
/// Field events as pages log them (`PageInkStorage`), kind `board`: `inkLoad` once per board open (all tiles: decode
/// time, bytes, strokes, points, tiles) and `inkSave` once per save that encoded a tile (encode time, bytes and strokes
/// of the tiles encoded, tiles encoded, tile files in all).
nonisolated struct BoardInkStore: Sendable {
    private var cache = BoardInkTiles.Cache()

    /// Tiles encoded by the last `write` (the rest reused their bytes).
    var lastEncoded: Int { cache.lastEncoded }

    /// Tile files (in the order given) as one drawing; `failed` lists the files that did not decode (damaged, or holding
    /// parts this build would lose on a save); the caller keeps the board read-only. Safe off the main thread.
    static func read(_ files: [Data]) -> (drawing: NibDrawing, failed: [Int]) {
        BoardInkTiles.join(files)
    }

    /// Every tile file of a board's content as one drawing (failed files skipped).
    static func read(_ content: BoardContent) -> NibDrawing {
        read(content.ink.map(\.data)).drawing
    }

    /// One tile's strokes as `validator` decoded them inside `WhiteboardPackage.loadBoard`.
    struct DecodedTile: Sendable {
        let tile: NibDrawing
        /// How long the decode took (the open's `inkLoad`).
        var decodeMs: Double = 0
    }

    /// The tile check `loadBoard` runs (as pages have `InkValidator.nibInk`): a tile whose strokes do not decode, or
    /// whose strokes carry extension blocks a save would lose, lands in `BoardContent.damaged` (the board is read-only
    /// and says so); the strokes come back in `inkDecoded`, so `open` decodes nothing again. Runs on the package's actor.
    /// A new check for each board read: its tiles share one point budget (`BoardInkTiles.Budget`), as in `read`.
    static func validator() -> InkValidator {
        let budget = BoardInkTiles.Budget()
        return InkValidator.decoding { data in try decodeChecked(data, budget: budget) }
    }

    private static func decodeChecked(_ data: Data, budget: BoardInkTiles.Budget) throws -> (strokes: Int, payload: (any Sendable)?) {
        do {
            let start = CFAbsoluteTimeGetCurrent()
            let tile = try budget.decode(data)
            return (tile.count, DecodedTile(tile: tile, decodeMs: (CFAbsoluteTimeGetCurrent() - start) * 1000))
        } catch is BoardInkTiles.NeedsNewerReader {
            throw PageInkFile.NeedsNewerReader(formatVersion: Int(NibInkFile.formatVersion))
        }
    }

    /// A board's tiles read once: the drawing, the files that failed, and a store that remembers the tiles (unless
    /// `seed` is false: conflict copies were read, so the next save rewrites every tile). Tiles `validator` already
    /// decoded (`decoded`, parallel to `tiles`) are not decoded again. Safe off the main thread.
    static func open(_ tiles: [(tile: BoardTile, data: Data)], decoded: [(any Sendable)?] = [], seed: Bool,
                     tileSize: Double) -> (drawing: NibDrawing, failed: [Int], store: BoardInkStore) {
        var drawing = NibDrawing()
        var failed: [Int] = []
        var store = BoardInkStore()
        var decodeMs = 0.0, bytes = 0
        // Tiles decoded here share the board's point budget with those the check decoded (`BoardInkTiles.Budget`).
        let budget = BoardInkTiles.Budget()
        for d in decoded { if let d = d as? DecodedTile { budget.spend(d.tile) } }
        for (i, t) in tiles.enumerated() {
            let tile: NibDrawing
            bytes += t.data.count
            if i < decoded.count, let d = decoded[i] as? DecodedTile {
                tile = d.tile
                decodeMs += d.decodeMs
            } else if let read = try? measured({ try budget.decode(t.data) }, into: &decodeMs) {
                tile = read
            } else {
                failed.append(i)
                continue
            }
            drawing.append(contentsOf: tile)
            if seed {
                store.cache.seed(.init(x: t.tile.x, y: t.tile.y), data: t.data, tile: tile, tileSize: CGFloat(tileSize))
            }
        }
        if !tiles.isEmpty {
            FieldPerf.emit("inkLoad", ["decodeMs": round(decodeMs * 100) / 100, "bytes": bytes, "strokes": drawing.count,
                                       "points": drawing.pointCount, "tiles": tiles.count, "failed": failed.count,
                                       "kind": "board", "source": "file"])
        }
        return (drawing, failed, store)
    }

    private static func measured<T>(_ body: () throws -> T, into ms: inout Double) rethrows -> T {
        let start = CFAbsoluteTimeGetCurrent()
        defer { ms += (CFAbsoluteTimeGetCurrent() - start) * 1000 }
        return try body()
    }

    /// A store that remembers `tiles` as read from disk, so a save never rewrites a tile that did not change.
    init(seed tiles: [(tile: BoardTile, data: Data)] = [], tileSize: Double = 2048) {
        for (tile, data) in tiles { cache.seed(.init(x: tile.x, y: tile.y), data: data, tileSize: CGFloat(tileSize)) }
    }

    /// The tile files for `drawing` (board points): unchanged tiles keep their bytes, a tile left without strokes has
    /// no file.
    mutating func write(_ drawing: NibDrawing, tileSize: Double) -> [BoardTile: Data] {
        let start = CFAbsoluteTimeGetCurrent()
        var out: [BoardTile: Data] = [:]
        for (k, v) in cache.encode(drawing, tileSize: CGFloat(tileSize)) { out[BoardTile(x: k.x, y: k.y)] = v }
        if cache.lastEncoded > 0 {
            let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
            FieldPerf.emit("inkSave", ["encodeMs": round(ms * 100) / 100, "bytes": cache.lastBytes, "strokes": cache.lastKept,
                                       "encoded": cache.lastEncoded, "tiles": out.count, "kind": "board"])
        }
        return out
    }

    /// The tile files for a new board's `drawing` (seeds, Convert to Whiteboard, Move to...).
    static func tiles(_ drawing: NibDrawing, tileSize: Double) -> [BoardTile: Data] {
        var store = BoardInkStore()
        return store.write(drawing, tileSize: tileSize)
    }
}
