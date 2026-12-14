import Foundation
import Testing
@testable import NibFormat

/// Objects format version 3 (import phase 4b): `path` shapes, shadows, exact dashes, curved connectors through
/// middle points, tape patterns, PDF image pages. All additive: version 2 files read and write back unchanged.
struct ObjectsV3FormatTests {
    static let page = """
    { "format": "nib.page.objects", "formatVersion": 3, "minReaderFormatVersion": 0, "pageId": "P",
      "layers": [ { "id": "default", "visible": true, "locked": false, "opacity": 1, "items": [
        { "id": "ink-default", "type": "ink", "z": "a0", "src": "ink/P.pkdrawing", "role": "main" },
        { "id": "S", "type": "shape", "z": "a1", "frame": { "x": 10, "y": 20, "w": 100, "h": 50 }, "rotation": 0,
          "opacity": 1, "locked": false, "createdAt": "2026-11-13T10:00:00Z", "modifiedAt": "2026-11-13T10:00:00Z",
          "shape": "path", "contours": [ { "closed": true, "segments": [[0, 0], [1, 0], [0.5, 0.2, 1, 1], [0.9, 1.2, 0.1, 1.2, 0, 1]] } ],
          "stroke": { "rgba": "#000000FF", "width": 2, "dash": "dashed", "dashLengths": [6.5, 3.25] },
          "fill": "#FF000033", "shadow": { "rgba": "#00000055", "blur": 4, "offset": [1, 2] } },
        { "id": "L", "type": "shape", "z": "a2", "frame": { "x": 0, "y": 0, "w": 200, "h": 100 }, "rotation": 0,
          "opacity": 1, "locked": false, "createdAt": "2026-11-13T10:00:00Z", "modifiedAt": "2026-11-13T10:00:00Z",
          "shape": "line", "points": [[0, 1], [0.5, 0], [1, 1]], "route": "curved",
          "stroke": { "rgba": "#000000FF", "width": 2, "dash": "solid" } },
        { "id": "T", "type": "tape", "z": "a3", "frame": { "x": 0, "y": 200, "w": 300, "h": 20 }, "rotation": 0,
          "opacity": 1, "locked": false, "createdAt": "2026-11-13T10:00:00Z", "modifiedAt": "2026-11-13T10:00:00Z",
          "points": [[0, 0.5], [1, 0.5]], "width": 20, "rgba": "#FFFFFFFF",
          "pattern": { "asset": "assets/abc.png", "scale": 1.5, "rotation": 0.25, "futureKey": 7 } },
        { "id": "I", "type": "image", "z": "a4", "frame": { "x": 0, "y": 300, "w": 100, "h": 140 }, "rotation": 0,
          "opacity": 1, "locked": false, "createdAt": "2026-11-13T10:00:00Z", "modifiedAt": "2026-11-13T10:00:00Z",
          "asset": "assets/def.pdf", "pixelSize": { "w": 595, "h": 842 }, "flipX": false, "flipY": false, "page": 3 }
      ] } ] }
    """

    @Test func version3MembersRoundTrip() throws {
        let o = try NibJSON.decode(PageObjects.self, from: Data(Self.page.utf8))
        let items = o.layers[0].sortedItems
        guard case .shape(let s) = items[1], case .shape(let l) = items[2], case .tape(let t) = items[3],
              case .image(let i) = items[4] else { Issue.record("types"); return }
        #expect(s.shape == .path && s.contours?.first?.segments.map(\.count) == [2, 2, 4, 6] && s.contours?.first?.closed == true)
        #expect(s.stroke?.dashLengths == [6.5, 3.25] && s.stroke?.validDashLengths == [6.5, 3.25])
        #expect(s.shadow?.blur == 4 && s.shadow?.dx == 1 && s.shadow?.dy == 2)
        #expect(l.route == .curved && l.points?.count == 3)
        #expect(t.pattern?.asset == "assets/abc.png" && t.pattern?.tileScale == 1.5 && t.pattern?.angle == 0.25)
        #expect(t.pattern?.extra["futureKey"] == .number(7))
        #expect(i.page == 3 && i.pdfPage == 3)
        #expect(try NibJSON.decode(PageObjects.self, from: NibJSON.encode(o)) == o)
    }

    /// A version 2 file (no new members) decodes and encodes to the same objects; nothing new appears.
    @Test func olderFilesStillRead() throws {
        let old = """
        { "format": "nib.page.objects", "formatVersion": 2, "minReaderFormatVersion": 0, "pageId": "P",
          "layers": [ { "id": "default", "visible": true, "locked": false, "opacity": 1, "items": [
            { "id": "ink-default", "type": "ink", "z": "a0", "src": "ink/P.pkdrawing", "role": "main" },
            { "id": "T", "type": "tape", "z": "a1", "frame": { "x": 0, "y": 0, "w": 100, "h": 20 }, "rotation": 0,
              "opacity": 1, "locked": false, "createdAt": "2026-11-13T10:00:00Z", "modifiedAt": "2026-11-13T10:00:00Z",
              "points": [[0, 0.5], [1, 0.5]], "width": 20, "rgba": "#FF5E67FF" },
            { "id": "I", "type": "image", "z": "a2", "frame": { "x": 0, "y": 0, "w": 10, "h": 10 }, "rotation": 0,
              "opacity": 1, "locked": false, "createdAt": "2026-11-13T10:00:00Z", "modifiedAt": "2026-11-13T10:00:00Z",
              "asset": "assets/a.png", "pixelSize": { "w": 10, "h": 10 }, "flipX": false, "flipY": false }
          ] } ] }
        """
        let o = try NibJSON.decode(PageObjects.self, from: Data(old.utf8))
        #expect(o.formatVersion == 2)
        guard case .tape(let t) = o.layers[0].sortedItems[1], case .image(let i) = o.layers[0].sortedItems[2] else {
            Issue.record("types"); return
        }
        #expect(t.pattern == nil && i.page == nil)
        let again = try NibJSON.encode(o)
        let text = String(decoding: again, as: UTF8.self)
        #expect(!text.contains("pattern") && !text.contains("\"page\""))
        #expect(try NibJSON.decode(PageObjects.self, from: again) == o)
    }

    /// Members this build cannot read are kept as they are, never dropped (and the page still opens).
    @Test func unreadableMembersAreKept() throws {
        let bad = Self.page
            .replacingOccurrences(of: "\"page\": 3", with: "\"page\": \"three\"")
            .replacingOccurrences(of: "\"asset\": \"assets/abc.png\"", with: "\"asset\": 5")
            .replacingOccurrences(of: "[[0, 0], [1, 0], [0.5, 0.2, 1, 1]", with: "[[0, 0, 0], [1, 0], [0.5, 0.2, 1, 1]")
        let o = try NibJSON.decode(PageObjects.self, from: Data(bad.utf8))
        let items = o.layers[0].sortedItems
        guard case .unknown(let s) = items[1], case .tape(let t) = items[3], case .image(let i) = items[4] else {
            Issue.record("types"); return
        }
        #expect(s.type == "shape") // a contour that cannot be read keeps the whole shape as it is
        #expect(t.pattern == nil && t.extra["pattern"] != nil)
        #expect(i.page == nil && i.extra["page"] == .string("three"))
        let back = try NibJSON.decode(PageObjects.self, from: NibJSON.encode(o))
        guard case .tape(let t2) = back.layers[0].sortedItems[3], case .image(let i2) = back.layers[0].sortedItems[4] else {
            Issue.record("types"); return
        }
        #expect(t2.extra["pattern"] == t.extra["pattern"] && i2.extra["page"] == .string("three"))
    }

    @Test func hobbyCurvePassesThroughItsPoints() {
        let pts = [HobbyCurve.Point(0, 0), HobbyCurve.Point(100, 0), HobbyCurve.Point(100, 100), HobbyCurve.Point(0, 100)]
        let closed = HobbyCurve.cubics(pts, closed: true)
        #expect(closed.count == 4)
        for (k, c) in closed.enumerated() {
            #expect(abs(c.p0.x - pts[k].x) < 1e-9 && abs(c.p0.y - pts[k].y) < 1e-9)
        }
        // Four points of a square: Hobby's closed curve is a circle through them (centre 50, 50, radius 70.7) to
        // within 0.1%.
        let r = 50 * 2.0.squareRoot()
        for c in closed {
            for t in stride(from: 0.0, through: 1, by: 0.1) {
                let q = c.at(t)
                #expect(abs(hypot(q.x - 50, q.y - 50) - r) < r * 0.001)
            }
        }
        // Open: one fewer piece; an interior corner splits the curve (both pieces straight for three points).
        #expect(HobbyCurve.cubics(Array(pts.prefix(3)), closed: false).count == 2)
        let cornered = HobbyCurve.cubics(Array(pts.prefix(3)), corners: [false, true, false], closed: false)
        #expect(cornered.count == 2)
        let mid = cornered[0].at(0.5)
        #expect(abs(mid.y) < 1e-9) // the first piece is the straight chord
        // Rounded corners: a square with radius 10 starts 10 from its first corner and adds four arcs.
        let square = HobbyCurve.cubics(pts, corners: [true, true, true, true], closed: true)
        let rounded = HobbyCurve.rounded(square, radiusAt: { _ in 10 }, closed: true)
        #expect(rounded.count == 8 && abs(rounded[0].p0.x - 10) < 0.05 && abs(rounded[0].p0.y) < 1e-6)
        let arc = rounded[1]
        let m = arc.at(0.5)
        #expect(abs(hypot(m.x - 90, m.y - 10) - 10) < 0.01) // on the corner circle
    }
}
