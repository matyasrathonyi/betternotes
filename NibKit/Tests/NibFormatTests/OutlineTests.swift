import Foundation
import Testing
@testable import NibFormat

let outlineManifest = """
{
  "format": "nib.notebook",
  "formatVersion": 3,
  "minReaderFormatVersion": 3,
  "id": "6F1C2D9E-0000-4000-8000-000000000000",
  "title": "Biology",
  "createdAt": "2026-11-06T21:00:00Z",
  "modifiedAt": "2026-11-06T21:30:00Z",
  "defaults": { "pageSize": { "w": 612, "h": 792 }, "paper": { "kind": "blank", "rgba": "#FFFFFFFF" } },
  "pages": [
    { "id": "P1", "size": { "w": 612, "h": 792 }, "paper": { "kind": "blank", "rgba": "#FFFFFFFF" },
      "ink": "ink/P1.nibink", "inked": false, "bookmarked": true },
    { "id": "P2", "size": { "w": 612, "h": 792 }, "paper": { "kind": "blank", "rgba": "#FFFFFFFF" },
      "ink": "ink/P2.nibink", "inked": false },
    { "id": "P3", "size": { "w": 612, "h": 792 }, "paper": { "kind": "blank", "rgba": "#FFFFFFFF" },
      "ink": "ink/P3.nibink", "inked": false, "bookmarked": true }
  ],
  "outline": [
    { "id": "A", "title": "Cells", "pageId": "P1", "children": [
      { "id": "A1", "title": "Membrane", "pageId": "P2", "children": [
        { "id": "A1a", "title": "Lipids", "pageId": "P2" } ] } ] },
    { "id": "B", "title": "Genetics", "pageId": "P3" }
  ]
}
"""

@Suite struct OutlineCodingTests {
    @Test func outlineAndBookmarksRoundTripExactly() throws {
        let m = try NibJSON.decode(Manifest.self, from: Data(outlineManifest.utf8))
        #expect(m.outline.map(\.title) == ["Cells", "Genetics"])
        #expect(m.outline[0].children[0].children[0].title == "Lipids")
        #expect(m.outline[0].depth == 3)
        #expect(m.pages.map(\.bookmarked) == [true, false, true])
        #expect(m.bookmarkedPages.map(\.id) == [PageID("P1"), PageID("P3")])
        let encoded = try NibJSON.encode(m)
        #expect(try json(encoded) == json(outlineManifest))
        #expect(try NibJSON.decode(Manifest.self, from: encoded) == m)
    }

    @Test func absentFieldsStayAbsent() throws {
        var m = Manifest(title: "New")
        m.pages = [m.makePage()]
        let back = try json(NibJSON.encode(m))
        #expect(back["outline"] == nil)
        guard case .array(let pages) = back["pages"] else { Issue.record("pages"); return }
        #expect(pages[0]["bookmarked"] == nil)
        // An entry without children writes no `children`.
        let entry = try json(NibJSON.encode(OutlineEntry(id: "x", title: "T", pageId: PageID("p"))))
        #expect(entry["children"] == nil)
    }

    @Test func nullAndMissingOptionalMembersAreAccepted() throws {
        let text = """
        { "format": "nib.notebook", "id": "x", "title": "t", "createdAt": "2026-11-06T21:00:00Z",
          "pages": [ { "id": "p", "bookmarked": null } ], "outline": null }
        """
        let m = try NibJSON.decode(Manifest.self, from: Data(text.utf8))
        #expect(m.outline.isEmpty)
        #expect(m.pages[0].bookmarked == false)
    }

    @Test func unknownFieldsInOutlineEntriesAreKept() throws {
        var doc = try json(outlineManifest)
        guard case .object(var top) = doc, case .array(var outline) = top["outline"],
              case .object(var a) = outline[0], case .array(var aChildren) = a["children"],
              case .object(var a1) = aChildren[0] else { Issue.record("fixture shape"); return }
        a["color"] = .string("#FF0000FF")
        a1["collapsed"] = .bool(true)
        aChildren[0] = .object(a1)
        a["children"] = .array(aChildren)
        outline[0] = .object(a)
        top["outline"] = .array(outline)
        top["outlineSort"] = .string("page")
        doc = .object(top)

        var m = try NibJSON.decode(Manifest.self, from: JSONEncoder().encode(doc))
        #expect(m.outline[0].extra["color"] == .string("#FF0000FF"))
        #expect(m.outline[0].children[0].extra["collapsed"] == .bool(true))
        // Editing a title keeps every unknown member.
        m.outline[0].title = "Cell Biology"
        let back = try json(NibJSON.encode(m))
        guard case .object(var expectedTop) = doc, case .array(var eo) = expectedTop["outline"],
              case .object(var ea) = eo[0] else { return }
        ea["title"] = .string("Cell Biology")
        eo[0] = .object(ea)
        expectedTop["outline"] = .array(eo)
        #expect(back == .object(expectedTop))
    }

    @Test func olderReaderShapeStillDecodes() throws {
        // The fields are additive: the v0 fixture without them decodes unchanged.
        let m = try NibJSON.decode(Manifest.self, from: Data(fullManifest.utf8))
        #expect(m.outline.isEmpty)
        #expect(m.pages.allSatisfy { !$0.bookmarked })
        #expect(m.formatVersion == NibFormat.currentVersion)
        #expect(m.access() == .readWrite)
    }
}

@Suite struct OutlinePruningTests {
    func entry(_ id: String, _ page: String, _ children: [OutlineEntry] = []) -> OutlineEntry {
        OutlineEntry(id: id, title: id, pageId: PageID(page), children: children)
    }

    @Test func entriesOfDeletedPagesAreDroppedAndChildrenLifted() {
        let tree = [
            entry("A", "P1", [entry("A1", "GONE", [entry("A1a", "P2"), entry("A1b", "GONE")]), entry("A2", "P3")]),
            entry("B", "GONE"),
            entry("C", "P3"),
        ]
        let pruned = OutlineEntry.pruned(tree, keeping: [PageID("P1"), PageID("P2"), PageID("P3")])
        #expect(pruned.map(\.id) == ["A", "C"])
        #expect(pruned[0].children.map(\.id) == ["A1a", "A2"])
        #expect(pruned[0].children[0].children.isEmpty)
    }

    @Test func validOutlineFollowsThePageList() throws {
        var m = try NibJSON.decode(Manifest.self, from: Data(outlineManifest.utf8))
        m.pages.removeAll { $0.id == PageID("P1") }
        // "Cells" led to P1: its child takes its place at the top level.
        #expect(m.validOutline.map(\.id) == ["A1", "B"])
        #expect(m.validOutline[0].children.map(\.id) == ["A1a"])
        // The stored outline itself is untouched until a writer saves.
        #expect(m.outline.map(\.id) == ["A", "B"])
    }

    @Test func depthCountsLevels() {
        #expect(entry("A", "P").depth == 1)
        #expect(entry("A", "P", [entry("B", "P", [entry("C", "P")])]).depth == 3)
        #expect(OutlineEntry.maxDepth == 3)
    }
}
