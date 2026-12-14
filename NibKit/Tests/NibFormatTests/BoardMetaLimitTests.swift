import Foundation
import NibFormat
import Testing

/// `board.json` is read from the whiteboard: a tile size of 1e-300 made tile numbers past `Int` (a crash on the
/// first save). Sizes this build never writes read as the default, as zero always has; real ones are unchanged.
@Suite struct BoardMetaLimitTests {
    static func meta(tile: String, extent: String) throws -> BoardMeta {
        let json = #"{"id": "B", "tileSize": \#(tile), "extent": \#(extent)}"#
        return try JSONDecoder().decode(BoardMeta.self, from: Data(json.utf8))
    }

    @Test func damagedSizesReadAsTheDefault() throws {
        let m = try Self.meta(tile: "1e-300", extent: "1e300")
        #expect(m.tileSize == BoardMeta.defaultTileSize)
        #expect(m.extent == BoardMeta.defaultExtent)
        _ = BoardTile(containing: 10, 10, tileSize: m.tileSize)
    }

    /// An object frame far off the board (`x: 1e300`) gives a tile number an `Int` holds; real points are unchanged.
    @Test func tileNumbersOfFarPoints() {
        #expect(BoardTile(containing: 1e300, -1e300, tileSize: 2048) == BoardTile(x: 1_000_000_000, y: -1_000_000_000))
        #expect(BoardTile(containing: .nan, .infinity, tileSize: 2048) == BoardTile(x: 0, y: 0))
        #expect(BoardTile(containing: 5000, -1, tileSize: 2048) == BoardTile(x: 2, y: -1))
    }

    @Test func realSizesAreKept() throws {
        for tile in [2048.0, 4096, 8192] {
            let m = try Self.meta(tile: "\(tile)", extent: "40000")
            #expect(m.tileSize == tile)
            #expect(m.extent == 40_000)
        }
        #expect(try Self.meta(tile: "2048", extent: "250000").extent == 250_000)
    }
}
