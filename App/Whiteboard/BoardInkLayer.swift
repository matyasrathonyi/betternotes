import UIKit
import NibEditing
import NibStroke
import NibInkFile

/// A whiteboard's ink on screen: Nib's own model (`NibDrawing`) and the Nib Ink surface
/// that shows it, with no PencilKit canvas. The board (`BoardCanvasView`) and its Zoom Window pane each own one; the
/// board's document (`BoardObjectsDocument`) holds the same value, so a pen lift, an eraser gesture and an undo step
/// share the arrays (copy on write) and nothing is converted.
///
/// Page points here are the board's content points (board point plus the board's extent, FORMAT.md section 10).
@MainActor
final class BoardInkLayer {
    let surface: InkSurfaceView
    /// The strokes the surface shows, with their dates.
    private(set) var model = NibDrawing()

    init(surface: InkSurfaceView) {
        self.surface = surface
    }

    /// Shows `drawing`. `pageOpen`: the board arrives on screen (its pencil strokes may be stamped off the main
    /// thread); a reload of the same board keeps what it shows.
    func show(_ drawing: NibDrawing, pageOpen: Bool = false) {
        model = drawing
        surface.setStrokes(drawing.strokes, pageOpen: pageOpen)
    }

    /// A finished stroke (pen lift): the surface already shows it (the same pieces), so nothing changes on screen.
    func append(_ stroke: EngineStroke, createdAt: Date) {
        model.append(stroke, createdAt: createdAt)
        surface.append(stroke)
    }

    /// The live stroke was dropped (cancelled, or the board cannot take it).
    func dropLive() { surface.dropEnded() }

    // MARK: Erasing

    /// One eraser gesture on this layer.
    struct Erase {
        var last: CGPoint?
        /// The strokes when the eraser went down (a cancelled gesture puts them back).
        var original: NibDrawing
        var session: StrokeErasing.Session
        var changed = false
    }

    /// Starts an eraser gesture, reusing `cached` (the last gesture's grid) when it still holds this layer's strokes.
    /// Nil when the layer has no strokes.
    func beginErase(cached: StrokeErasing.Session?) -> Erase? {
        guard !model.isEmpty else { return nil }
        let session = cached.flatMap { Self.sameStorage($0.strokes, model.strokes) ? $0 : nil }
            ?? StrokeErasing.Session(model.strokes)
        return Erase(original: model, session: session)
    }

    private static func sameStorage(_ a: [EngineStroke], _ b: [EngineStroke]) -> Bool {
        a.count == b.count && a.withUnsafeBufferPointer { pa in b.withUnsafeBufferPointer { pb in pa.baseAddress == pb.baseAddress } }
    }

    /// Erases along `points` (content points, after the gesture's last point) with a circle of `radius`; the surface
    /// re-renders only the changed rect. Budget B12 (rule 11): the session's grid limits each move to the strokes in
    /// the cells it covers. Each piece of a cut stroke keeps the stroke's date.
    func erase(_ e: inout Erase, along points: [CGPoint], radius: Double, mode: StrokeErasing.Mode,
               erases: (EngineStroke) -> Bool) {
        guard !points.isEmpty else { return }
        var path: [CGPoint] = []
        path.reserveCapacity(points.count + 1)
        if let l = e.last { path.append(l) }
        path += points
        e.last = points.last
        let eraser = StrokeErasing.Eraser(points: path, radius: radius)
        guard let change = e.session.erase(eraser, mode: mode, erases: erases) else { return }
        // The dates follow the same splices, from the last to the first; the strokes are the session's own array, so
        // the next gesture can reuse its grid (`beginErase`).
        var dates = model.dates
        for sp in change.splices.reversed() {
            let date = dates[sp.index]
            dates.replaceSubrange(sp.index...sp.index, with: repeatElement(date, count: sp.pieces.count))
        }
        model = NibDrawing(strokes: e.session.strokes, dates: dates)
        e.changed = true
        surface.replace(model.strokes, dirty: change.dirty)
    }

    /// A cancelled gesture: the strokes it started with.
    func cancelErase(_ e: Erase) {
        guard e.changed else { return }
        show(e.original)
    }
}
