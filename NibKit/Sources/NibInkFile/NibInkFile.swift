import Foundation
import CoreGraphics
import NibStroke

/// Nib's own ink file, `.nibink` (docs/FORMAT.md section 15):
/// one file per page holding every engine stroke of the page on `InkGrid`'s integer grid, as zigzag LEB128
/// differences, behind a stroke directory and inside one LZFSE block, ending in a CRC32C.
///
/// Pure value code: no PencilKit, no UIKit or AppKit, safe on any thread.
public enum NibInkFile {
    public static let fileExtension = "nibink"
    public static let formatVersion: UInt8 = 1
    public static let magic: [UInt8] = [0x4E, 0x49, 0x42, 0x49]   // "NIBI"

    /// One stored stroke: the engine stroke (its transform is baked into the points on encode; decode returns identity
    /// transforms) and the wall-clock time it was made (audio links read it: FORMAT.md section 12), kept to the ms.
    public struct Stroke: Sendable, Equatable {
        public var stroke: EngineStroke
        public var createdAt: Date
        /// Extension blocks (flag 7) read from the file, kept byte for byte and written back.
        public var extensions: [Data]

        public init(stroke: EngineStroke, createdAt: Date, extensions: [Data] = []) {
            self.stroke = stroke
            self.createdAt = createdAt
            self.extensions = extensions
        }
    }

    public enum Failure: Error, Equatable {
        /// The magic is not "NIBI" (or the data is shorter than it).
        case notNibInk
        /// The data ends before the file does.
        case truncated
        /// The CRC32C at the end does not match the bytes before it.
        case checksum
        /// `minReaderVersion` is above this reader's version (the value given).
        case newerVersion(UInt8)
        /// Anything else that is not a valid file; the text says what.
        case corrupt(String)
    }

    /// What the uncompressed part of a file says, read without decompressing the body. Reading it checks the magic,
    /// the versions, the lengths and the CRC.
    public struct Header: Sendable, Equatable {
        public var formatVersion: UInt8
        public var minReaderVersion: UInt8
        public var strokeCount: Int
        public var storedLength: Int
        public var bodyLength: Int
        /// The directory: each stroke's drawn bounds in whole points (floor of the minimum, ceil of the maximum of
        /// the stored points' extent including their radius), in stroke order.
        public var bounds: [CGRect]

        public init(formatVersion: UInt8, minReaderVersion: UInt8, strokeCount: Int, storedLength: Int,
                    bodyLength: Int, bounds: [CGRect]) {
            self.formatVersion = formatVersion
            self.minReaderVersion = minReaderVersion
            self.strokeCount = strokeCount
            self.storedLength = storedLength
            self.bodyLength = bodyLength
            self.bounds = bounds
        }
    }

    /// The file holding `strokes`, in their order. Never fails: values outside the grid's range are clamped onto it
    /// (`InkGrid`), and an empty page is a valid small file. A stroke without points is not written (the result
    /// of `decode` then has fewer strokes than `strokes`).
    public static func encode(_ strokes: [Stroke]) -> Data {
        Encoder.encode(strokes)
    }

    /// Every stroke of the file, in order. Points are exactly `InkGrid.snapped(_:tool:nibRatio:)` of the encoded page points;
    /// transforms are the identity; widths are derived from the radii (`2 * median r / BallPen.widthFactor`).
    public static func decode(_ data: Data) throws(Failure) -> [Stroke] {
        try Decoder.decode(data, visibleIn: nil).map(\.stroke)
    }

    /// The strokes whose directory bounds meet `rect` (closed intervals: a stroke whose bounds touch `rect`'s edge is
    /// included), with their index in the file. The body is decompressed whole; only these records are decoded.
    public static func decode(_ data: Data, visibleIn rect: CGRect) throws(Failure) -> [(index: Int, stroke: Stroke)] {
        try Decoder.decode(data, visibleIn: rect)
    }

    public static func header(_ data: Data) throws(Failure) -> Header {
        try Decoder.header(data).header
    }

    /// Whether `data` starts with the magic (a quick sniff; nothing else is checked).
    public static func isNibInk(_ data: Data) -> Bool {
        data.count >= 4 && data.prefix(4).elementsEqual(magic)
    }
}
