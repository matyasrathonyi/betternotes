import Foundation
import Testing
import NibFormat
@testable import NibEditing

@Suite struct OutlineEditingTests {
    func e(_ id: String, _ children: [OutlineEntry] = []) -> OutlineEntry {
        OutlineEntry(id: id, title: id.uppercased(), pageId: PageID("p-\(id)"), children: children)
    }

    /// Compact shape: "a(b(c)),d".
    func shape(_ tree: [OutlineEntry]?) -> String {
        guard let tree else { return "nil" }
        return tree.map { $0.children.isEmpty ? $0.id : "\($0.id)(\(shape($0.children)))" }.joined(separator: ",")
    }

    @Test func rowsFlattenWithLevels() {
        let rows = OutlineEditing.rows([e("a", [e("b", [e("c")])]), e("d")])
        #expect(rows.map(\.id) == ["a", "b", "c", "d"])
        #expect(rows.map(\.level) == [0, 1, 2, 0])
        #expect(rows.map(\.hasChildren) == [true, true, false, false])
        #expect(OutlineEditing.titles(for: PageID("p-c"), in: [e("a", [e("b", [e("c")])])]) == ["C"])
    }

    @Test func indentNestsUnderThePreviousSiblingUpToThreeLevels() {
        var tree = [e("a"), e("b"), e("c")]
        tree = OutlineEditing.indenting("b", in: tree)!
        #expect(shape(tree) == "a(b),c")
        tree = OutlineEditing.indenting("c", in: tree)!
        #expect(shape(tree) == "a(b,c)")
        tree = OutlineEditing.indenting("c", in: tree)!
        #expect(shape(tree) == "a(b(c))")
        // A fourth level is refused, and so is indenting the first item of a list.
        tree.append(e("d"))
        tree = OutlineEditing.indenting("d", in: tree)! // d under a: level 2
        #expect(shape(tree) == "a(b(c),d)")
        tree = OutlineEditing.indenting("d", in: tree)! // d under b: level 3
        #expect(shape(tree) == "a(b(c,d))")
        #expect(OutlineEditing.indenting("d", in: tree) == nil)
        #expect(OutlineEditing.indenting("a", in: tree) == nil)
        // A branch two levels deep cannot go under a sibling at level 2.
        let deep = [e("x", [e("y")]), e("z", [e("w")])]
        #expect(shape(OutlineEditing.indenting("z", in: deep)) == "x(y,z(w))")
        #expect(OutlineEditing.indenting("z", in: [e("x", [e("y"), e("z", [e("w")])])]) == nil)
    }

    @Test func outdentPlacesTheItemAfterItsParent() {
        let tree = [e("a", [e("b", [e("c")]), e("d")]), e("e")]
        #expect(shape(OutlineEditing.outdenting("b", in: tree)) == "a(d),b(c),e")
        #expect(shape(OutlineEditing.outdenting("c", in: tree)) == "a(b,c,d),e")
        #expect(OutlineEditing.outdenting("a", in: tree) == nil)
        #expect(OutlineEditing.canOutdent("d", in: tree))
        #expect(!OutlineEditing.canIndent("a", in: tree))
    }

    @Test func deleteLiftsChildren() {
        let tree = [e("a", [e("b", [e("c")]), e("d")]), e("e")]
        #expect(shape(OutlineEditing.deleting("b", in: tree)) == "a(c,d),e")
        #expect(shape(OutlineEditing.deleting("a", in: tree)) == "b(c),d,e")
        #expect(OutlineEditing.deleting("zz", in: tree) == nil)
    }

    @Test func renameKeepsEverythingElse() {
        var tree = [e("a", [e("b")])]
        tree[0].children[0].extra["color"] = .string("#FF0000FF")
        let renamed = OutlineEditing.renaming("b", to: "Membrane", in: tree)!
        #expect(renamed[0].children[0].title == "Membrane")
        #expect(renamed[0].children[0].extra["color"] == .string("#FF0000FF"))
        #expect(renamed[0].children[0].pageId == tree[0].children[0].pageId)
    }

    @Test func moveBeforeATargetBecomesItsSibling() {
        let tree = [e("a", [e("b"), e("c")]), e("d"), e("e")]
        #expect(shape(OutlineEditing.moving("e", before: "c", in: tree)) == "a(b,e,c),d")
        #expect(shape(OutlineEditing.moving("a", before: "e", in: tree)) == "d,a(b,c),e")
        #expect(shape(OutlineEditing.moving("b", before: nil, in: tree)) == "a(c),d,e,b")
        // Into itself or its own subtree: nothing to do.
        #expect(OutlineEditing.moving("a", before: "b", in: tree) == nil)
        #expect(OutlineEditing.moving("a", before: "a", in: tree) == nil)
        // A two-level branch cannot land on level 3.
        let deep = [e("a", [e("b", [e("c")])]), e("x", [e("y")])]
        #expect(OutlineEditing.moving("x", before: "c", in: deep) == nil)
        #expect(shape(OutlineEditing.moving("x", before: "b", in: deep)) == "a(x(y),b(c))")
    }

    @Test func appendGoesToTheEndOfTheTopLevel() {
        #expect(shape(OutlineEditing.appending(e("z"), to: [e("a", [e("b")])])) == "a(b),z")
    }
}
