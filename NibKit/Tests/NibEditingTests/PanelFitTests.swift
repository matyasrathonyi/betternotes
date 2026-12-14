import CoreGraphics
import Testing
import NibEditing

/// A crash: the panel's fit and its shrink to the room under its button must land on one height.
@Suite struct PanelFitTests {
    /// The crash: the More button measured 1186 pt down a 1194 pt window, room -10. The page opened with -10 as its
    /// largest height and the fit and the shrink fought over -10 and 60.
    @Test func negativeRoomKeepsTheMinimumAndNeedsNoShrink() {
        let page = PanelFit.maxHeight(page: 760, room: -10)
        #expect(page == PanelFit.minimumHeight)
        let h = PanelFit.height(content: 700, maxHeight: page, room: -10, cap: nil)
        #expect(h == PanelFit.minimumHeight)
        #expect(PanelFit.shrinkTarget(height: h, room: -10) == nil)
    }

    /// Whatever the room, content and learned cap, the fitted height is one the shrink leaves alone, and fitting
    /// again at that height gives the same height (one pass, no flip).
    @Test func fitAndShrinkAgreeEverywhere() {
        let rooms: [CGFloat] = stride(from: -200, through: 900, by: 7.25).map { $0 }
        let contents: [CGFloat] = [0, 44.2, 119.6, 120, 120.4, 333.5, 612.01, 700, 1200]
        let caps: [CGFloat?] = [nil, 121, 300, 500.5]
        for room in rooms {
            for pageMax in [CGFloat(760), 270] {
                let maxHeight = PanelFit.maxHeight(page: pageMax, room: room)
                #expect(maxHeight >= min(pageMax, PanelFit.minimumHeight))
                for content in contents {
                    for cap in caps {
                        let h = PanelFit.height(content: content, maxHeight: maxHeight, room: room, cap: cap)
                        #expect(h >= PanelFit.minimumHeight, "room \(room) content \(content)")
                        #expect(PanelFit.shrinkTarget(height: h, room: room) == nil, "room \(room) content \(content) h \(h)")
                        #expect(PanelFit.height(content: h, maxHeight: maxHeight, room: room, cap: cap) == h)
                    }
                }
            }
        }
    }

    /// With room enough, the rules are unchanged: the content in whole points, the room floored.
    @Test func ordinaryRoomUnchanged() {
        #expect(PanelFit.height(content: 612.2, maxHeight: 760, room: 700.8, cap: nil) == 613)
        #expect(PanelFit.height(content: 900, maxHeight: 760, room: 700.8, cap: nil) == 700)
        #expect(PanelFit.height(content: 900, maxHeight: 760, room: 700.8, cap: 650) == 650)
        #expect(PanelFit.height(content: 80, maxHeight: 760, room: 700, cap: nil) == 120)
        #expect(PanelFit.maxHeight(page: 760, room: 512.6) == 512.6)
        #expect(PanelFit.shrinkTarget(height: 760, room: 700.8) == 700)
        #expect(PanelFit.shrinkTarget(height: 700.4, room: 700.8) == nil)
    }
}
