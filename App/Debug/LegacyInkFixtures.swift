import Foundation
import NibFormat
import NibStore

#if DEBUG
/// DEBUG fixtures of ink files in the form notebooks, whiteboards and study sets stored before Nib's own ink file:
/// `.pkdrawing` files holding PencilKit data. Nib no longer reads them (no converter); UI tests use these to show old
/// files are left alone. The bytes are a real drawing PencilKit wrote (one monoline stroke, the pen Nib used before
/// Nib Ink), kept here as data so no fixture needs PencilKit (stage 5 test cleanup). Nothing reads what is
/// inside; the files only have to be what an old build left.
enum LegacyInkFixtures {
    /// `PKDrawing.dataRepresentation()` of one monoline stroke (433 bytes; it starts with PencilKit's `wrd` header).
    static let pencilKitDrawing = Data(base64Encoded: """
        d3Jk8AIACAASEAAAAAAAAAAAAAAAAAAAAAASED9MGZvkHEPduv/ZLM60ngcaBggAEAAYABoGCAEQARgBIkEKFA0AAAAAFQAAAAAdAAAAACUAAIA/\
        EhFjb20uYXBwbGUuaW5rLnBlbhgDIgtmaXhlZC13aWR0aEEAAAAAAAAAACqVAgoQITRA3PAHSAq6BfLOhXGA4RIGCAAQARgBGgYIABABGAAgACrR\
        AQoQ4ZXiFpMdSXKjErryUCpNeBEAAACAuTDIQRgMIAMo/B8yGmZmJkDoAwAA6AP/fwAA/39mZiZAAAAAAAAAOpABAADIQgAAyEIAAAAARhfhQj9w\
        60IJ8pQ8jC76Qkd41EIJ8hQ96aIJQwjzqEIOa189jC4WQ7OasEIJ8pQ9L7oiQ3/R3kKMLro90UUvQ8Rs50IOa989dNE7Qz09vELIUwI+F11IQ9Rv\
        pEIJ8hQ+uuhUQ0A/x0JKkCc+XXRhQ1lM60KMLjo+AABuQ2Us1ULNzEw+MhQNAADGQhUAAKxCHQAADEMlAADgQUDgotjTyQc6BggAEAAYAEIQvhO4\
        svONTdOWzX4P3NWgTA==
        """)!

    /// The PencilKit content version of `pencilKitDrawing` (`PKDrawing.requiredContentVersion`), as an old manifest lists
    /// it.
    static let pencilKitContentVersion = 2

    /// The centres of `n` strokes in the speed seed's grid (`DebugBoards.seed`), board content points.
    static func boardStrokeCentres(_ n: Int) -> [CGPoint] {
        (0..<n).map { i in
            CGPoint(x: Double(i % 60) * 300 - 9000 + 69, y: Double(i / 60) * 300 - 4000)
        }
    }

    /// `-NibBoardLegacyTiles N`: the tiles an old build left for N strokes on `board` in `package`, named
    /// `boards/<id>/ink/<tx>_<ty>.pkdrawing` (PencilKit data, one file per tile a stroke's centre falls in). Returns the
    /// number of tile files.
    @discardableResult
    static func writeBoardTiles(strokes n: Int, board: String, package url: URL, tileSize: Double) throws -> Int {
        var keys = Set<String>()
        for c in boardStrokeCentres(n) {
            keys.insert("\(Int((c.x / tileSize).rounded(.down)))_\(Int((c.y / tileSize).rounded(.down)))")
        }
        let dir = url.appending(path: "boards/\(board)/ink", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for key in keys {
            try pencilKitDrawing.write(to: dir.appending(path: "\(key).\(NibFormat.legacyInkExtension)"), options: .atomic)
        }
        return keys.count
    }

    /// `-NibStudySetLegacyInk`: a card side's handwriting as a set made before stage 3c stored it,
    /// `cards/ink/<sha256>.pkdrawing`. The path and the bytes.
    static func cardInk() -> (path: String, data: Data) {
        let data = pencilKitDrawing
        return ("\(StudySet.inkFolder)/\(SHA.hex(data)).\(NibFormat.legacyInkExtension)", data)
    }
}
#endif
