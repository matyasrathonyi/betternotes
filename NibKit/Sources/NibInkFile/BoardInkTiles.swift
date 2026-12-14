import CoreGraphics
import Foundation
import NibStroke
import Synchronization

/// Splits a whiteboard's ink into tile files and back (FORMAT.md section 10).
///
/// A tile file is Nib's own ink file (`.nibink`, FORMAT.md section 15), the same file a notebook page stores: the
/// tile's strokes in board points, transforms baked in. A board holds its ink as Nib's
/// own model (`NibDrawing`) from load to save, and this type turns a tile's bytes into that model and back with no
/// PencilKit step.
///
/// A stroke belongs to the tile holding the centre of its bounds. Strokes keep their board coordinates in every tile
/// file, so joining tiles is concatenation. A cheap per-tile fingerprint tells which tiles changed since the last save,
/// so only those are encoded.
public enum BoardInkTiles {
    public struct Key: Hashable, Sendable, Comparable {
        public var x: Int
        public var y: Int
        public init(x: Int, y: Int) { self.x = x; self.y = y }
        public static func < (a: Key, b: Key) -> Bool { (a.y, a.x) < (b.y, b.x) }
    }

    /// A sound tile file whose strokes carry extension blocks: a board's drawing cannot keep them, so a save would lose
    /// them (FORMAT.md section 15). The tile counts as unreadable and the board stays read-only.
    public struct NeedsNewerReader: Error, Sendable, Equatable {
        public let strokes: Int
    }

    /// The tile of the centre of `stroke`'s page-space bounds (radius included).
    public static func key(of stroke: EngineStroke, tileSize: CGFloat) -> Key {
        let b = stroke.bounds
        let c = CGPoint(x: !b.isNull && b.midX.isFinite ? b.midX : 0, y: !b.isNull && b.midY.isFinite ? b.midY : 0)
        // Held within a billion tiles either way, as `BoardTile.index` does (an `Int` conversion never traps).
        func index(_ v: CGFloat) -> Int { v.isFinite ? Int(min(max(v.rounded(.down), -1e9), 1e9)) : 0 }
        return Key(x: index(c.x / tileSize), y: index(c.y / tileSize))
    }

    /// The strokes of `drawing` by tile, each tile in drawing order, with their dates.
    public static func partition(_ drawing: NibDrawing, tileSize: CGFloat) -> [Key: NibDrawing] {
        var out: [Key: NibDrawing] = [:]
        for i in drawing.strokes.indices {
            let s = drawing.strokes[i]
            out[key(of: s, tileSize: tileSize), default: NibDrawing()].append(s, createdAt: drawing.dates[i])
        }
        return out
    }

    /// Changes whenever a stroke of the tile is added, removed, moved, recoloured, resized or erased. Reads page space
    /// only (bounds, end points, the mask's outline), never the transform, so the same stroke hashes the same whether a
    /// move is still its transform or baked into its points (a board's in-memory shift by its extent and back, a stroke
    /// that came back through the PencilKit bridge).
    public static func fingerprint(_ tile: NibDrawing) -> Int {
        var h = Hasher()
        h.combine(tile.count)
        for i in tile.strokes.indices {
            let s = tile.strokes[i]
            let b = s.bounds
            h.combine(snap(b.minX)); h.combine(snap(b.minY)); h.combine(snap(b.width)); h.combine(snap(b.height))
            let pts = s.pagePoints
            h.combine(pts.count)
            if let p = pts.first { h.combine(snap(p.x)); h.combine(snap(p.y)); h.combine(snap(p.r)) }
            if let p = pts.last { h.combine(snap(p.x)); h.combine(snap(p.y)); h.combine(snap(p.r)) }
            h.combine(tile.dates[i].timeIntervalSinceReferenceDate)
            h.combine(s.tool.rawValue)
            h.combine(s.color.r); h.combine(s.color.g); h.combine(s.color.b); h.combine(s.color.a)
            h.combine(s.width)
            h.combine(s.nibRatio)
            h.combine(s.shape)
            h.combine(s.dash != nil)
            h.combine(s.mask != nil)
            if let path = s.pageMaskPath {
                // Every element's points: a second hole inside an erased stroke changes neither its bounds nor its ink.
                var elements = 0
                path.applyWithBlock { e in
                    elements += 1
                    h.combine(e.pointee.type.rawValue)
                    let n: Int
                    switch e.pointee.type {
                    case .moveToPoint, .addLineToPoint: n = 1
                    case .addQuadCurveToPoint: n = 2
                    case .addCurveToPoint: n = 3
                    default: n = 0
                    }
                    for k in 0..<n { h.combine(snap(e.pointee.points[k].x)); h.combine(snap(e.pointee.points[k].y)) }
                }
                h.combine(elements)
            }
        }
        return h.finalize()
    }

    /// `v` on the ink file's 0.01 pt grid, so floating point noise from a shift and back does not count as a change.
    private static func snap(_ v: Double) -> Int { v.isFinite ? Int((v * 100).rounded()) : 0 }
    private static func snap(_ v: CGFloat) -> Int { snap(Double(v)) }

    /// The strokes of one tile file, in file order. Throws `NibInkFile.Failure` for a file that is not a sound
    /// `.nibink` (an old PencilKit tile included), and `NeedsNewerReader` for one whose strokes carry extension blocks.
    /// Strokes whose mask leaves nothing visible are left out (they show nowhere, as on a page).
    public static func decode(_ data: Data) throws -> NibDrawing {
        try decode(data, maximumPoints: Layout.maximumFilePoints)
    }

    /// Points all tiles of one board may hold together: four times one file's limit (`Layout.maximumFilePoints`,
    /// about 940 MB of points), some 320 dense pages of ink. Many small hand-made tiles cannot add up past it.
    public static let maximumBoardPoints = 4 * Layout.maximumFilePoints

    /// What is left of one board's point budget while its tiles are read. Every reader of a board's tiles (opening
    /// it in the editor, export, search) decodes through one, so a tile past what is left counts as unreadable in
    /// all of them alike.
    public final class Budget: Sendable {
        private let left: Mutex<Int>

        public init(points: Int = BoardInkTiles.maximumBoardPoints) { left = Mutex(points) }

        /// Points still allowed.
        public var remaining: Int { left.withLock { $0 } }

        /// One tile, decoded within what is left (and one file's limit), which then shrinks by its points.
        public func decode(_ data: Data) throws -> NibDrawing {
            let allowed = min(remaining, Layout.maximumFilePoints)
            let tile = try BoardInkTiles.decode(data, maximumPoints: allowed)
            spend(tile)
            return tile
        }

        /// Takes a tile decoded elsewhere off the budget.
        public func spend(_ tile: NibDrawing) {
            let points = tile.strokes.reduce(0) { $0 + $1.points.count }
            left.withLock { $0 -= points }
        }
    }

    static func decode(_ data: Data, maximumPoints: Int) throws -> NibDrawing {
        let r = try NibDrawing.read(data, maximumPoints: maximumPoints)
        if r.extensions > 0 { throw NeedsNewerReader(strokes: r.extensions) }
        return r.drawing
    }

    /// The bytes of one tile (`NibDrawing.fileData`), and how many strokes it holds (strokes without points are not
    /// stored).
    public static func encode(_ tile: NibDrawing) -> (data: Data, strokes: Int) {
        let stored = tile.stored
        return (NibInkFile.encode(stored), stored.count)
    }

    /// Tile files read: the board's one drawing, the indices of the files that did not decode (the caller keeps the
    /// board read-only), and each file's strokes (empty for a failed file), parallel to the files given.
    public struct Joined: Sendable {
        public var drawing: NibDrawing
        public var failed: [Int]
        public var tiles: [NibDrawing]
    }

    /// Joins tile files (in the order given) into one drawing. Files that do not decode are skipped and returned by
    /// index, so the caller can keep the board read-only.
    public static func join(_ files: [Data]) -> (drawing: NibDrawing, failed: [Int]) {
        let j = read(files)
        return (j.drawing, j.failed)
    }

    /// `join` that also hands back each file's strokes, so a cache can be seeded without decoding again.
    public static func read(_ files: [Data]) -> Joined { read(files, budget: Budget()) }

    /// `read` within `budget`, shared by all the tiles (`Budget`): a tile past what is left counts as unreadable.
    public static func read(_ files: [Data], budget: Budget) -> Joined {
        var drawing = NibDrawing()
        var failed: [Int] = []
        var tiles: [NibDrawing] = []
        tiles.reserveCapacity(files.count)
        for (i, data) in files.enumerated() {
            do {
                let tile = try budget.decode(data)
                drawing.append(contentsOf: tile)
                tiles.append(tile)
            } catch {
                failed.append(i)
                tiles.append(NibDrawing())
            }
        }
        return Joined(drawing: drawing, failed: failed, tiles: tiles)
    }

    /// Incremental serialiser: remembers each tile's fingerprint and bytes, so a save encodes only the tiles that
    /// changed. Not thread safe; one per open board.
    public struct Cache: Sendable {
        private var prints: [Key: Int] = [:]
        private var bytes: [Key: Data] = [:]
        /// Tiles encoded by the last `encode` (the rest reused their bytes).
        public private(set) var lastEncoded = 0
        /// Strokes kept in the tiles the last `encode` encoded.
        public private(set) var lastKept = 0
        /// Bytes of the tiles the last `encode` encoded.
        public private(set) var lastBytes = 0
        public init() {}

        /// Remembers a tile as read from disk, so an untouched tile is never rewritten.
        public mutating func seed(_ key: Key, data: Data, tileSize: CGFloat) {
            guard let tile = try? BoardInkTiles.decode(data) else { return }
            seed(key, data: data, tile: tile, tileSize: tileSize)
        }

        /// `seed` with the strokes `data` decoded to (`BoardInkTiles.read`), so nothing is decoded twice.
        public mutating func seed(_ key: Key, data: Data, tile: NibDrawing, tileSize: CGFloat) {
            guard !tile.isEmpty, tile.strokes.allSatisfy({ BoardInkTiles.key(of: $0, tileSize: tileSize) == key }) else { return }
            bytes[key] = data
            prints[key] = fingerprint(tile)
        }

        /// Every non-empty tile's bytes for `drawing`. Tiles whose fingerprint is unchanged reuse their bytes;
        /// `lastEncoded` counts the ones encoded now. A tile left with no strokes has no file (it is not in the
        /// result, so the store removes its file).
        public mutating func encode(_ drawing: NibDrawing, tileSize: CGFloat) -> [Key: Data] {
            let parts = partition(drawing, tileSize: tileSize)
            var out: [Key: Data] = [:]
            var encoded = 0, kept = 0, written = 0
            for (key, tile) in parts {
                let fp = fingerprint(tile)
                if prints[key] == fp, let data = bytes[key] {
                    out[key] = data
                    continue
                }
                let e = BoardInkTiles.encode(tile)
                encoded += 1
                kept += e.strokes
                guard e.strokes > 0 else {
                    bytes[key] = nil
                    prints[key] = nil
                    continue
                }
                prints[key] = fp
                bytes[key] = e.data
                out[key] = e.data
                written += e.data.count
            }
            for key in Array(bytes.keys) where parts[key] == nil {
                bytes[key] = nil
                prints[key] = nil
            }
            lastEncoded = encoded
            lastKept = kept
            lastBytes = written
            return out
        }
    }
}
