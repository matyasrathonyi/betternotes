import CoreGraphics
import Foundation
import Testing
import NibEditing
import NibFormat

/// Tape as its own page item (FORMAT.md section 4, `tape`), selected, moved, scaled,
/// recoloured and turned like other objects; files written before the case existed read the same.
@Suite struct TapeObjectTests {
    let page = PageID("A1B2C3D4-0000-4000-8000-000000000004")
    let date = Date(timeIntervalSince1970: 1_800_000_000)

    func strip(_ a: CGPoint, _ b: CGPoint, width: Double = 20) -> TapeStrip {
        var s = TapeStrip(points: [a, b], width: width, rgba: RGBA(hex: "#FF5E67FF")!, createdAt: date)
        s.modifiedAt = date
        return s
    }

    /// The exact JSON an earlier build wrote reads as a `tape` item and writes back with the same members
    /// and values.
    @Test func earlierBuildTapeJSONRoundTrips() throws {
        let json = ##"""
        { "id": "T1", "type": "tape", "z": "a1",
          "frame": { "x": 60, "y": 400, "w": 320, "h": 24 }, "rotation": 0, "opacity": 1, "locked": false,
          "createdAt": "2026-11-06T21:20:00Z", "modifiedAt": "2026-11-06T21:20:00Z",
          "points": [[0, 0.5], [1, 0.5]], "width": 20, "rgba": "#FF5E67FF", "pattern": "stripes" }
        """##
        let item = try NibJSON.decode(PageItem.self, from: Data(json.utf8))
        guard case .tape(let t) = item else { Issue.record("not a tape item"); return }
        #expect(t.width == 20 && t.points == [[0, 0.5], [1, 0.5]] && t.rgba.hex == "#FF5E67FF")
        #expect(t.extra["pattern"] == .string("stripes"))
        let again = try JSONSerialization.jsonObject(with: NibJSON.encode(item)) as? NSDictionary
        let original = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary
        #expect(again == original)
    }

    /// A strip this build cannot read (one point) stays as written, never dropped.
    @Test func unreadableTapeIsKept() throws {
        let json = ##"{ "id": "T2", "type": "tape", "z": "a1", "frame": { "x": 0, "y": 0, "w": 1, "h": 1 }, "points": [[0, 0]], "width": 4, "rgba": "#000000FF" }"##
        let item = try NibJSON.decode(PageItem.self, from: Data(json.utf8))
        guard case .unknown = item else { Issue.record("expected unknown"); return }
        let again = try JSONSerialization.jsonObject(with: NibJSON.encode(item)) as? NSDictionary
        #expect(again == (try JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary))
    }

    @Test func lassoSeesTapeAndItsFilterRow() throws {
        var o = PageObjects.empty(pageId: page)
        let s = strip(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100))
        try TapeEditing.add(s, to: &o)
        let seen = PageObjectEditing.lassoObjects(o)
        #expect(seen.map(\.kind) == [.tape])
        #expect(seen[0].frame == CGRect(x: 90, y: 90, width: 220, height: 20))
        var filter = LassoFilter.all
        #expect(filter.includes(.tape))
        filter.tape = false
        #expect(!filter.includes(.tape))
        let polygon = LassoPolygon(points: [CGPoint(x: 50, y: 50), CGPoint(x: 350, y: 50),
                                            CGPoint(x: 350, y: 150), CGPoint(x: 50, y: 150)])
        let hit = LassoGeometry.select(strokeCount: 0, strokeBounds: { _ in .zero }, strokeSamples: { _ in [] },
                                       objects: seen, polygon: polygon, filter: .all)
        #expect(hit.objects == [s.id])
    }

    @Test func moveScaleAndTurnKeepTapeUnrotated() throws {
        var o = PageObjects.empty(pageId: page)
        try TapeEditing.add(strip(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100)), to: &o)
        let item = try #require(PageObjectEditing.drawable(o).first?.item)
        // Move.
        let moved = SelectionTransform.apply(CGAffineTransform(translationX: 10, y: 50), to: item)
        var m = try #require(TapeStrip(moved))
        #expect(abs(m.points[0].x - 110) < 0.01 && abs(m.points[1].y - 150) < 0.01 && m.width == 20)
        // Scale 2x about the origin: the width follows.
        let scaled = SelectionTransform.apply(CGAffineTransform(scaleX: 2, y: 2), to: item)
        m = try #require(TapeStrip(scaled))
        #expect(abs(m.points[1].x - 600) < 0.01 && m.width == 40)
        // A quarter turn: the line turns, the item keeps rotation 0.
        let turned = SelectionTransform.apply(CGAffineTransform(rotationAngle: .pi / 2), to: item)
        guard case .tape(let t) = turned else { Issue.record("not tape"); return }
        #expect(t.header.rotation == 0)
        m = try #require(TapeStrip(turned))
        #expect(abs(m.points[0].x - -100) < 0.01 && abs(m.points[1].y - 300) < 0.01)
        // Rotate Page turns tape the same way.
        var page = o
        page = PageTurn.rotated(page, turns: 1, pageSize: Size(w: 600, h: 800))
        guard case .tape(let p)? = PageObjectEditing.drawable(page).first?.item else { Issue.record("no tape"); return }
        #expect(p.header.rotation == 0)
    }

    @Test func recolorKeepsTapeOpaque() throws {
        var o = PageObjects.empty(pageId: page)
        let s = strip(.zero, CGPoint(x: 100, y: 0))
        try TapeEditing.add(s, to: &o)
        PageObjectEditing.recolor([s.id], to: RGBA(hex: "#3366FF80")!, in: &o)
        #expect(TapeEditing.strips(in: o).first?.rgba.hex == "#3366FFFF")
    }

    @Test func tapeCountsAsTapeForDeleteSpecificItems() throws {
        var o = PageObjects.empty(pageId: page)
        try TapeEditing.add(strip(.zero, CGPoint(x: 100, y: 0)), to: &o)
        let item = try #require(PageObjectEditing.drawable(o).first?.item)
        #expect(PageItemCategory.of(item) == .tape)
    }

    @Test func pastedTapeGetsNewIDAndStaysTape() throws {
        var o = PageObjects.empty(pageId: page)
        try TapeEditing.add(strip(.zero, CGPoint(x: 100, y: 0)), to: &o)
        let items = PageObjectEditing.drawable(o)
        let ids = try PageObjectEditing.paste(items, into: &o, offset: CGVector(dx: 20, dy: 20))
        #expect(ids.count == 1 && ids[0] != items[0].item.id)
        #expect(TapeEditing.strips(in: o).count == 2)
    }

    /// `meta.commentResolved` round-trips, needs a comment, and goes when the comment goes.
    @Test func commentResolvedRoundTripsAndFollowsTheComment() throws {
        var o = PageObjects.empty(pageId: page)
        let box = PageItem.text(TextObject(header: ObjectHeader(id: "B", z: "a2", frame: Rect(x: 0, y: 0, w: 100, h: 40), createdAt: date), text: "x"))
        try PageObjectEditing.insert(box, into: &o, placement: .aboveInk)
        // No comment: resolving does nothing.
        PageObjectEditing.setCommentResolved(["B"], true, in: &o, now: date)
        #expect(PageObjectEditing.item("B", in: o).flatMap(PageObjectEditing.header(of:))?.meta == nil)
        PageObjectEditing.setComment(["B"], "Check", in: &o, now: date)
        PageObjectEditing.setCommentResolved(["B"], true, in: &o, now: date)
        let back = try NibJSON.decode(PageObjects.self, from: NibJSON.encode(o))
        let h = try #require(PageObjectEditing.item("B", in: back).flatMap(PageObjectEditing.header(of:)))
        #expect(h.comment == "Check" && h.commentResolved)
        #expect(String(decoding: try NibJSON.encode(back), as: UTF8.self).contains("commentResolved"))
        // Deleting the comment removes the flag and the empty meta.
        var d = back
        PageObjectEditing.setComment(["B"], nil, in: &d, now: date)
        #expect(PageObjectEditing.item("B", in: d).flatMap(PageObjectEditing.header(of:))?.meta == nil)
    }
}
