import Foundation
import CoreGraphics
import NibStroke

/// Constants of the byte layout (docs/FORMAT.md section 15) that are not `InkGrid`'s.
enum Layout {
    /// The version this reader reads; files with a higher `minReaderVersion` are refused.
    static let readerVersion: UInt8 = 1
    /// File flags bit 0: the body is one LZFSE block.
    static let compressedFlag: UInt16 = 1

    // Stroke record flags.
    static let maskFlag: UInt8 = 1 << 0
    static let shapeFlag: UInt8 = 1 << 1
    static let dashFlag: UInt8 = 1 << 2
    static let radiusConstantFlag: UInt8 = 1 << 3
    static let poseConstantFlag: UInt8 = 1 << 4
    static let nibRatioFlag: UInt8 = 1 << 5
    static let poseFlag: UInt8 = 1 << 6
    static let extensionFlag: UInt8 = 1 << 7

    // Mask path ops.
    static let opMove: UInt8 = 0, opLine: UInt8 = 1, opQuad: UInt8 = 2, opCubic: UInt8 = 3, opClose: UInt8 = 4

    /// The fixed part of a file: magic, the two versions and the flags.
    static let fixedHeader = 8
    /// The smallest file: the fixed part, four one-byte varints (strokeCount, colourCount, bodyLength,
    /// storedLength) and the CRC.
    static let minimumFile = fixedHeader + 4 + 4
    /// The smallest directory entry: a one-byte recordLength and four one-byte bounds.
    static let minimumDirectoryEntry = 5
    /// The decompressed body is refused above this (a damaged or hostile length). 64 MB is about 300 times a dense
    /// page's body (500 strokes, 52,566 points: 219 KB); it bounds what a hostile file can make a reader allocate (a
    /// point takes at least 3 body bytes and 56 bytes as a `StrokePoint`, so at most about 1.2 GB).
    static let maximumBody = 64 << 20
    /// Most points one stroke may have. A point takes at least 3 body bytes, so without this a small compressed file
    /// could ask for about 22 million points in one stroke. A minute of writing at 240 points a second is 14,400.
    static let maximumStrokePoints = 1 << 20
    /// Most points one file may have, all strokes together: about 80 times a dense page (52,566 points). Bounds
    /// what decoding allocates for points to about 235 MB. A board's tiles share one such budget (`BoardInkTiles`).
    static let maximumFilePoints = 1 << 22

    /// Largest magnitude of a creation time in ms from 2001-01-01 (about 17,800 years): small enough that a ms count
    /// survives `Double(ms) / 1000` and back exactly.
    static let maximumMs: Int64 = 1 << 49

    /// Force integers run from 0 to the grid's largest force (`InkGrid.forceUnits` clamps there).
    static let maximumForce = InkGrid.forceUnits(.greatestFiniteMagnitude)
    /// Altitude step indices: 0...65535 (u16 range, as PencilKit keeps them).
    static let maximumAltitude: Int64 = 65535
    /// Azimuth step indices: 0...65534; one turn is 65535 steps, differences are wrapped into -32767...32767.
    static let azimuthTurn: Int64 = 65535
    static let azimuthHalfTurn: Int64 = 32767

    /// The pose channels a stroke of `tool` stores without the pose flag: the fountain pen's nib angle (azimuth);
    /// nothing for the other tools.
    static func impliedPose(_ tool: EngineTool) -> InkGrid.Pose { tool == .fountainPen ? azimuthOnly : .none }

    static let azimuthOnly: InkGrid.Pose = {
        var p = InkGrid.Pose.none
        p.azimuth = true
        return p
    }()

    static func ms(_ d: Date) -> Int64 {
        let v = (d.timeIntervalSinceReferenceDate * 1000).rounded()
        guard v.isFinite else { return 0 }
        return Int64(min(max(v, -Double(maximumMs)), Double(maximumMs)))
    }

    static func date(_ ms: Int64) -> Date { Date(timeIntervalSinceReferenceDate: Double(ms) / 1000) }

    /// Whole-point floor and ceil of a 0.01 pt integer.
    static func floorPoints(_ q: Int64) -> Int64 {
        let k = Int64(InkGrid.unitsPerPoint)
        return q >= 0 ? q / k : -((-q + k - 1) / k)
    }

    static func ceilPoints(_ q: Int64) -> Int64 { -floorPoints(-q) }
}
