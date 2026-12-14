import CoreGraphics
import Testing
import NibEditing

/// The hover rule set's geometry (`HoverShape`): highlights follow the control and stay inside its container.
@Suite struct HoverShapeTests {
    /// The Mac title row's tab cell (DocumentTabBar `TabCell`): 36 pt tall, the pill inset 2 pt at the sides and 4 pt
    /// at the top and bottom (`MacTitleBar.segmentInsetY`), the close button a 40 x 42 target flush right and centred.
    let cell = CGRect(x: 0, y: 0, width: 226, height: 36)
    var pill: CGRect { cell.insetBy(dx: 2, dy: 4) }
    var closeTarget: CGRect { CGRect(x: cell.maxX - 40, y: (cell.height - 42) / 2, width: 40, height: 42) }

    @Test func closeCircleStaysInsideThePill() {
        let local = HoverShape.circle(diameter: HoverShape.Size.closeCircle)
            .frame(in: CGRect(origin: .zero, size: closeTarget.size))
        let inCell = local.offsetBy(dx: closeTarget.minX, dy: closeTarget.minY)
        #expect(HoverShape.fits(inCell, in: pill))
        #expect(inCell.width == 18 && inCell.height == 18)
        #expect(HoverShape.circle(diameter: 18).corner(for: inCell) == 9)
    }

    /// The close button's highlight was its whole 40 x 42 target, taller than the
    /// tab and outside the pill.
    @Test func oldCloseHighlightLeftThePill() {
        let local = HoverShape.bounds(corner: 10).frame(in: CGRect(origin: .zero, size: closeTarget.size))
        let inCell = local.offsetBy(dx: closeTarget.minX, dy: closeTarget.minY)
        #expect(!HoverShape.fits(inCell, in: pill))
        #expect(!HoverShape.fits(inCell, in: cell))
    }

    /// Home: a 60 x 36 button whose glyph sits 8.5 pt right of centre (its leading content inset); the highlight is a
    /// 28 pt square on the glyph, as tall as the open tab's pill and on the same band.
    @Test func homeHighlightCentresOnTheGlyph() {
        let home = CGRect(x: 0, y: 0, width: 60, height: 36)
        let glyph = CGPoint(x: 8.5 + (60 - 8.5) / 2, y: 18)
        let side = HoverShape.Size.tabRowIcon
        let f = HoverShape.centered(width: side, height: side, corner: HoverShape.Size.iconCorner).frame(in: home, glyphCenter: glyph)
        #expect(f.midX == glyph.x && f.midY == glyph.y)
        #expect(HoverShape.fits(f, in: home))
        #expect(f.minY == pill.minY && f.maxY == pill.maxY)
    }

    @Test func boundsKeepsTheOldInsetAndOutset() {
        let b = CGRect(x: 0, y: 0, width: 100, height: 30)
        #expect(HoverShape.bounds(corner: 6, outset: 8).frame(in: b) == CGRect(x: -8, y: 0, width: 116, height: 30))
        #expect(HoverShape.bounds(corner: 10, inset: 3.5).frame(in: b) == b.insetBy(dx: 3.5, dy: 3.5))
    }

    /// A tool's hover is the 36 pt tile its selection sits on (EditorChrome `tileInsets`), not its 46 x 44 button.
    @Test func toolHoverIsTheSelectionTile() {
        let button = CGRect(x: 0, y: 0, width: 46, height: 44)
        let side = HoverShape.Size.toolTile
        let f = HoverShape.inset(dx: (46 - side) / 2, dy: 4, corner: 10).frame(in: button)
        #expect(f == CGRect(x: 5, y: 4, width: 36, height: 36))
    }

    @Test func capsuleRoundsItsEnds() {
        let b = CGRect(x: 0, y: 0, width: 120, height: 49.5)
        let shape = HoverShape.capsule()
        #expect(shape.corner(for: shape.frame(in: b)) == 24.75)
    }

    @Test func fadesOutSlowerThanIn() {
        #expect(HoverShape.fadeIn < HoverShape.fadeOut)
        #expect(HoverShape.fadeOut <= 0.2)
    }
}
