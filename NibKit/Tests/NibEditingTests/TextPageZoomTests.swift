import CoreGraphics
import Testing
@testable import NibEditing

@Suite struct TextPageZoomTests {
    // A4 paper (595 pt) plus a 24 pt desk each side.
    let fit: CGFloat = 643

    @Test func defaultIsTodaysFit() {
        let wide = TextPageZoom(host: CGSize(width: 1000, height: 700), fitWidth: fit, zoom: 1)
        #expect(wide.scale == 1)
        #expect(wide.textSize.width == 1000)
        #expect(wide.maxOffsetX == 0)
        let narrow = TextPageZoom(host: CGSize(width: 500, height: 700), fitWidth: fit, zoom: 1)
        #expect(abs(narrow.scale - 500 / fit) < 1e-9)
        #expect(abs(narrow.textSize.width - fit) < 1e-9)
        #expect(narrow.maxOffsetX < 1e-9)
    }

    @Test func zoomedInOverflowsSidewaysWithTheTextViewAtLeastThePaper() {
        let z = TextPageZoom(host: CGSize(width: 800, height: 600), fitWidth: fit, zoom: 2)
        #expect(z.scale == 2)
        #expect(z.textSize.width == fit)  // never narrower than the paper and the desk
        #expect(z.contentWidth == fit * 2)
        #expect(z.textMinX == 0)
        #expect(z.maxOffsetX == fit * 2 - 800)
        #expect(abs(z.textSize.height - 300) < 1e-9)
    }

    @Test func zoomIsClampedToTheScaleLimits() {
        let big = TextPageZoom(host: CGSize(width: 800, height: 600), fitWidth: fit, zoom: 50)
        #expect(big.scale == TextPageZoom.maxScale)
        let small = TextPageZoom(host: CGSize(width: 400, height: 600), fitWidth: fit, zoom: 0.01)
        #expect(abs(small.scale - TextPageZoom.minScale) < 1e-9)
    }

    @Test func thePointUnderThePointerStays() {
        let host = CGSize(width: 900, height: 700)
        let pointer = CGPoint(x: 610, y: 333)
        var old = TextPageZoom(host: host, fitWidth: fit, zoom: 1.6)
        var x: CGFloat = 120, y: CGFloat = 2400
        for next in [2.2, 1.9, 2.8, 1.7] as [CGFloat] {
            let new = TextPageZoom(host: host, fitWidth: fit, zoom: next)
            func screen(_ z: TextPageZoom, _ ox: CGFloat, _ oy: CGFloat, textX: CGFloat, textY: CGFloat) -> CGPoint {
                CGPoint(x: z.textMinX + textX * z.scale - ox, y: (textY - oy) * z.scale)
            }
            // The text point under the pointer, in distance from the text view's centre.
            let tx = (pointer.x + x - old.textMinX) / old.scale - old.textSize.width / 2
            let ty = y + pointer.y / old.scale
            let o = new.offsets(keeping: pointer, from: old, offsetX: x, textOffsetY: y)
            let after = screen(new, o.x, o.textY, textX: tx + new.textSize.width / 2, textY: ty)
            #expect(abs(after.x - pointer.x) < 1e-6 && abs(after.y - pointer.y) < 1e-6)
            (old, x, y) = (new, o.x, o.textY)
        }
    }

    @Test func backToTheDefaultCentresAgain() {
        let host = CGSize(width: 900, height: 700)
        let zoomed = TextPageZoom(host: host, fitWidth: fit, zoom: 2)
        let back = TextPageZoom(host: host, fitWidth: fit, zoom: 1)
        let o = back.offsets(keeping: CGPoint(x: 800, y: 100), from: zoomed, offsetX: 300, textOffsetY: 900)
        #expect(o.x == 0)  // no overflow, nothing to scroll sideways
    }

    @Test func smartZoomGoesInAndBack() {
        let host = CGSize(width: 1200, height: 800)
        let fitZoom = TextPageZoom(host: host, fitWidth: fit, zoom: 1)
        let target = fitZoom.smartTarget(paperWidth: 595)
        #expect(target >= 1.5)
        #expect(abs(target - 1200 / 627) < 1e-9)
        let zoomed = TextPageZoom(host: host, fitWidth: fit, zoom: target)
        #expect(zoomed.smartTarget(paperWidth: 595) == 1)
        // A narrow area (paper already fills it): at least 1.5 times.
        let narrow = TextPageZoom(host: CGSize(width: 500, height: 800), fitWidth: fit, zoom: 1)
        #expect(narrow.smartTarget(paperWidth: 595) == 1.5)
    }
}
