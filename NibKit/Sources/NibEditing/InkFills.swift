import CoreGraphics
import Foundation
import NibFormat

/// The fill of a shape snapped from ink (Draw Shape, Draw and Hold with `Fill Color`) is a
/// shape object without an outline under the ink, and its outline is ink. The eraser treats the two as
/// one shape: when the eraser removes the whole outline, the fill goes in the same undo step; when the
/// eraser passes over the fill itself, the fill goes too (the Stroke eraser takes the outline with it).
///
/// Newer fills carry `inkFill: true` and the outline's creation date (`inkFillDate`,
/// seconds since 2001, the date of every stroke of the outline, dashes included), so pieces a pixel
/// eraser cuts from the outline still count as it. Older fills are found by shape (a filled shape
/// with no outline) and matched to their outline by bounds.
public enum InkFills {
    public static let flagKey = "inkFill"
    public static let dateKey = "inkFillDate"

    /// Marks `s` as the fill of the outline drawn at `outlineDate`.
    public static func tag(_ s: inout ShapeObject, outlineDate: Date) {
        s.extra[flagKey] = .bool(true)
        s.extra[dateKey] = .number(outlineDate.timeIntervalSinceReferenceDate)
    }

    /// A fill of an ink shape: tagged. Untagged filled shapes with no outline are Shapes-tool shapes with Stroke
    /// None, not ink: the eraser took them when it passed over them or erased ink that matched their box
    /// (older untagged ink fills are not kept up, Nib's test data is disposable).
    public static func isInkFill(_ s: ShapeObject) -> Bool {
        if case .bool(true)? = s.extra[flagKey] { return true }
        return false
    }

    public static func outlineDate(_ s: ShapeObject) -> Double? {
        if case .number(let d)? = s.extra[dateKey] { return d }
        return nil
    }

    /// A stroke as the eraser rules see it: its path's creation date and its bounds in page points.
    public struct Stroke: Sendable, Equatable {
        public var date: Double
        /// The stroke's drawn box (its width included).
        public var bounds: CGRect
        /// Half the stroke's width: how far its drawn box spills past its centre line.
        public var halfWidth: Double
        public init(date: Double, bounds: CGRect, halfWidth: Double = 0) {
            self.date = date
            self.bounds = bounds
            self.halfWidth = halfWidth
        }
    }

    /// The outline strokes of `fill` among `strokes`.
    ///
    /// Tagged fills: the strokes with the outline's creation date that also lie inside the fill's box (the
    /// outline's width spilling over a little). The date alone is not unique: two outlines made in the same
    /// instant (a paste, a duplicate, strokes made by code) would each count as the other's, so erasing one
    /// left its fill or took the wrong outline. Pieces a pixel eraser cut from an
    /// outline stay inside its box, so they still count.
    public static func outline(of fill: ShapeObject, in strokes: [Stroke]) -> [Int] {
        let f = LassoGeometry.bounds(of: CGRect(fill.header.frame), rotation: fill.header.rotation)
        if let d = outlineDate(fill) {
            // The room grows by the outline's half width: a 14 pt outline spills 7 pt past the fill's frame,
            // more than 10% of a small shape.
            return strokes.indices.filter { i in
                guard abs(strokes[i].date - d) < 0.001 else { return false }
                let w = strokes[i].halfWidth
                return f.insetBy(dx: -max(6, 0.1 * f.width) - w, dy: -max(6, 0.1 * f.height) - w).contains(strokes[i].bounds)
            }
        }
        // Older fills: the stroke whose bounds are the fill's (the outline's width spills over a little).
        let tolerance = max(4, 0.08 * min(f.width, f.height))
        return strokes.indices.filter { i in
            let b = strokes[i].bounds
            return abs(b.minX - f.minX) <= tolerance && abs(b.maxX - f.maxX) <= tolerance
                && abs(b.minY - f.minY) <= tolerance && abs(b.maxY - f.maxY) <= tolerance
        }
    }

    /// A selection grown to whole ink shapes: a selected fill brings its outline strokes, and a selected
    /// stroke of an outline brings its fill and the rest of that outline, so the shape moves, resizes,
    /// copies and deletes as one thing. Before, moving a filled shape moved only the fill (a tap selected the
    /// fill object alone).
    /// Only tagged fills count (a Shapes-tool shape with Stroke None looks like an old untagged fill and would
    /// pull in nearby ink; Nib's own test data is disposable, so old untagged fills are left out). A locked
    /// fill stays out and so does its outline: a lasso that caught the outline lets go of it, so the locked
    /// shape stays whole.
    public static func wholeShapes(strokes selected: IndexSet, objectIDs: [String], fills: [ShapeObject],
                                   in strokes: [Stroke]) -> (strokes: IndexSet, objectIDs: [String]) {
        var outStrokes = selected
        var outIDs = objectIDs
        var ids = Set(objectIDs)
        for f in fills where isInkFill(f) && outlineDate(f) != nil {
            let outline = outline(of: f, in: strokes)
            if f.header.locked {
                for i in outline { outStrokes.remove(i) }
                continue
            }
            guard ids.contains(f.header.id) || outline.contains(where: { selected.contains($0) }) else { continue }
            for i in outline { outStrokes.insert(i) }
            if ids.insert(f.header.id).inserted { outIDs.append(f.header.id) }
        }
        return (outStrokes, outIDs)
    }

    /// The whole ink shapes inside a selection: each tagged, unlocked fill among `objectIDs` with the outline
    /// strokes it has among `selected`. Align moves each one as a unit (before, the fill moved apart
    /// from its outline).
    public static func units(strokes selected: IndexSet, objectIDs: [String], fills: [ShapeObject],
                             in strokes: [Stroke]) -> [(id: String, strokes: IndexSet)] {
        let ids = Set(objectIDs)
        return fills.compactMap { f in
            guard isInkFill(f), outlineDate(f) != nil, !f.header.locked, ids.contains(f.header.id) else { return nil }
            return (f.header.id, IndexSet(outline(of: f, in: strokes)).intersection(selected))
        }
    }

    /// Pasted or duplicated ink shapes get outline dates of their own: each tagged fill in `fills` is tagged
    /// again with `now + 0.01 k`, and the strokes of its outline among `strokes` (as copied, before any
    /// offset, in the same space as the fills) take that date. Returns the new date for each such stroke.
    /// Without it a copy of a large filled shape placed 20 pt off still matched the original's outline (same
    /// date, inside the bigger room) and a move of one took the other's outline.
    public static func redated(_ fills: inout [ShapeObject], strokes: [Stroke], now: Double) -> [Int: Double] {
        var out: [Int: Double] = [:]
        var k = 0
        for j in fills.indices where isInkFill(fills[j]) && outlineDate(fills[j]) != nil {
            let fresh = now + 0.01 * Double(k)
            k += 1
            for i in outline(of: fills[j], in: strokes) where out[i] == nil { out[i] = fresh }
            fills[j].extra[dateKey] = .number(fresh)
        }
        return out
    }

    /// Points spread over the inside of `fill`: a grid of up to `n` x `n` over its frame, rotated with it, kept
    /// where the shape is (an ellipse leaves its corners out). What a scribble covers of a filled shape.
    public static func interior(of fill: ShapeObject, n: Int = 10) -> [CGPoint] {
        let f = CGRect(fill.header.frame)
        guard f.width > 0, f.height > 0, n > 0 else { return [] }
        let c = CGPoint(x: f.midX, y: f.midY)
        let turn = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: fill.header.rotation).translatedBy(x: -c.x, y: -c.y)
        var out: [CGPoint] = []
        for i in 0..<n {
            for j in 0..<n {
                let q = CGPoint(x: f.minX + f.width * (CGFloat(i) + 0.5) / CGFloat(n),
                                y: f.minY + f.height * (CGFloat(j) + 0.5) / CGFloat(n)).applying(turn)
                if ShapeGeometry.hit(fill, at: q, tolerance: 0) { out.append(q) }
            }
        }
        return out
    }

    /// Scribble to Erase over filled ink shapes, fill included, as with anything else the user drew. A filled
    /// shape is one thing, judged as a
    /// stroke is (the share of it the scribble covers, `covered`, from 0.5 up): it goes, outline and fill, when the
    /// scribble covers half its outline (all its strokes together, dashes included), or half its inside when it
    /// took no other strokes, or when the scribble erased every stroke of its outline. A scribble over a word
    /// written on a big box covers little of the box and leaves it; one over writing in a small box covers much of
    /// the box but takes the writing, so the box stays. Only tagged fills with an outline among `strokes` count (a Shapes-tool shape is not
    /// drawn ink). `erased`: the strokes the scribble takes on their own. Returns the fills that go and the outline
    /// strokes that go with them.
    public static func scribbled(_ fills: [ShapeObject], strokes: [Stroke], erased: IndexSet,
                                 outlinePoints: (Int) -> [CGPoint], covered: ([CGPoint]) -> Double)
        -> (fills: Set<String>, strokes: IndexSet) {
        var ids = Set<String>()
        var out = IndexSet()
        for f in fills where isInkFill(f) && outlineDate(f) != nil {
            let outline = outline(of: f, in: strokes)
            guard !outline.isEmpty else { continue }
            let tookOthers = !erased.subtracting(IndexSet(outline)).isEmpty
            let takes = outline.allSatisfy(erased.contains)
                || covered(outline.flatMap(outlinePoints)) >= 0.5
                || (!tookOthers && covered(interior(of: f)) >= 0.5)
            guard takes else { continue }
            ids.insert(f.header.id)
            out.formUnion(IndexSet(outline))
        }
        return (ids, out)
    }

    /// Ink fills in `fills` whose outline was in `before` and is all gone from `after`.
    public static func orphaned(_ fills: [ShapeObject], before: [Stroke], after: [Stroke]) -> Set<String> {
        var out = Set<String>()
        for f in fills where isInkFill(f) {
            guard !outline(of: f, in: before).isEmpty, outline(of: f, in: after).isEmpty else { continue }
            out.insert(f.header.id)
        }
        return out
    }

    /// The ink fills of a page, front to back as drawn.
    public static func fills(in objects: PageObjects?) -> [ShapeObject] {
        guard let objects else { return [] }
        return PageObjectEditing.drawable(objects).compactMap { entry in
            if case .shape(let s) = entry.item, isInkFill(s) { return s }
            return nil
        }
    }
}
