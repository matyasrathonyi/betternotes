import UIKit
import NibEditing
import NibStroke
import NibInk
import NibInkFile

/// One ink plane on screen: Nib Ink's engine strokes on a Metal surface. The plane holds Nib's own model
/// (`NibDrawing`); a notebook page slot (`PageSlotView`) owns one. (Whiteboards have their own `BoardInkLayer`;
/// no plane has a PencilKit canvas or PencilKit strokes.)
///
/// Page points here are the page's points.
@MainActor
final class EngineInkLayer {
    let surface: InkSurfaceView
    /// The plane's engine strokes and their dates (Nib's own model): what the surface shows
    /// and the eraser cuts. A notebook page's model is this value (`EditorPage.ink`).
    private(set) var model = NibDrawing()
    /// The engine strokes, decoded (`model.strokes`), for the surface and the eraser.
    var decoded: [EngineStroke] { model.strokes }

    init(surface: InkSurfaceView) {
        self.surface = surface
    }

    // MARK: The model (notebook pages)

    /// Shows `model` on the surface. `pageOpen`: the plane arrives on screen (its
    /// pencil strokes may be stamped off the main thread); a reload of the same plane keeps what it shows.
    func show(model: NibDrawing, pageOpen: Bool = false) {
        set(model: model, pageOpen: pageOpen)
    }

    func set(model: NibDrawing, pageOpen: Bool = false) {
        self.model = model
        surface.setStrokes(model.strokes, pageOpen: pageOpen)
    }

    /// A finished engine stroke (pen lift): the surface already shows it (the same pieces), so nothing changes on
    /// screen.
    func append(_ stroke: EngineStroke, createdAt: Date) {
        model.append(stroke, createdAt: createdAt)
        surface.append(stroke)
    }

    /// After the model took `drawing` without a reload: picks up strokes appended outside the pen path (a snapped
    /// shape, a pen gesture's result); anything else shows `drawing` again.
    func adopt(model drawing: NibDrawing) {
        guard !drawing.sharesStorage(with: model) else { return }
        let n = model.count
        if drawing.count > n, Array(drawing.strokes.prefix(n)) == model.strokes {
            let added = drawing.strokes.suffix(drawing.count - n)
            model = drawing
                for d in added { surface.append(d) }
        } else if drawing != model {
            set(model: drawing)
        } else {
            model = drawing
            }
    }

    /// The live stroke was dropped (cancelled, or the plane cannot take it).
    func dropLive() { surface.dropEnded() }

    // MARK: Erasing (the same circle on both layers)

    /// The engine part of one eraser gesture on this plane.
    struct EngineErase {
        var last: CGPoint?
        /// The engine strokes when the eraser went down (a cancelled gesture puts them back).
        var original: NibDrawing
        /// The engine strokes as stored now, parallel to `session.strokes`.
        var stored: NibDrawing
        var session: StrokeErasing.Session
        var changed = false
    }

    /// Starts the engine part of an eraser gesture, reusing `cached` (the last gesture's grid) when it still holds
    /// this plane's strokes. Nil when the plane has no engine strokes.
    func beginErase(cached: StrokeErasing.Session?) -> EngineErase? {
        guard !model.isEmpty else { return nil }
        let session = cached.flatMap { Self.sameStorage($0.strokes, model.strokes) ? $0 : nil } ?? StrokeErasing.Session(model.strokes)
        return EngineErase(original: model, stored: model, session: session)
    }

    private static func sameStorage(_ a: [EngineStroke], _ b: [EngineStroke]) -> Bool {
        a.count == b.count && a.withUnsafeBufferPointer { pa in b.withUnsafeBufferPointer { pb in pa.baseAddress == pb.baseAddress } }
    }

    /// The eraser mode: Stroke removes touched strokes, Standard
    /// their touched node-to-node segments, Precision exactly what is under the eraser.
    static func eraseMode(_ tools: ToolState) -> StrokeErasing.Mode {
        switch tools.eraserMode {
        case .stroke: .stroke
        case .standard: .segments
        case .precision: .exact
        }
    }

    /// Erases engine strokes along `points` (plane points, after the gesture's last point) with a circle of `radius`;
    /// the surface re-renders only the changed rect. Budget B12 (rule 11): the session's grid limits each move to
    /// the strokes in the cells it covers.
    func erase(_ e: inout EngineErase, along points: [CGPoint], radius: Double, mode: StrokeErasing.Mode,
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
        var dates = e.stored.dates
        for sp in change.splices.reversed() {
            let date = dates[sp.index]
            dates.replaceSubrange(sp.index...sp.index, with: repeatElement(date, count: sp.pieces.count))
        }
        e.stored = NibDrawing(strokes: e.session.strokes, dates: dates)
        e.changed = true
        model = e.stored
        surface.replace(model.strokes, dirty: change.dirty)
    }

    /// A cancelled gesture: the engine strokes it started with.
    func cancelErase(_ e: EngineErase) {
        guard e.changed else { return }
        model = e.original
        surface.setStrokes(model.strokes)
    }
}
