import Foundation
import Testing
import NibEditing
import NibFormat

/// More > Delete Specific Items: which objects each switch removes.
@Suite struct DeleteSpecificItemsTests {
    static let json = """
    {
      "format": "nib.page.objects", "formatVersion": 1, "minReaderFormatVersion": 0,
      "pageId": "P",
      "layers": [ { "id": "default", "visible": true, "locked": false, "opacity": 1, "items": [
        { "id": "ink-default", "type": "ink", "z": "a0", "src": "ink/P.pkdrawing", "role": "main" },
        { "id": "I", "type": "image", "z": "Zz", "frame": { "x": 1, "y": 1, "w": 10, "h": 10 },
          "asset": "assets/abc.jpg", "pixelSize": { "w": 10, "h": 10 } },
        { "id": "T", "type": "text", "z": "a1", "frame": { "x": 1, "y": 1, "w": 10, "h": 10 }, "text": "x" },
        { "id": "S", "type": "shape", "z": "a2", "frame": { "x": 1, "y": 1, "w": 5, "h": 5 },
          "shape": { "kind": "ellipse" }, "stroke": { "rgba": "#000000FF", "width": 2, "dash": "solid" } },
        { "id": "N", "type": "stickyNote", "z": "a3" },
        { "id": "K", "type": "tape", "z": "a4" },
        { "id": "L", "type": "laserTrail", "z": "a5" }
      ] } ]
    }
    """

    func objects() throws -> PageObjects { try NibJSON.decode(PageObjects.self, from: Data(Self.json.utf8)) }
    func ids(_ o: PageObjects) -> [String] { o.layers.flatMap(\.items).map(\.id) }

    @Test func categoriesFollowTheStandardOrder() {
        #expect(PageItemCategory.allCases.map(\.title) ==
                ["Pen", "Pencil", "Highlighter", "Tape", "Text", "Elements", "Images", "Sticky Notes"])
    }

    @Test func eachSwitchRemovesOnlyItsKind() throws {
        var o = try objects()
        #expect(PageItemCategory.remove([.images], from: &o))
        #expect(ids(o) == ["ink-default", "T", "S", "N", "K", "L"])
        #expect(PageItemCategory.remove([.text, .stickyNotes], from: &o))
        #expect(ids(o) == ["ink-default", "S", "K", "L"])
        // "S" is a shape this build cannot read (kept as an unknown item): it is never deleted here.
        #expect(PageItemCategory.remove([.pen, .tape], from: &o))
        #expect(ids(o) == ["ink-default", "S", "L"])
        // The ink reference and unknown kinds never go; nothing left to remove reports false.
        #expect(!PageItemCategory.remove(Set(PageItemCategory.allCases), from: &o))
        #expect(ids(o) == ["ink-default", "S", "L"])
    }

    @Test func penRemovesReadableShapes() throws {
        var o = PageObjects.empty(pageId: PageID("P"))
        let header = ObjectHeader(id: "S", z: "a0", frame: Rect(x: 10, y: 20, w: 40, h: 10))
        try PageObjectEditing.insert(.shape(ShapeObject(header: header, shape: .line, points: [[0, 0], [1, 1]],
                                                        stroke: nil, fill: nil)), into: &o)
        #expect(!PageItemCategory.remove([.text], from: &o))
        #expect(PageItemCategory.remove([.pen], from: &o))
        #expect(PageObjectEditing.drawable(o).isEmpty)
    }
}
