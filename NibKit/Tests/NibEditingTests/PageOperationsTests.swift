import CoreGraphics
import Testing
import NibEditing
import NibFormat

@Suite struct PagePlanningTests {
    let a = PageID("A"), b = PageID("B"), c = PageID("C"), n = PageID("N")

    @Test func insertionIndexFollowsPlacement() {
        #expect(PagePlanning.insertionIndex(.before, anchor: 1, count: 3) == 1)
        #expect(PagePlanning.insertionIndex(.after, anchor: 1, count: 3) == 2)
        #expect(PagePlanning.insertionIndex(.after, anchor: 2, count: 3) == 3)
        #expect(PagePlanning.insertionIndex(.end, anchor: 0, count: 3) == 3)
        #expect(PagePlanning.insertionIndex(.before, anchor: 0, count: 3) == 0)
        // No anchor or a stale one: the end.
        #expect(PagePlanning.insertionIndex(.before, anchor: nil, count: 3) == 3)
        #expect(PagePlanning.insertionIndex(.after, anchor: 7, count: 3) == 3)
        #expect(PagePlanning.insertionIndex(.before, anchor: -1, count: 0) == 0)
    }

    @Test func everyEditHasAnInverse() {
        let start = [a, b, c]
        let edits: [PageEdit] = [.insert(n, at: 0), .insert(n, at: 2), .insert(n, at: 99),
                                 .remove(a), .remove(c), .move(a, to: 2), .move(c, to: 0), .move(b, to: 1)]
        for edit in edits {
            var order = start
            let inverse = PagePlanning.apply(edit, to: &order)
            #expect(inverse != nil, "\(edit)")
            #expect(order != start || edit == .move(b, to: 1), "\(edit)")
            PagePlanning.apply(inverse!, to: &order)
            #expect(order == start, "\(edit) then \(inverse!)")
        }
    }

    @Test func applyResults() {
        var order = [a, b, c]
        #expect(PagePlanning.apply(.insert(n, at: 1), to: &order) == .remove(n))
        #expect(order == [a, n, b, c])
        #expect(PagePlanning.apply(.move(a, to: 3), to: &order) == .move(a, to: 0))
        #expect(order == [n, b, c, a])
        #expect(PagePlanning.apply(.remove(b), to: &order) == .insert(b, at: 1))
        #expect(order == [n, c, a])
    }

    @Test func invalidEditsDoNothing() {
        var order = [a, b]
        #expect(PagePlanning.apply(.insert(a, at: 0), to: &order) == nil)
        #expect(PagePlanning.apply(.remove(n), to: &order) == nil)
        #expect(PagePlanning.apply(.move(n, to: 0), to: &order) == nil)
        #expect(order == [a, b])
    }

    @Test func currentPageAfterRemoving() {
        // Removing a page above the current one keeps the same page in view.
        #expect(PagePlanning.currentAfterRemoving(0, current: 2, countBefore: 4) == 1)
        // Removing the current page shows the one that took its place.
        #expect(PagePlanning.currentAfterRemoving(1, current: 1, countBefore: 4) == 1)
        // ... or the new last page.
        #expect(PagePlanning.currentAfterRemoving(3, current: 3, countBefore: 4) == 2)
        // Removing a later page does not move.
        #expect(PagePlanning.currentAfterRemoving(3, current: 0, countBefore: 4) == 0)
        #expect(PagePlanning.currentAfterRemoving(0, current: 0, countBefore: 1) == 0)
        #expect(!PagePlanning.canRemove(count: 1))
        #expect(PagePlanning.canRemove(count: 2))
    }
}

@Suite struct ThumbnailKeyTests {
    @Test func keysChangeWithRevisionAndWidth() {
        let p = PageID("P")
        let k = ThumbnailKey(page: p, revision: 3, pixelWidth: 320)
        #expect(k == ThumbnailKey(page: p, revision: 3, pixelWidth: 320))
        #expect(k != ThumbnailKey(page: p, revision: 4, pixelWidth: 320))
        #expect(k != ThumbnailKey(page: p, revision: 3, pixelWidth: 352))
        #expect(k != ThumbnailKey(page: PageID("Q"), revision: 3, pixelWidth: 320))
        #expect(k.description == "P-r3-w320")
    }

    @Test func pixelWidthIsBucketed() {
        #expect(ThumbnailKey.pixelWidth(pointWidth: 160, screenScale: 2) == 320)
        #expect(ThumbnailKey.pixelWidth(pointWidth: 159.5, screenScale: 2) == 320)
        #expect(ThumbnailKey.pixelWidth(pointWidth: 161, screenScale: 2) == 352)
        #expect(ThumbnailKey.pixelWidth(pointWidth: 100, screenScale: 0) == 128)
        #expect(ThumbnailKey.pixelWidth(pointWidth: 0, screenScale: 2) == 32)
    }

    @Test func thumbnailPathIsInThumbs() {
        #expect(Page.thumbnailPath(for: PageID("X")) == "thumbs/X.png")
    }

    @Test func frameFitsAndBottomAligns() {
        let box = CGSize(width: 140, height: 200)
        let portrait = ThumbnailGeometry.frame(page: .letter, in: box)
        #expect(abs(portrait.width / portrait.height - 612.0 / 792.0) < 0.001)
        #expect(portrait.maxY == 200)
        #expect(portrait.width <= 140.0001 && portrait.height <= 200.0001)
        let landscape = ThumbnailGeometry.frame(page: Size(w: 792, h: 612), in: box)
        #expect(landscape.width == 140)
        #expect(abs(landscape.maxY - 200) < 0.0001)
        #expect(abs(landscape.midX - 70) < 0.0001)
        #expect(ThumbnailGeometry.frame(page: Size(w: 0, h: 10), in: box) == .zero)
    }
}

@Suite struct PageTurnTests {
    let size = Size(w: 100, h: 200)

    @Test func cornersLandOnTheTurnedPage() {
        let p = CGPoint(x: 10, y: 20)
        #expect(p.applying(PageTurn.transform(turns: 1, pageSize: size)) == CGPoint(x: 180, y: 10))
        #expect(p.applying(PageTurn.transform(turns: 2, pageSize: size)) == CGPoint(x: 90, y: 180))
        #expect(p.applying(PageTurn.transform(turns: 3, pageSize: size)) == CGPoint(x: 20, y: 90))
        // Four quarter turns come back.
        var q = p
        var s = size
        for _ in 0..<4 {
            q = q.applying(PageTurn.transform(turns: 1, pageSize: s))
            s = PageRotation.rotatedSize(s, turns: 1)
        }
        #expect(abs(q.x - p.x) < 1e-9 && abs(q.y - p.y) < 1e-9)
    }

    @Test func objectsKeepTheirSizeAndTurn() throws {
        let pid = PageID("P")
        var o = PageObjects.empty(pageId: pid)
        let header = ObjectHeader(id: "T", z: "a0", frame: Rect(x: 10, y: 20, w: 40, h: 10))
        try PageObjectEditing.insert(.text(TextObject(header: header, text: "Hi")), into: &o)
        let turned = PageTurn.rotated(o, turns: 1, pageSize: size)
        guard case .text(let t)? = PageObjectEditing.drawable(turned).first?.item else { Issue.record("no text"); return }
        #expect(t.header.frame.w == 40 && t.header.frame.h == 10)
        // Centre (30, 25) goes to (200 - 25, 30).
        #expect(abs(t.header.frame.x + 20 - 175) < 1e-9 && abs(t.header.frame.y + 5 - 30) < 1e-9)
        #expect(abs(t.header.rotation - .pi / 2) < 1e-9)
    }

    @Test func shapesTurnWithThePage() throws {
        var o = PageObjects.empty(pageId: PageID("P"))
        let header = ObjectHeader(id: "S", z: "a0", frame: Rect(x: 10, y: 20, w: 40, h: 10))
        let line = ShapeObject(header: header, shape: .line, points: [[0, 0], [1, 1]], stroke: nil, fill: nil)
        try PageObjectEditing.insert(.shape(line), into: &o)
        let turned = PageTurn.rotated(o, turns: 1, pageSize: size)
        guard case .shape(let s)? = PageObjectEditing.drawable(turned).first?.item else { Issue.record("no shape"); return }
        #expect(abs(s.header.frame.x + 20 - 175) < 1e-9 && abs(s.header.frame.y + 5 - 30) < 1e-9)
        #expect(abs(s.header.rotation - .pi / 2) < 1e-9)
        #expect(s.points == line.points)
    }

    /// A connector attached to a box still meets the box after the page turns, and stays unrotated
    /// (its route runs along the page's axes, as `Connectors.follow` keeps it).
    @Test func connectorsFollowTheirObjectsWhenThePageTurns() throws {
        var o = PageObjects.empty(pageId: PageID("P"))
        let box = ShapeObject(header: ObjectHeader(id: "B", z: "a0", frame: Rect(x: 20, y: 20, w: 40, h: 30)),
                              shape: .rectangle, points: nil, stroke: nil, fill: nil)
        var line = ShapeObject(header: ObjectHeader(id: "L", z: "a1", frame: Rect(x: 0, y: 0, w: 1, h: 1)),
                               shape: .line, points: nil, stroke: nil, fill: nil, route: .elbow,
                               start: ShapeAttachment(objectId: "B", at: [1, 0.5]))
        Connectors.setEnds(&line, CGPoint(x: 60, y: 35), CGPoint(x: 120, y: 90))
        try PageObjectEditing.insert(.shape(box), into: &o)
        try PageObjectEditing.insert(.shape(line), into: &o)
        let turned = PageTurn.rotated(o, turns: 1, pageSize: size)
        let items = PageObjectEditing.drawable(turned).map(\.item)
        guard case .shape(let b)? = items.first(where: { PageObjectEditing.header(of: $0)?.id == "B" }),
              case .shape(let l)? = items.first(where: { PageObjectEditing.header(of: $0)?.id == "L" }),
              let (start, end) = Connectors.ends(l) else { Issue.record("missing shapes"); return }
        #expect(l.header.rotation == 0)
        let attach = Connectors.point([1, 0.5], frame: b.header.frame, rotation: b.header.rotation)
        #expect(hypot(start.x - attach.x, start.y - attach.y) < 1e-6)
        let t = PageTurn.transform(turns: 1, pageSize: size)
        let want = CGPoint(x: 120, y: 90).applying(t)
        #expect(hypot(end.x - want.x, end.y - want.y) < 1e-6)
    }
}
