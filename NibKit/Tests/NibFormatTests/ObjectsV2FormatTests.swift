import Foundation
import Testing
@testable import NibFormat

/// FORMAT.md section 4, version 2: sticky notes, Full-Page Typing, list presets, shape labels,
/// connectors, `locked`.
@Suite struct ObjectsV2FormatTests {
    static let v2 = """
    {
      "format": "nib.page.objects", "formatVersion": 2, "minReaderFormatVersion": 0,
      "pageId": "P1",
      "layers": [ { "id": "default", "visible": true, "locked": false, "opacity": 1, "items": [
        { "id": "ink-default", "type": "ink", "z": "a0", "src": "ink/P1.pkdrawing", "role": "main" },
        { "id": "N1", "type": "text", "z": "a1",
          "frame": { "x": 10, "y": 20, "w": 150, "h": 150 }, "rotation": 0, "opacity": 1, "locked": true,
          "createdAt": "2026-11-06T21:20:00Z", "modifiedAt": "2026-11-06T21:20:00Z",
          "text": "Note", "style": { "size": 24, "background": "#FAE778FF", "shadow": true },
          "runs": [], "paragraphs": [ { "start": 0, "length": 4, "preset": "heading1", "list": "bullet", "later": 1 } ],
          "sticky": { "collapsed": true, "author": "x" } },
        { "id": "F1", "type": "text", "z": "a2", "frame": { "x": 40, "y": 40, "w": 375, "h": 30 },
          "createdAt": "2026-11-06T21:20:00Z", "text": "Full page", "fullPage": true },
        { "id": "S1", "type": "shape", "z": "a3",
          "frame": { "x": 100, "y": 420, "w": 142, "h": 96 }, "createdAt": "2026-11-06T21:20:00Z",
          "shape": "rectangle", "stroke": { "rgba": "#1E1B1BFF", "width": 1.7 },
          "label": { "text": "Nib", "style": { "size": 22, "align": "center" }, "runs": [ { "start": 0, "length": 3, "bold": true } ] } },
        { "id": "C1", "type": "shape", "z": "a4",
          "frame": { "x": 242, "y": 468, "w": 100, "h": 50 }, "createdAt": "2026-11-06T21:20:00Z",
          "shape": "line", "points": [[0, 0], [1, 1]], "stroke": { "rgba": "#1E1B1BFF", "width": 1.7 },
          "route": "elbow", "start": { "objectId": "S1", "at": [1, 0.5] }, "end": { "objectId": "S9", "at": [0, 0.5], "side": "w" },
          "arrowEnd": true }
      ] } ]
    }
    """

    @Test func everyVersion2MemberDecodes() throws {
        let o = try NibJSON.decode(PageObjects.self, from: Data(Self.v2.utf8))
        #expect(o.formatVersion == 2)
        #expect(o.access() == .readWrite)
        let items = o.layers[0].items
        guard case .text(let note) = items[1], case .text(let full) = items[2],
              case .shape(let shape) = items[3], case .shape(let line) = items[4] else {
            Issue.record("wrong item types"); return
        }
        #expect(note.isSticky && note.sticky?.collapsed == true)
        #expect(note.sticky?.extra["author"] == .string("x"))
        #expect(note.header.locked)
        #expect(note.style.background == RGBA(hex: "#FAE778FF"))
        #expect(note.paragraphs.first?.preset == "heading1")
        #expect(note.paragraphs.first?.list == .bullet)
        #expect(note.paragraphs.first?.extra["later"] != nil)
        #expect(full.isFullPage && !full.isSticky)
        #expect(shape.label?.text == "Nib")
        #expect(shape.label?.style.align == .center)
        #expect(shape.label?.runs.first?.bold == true)
        #expect(line.route == .elbow && line.isConnector)
        #expect(line.start == ShapeAttachment(objectId: "S1", at: [1, 0.5]))
        #expect(line.end?.extra["side"] == .string("w"))
        #expect(line.arrowEnd == true)
    }

    @Test func version2RoundTripsUnchanged() throws {
        let o = try NibJSON.decode(PageObjects.self, from: Data(Self.v2.utf8))
        let again = try NibJSON.decode(PageObjects.self, from: NibJSON.encode(o))
        #expect(again == o)
        #expect(try json(NibJSON.encode(again)) == json(NibJSON.encode(o)))
    }

    /// What a version 0 or 1 reader does: every version 2 member is an unknown field it writes back
    /// (simulated with the unknown-item path, which keeps every member as read).
    @Test func olderReadersKeepVersion2Members() throws {
        let o = try NibJSON.decode(PageObjects.self, from: Data(Self.v2.utf8))
        for item in o.layers[0].items.dropFirst() {
            let data = try NibJSON.encode(item)
            let rewritten = try NibJSON.encode(try NibJSON.decode(UnknownItem.self, from: data))
            #expect(try json(rewritten) == json(data))
            #expect(try NibJSON.decode(PageItem.self, from: rewritten) == item)
        }
    }

    /// A sticky member this build cannot read (another writer's layout) is kept as it is and the
    /// text box still opens.
    @Test func unreadableStickyStaysAnUnknownField() throws {
        let text = #"{ "id": "T", "type": "text", "z": "a1", "frame": { "x": 1, "y": 1, "w": 5, "h": 5 }, "text": "x", "sticky": "yes", "fullPage": "no" }"#
        let item = try NibJSON.decode(PageItem.self, from: Data(text.utf8))
        guard case .text(let t) = item else { Issue.record("expected text"); return }
        #expect(t.sticky == nil && t.fullPage == nil)
        #expect(t.extra["sticky"] == .string("yes"))
        let again = try json(NibJSON.encode(item))
        guard case .object(let obj) = again else { Issue.record("not an object"); return }
        #expect(obj["sticky"] == .string("yes"))
        #expect(obj["fullPage"] == .string("no"))
    }

    /// Version 1 files (shapes, no version 2 members) read and write as before: nothing new appears.
    @Test func version1FilesWriteNoNewMembers() throws {
        let o = try NibJSON.decode(PageObjects.self, from: Data(ShapeFormatTests.v1.utf8))
        let text = String(decoding: try NibJSON.encode(o), as: UTF8.self)
        for key in ["\"sticky\"", "\"fullPage\"", "\"label\"", "\"route\"", "\"arrowEnd\"", "\"preset\""] {
            #expect(!text.contains(key))
        }
    }
}
