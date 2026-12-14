import CoreGraphics
import Foundation
import Testing
@testable import NibEditing

@Suite struct PointerMenuModelTests {
    typealias E = PointerMenuLevel.Entry

    /// Write | Notebook, Whiteboard, (dimmed) Camera | separator | Bring In | Import, Open Recent >
    static let entries: [E] = [
        E(.header, title: "Write"), E(.row, title: "Notebook"), E(.row, title: "Whiteboard"),
        E(.row, title: "Camera", enabled: false), E(.separator), E(.header, title: "Bring In"),
        E(.row, title: "Import from Files"), E(.submenu, title: "Open Recent"),
    ]

    @Test func arrowsSkipHeadersSeparatorsAndDimmedRowsAndWrap() {
        var m = PointerMenuLevel(entries: Self.entries)
        #expect(m.selected == nil)
        m.move(1); #expect(m.selected == 1)
        m.move(1); #expect(m.selected == 2)
        m.move(1); #expect(m.selected == 6)   // Camera (dimmed), separator and header skipped
        m.move(1); #expect(m.selected == 7)
        m.move(1); #expect(m.selected == 1)   // wraps
        m.move(-1); #expect(m.selected == 7)
        var up = PointerMenuLevel(entries: Self.entries)
        up.move(-1); #expect(up.selected == 7)
    }

    @Test func homeEndAndHover() {
        var m = PointerMenuLevel(entries: Self.entries)
        m.last(); #expect(m.selected == 7)
        m.first(); #expect(m.selected == 1)
        m.hover(2); #expect(m.selected == 2)
        m.hover(3); #expect(m.selected == nil)   // dimmed row: nothing selected, a click there does nothing
        m.hover(6); #expect(m.selected == 6)
        m.hover(0); #expect(m.selected == nil)   // header
        m.hover(nil); #expect(m.selected == nil)
        m.select(2); m.select(4); #expect(m.selected == 2)   // a separator cannot be selected
    }

    @Test func typeSelectFindsTheFirstMatchingRowIgnoringCaseAndAccents() {
        var m = PointerMenuLevel(entries: Self.entries)
        let a = m.typeSelect("w"); #expect(a); #expect(m.selected == 2)
        let b = m.typeSelect("IMP"); #expect(b); #expect(m.selected == 6)
        let c = m.typeSelect("c"); #expect(!c); #expect(m.selected == 6)   // Camera is dimmed
        let d = m.typeSelect("write"); #expect(!d); #expect(m.selected == 6)   // headers are not rows
        let e = m.typeSelect("ó"); #expect(e); #expect(m.selected == 7)   // accents folded: "Open Recent"
        var buffer = TypeSelectBuffer()
        #expect(buffer.add("n", at: 10) == "n")
        #expect(buffer.add("o", at: 10.5) == "no")
        #expect(buffer.add("w", at: 12) == "w")   // more than a second later starts again
    }

    @Test func belowFlipsAboveAndScrollsWhenNeitherFits() {
        let window = CGRect(x: 8, y: 8, width: 1000, height: 600)
        let button = CGRect(x: 900, y: 40, width: 90, height: 36)
        // Below the button, kept inside the right edge.
        let f = PointerMenuPlacement.below(anchor: button, size: CGSize(width: 240, height: 300), in: window)
        #expect(f.minY == button.maxY + 4)
        #expect(f.maxX <= window.maxX)
        #expect(f.height == 300)
        // A button near the bottom: the menu goes above it.
        let low = CGRect(x: 100, y: 540, width: 90, height: 36)
        let up = PointerMenuPlacement.below(anchor: low, size: CGSize(width: 240, height: 300), in: window)
        #expect(up.maxY == low.minY - 4)
        #expect(up.minY >= window.minY)
        // Taller than either side: the larger side, cut to fit (the menu scrolls).
        let tall = PointerMenuPlacement.below(anchor: button, size: CGSize(width: 240, height: 2000), in: window)
        #expect(tall.minY == button.maxY + 4)
        #expect(tall.maxY == window.maxY)
    }

    @Test func contextMenuFlipsLeftAndMovesUp() {
        let window = CGRect(x: 0, y: 0, width: 800, height: 600)
        let size = CGSize(width: 220, height: 200)
        let f = PointerMenuPlacement.atPoint(CGPoint(x: 100, y: 100), size: size, in: window)
        #expect(f.origin == CGPoint(x: 100, y: 100))
        let right = PointerMenuPlacement.atPoint(CGPoint(x: 700, y: 100), size: size, in: window)
        #expect(right.maxX == 700)
        let bottom = PointerMenuPlacement.atPoint(CGPoint(x: 100, y: 550), size: size, in: window)
        #expect(bottom.maxY == window.maxY)
        let huge = PointerMenuPlacement.atPoint(CGPoint(x: 100, y: 300), size: CGSize(width: 220, height: 900), in: window)
        #expect(huge.minY == 0)
        #expect(huge.height == 600)
        for r in [f, right, bottom, huge] { #expect(window.contains(r)) }
    }

    @Test func submenuOpensRightThenLeft() {
        let window = CGRect(x: 0, y: 0, width: 800, height: 600)
        let parent = CGRect(x: 100, y: 100, width: 200, height: 300)
        let row = CGRect(x: 106, y: 160, width: 188, height: 30)
        let size = CGSize(width: 180, height: 120)
        let r = PointerMenuPlacement.submenu(row: row, parent: parent, size: size, in: window, inset: 6)
        #expect(r.minX == parent.maxX - 2)
        #expect(r.minY == row.minY - 6)
        let farRight = CGRect(x: 560, y: 100, width: 200, height: 300)
        let l = PointerMenuPlacement.submenu(row: row, parent: farRight, size: size, in: window, inset: 6)
        #expect(l.maxX == farRight.minX + 2)
        let lowRow = CGRect(x: 106, y: 560, width: 188, height: 30)
        let b = PointerMenuPlacement.submenu(row: lowRow, parent: parent, size: size, in: window, inset: 6)
        #expect(b.maxY == window.maxY)
    }

    @Test func pressDragReleasePicksAClickKeepsTheMenuOpen() {
        #expect(PointerMenuRelease.outcome(overRow: true, travelled: 40, held: 0.2) == .pick)
        #expect(PointerMenuRelease.outcome(overRow: true, travelled: 0, held: 0.6) == .pick)
        #expect(PointerMenuRelease.outcome(overRow: false, travelled: 1, held: 0.1) == .stayOpen)
        #expect(PointerMenuRelease.outcome(overRow: false, travelled: 60, held: 0.3) == .close)
        #expect(PointerMenuRelease.outcome(overRow: true, travelled: 2, held: 0.1) == .stayOpen)
    }

    @Test func oneSwitchBringsTheSystemMenusBack() {
        #expect(PointerMenuChoice.usesOwnMenus(style: .pointer, arguments: []))
        #expect(!PointerMenuChoice.usesOwnMenus(style: .touch, arguments: []))
        #expect(!PointerMenuChoice.usesOwnMenus(style: .pointer, arguments: ["-NibMacNativeMenus", "YES"]))
        #expect(PointerMenuChoice.usesOwnMenus(style: .pointer, arguments: ["-NibMacNativeMenus", "NO"]))
        #expect(!PointerMenuChoice.usesOwnMenus(style: .touch, arguments: ["-NibMacNativeMenus", "NO"]))
    }

    @Test func menuRowsArePointerSizedNotTouchSized() {
        let m = MenuMetrics.pointerMenu
        // 23 Mac points: a little roomier than macOS's 22, far from a 44 pt touch row.
        #expect(abs(m.rowHeight * 0.77 - 23) < 0.5)
        #expect(m.rowHeight < MenuMetrics.touch.rowHeight * 0.75)
        #expect(m.selectionCorner == m.corner - m.inset)
    }
}

@Suite struct PanelDensityTests {
    @Test func denseOnTheMacUnlessAskedForTouch() {
        let mac = InputStyle.pointer, pad = InputStyle.touch
        #expect(PanelDensityChoice.isDense(style: mac, arguments: []))
        #expect(!PanelDensityChoice.isDense(style: mac, arguments: ["-NibMacTouchPanels", "YES"]))
        #expect(PanelDensityChoice.isDense(style: mac, arguments: ["-NibMacTouchPanels", "NO"]))
        #expect(!PanelDensityChoice.isDense(style: pad, arguments: []))
    }

    /// The iPad keeps the approved panel's numbers.
    @Test func touchIsTheApprovedPanel() {
        let t = PanelDensityMetrics.touch
        #expect(t.rowHeight == 44 && t.tileHeight == 62 && t.inset == 12 && t.tight == 6 && t.lead == 14)
        #expect(t.titleLead == 46 && t.labelLead == 18 && t.sectionGap == 33 && t.firstLabelBlock == 35)
        #expect(t.cardRadius == 22 && t.controlRadius == 10 && t.width == 340)
        #expect(t.scaled(50) == 50)
    }

    /// The Mac's rows sit in the menus' range (22 to 26 Mac points), the corners nest, the type stays.
    @Test func pointerIsMenuDensity() {
        let p = PanelDensityMetrics.pointer
        #expect((22...26).contains(p.rowHeight * 0.77))
        #expect(p.cardRadius == p.panelRadius - p.inset && p.controlRadius == p.cardRadius - p.inset && p.controlRadius > 0)
        #expect(p.titlePoint == PanelDensityMetrics.touch.titlePoint)
        #expect(p.buttonSize.height < p.rowHeight && p.fieldSize.height < p.rowHeight)
        #expect(31 * p.switchScale < p.rowHeight - 2 * p.rowPad)
        #expect(p.scaled(50) == 36 && p.scaled(55) == 40 && p.scaled(10, minimum: 8) == 8)
    }
}
