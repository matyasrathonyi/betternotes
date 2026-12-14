import Foundation
import Testing
@testable import NibFormat

/// FORMAT.md section 4, `shape` (objects format version 1).
@Suite struct ShapeFormatTests {
    static let v1 = """
    {
      "format": "nib.page.objects", "formatVersion": 1, "minReaderFormatVersion": 0,
      "pageId": "P1",
      "layers": [ { "id": "default", "visible": true, "locked": false, "opacity": 1, "items": [
        { "id": "ink-default", "type": "ink", "z": "a0", "src": "ink/P1.pkdrawing", "role": "main" },
        { "id": "S1", "type": "shape", "z": "a1",
          "frame": { "x": 100, "y": 420, "w": 142, "h": 96 }, "rotation": 0.5, "opacity": 1, "locked": false,
          "createdAt": "2026-11-06T21:20:00Z", "modifiedAt": "2026-11-06T21:20:00Z",
          "shape": "rectangle",
          "stroke": { "rgba": "#1E1B1BFF", "width": 1.7, "dash": "dashed", "cap": "square" },
          "fill": "#1E1B1B1A", "future": { "gradient": true } },
        { "id": "S2", "type": "shape", "z": "a2",
          "frame": { "x": 0, "y": 0, "w": 10, "h": 10 }, "createdAt": "2026-11-06T21:20:00Z",
          "shape": "star", "points": [[0.5, 0], [1, 1], [0, 1]] },
        { "id": "S3", "type": "shape", "z": "a3",
          "frame": { "x": 0, "y": 0, "w": 10, "h": 10 }, "createdAt": "2026-11-06T21:20:00Z",
          "shape": "line", "points": [[0, 0], [1, 1]] }
      ] } ]
    }
    """

    @Test func shapesDecodeWithEveryField() throws {
        let o = try NibJSON.decode(PageObjects.self, from: Data(Self.v1.utf8))
        #expect(o.formatVersion == 1)
        #expect(o.access() == .readWrite)
        let items = o.layers[0].items
        guard case .shape(let s) = items[1] else { Issue.record("not a shape"); return }
        #expect(s.shape == .rectangle)
        #expect(s.header.rotation == 0.5)
        #expect(s.stroke == ShapeStroke(rgba: RGBA(hex: "#1E1B1BFF")!, width: 1.7, dash: .dashed,
                                        extra: ["cap": .string("square")]))
        #expect(s.fill == RGBA(hex: "#1E1B1B1A"))
        #expect(s.extra["future"] != nil)
        guard case .shape(let star) = items[2] else { Issue.record("not a shape"); return }
        #expect(star.shape == .other("star"))
        #expect(star.points?.count == 3)
        #expect(star.stroke == nil && star.fill == nil)
        guard case .shape(let line) = items[3] else { Issue.record("not a shape"); return }
        #expect(line.shape == .line)
    }

    /// Unknown kinds, unknown stroke keys and unknown shape fields survive a round trip.
    @Test func shapesRoundTripUnchanged() throws {
        let o = try NibJSON.decode(PageObjects.self, from: Data(Self.v1.utf8))
        let again = try NibJSON.decode(PageObjects.self, from: NibJSON.encode(o))
        #expect(again == o)
        #expect(try json(NibJSON.encode(again)) == json(NibJSON.encode(o)))
    }

    /// What a version 0 reader does with a shape: it decodes as an unknown item and is written back
    /// with every field (the reason version 1 keeps `minReaderFormatVersion` at 0).
    @Test func versionZeroReadersKeepShapesAsUnknownItems() throws {
        let o = try NibJSON.decode(PageObjects.self, from: Data(Self.v1.utf8))
        let shapeJSON = try NibJSON.encode(o.layers[0].items[1])
        let unknown = try NibJSON.decode(UnknownItem.self, from: shapeJSON)
        let rewritten = try NibJSON.encode(unknown)
        #expect(try json(rewritten) == json(shapeJSON))
        // And it comes back as a shape in this build.
        let back = try NibJSON.decode(PageItem.self, from: rewritten)
        #expect(back == o.layers[0].items[1])
    }

    /// Version 0 files (no shapes) still read and write the same.
    @Test func versionZeroFilesStillRead() throws {
        let v0 = """
        { "format": "nib.page.objects", "formatVersion": 0, "minReaderFormatVersion": 0, "pageId": "P1",
          "layers": [ { "id": "default", "items": [
            { "id": "ink-default", "type": "ink", "z": "a0", "src": "ink/P1.pkdrawing" },
            { "id": "T", "type": "text", "z": "a1", "frame": { "x": 1, "y": 2, "w": 3, "h": 4 }, "text": "Hi" } ] } ] }
        """
        let o = try NibJSON.decode(PageObjects.self, from: Data(v0.utf8))
        #expect(o.formatVersion == 0)
        #expect(o.access() == .readWrite)
        guard case .text(let t) = o.layers[0].items[1] else { Issue.record("not text"); return }
        #expect(t.text == "Hi")
        #expect(try NibJSON.decode(PageObjects.self, from: NibJSON.encode(o)) == o)
    }

    @Test func newFilesAreTheCurrentVersion() {
        // Import phases 4a and 4b: `link` items and the version 3 members.
        #expect(PageObjects.currentVersion == 3)
        #expect(PageObjects.empty(pageId: PageID("P")).formatVersion == 3)
        #expect(PageObjects.empty(pageId: PageID("P")).minReaderFormatVersion == 0)
    }
}

@Suite struct ShapeFallbackTests {
    /// A `shape` item whose fields do not decode (another writer's layout) is an unknown item, so the
    /// page still opens and the item survives.
    @Test func unreadableShapeIsKeptAsUnknown() throws {
        let text = #"{ "id": "X", "type": "shape", "z": "a2", "frame": { "x": 1, "y": 1, "w": 5, "h": 5 }, "shape": { "kind": "ellipse" } }"#
        let item = try NibJSON.decode(PageItem.self, from: Data(text.utf8))
        guard case .unknown(let u) = item else { Issue.record("expected unknown"); return }
        #expect(u.type == "shape")
        #expect(try json(NibJSON.encode(item)) == json(text))
    }
}
