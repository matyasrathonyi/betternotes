import CoreGraphics
import Foundation
import NibFormat
import Testing
@testable import NibEditing

/// Add Comment (`meta.comment`, FORMAT.md section 4) and moving objects under or over
/// the ink (handwriting in a sticky note).
@Suite struct ObjectCommentAndPlacementTests {
    static func page() throws -> (PageObjects, ShapeObject) {
        var o = PageObjects.empty(pageId: PageID("P"))
        let s = ShapeObject(header: ObjectHeader(z: "a0", frame: Rect(x: 10, y: 20, w: 100, h: 60),
                                                 meta: ["later": .number(1)]),
                            shape: .rectangle, stroke: nil, fill: nil)
        try PageObjectEditing.insert(.shape(s), into: &o, placement: .aboveInk)
        return (o, s)
    }

    @Test func commentRoundTripsAndKeepsOtherMeta() throws {
        var (o, s) = try Self.page()
        let before = o.formatVersion
        PageObjectEditing.setComment([s.header.id], "  Check this  ", in: &o)
        let data = try NibJSON.encode(o)
        #expect(String(decoding: data, as: UTF8.self).replacingOccurrences(of: " ", with: "").contains("\"comment\":\"Checkthis\""))
        let back = try NibJSON.decode(PageObjects.self, from: data)
        let h = PageObjectEditing.header(of: PageObjectEditing.item(s.header.id, in: back)!)!
        #expect(h.comment == "Check this")
        #expect(h.meta?["later"] == .number(1))
        // Additive: no version bump for a comment.
        #expect(back.formatVersion == before)
        #expect(back == o)
    }

    @Test func emptyCommentRemovesItAndAnEmptyMeta() throws {
        var o = PageObjects.empty(pageId: PageID("P"))
        let t = TextObject(header: ObjectHeader(z: "a0", frame: Rect(x: 0, y: 0, w: 50, h: 20)), text: "Hi",
                           style: TextStyle())
        try PageObjectEditing.insert(.text(t), into: &o)
        PageObjectEditing.setComment([t.header.id], "Note", in: &o)
        PageObjectEditing.setComment([t.header.id], "   ", in: &o)
        let h = PageObjectEditing.header(of: PageObjectEditing.item(t.header.id, in: o)!)!
        #expect(h.comment == nil)
        #expect(h.meta == nil)
    }

    @Test func oldFileWithoutCommentOpensUnchanged() throws {
        let json = """
        { "format": "nib.page.objects", "formatVersion": 1, "minReaderFormatVersion": 0, "pageId": "P",
          "layers": [ { "id": "default", "visible": true, "locked": false, "opacity": 1, "items": [
            { "id": "ink-default", "type": "ink", "z": "a0", "src": "ink/P.pkdrawing", "role": "main" },
            { "id": "S", "type": "shape", "z": "a1", "frame": { "x": 1, "y": 2, "w": 3, "h": 4 },
              "createdAt": "2026-11-06T21:20:00Z", "shape": "ellipse" } ] } ] }
        """
        let o = try NibJSON.decode(PageObjects.self, from: Data(json.utf8))
        let h = PageObjectEditing.header(of: PageObjectEditing.item("S", in: o)!)!
        #expect(h.comment == nil && h.meta == nil)
        let again = try NibJSON.decode(PageObjects.self, from: NibJSON.encode(o))
        #expect(again == o)
    }

    @Test func placementMovesUnderAndOverTheInk() throws {
        var (o, s) = try Self.page()
        #expect(PageObjectEditing.drawable(o).first { $0.item.id == s.header.id }?.aboveInk == true)
        try PageObjectEditing.setPlacement([s.header.id], .belowInk, in: &o)
        #expect(PageObjectEditing.drawable(o).first { $0.item.id == s.header.id }?.aboveInk == false)
        try PageObjectEditing.setPlacement([s.header.id], .aboveInk, in: &o)
        #expect(PageObjectEditing.drawable(o).first { $0.item.id == s.header.id }?.aboveInk == true)
    }

    /// A sticky over a shape keeps covering it when its handwriting goes under the ink,
    /// a shape drawn over the note stays over it, and turning handwriting off keeps that order.
    @Test func handwritingInNoteKeepsTheStackingOrder() throws {
        var o = PageObjects.empty(pageId: PageID("P"))
        func shape(_ x: Double) -> ShapeObject {
            ShapeObject(header: ObjectHeader(z: "a0", frame: Rect(x: x, y: 0, w: 100, h: 100)), shape: .ellipse,
                        stroke: nil, fill: nil)
        }
        let under = shape(0), elsewhere = shape(500), chained = shape(-80)
        // Back to front: chained (under `under` only), under, elsewhere, note, over.
        try PageObjectEditing.insert(.shape(chained), into: &o, placement: .aboveInk)
        try PageObjectEditing.insert(.shape(under), into: &o, placement: .aboveInk)
        try PageObjectEditing.insert(.shape(elsewhere), into: &o, placement: .aboveInk)
        let note = TextObject(header: ObjectHeader(z: "a0", frame: Rect(x: 50, y: 50, w: 120, h: 120)), text: "",
                              style: TextStyle())
        try PageObjectEditing.insert(.text(note), into: &o, placement: .aboveInk)
        let over = shape(60)
        try PageObjectEditing.insert(.shape(over), into: &o, placement: .aboveInk)
        let ids = [chained, under, elsewhere].map(\.header.id) + [note.header.id, over.header.id]
        func stack() -> [String] { PageObjectEditing.drawable(o).map(\.item.id).filter { ids.contains($0) } }
        func isAbove(_ id: String) -> Bool { PageObjectEditing.drawable(o).first { $0.item.id == id }!.aboveInk }
        let before = stack()
        #expect(before == [chained.header.id, under.header.id, elsewhere.header.id, note.header.id, over.header.id])

        try PageObjectEditing.setPlacement([note.header.id], .belowInk, in: &o)
        // The note and what it covers (directly or through `under`) go under the ink, in their order.
        #expect(!isAbove(note.header.id) && !isAbove(under.header.id) && !isAbove(chained.header.id))
        #expect(isAbove(elsewhere.header.id) && isAbove(over.header.id))
        let below = PageObjectEditing.drawable(o).filter { !$0.aboveInk }.map(\.item.id)
        #expect(below == [chained.header.id, under.header.id, note.header.id])
        // What overlaps the note keeps its order with it.
        let now = stack()
        #expect(now.firstIndex(of: under.header.id)! < now.firstIndex(of: note.header.id)!)
        #expect(now.firstIndex(of: note.header.id)! < now.firstIndex(of: over.header.id)!)

        try PageObjectEditing.setPlacement([note.header.id], .aboveInk, in: &o)
        // Back over the ink, directly: still under the shape drawn over it.
        #expect(isAbove(note.header.id))
        let after = stack()
        #expect(after.firstIndex(of: under.header.id)! < after.firstIndex(of: note.header.id)!)
        #expect(after.firstIndex(of: note.header.id)! < after.firstIndex(of: over.header.id)!)
        #expect(after.last == over.header.id)
    }
}
