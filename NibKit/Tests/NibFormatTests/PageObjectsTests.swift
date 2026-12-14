import Foundation
import Testing
@testable import NibFormat

/// An example objects file, plus a reserved `shape` item.
let objectsExample = """
{
  "format": "nib.page.objects",
  "formatVersion": 0,
  "minReaderFormatVersion": 0,
  "pageId": "A1B2C3D4-0000-4000-8000-000000000001",
  "layers": [
    {
      "id": "default", "name": null, "visible": true, "locked": false, "opacity": 1,
      "items": [
        { "id": "ink-default", "type": "ink", "z": "a0",
          "src": "ink/A1B2C3D4-0000-4000-8000-000000000001.pkdrawing", "role": "main" },
        { "id": "7D0B6C1E-1111-4111-8111-000000000001", "type": "image", "z": "Zz",
          "frame": { "x": 72, "y": 96, "w": 240, "h": 180 }, "rotation": 0, "opacity": 1, "locked": false,
          "groupId": null, "createdAt": "2026-11-06T21:10:00Z", "modifiedAt": "2026-11-06T21:12:00Z",
          "asset": "assets/9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08.jpg",
          "pixelSize": { "w": 4032, "h": 3024 }, "crop": { "x": 0.1, "y": 0.05, "w": 0.8, "h": 0.9 },
          "cropPath": null, "flipX": false, "flipY": false, "alt": "Whiteboard photo from the lecture" },
        { "id": "3C2E9A40-2222-4222-8222-000000000002", "type": "text", "z": "a1",
          "frame": { "x": 72, "y": 320, "w": 300, "h": 64 }, "rotation": 0, "opacity": 1, "locked": false,
          "groupId": null, "createdAt": "2026-11-06T21:15:00Z", "modifiedAt": "2026-11-06T21:16:30Z",
          "text": "Exam on Friday\\nRead chapter 4",
          "style": { "font": "system", "size": 17, "rgba": "#1C1C1EFF", "align": "left", "lineSpacing": "auto",
                     "autoHeight": true, "background": null, "border": null, "padding": 6, "cornerRadius": 0,
                     "shadow": false },
          "runs": [
            { "start": 0, "length": 4, "bold": true },
            { "start": 8, "length": 6, "highlight": "#FFE066FF" },
            { "start": 15, "length": 14, "link": { "kind": "page", "pageId": "C3D4E5F6-0000-4000-8000-000000000002" } }
          ],
          "paragraphs": [ { "start": 15, "length": 14, "list": "check", "checked": false, "indent": 0 } ] },
        { "id": "9A9A9A9A-3333-4333-8333-000000000003", "type": "shape", "z": "a2",
          "frame": { "x": 10, "y": 10, "w": 50, "h": 50 },
          "shape": { "kind": "ellipse" }, "stroke": { "rgba": "#000000FF", "width": 2, "dash": "solid" } }
      ]
    }
  ]
}
"""

@Suite struct PageObjectsCodingTests {
    @Test func exampleRoundTrips() throws {
        let o = try NibJSON.decode(PageObjects.self, from: Data(objectsExample.utf8))
        #expect(o.layers.count == 1)
        let layer = o.layers[0]
        #expect(layer.items.count == 4)
        #expect(layer.inkItem?.src == "ink/A1B2C3D4-0000-4000-8000-000000000001.pkdrawing")
        guard case .image(let image) = layer.items[1], case .text(let text) = layer.items[2],
              case .unknown(let shape) = layer.items[3]
        else { Issue.record("item types"); return }
        #expect(image.pixelSize == Size(w: 4032, h: 3024))
        #expect(image.crop == Rect(x: 0.1, y: 0.05, w: 0.8, h: 0.9))
        #expect(text.text == "Exam on Friday\nRead chapter 4")
        #expect(text.runs[2].link?.kind == .page)
        #expect(text.runs[2].link?.pageId == PageID("C3D4E5F6-0000-4000-8000-000000000002"))
        #expect(text.paragraphs[0].list == .check)
        #expect(text.style.lineSpacing == .auto)
        #expect(shape.type == "shape")
        #expect(shape.z == "a2")

        // Nib omits absent optionals instead of writing null; otherwise the file is identical.
        let back = try json(NibJSON.encode(o))
        #expect(back == (try json(objectsExample)).removingNulls())
        #expect(try NibJSON.decode(PageObjects.self, from: NibJSON.encode(o)) == o)
    }

    @Test func unknownFieldsOnObjectsAndLayersSurvive() throws {
        var text = objectsExample
        text = text.replacingOccurrences(of: #""alt": "Whiteboard photo from the lecture""#,
                                         with: #""alt": "Whiteboard photo from the lecture", "filters": ["mono"]"#)
        text = text.replacingOccurrences(of: #""id": "default", "name": null,"#,
                                         with: #""id": "default", "blend": "multiply", "name": null,"#)
        text = text.replacingOccurrences(of: #""pageId": "A1B2C3D4-0000-4000-8000-000000000001","#,
                                         with: #""pageId": "A1B2C3D4-0000-4000-8000-000000000001", "grid": {"snap": true},"#)
        let o = try NibJSON.decode(PageObjects.self, from: Data(text.utf8))
        #expect(o.extra["grid"] == .object(["snap": .bool(true)]))
        #expect(o.layers[0].extra["blend"] == .string("multiply"))
        guard case .image(let image) = o.layers[0].items[1] else { Issue.record("image"); return }
        #expect(image.extra["filters"] == .array([.string("mono")]))
        #expect(try json(NibJSON.encode(o)) == (try json(text)).removingNulls())
    }

    @Test func renderOrderSplitsAroundInk() throws {
        let o = try NibJSON.decode(PageObjects.self, from: Data(objectsExample.utf8))
        let layer = o.layers[0]
        #expect(layer.sortedItems.map(\.z) == ["Zz", "a0", "a1", "a2"])
        #expect(layer.itemsBelowInk.map(\.type) == ["image"])
        #expect(layer.itemsAboveInk.map(\.type) == ["text", "shape"])
    }

    @Test func newObjectKeys() throws {
        let o = try NibJSON.decode(PageObjects.self, from: Data(objectsExample.utf8))
        let layer = o.layers[0]
        let below = try layer.zForNewObject(.belowInk)
        #expect(FractionalIndex.precedes("Zz", below) && FractionalIndex.precedes(below, "a0"))
        let above = try layer.zForNewObject(.aboveInk)
        #expect(FractionalIndex.precedes("a2", above))

        let empty = PageObjects.empty(pageId: PageID("p")).layers[0]
        let first = try empty.zForNewObject(.belowInk)
        #expect(FractionalIndex.precedes(first, "a0"))
    }

    @Test func textAndImageObjectsRoundTrip() throws {
        var o = PageObjects.empty(pageId: PageID("p"))
        let header = ObjectHeader(z: "a1", frame: Rect(x: 1, y: 2, w: 3, h: 4), rotation: 0.5,
                                  createdAt: Date(timeIntervalSince1970: 1_793_000_000),
                                  meta: ["plugin": .string("x")])
        o.layers[0].items.append(.text(TextObject(header: header, text: "Hi",
                                                  style: TextStyle(lineSpacing: .multiple(1.2), border: TextBorder(rgba: .black, width: 1)),
                                                  runs: [TextRun(start: 0, length: 2, italic: true, link: TextLink(kind: .url, url: "https://example.org"))])))
        var h2 = header
        h2.id = UUID().uuidString
        h2.z = "Zz"
        h2.locked = true
        h2.groupId = "G"
        h2.audio = AudioAnchor(recordingId: "r", t: 3.5)
        o.layers[0].items.append(.image(ImageObject(header: h2, asset: "assets/a.png", pixelSize: Size(w: 10, h: 10),
                                                    cropPath: [[0, 0], [1, 0], [1, 1]], flipX: true)))
        let back = try NibJSON.decode(PageObjects.self, from: NibJSON.encode(o))
        #expect(back == o)
    }
}

@Suite struct FractionalIndexTests {
    @Test func basicKeys() throws {
        #expect(try FractionalIndex.keyBetween(nil, nil) == "a0")
        #expect(try FractionalIndex.keyBetween("a0", nil) == "a1")
        #expect(try FractionalIndex.keyBetween(nil, "a0") == "Zz")
        #expect(try FractionalIndex.keyBetween("a0", "a1") == "a0V")
        #expect(try FractionalIndex.keyBetween("az", nil) == "b00")
        #expect(try FractionalIndex.keyBetween("Zz", "a0") == "ZzV")
    }

    @Test func rejectsBadInput() {
        #expect(throws: FractionalIndex.KeyError.self) { try FractionalIndex.keyBetween("a1", "a0") }
        #expect(throws: FractionalIndex.KeyError.self) { try FractionalIndex.keyBetween("a00", nil) }
        #expect(throws: FractionalIndex.KeyError.self) { try FractionalIndex.keyBetween("!", nil) }
        #expect(FractionalIndex.isValid("a0"))
        #expect(!FractionalIndex.isValid(""))
    }

    @Test func repeatedInsertsStayOrdered() throws {
        // Append, prepend and always-between-the-first-two, many times.
        var keys = ["a0"]
        for _ in 0..<200 { keys.append(try FractionalIndex.keyBetween(keys.last, nil)) }
        for _ in 0..<200 { keys.insert(try FractionalIndex.keyBetween(nil, keys.first), at: 0) }
        for _ in 0..<100 { keys.insert(try FractionalIndex.keyBetween(keys[0], keys[1]), at: 1) }
        for i in 1..<keys.count {
            #expect(FractionalIndex.precedes(keys[i - 1], keys[i]), "\(keys[i - 1]) < \(keys[i])")
            #expect(FractionalIndex.isValid(keys[i]))
        }
        let many = try FractionalIndex.keys(between: "a0", and: "a1", count: 50)
        #expect(many.count == 50)
        #expect(zip(many, many.dropFirst()).allSatisfy { FractionalIndex.precedes($0, $1) })
    }
}
