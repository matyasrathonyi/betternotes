import CoreGraphics
import Foundation
import Testing
import NibFormat
@testable import NibEditing
import NibShapes

/// Fills used to be matched to their outline by creation date alone.
@Suite struct InkFillsTests {
    func fill(_ x: Double, date: Date) -> ShapeObject {
        var s = ShapeObject(header: ObjectHeader(z: "a0", frame: Rect(x: x, y: 50, w: 100, h: 60)), shape: .rectangle,
                            stroke: nil, fill: nil)
        InkFills.tag(&s, outlineDate: date)
        return s
    }

    let date = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// Outline strokes as drawn: the box of the fill with the line's width spilling 1.5 pt over.
    func outline(_ x: Double) -> InkFills.Stroke {
        InkFills.Stroke(date: date.timeIntervalSinceReferenceDate, bounds: CGRect(x: x - 1.5, y: 48.5, width: 103, height: 63))
    }

    @Test func twoOutlinesWithOneDateEachKeepTheirOwnFill() {
        let a = fill(0, date: date), b = fill(300, date: date)
        let before = [outline(0), outline(300)]
        #expect(InkFills.outline(of: a, in: before) == [0])
        #expect(InkFills.outline(of: b, in: before) == [1])
        // B's outline erased: only B's fill is orphaned (with the date alone, A's outline hid it).
        let after = [outline(0)]
        #expect(InkFills.orphaned([a, b], before: before, after: after) == [b.header.id])
    }

    @Test func piecesCutFromAnOutlineStillCount() {
        let a = fill(0, date: date)
        let pieces = [InkFills.Stroke(date: date.timeIntervalSinceReferenceDate, bounds: CGRect(x: -1.5, y: 48.5, width: 40, height: 63)),
                      InkFills.Stroke(date: date.timeIntervalSinceReferenceDate, bounds: CGRect(x: 60, y: 48.5, width: 41.5, height: 3))]
        #expect(InkFills.outline(of: a, in: pieces) == [0, 1])
        #expect(InkFills.orphaned([a], before: [outline(0)], after: pieces).isEmpty)
    }

    @Test func anotherStrokeWithTheDateOutsideTheBoxIsNotTheOutline() {
        let a = fill(0, date: date)
        let far = InkFills.Stroke(date: date.timeIntervalSinceReferenceDate, bounds: CGRect(x: 400, y: 400, width: 20, height: 20))
        #expect(InkFills.outline(of: a, in: [far]).isEmpty)
    }

    /// Selecting and moving a filled shape moves its outline too, not only the fill.
    @Test func aSelectedFillBringsItsOutlineAndAnOutlineStrokeBringsItsFill() {
        let a = fill(0, date: date), b = fill(300, date: date)
        let other = InkFills.Stroke(date: 1, bounds: CGRect(x: 0, y: 300, width: 50, height: 10))
        let strokes = [other, outline(0), outline(300)]
        // A tap on A's fill: its outline (stroke 1) comes along, B's does not.
        let tap = InkFills.wholeShapes(strokes: [], objectIDs: [a.header.id], fills: [a, b], in: strokes)
        #expect(tap.strokes == [1])
        #expect(tap.objectIDs == [a.header.id])
        // A lasso that caught B's outline and another stroke: B's fill comes along.
        let lasso = InkFills.wholeShapes(strokes: [0, 2], objectIDs: [], fills: [a, b], in: strokes)
        #expect(lasso.strokes == [0, 2])
        #expect(lasso.objectIDs == [b.header.id])
        // Already whole: unchanged.
        let whole = InkFills.wholeShapes(strokes: [1], objectIDs: [a.header.id], fills: [a, b], in: strokes)
        #expect(whole.strokes == [1] && whole.objectIDs == [a.header.id])
    }

    /// A locked fill stays out, and so does its outline (a lasso used to take the outline away from its
    /// locked fill).
    @Test func aLockedFillStaysOut() {
        var a = fill(0, date: date)
        a.header.locked = true
        let picked = InkFills.wholeShapes(strokes: [0], objectIDs: [], fills: [a], in: [outline(0)])
        #expect(picked.strokes.isEmpty && picked.objectIDs.isEmpty)
    }

    /// A Shapes-tool shape with Stroke None (untagged) pulls in no ink; a lasso that caught a
    /// locked fill's outline lets go of it.
    @Test func untaggedFillsPullInNothingAndALockedFillsOutlineIsLetGo() {
        var plain = ShapeObject(header: ObjectHeader(z: "a0", frame: Rect(x: 0, y: 50, w: 100, h: 60)), shape: .rectangle,
                                stroke: nil, fill: nil)
        plain.fill = RGBA(hex: "#FF000044")!
        let near = InkFills.Stroke(date: 5, bounds: CGRect(x: -1.5, y: 48.5, width: 103, height: 63))
        let picked = InkFills.wholeShapes(strokes: [], objectIDs: [plain.header.id], fills: [plain], in: [near])
        #expect(picked.strokes.isEmpty)
        var a = fill(0, date: date)
        a.header.locked = true
        let lasso = InkFills.wholeShapes(strokes: [0, 1], objectIDs: [], fills: [a],
                                         in: [outline(0), InkFills.Stroke(date: 1, bounds: CGRect(x: 0, y: 300, width: 9, height: 9))])
        #expect(lasso.strokes == [1] && lasso.objectIDs.isEmpty)
    }

    /// Align moves a filled shape as one unit.
    @Test func unitsPairEachFillWithItsSelectedOutline() {
        let a = fill(0, date: date), b = fill(300, date: date)
        let u = InkFills.units(strokes: [0, 1, 2], objectIDs: [a.header.id, b.header.id], fills: [a, b],
                               in: [outline(0), outline(300), InkFills.Stroke(date: 1, bounds: CGRect(x: 0, y: 300, width: 9, height: 9))])
        #expect(u.map(\.id) == [a.header.id, b.header.id])
        #expect(u.map(\.strokes) == [[0], [1]])
    }

    /// A duplicate of a large filled shape 20 pt off kept the original's date and matched its
    /// outline. Pasted shapes get dates of their own.
    @Test func pastedShapesGetDatesOfTheirOwn() {
        var big = ShapeObject(header: ObjectHeader(z: "a0", frame: Rect(x: 0, y: 0, w: 300, h: 260)), shape: .rectangle,
                              stroke: nil, fill: nil)
        InkFills.tag(&big, outlineDate: date)
        let original = InkFills.Stroke(date: date.timeIntervalSinceReferenceDate, bounds: CGRect(x: -1.5, y: -1.5, width: 303, height: 263))
        var copy = big
        copy.header.frame = Rect(x: 20, y: 20, w: 300, h: 260)
        let pasted = InkFills.Stroke(date: date.timeIntervalSinceReferenceDate, bounds: CGRect(x: 18.5, y: 18.5, width: 303, height: 263))
        // Before: the copy's fill matches both outlines.
        #expect(InkFills.outline(of: copy, in: [original, pasted]) == [0, 1])
        var fills = [copy]
        let now = date.timeIntervalSinceReferenceDate + 1000
        let dates = InkFills.redated(&fills, strokes: [pasted], now: now)
        #expect(dates == [0: now])
        let moved = InkFills.Stroke(date: now, bounds: pasted.bounds)
        #expect(InkFills.outline(of: fills[0], in: [original, moved]) == [1])
        #expect(InkFills.outline(of: big, in: [original, moved]) == [0])
    }

    /// A 14 pt outline on a 40 pt shape spills 7 pt past the fill's frame, more than the
    /// 6 pt room; with its half width counted it is the fill's outline.
    @Test func aThickOutlineOnASmallShapeStillGroups() {
        var small = ShapeObject(header: ObjectHeader(z: "a0", frame: Rect(x: 100, y: 100, w: 40, h: 40)), shape: .rectangle,
                                stroke: nil, fill: nil)
        InkFills.tag(&small, outlineDate: date)
        let d = date.timeIntervalSinceReferenceDate
        let thick = InkFills.Stroke(date: d, bounds: CGRect(x: 92.5, y: 92.5, width: 55, height: 55), halfWidth: 7.5)
        #expect(InkFills.outline(of: small, in: [thick]) == [0])
        let picked = InkFills.wholeShapes(strokes: [], objectIDs: [small.header.id], fills: [small], in: [thick])
        #expect(picked.strokes == [0])
    }

    /// A zigzag over `r`: `turns` swings left and right, top to bottom.
    func zigzag(_ r: CGRect, turns: Int = 8) -> [CGPoint] {
        (0...turns * 8).map { k in
            let t = CGFloat(k) / CGFloat(turns * 8)
            let swing = (CGFloat(k % 16) / 8)
            let x = swing <= 1 ? r.minX + r.width * swing : r.maxX - r.width * (swing - 1)
            return CGPoint(x: x, y: r.minY + r.height * t)
        }
    }

    /// The outline's points: around the fill's frame.
    func ring(_ r: CGRect) -> [CGPoint] {
        (0..<40).map { k in
            let t = CGFloat(k) / 40 * 4
            switch Int(t) {
            case 0: return CGPoint(x: r.minX + r.width * t, y: r.minY)
            case 1: return CGPoint(x: r.maxX, y: r.minY + r.height * (t - 1))
            case 2: return CGPoint(x: r.maxX - r.width * (t - 2), y: r.maxY)
            default: return CGPoint(x: r.minX, y: r.maxY - r.height * (t - 3))
            }
        }
    }

    /// Scribble erase takes fills too. A scribble over most of a
    /// filled shape takes fill and outline; a scribble over a word on a big box leaves the box; a scribble that
    /// erased the whole outline takes the fill.
    @Test func aScribbleTakesAFilledShapeAsOneThing() {
        let a = fill(0, date: date)              // frame 0,50 100x60
        let frame = CGRect(x: 0, y: 50, width: 100, height: 60)
        let strokes = [outline(0)]
        func scribble(_ r: CGRect, erased: IndexSet = []) -> (fills: Set<String>, strokes: IndexSet) {
            let pts = zigzag(r)
            return InkFills.scribbled([a], strokes: strokes, erased: erased, outlinePoints: { _ in self.ring(frame) },
                                      covered: { PenGestures.coverage(of: $0, by: pts, reach: 4) })
        }
        // Over the inside (the outline itself barely touched): the whole shape goes.
        let inside = scribble(frame.insetBy(dx: 12, dy: 10))
        #expect(inside.fills == [a.header.id] && inside.strokes == [0])
        // Over a word written in a corner of the box: the box stays.
        #expect(scribble(CGRect(x: 30, y: 70, width: 25, height: 12)).fills.isEmpty)
        // The scribble took the outline stroke itself: the fill goes with it.
        #expect(scribble(CGRect(x: 30, y: 70, width: 25, height: 12), erased: [0]).fills == [a.header.id])
        // An untagged fill (a Shapes-tool shape with Stroke None) is not drawn ink: it stays.
        var plain = ShapeObject(header: ObjectHeader(z: "a0", frame: Rect(x: 0, y: 50, w: 100, h: 60)), shape: .rectangle,
                                stroke: nil, fill: nil)
        plain.fill = RGBA(hex: "#FF000044")!
        let all = zigzag(frame)
        #expect(InkFills.scribbled([plain], strokes: strokes, erased: [], outlinePoints: { _ in self.ring(frame) },
                                   covered: { PenGestures.coverage(of: $0, by: all, reach: 4) }).fills.isEmpty)
    }

    /// A scribble over writing inside a small filled box takes the writing and keeps the box;
    /// the same scribble over the empty box takes the box.
    @Test func aScribbleOverWritingInASmallBoxKeepsTheBox() {
        let a = fill(0, date: date)              // frame 0,50 100x60
        let frame = CGRect(x: 0, y: 50, width: 100, height: 60)
        let pts = zigzag(frame.insetBy(dx: 12, dy: 10))
        func scribble(_ strokes: [InkFills.Stroke], erased: IndexSet) -> Set<String> {
            InkFills.scribbled([a], strokes: strokes, erased: erased, outlinePoints: { _ in self.ring(frame) },
                               covered: { PenGestures.coverage(of: $0, by: pts, reach: 4) }).fills
        }
        // A title filling most of the box (stroke 1), taken by the scribble: the box stays.
        let titled = [outline(0), InkFills.Stroke(date: 1, bounds: CGRect(x: 10, y: 60, width: 80, height: 40))]
        #expect(scribble(titled, erased: [1]).isEmpty)
        // The same scribble over the empty box: the box goes.
        #expect(scribble([outline(0)], erased: []) == [a.header.id])
        // A dashed box: the scribble took two of its own dashes, which are not other strokes, so the box goes.
        let d = date.timeIntervalSinceReferenceDate
        let dashes = [InkFills.Stroke(date: d, bounds: CGRect(x: -1.5, y: 48.5, width: 30, height: 3)),
                      InkFills.Stroke(date: d, bounds: CGRect(x: 40, y: 48.5, width: 30, height: 3)),
                      InkFills.Stroke(date: d, bounds: CGRect(x: -1.5, y: 108.5, width: 30, height: 3)),
                      InkFills.Stroke(date: d, bounds: CGRect(x: 70, y: 108.5, width: 31.5, height: 3))]
        #expect(scribble(dashes, erased: [0, 1]) == [a.header.id])
        // With a title beside those dashes, the box stays.
        #expect(scribble(dashes + [InkFills.Stroke(date: 1, bounds: CGRect(x: 10, y: 60, width: 80, height: 40))],
                         erased: [0, 1, 4]).isEmpty)
    }

    @Test func interiorFollowsTheShape() {
        var e = ShapeObject(header: ObjectHeader(z: "a0", frame: Rect(x: 0, y: 0, w: 100, h: 100)), shape: .ellipse,
                            stroke: nil, fill: nil)
        InkFills.tag(&e, outlineDate: date)
        let pts = InkFills.interior(of: e)
        #expect(pts.count > 60 && pts.count < 100)
        #expect(pts.allSatisfy { hypot($0.x - 50, $0.y - 50) <= 51 })
    }

    /// A Shapes-tool shape with Stroke None is not an ink fill, so the eraser leaves it and
    /// erasing ink that happens to match its box does not take it.
    @Test func aShapesToolShapeWithNoStrokeIsNotAnInkFill() {
        var plain = ShapeObject(header: ObjectHeader(z: "a0", frame: Rect(x: 0, y: 50, w: 100, h: 60)), shape: .rectangle,
                                stroke: nil, fill: nil)
        plain.fill = RGBA(hex: "#FF000044")!
        #expect(!InkFills.isInkFill(plain))
        let near = InkFills.Stroke(date: 5, bounds: CGRect(x: -1.5, y: 48.5, width: 103, height: 63))
        #expect(InkFills.orphaned([plain], before: [near], after: []).isEmpty)
    }
}

