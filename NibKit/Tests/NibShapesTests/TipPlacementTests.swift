import CoreGraphics
import Testing
@testable import NibShapes

/// L1 onboarding rework: a tip card stays fully on screen in every layout and hangs from its control.
struct TipPlacementTests {
    let m = TipPlacement.Metrics.nib

    /// iPad 11 inch landscape and portrait, a narrow window (`-NibNarrowWindow`, Slide Over width) and an iPhone-size
    /// compact width.
    static let layouts: [(String, CGRect)] = [
        ("landscape", CGRect(x: 0, y: 0, width: 1210, height: 834)),
        ("portrait", CGRect(x: 0, y: 0, width: 834, height: 1210)),
        ("narrow", CGRect(x: 0, y: 0, width: 320, height: 834)),
        ("narrow-portrait", CGRect(x: 0, y: 0, width: 375, height: 667)),
    ]

    /// One-line hint, coach, illustrated tip, and an illustrated tip at the largest text size.
    static let cards: [CGSize] = [CGSize(width: 430, height: 44), CGSize(width: 320, height: 120),
                                  CGSize(width: 320, height: 300), CGSize(width: 320, height: 560)]

    private func inside(_ p: TipPlacement, _ bounds: CGRect) -> Bool {
        let area = bounds.insetBy(dx: m.margin - 0.5, dy: m.margin - 0.5)
        return area.contains(p.card)
    }

    @Test func everyCardStaysOnScreenForEveryAnchor() {
        for (name, bounds) in Self.layouts {
            for card in Self.cards {
                let w = TipPlacement.cardWidth(preferred: card.width, in: bounds)
                let size = CGSize(width: w, height: card.height)
                // A grid of 44 pt controls over the whole screen, edges and corners included.
                var x: CGFloat = 0
                while x <= bounds.maxX - 44 {
                    var y: CGFloat = 0
                    while y <= bounds.maxY - 44 {
                        let a = CGRect(x: x, y: y, width: 44, height: 44)
                        let p = TipPlacement.place(size: size, anchor: a, in: bounds, metrics: m)
                        #expect(inside(p, bounds), "\(name) \(card) at \(a): \(p.card)")
                        if p.arrowEdge != .none {
                            let length = p.arrowEdge == .top || p.arrowEdge == .bottom ? p.card.width : p.card.height
                            #expect(p.arrowOffset >= m.cornerRadius && p.arrowOffset <= length - m.cornerRadius,
                                    "\(name) arrow on a corner: \(p.arrowOffset) of \(length)")
                        }
                        y += 61
                    }
                    x += 53
                }
                let free = TipPlacement.place(size: size, anchor: nil, in: bounds, barsBottom: 120, metrics: m)
                #expect(inside(free, bounds), "\(name) \(card) unanchored: \(free.card)")
            }
        }
    }

    @Test func hangsUnderAToolbarButtonWithTheArrowOnIt() {
        let bounds = CGRect(x: 0, y: 0, width: 1210, height: 834)
        let tape = CGRect(x: 760, y: 97, width: 46, height: 45)
        let p = TipPlacement.place(size: CGSize(width: 380, height: 60), anchor: tape, in: bounds)
        #expect(p.arrowEdge == .top)
        #expect(p.arrowOnAnchor)
        #expect(p.card.minY == tape.maxY + m.arrowLength)
        #expect(abs(p.card.minX + p.arrowOffset - tape.midX) < 0.5)
        #expect(abs(p.card.midX - tape.midX) < 0.5, "centred under the control when there is room")
        let tip = p.arrowTip(length: m.arrowLength)!
        #expect(abs(tip.y - tape.maxY) < 0.5)
    }

    @Test func slidesAlongTheEdgeNearACorner() {
        let bounds = CGRect(x: 0, y: 0, width: 1210, height: 834)
        let search = CGRect(x: 46, y: 44, width: 44, height: 44)
        let p = TipPlacement.place(size: CGSize(width: 320, height: 200), anchor: search, in: bounds)
        #expect(p.arrowEdge == .top)
        #expect(p.card.minX == m.margin)
        #expect(p.arrowOnAnchor)
        let right = CGRect(x: 1210 - 50, y: 44, width: 44, height: 44)
        let q = TipPlacement.place(size: CGSize(width: 320, height: 200), anchor: right, in: bounds)
        #expect(q.card.maxX == 1210 - m.margin)
        #expect(q.arrowEdge == .top)
    }

    @Test func flipsOverAControlNearTheBottom() {
        let bounds = CGRect(x: 0, y: 0, width: 834, height: 1210)
        let bottomBar = CGRect(x: 400, y: 1150, width: 44, height: 44)
        let p = TipPlacement.place(size: CGSize(width: 320, height: 200), anchor: bottomBar, in: bounds)
        #expect(p.arrowEdge == .bottom)
        #expect(p.card.maxY == bottomBar.minY - m.arrowLength)
        #expect(p.arrowOnAnchor)
    }

    @Test func goesBesideWhenNeitherUnderNorOverFits() {
        // A stroke in the middle of a short window: a tall card has no room under or over it.
        let bounds = CGRect(x: 0, y: 0, width: 1210, height: 600)
        let stroke = CGRect(x: 300, y: 250, width: 100, height: 100)
        let p = TipPlacement.place(size: CGSize(width: 320, height: 300), anchor: stroke, in: bounds)
        #expect(p.arrowEdge == .left)
        #expect(p.card.minX == stroke.maxX + m.arrowLength)
        #expect(p.arrowOnAnchor)
    }

    @Test func keepsClearOfTheKeyboardWhenItCan() {
        let bounds = CGRect(x: 0, y: 0, width: 1210, height: 834)
        let bar = CGRect(x: 500, y: 400, width: 44, height: 44)
        let keyboard = CGRect(x: 0, y: 520, width: 1210, height: 314)
        let p = TipPlacement.place(size: CGSize(width: 320, height: 120), anchor: bar, in: bounds, avoiding: [keyboard])
        #expect(!p.card.intersects(keyboard))
        #expect(p.arrowEdge == .bottom)
    }

    @Test func unanchoredHangsFromTheBarsAtTheTopCentre() {
        for (name, bounds) in Self.layouts {
            let w = TipPlacement.cardWidth(preferred: 430, in: bounds)
            let p = TipPlacement.place(size: CGSize(width: w, height: 44), anchor: nil, in: bounds, barsBottom: 140)
            #expect(p.arrowEdge == .none, "\(name)")
            #expect(p.card.minY == 140 + m.barGap, "\(name)")
            #expect(abs(p.card.midX - bounds.midX) < 0.5, "\(name)")
        }
    }

    @Test func aCardTooTallForThePlaceStaysOnScreenOverItsControl() {
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 500)
        let a = CGRect(x: 140, y: 200, width: 44, height: 44)
        let p = TipPlacement.place(size: CGSize(width: 296, height: 470), anchor: a, in: bounds)
        #expect(inside(p, bounds))
    }

    @Test func prefersOverTheControlWhenAsked() {
        let bounds = CGRect(x: 0, y: 0, width: 1210, height: 834)
        let highlighter = CGRect(x: 500, y: 400, width: 44, height: 44)
        let p = TipPlacement.place(size: CGSize(width: 320, height: 120), anchor: highlighter, in: bounds, preferAbove: true)
        #expect(p.arrowEdge == .bottom)
        #expect(p.card.maxY == highlighter.minY - m.arrowLength)
        // No room over it: under it instead.
        let high = CGRect(x: 500, y: 60, width: 44, height: 44)
        let q = TipPlacement.place(size: CGSize(width: 320, height: 120), anchor: high, in: bounds, preferAbove: true)
        #expect(q.arrowEdge == .top)
    }

    @Test func widthNeverExceedsTheArea() {
        #expect(TipPlacement.cardWidth(preferred: 430, in: CGRect(x: 0, y: 0, width: 320, height: 600)) == 296)
        #expect(TipPlacement.cardWidth(preferred: 900, in: CGRect(x: 0, y: 0, width: 1210, height: 600)) == m.maxWidth)
    }
}
