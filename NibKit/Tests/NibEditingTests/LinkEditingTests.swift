import CoreGraphics
import Foundation
import Testing
import NibFormat
@testable import NibEditing

/// Import phase 4a: link areas made from a selection, retargeted, hit, moved and turned with the page.
@Suite struct LinkEditingTests {
    let target = TextLink(kind: .url, url: "https://example.com")

    @Test func addLinkOverASelectionGoesOnTopAndHits() throws {
        var o = PageObjects.empty(pageId: PageID("P1"))
        let link = LinkEditing.make(over: CGRect(x: 100, y: 100, width: 2, height: 80), target: target)
        // A thin selection still makes a tappable box: 24 pt wide at least, 4 pt margin around the rest.
        #expect(link.header.frame.w == 24 && link.header.frame.h == 88)
        try LinkEditing.insert(link, into: &o)
        #expect(o.formatVersion == 3)
        let ink = try #require(o.layers[0].inkItem)
        #expect(FractionalIndex.precedes(ink.z, o.layers[0].items.last!.z))
        #expect(LinkEditing.hit(o, at: CGPoint(x: 101, y: 150))?.header.id == link.header.id)
        #expect(LinkEditing.hit(o, at: CGPoint(x: 300, y: 150)) == nil)
        #expect(PageObjectEditing.lassoObjects(o).first?.kind == .link)

        let page = TextLink(kind: .page, pageId: PageID("P9"))
        #expect(LinkEditing.retarget([link.header.id], to: page, in: &o))
        #expect(LinkEditing.links(in: o).first?.target == page)
        #expect(!LinkEditing.retarget([link.header.id], to: page, in: &o))
    }

    @Test func linksStayUprightWhenTurnedOrRotated() {
        let link = PageItem.link(LinkObject(header: ObjectHeader(z: "a1", frame: Rect(x: 10, y: 20, w: 100, h: 40)),
                                            target: target))
        // A quarter turn of the selection: the box's bounds, no rotation of its own.
        let c = CGPoint(x: 60, y: 40)
        let t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: .pi / 2).translatedBy(x: -c.x, y: -c.y)
        guard case .link(let turned) = SelectionTransform.apply(t, to: link) else { Issue.record("not a link"); return }
        #expect(turned.header.rotation == 0)
        #expect(abs(turned.header.frame.w - 40) < 0.01 && abs(turned.header.frame.h - 100) < 0.01)

        // Rotations off the right angles move the box without growing it.
        var item = link
        for _ in 0..<12 {
            let small = CGAffineTransform(translationX: 300, y: 300).rotated(by: .pi / 6).translatedBy(x: -300, y: -300)
            item = SelectionTransform.apply(small, to: item)
        }
        guard case .link(let spun) = item else { Issue.record("not a link"); return }
        let s = spun.header.frame
        // Twelve turns of 30 degrees are a full turn: same size, same place.
        #expect(abs(s.w - 100) < 0.05 && abs(s.h - 40) < 0.05 && abs(s.x - 10) < 0.05 && abs(s.y - 20) < 0.05)
        guard case .link(let once) = SelectionTransform.apply(
            CGAffineTransform(translationX: 60, y: 40).rotated(by: .pi / 9).translatedBy(x: -60, y: -40), to: link)
        else { Issue.record("not a link"); return }
        #expect(abs(once.header.frame.w - 100) < 0.01 && abs(once.header.frame.h - 40) < 0.01)

        var o = PageObjects.empty(pageId: PageID("P1"))
        o.layers[0].items.append(link)
        let page = PageTurn.rotated(o, turns: 1, pageSize: Size(w: 600, h: 800))
        guard case .link(let r) = page.layers[0].items[1] else { Issue.record("not a link"); return }
        // (x, y) -> (800 - y, x): the box 10...110 x 20...60 becomes 740...780 x 10...110.
        #expect(r.header.frame == Rect(x: 740, y: 10, w: 40, h: 100) && r.header.rotation == 0)
    }

    /// A host and port is a website, not a scheme.
    @Test func typedURLsGetASchemeOnlyWhenTheyHaveNone() {
        #expect(LinkEditing.urlText("host:8080") == "https://host:8080")
        #expect(LinkEditing.urlText(" localhost:3000/a ") == "https://localhost:3000/a")
        #expect(LinkEditing.urlText("example.com") == "https://example.com")
        #expect(LinkEditing.urlText("https://example.com") == "https://example.com")
        #expect(LinkEditing.urlText("HTTP://example.com:80") == "HTTP://example.com:80")
        #expect(LinkEditing.urlText("mailto:a@example.com") == "mailto:a@example.com")
        // Other schemes stay as typed, so the sheet refuses them instead of turning them into a website.
        #expect(LinkEditing.urlText("javascript:alert(1)") == "javascript:alert(1)")
        #expect(LinkEditing.urlText("   ") == nil)
        #expect(TextLink(kind: .url, url: LinkEditing.urlText("host:8080")).webURL != nil)
    }

    @Test func copiedPagesGetNewLinkIdsAndDeleteSpecificItemsLeavesLinks() {
        var o = PageObjects.empty(pageId: PageID("P1"))
        o.layers[0].items.append(.link(LinkObject(header: ObjectHeader(id: "L", z: "a1", frame: Rect(x: 0, y: 0, w: 30, h: 30)),
                                                  target: target)))
        let copy = PageObjectEditing.copy(o, to: PageID("P2"))
        #expect(copy.layers[0].items[1].id != "L" && copy.layers[0].items[1].type == "link")
        var cleared = o
        #expect(!PageItemCategory.remove(Set(PageItemCategory.allCases), from: &cleared))
    }
}
