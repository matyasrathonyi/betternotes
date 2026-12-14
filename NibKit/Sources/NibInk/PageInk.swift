import Foundation
import NibStroke
import NibInkFile

/// A notebook page's ink as stored (`ink/<pageID>.nibink`, `NibInkFile`) and as the editor holds it in memory
/// (`NibDrawing`). Only the file boundary lives here: every place that writes or reads page
/// ink bytes goes through `encode` and `decode`. Safe off the main thread.
public enum PageInk {
    /// The `minReaderVersion` of the files this build writes: the manifest's `inkContentVersion` for a page saved now.
    public static var contentVersion: Int { Int(NibInkFile.formatVersion) }

    /// The bytes of a page and what went into them.
    public struct Encoded: Sendable {
        public var data: Data
        /// Engine strokes and their points written.
        public var strokes: Int
        public var points: Int
        /// Strokes left out because they are not engine strokes.
        public var dropped: Int
    }

    /// `encode` of engine strokes the caller already holds (the notebook importer, fixtures): no PencilKit round trip.
    public static func encode(engine strokes: [EngineStroke], createdAt: Date = Date()) -> Encoded {
        let stored = strokes.filter { !$0.points.isEmpty }.map { NibInkFile.Stroke(stroke: $0, createdAt: createdAt) }
        let points = stored.reduce(0) { $0 + $1.stroke.points.count }
        return Encoded(data: NibInkFile.encode(stored), strokes: stored.count, points: points, dropped: 0)
    }

    /// `encode` of Nib's own page model: the codec straight from the editor's strokes, no
    /// PencilKit step.
    public static func encode(_ drawing: NibDrawing) -> Encoded {
        let stored = drawing.stored
        let points = stored.reduce(0) { $0 + $1.stroke.points.count }
        return Encoded(data: NibInkFile.encode(stored), strokes: stored.count, points: points, dropped: 0)
    }

    /// A page read from its file: the page as the editor holds it (`model`, Nib's own strokes, decoded straight from
    /// the file).
    public struct Decoded: Sendable {
        public var model: NibDrawing
        /// The same strokes as the file decoded them (`model.strokes`).
        public var engine: [EngineStroke] { model.strokes }
        public var points: Int
        /// Strokes of the file that carry extension blocks. The editor's model does not keep them, so a save would
        /// lose them (FORMAT.md section 15): the store shows such a page read-only (`newerInk`) and never rewrites it.
        public var extensionStrokes: Int
        /// Strokes of the file left out because their mask leaves nothing visible (section 15: such a stroke shows
        /// nowhere).
        public var hiddenStrokes: Int
    }

    /// The page in `data`. Throws `NibInkFile.Failure` for a file that is not a sound `.nibink`.
    public static func decode(_ data: Data) throws -> Decoded {
        let r = try NibDrawing.read(data)
        return Decoded(model: r.drawing, points: r.drawing.pointCount, extensionStrokes: r.extensions,
                       hiddenStrokes: r.hidden)
    }
}
