import CoreGraphics
import Foundation
import Testing
import NibEditing

@Suite struct ZoomBoxTests {
    let page = CGSize(width: 455, height: 588)

    func box(x: CGFloat = 100, y: CGFloat = 100, w: CGFloat = 160) -> ZoomBox {
        ZoomBox(pageSize: page, frame: CGRect(x: x, y: y, width: w, height: 33))
    }

    @Test func autoAdvanceMovesTheBoxSoTheInkSitsAtItsLeft() {
        var b = box()
        // Ink ending in the left three quarters: no move.
        let r1 = b.advance(afterStrokeEndingAt: 200)
        #expect(!r1)
        #expect(b.frame.minX == 100)
        // Ink ending in the right quarter: the box moves on.
        let r2 = b.advance(afterStrokeEndingAt: 240)
        #expect(r2)
        #expect(abs(b.frame.minX - (240 - 160 * ZoomBox.advanceLead)) < 0.001)
        #expect(b.frame.minY == 100)
    }

    @Test func advancingPastTheRightMarginStartsANewLine() {
        var b = box(x: 270)
        let r3 = b.advance(afterStrokeEndingAt: 425)
        #expect(r3)
        #expect(b.frame.minX == b.leftMargin)
        #expect(b.frame.minY == 133)
    }

    @Test func returnHeightDecidesHowFarANewLineGoes() {
        var b = box()
        b.returnHeight = 29.33
        b.newLine()
        #expect(abs(b.frame.minY - 129.33) < 0.001)
        #expect(b.frame.minX == b.leftMargin)
    }

    @Test func arrowsStayBetweenTheMargins() {
        var b = box(x: 30)
        b.moveRight()
        #expect(b.frame.minX == 30 + 160 * ZoomBox.arrowStep)
        b.moveRight()
        b.moveRight()
        #expect(abs(b.frame.maxX - b.rightLimit) < 0.001) // stops at the right margin
        b.moveRight() // at the right limit: new line
        #expect(b.frame.minX == b.leftMargin)
        #expect(b.frame.minY == 133)
        b.moveLeft() // at the left margin: end of the previous line
        #expect(b.frame.minY == 100)
        #expect(abs(b.frame.maxX - b.rightLimit) < 0.001)
    }

    @Test func indentMovesTheMarginAndTheBox() {
        var b = box(x: 24)
        b.indent()
        #expect(abs(b.leftMargin - 64) < 0.001)
        #expect(abs(b.frame.minX - 64) < 0.001)
        b.outdent()
        #expect(abs(b.leftMargin - 24) < 0.001)
        #expect(abs(b.frame.minX - 24) < 0.001)
        b.outdent()
        #expect(b.leftMargin == 0)
    }

    @Test func boxStaysOnThePage() {
        var b = box()
        b.move(to: CGPoint(x: -50, y: 900))
        #expect(b.frame.minX == 0)
        #expect(b.frame.maxY == page.height)
        b.resize(width: 9999, aspect: 0.2)
        #expect(b.frame.width == page.width)
        b.resize(width: 1, aspect: 0.2)
        #expect(b.frame.width == ZoomBox.minWidth)
    }

    /// The box opens at a share of the page width (0.36), not a screen size.
    @Test func defaultBoxIsAShareOfThePage() {
        #expect(abs(ZoomBox.defaultWidth(pageWidth: 612) - 612 * 0.360) < 0.001)
        // Zoomed far in: at most 60 % of the page part on screen.
        #expect(abs(ZoomBox.defaultWidth(pageWidth: 612, visibleWidth: 200) - 120) < 0.001)
        #expect(ZoomBox.defaultWidth(pageWidth: 30) == ZoomBox.minWidth)
    }

    @Test func longPressZoomOpensAroundThePoint() {
        let b = ZoomBox.around(CGPoint(x: 200, y: 300), pageSize: page, width: 160, aspect: 0.2)
        #expect(b.frame.contains(CGPoint(x: 200, y: 300)))
        #expect(abs(b.frame.height - 32) < 0.001)
    }
}

@Suite struct RulerGeometryTests {
    @Test func flatRulerSnapsToTheNearerEdge() {
        let r = RulerGeometry(center: CGPoint(x: 600, y: 400))
        #expect(r.snapEdge(for: CGPoint(x: 100, y: 380)) == .top)
        #expect(r.snapEdge(for: CGPoint(x: 100, y: 470)) == .bottom)
        #expect(r.snapEdge(for: CGPoint(x: 100, y: 400 + 64 + 27)) == .bottom)
        #expect(r.snapEdge(for: CGPoint(x: 100, y: 400 + 64 + 40)) == nil)
        let p = r.project(CGPoint(x: 250, y: 470), onto: .bottom)
        #expect(abs(p.x - 250) < 0.001 && abs(p.y - 464) < 0.001)
        let q = r.project(CGPoint(x: 250, y: 330), onto: .top, inset: 2)
        #expect(abs(q.y - 334) < 0.001)
    }

    @Test func rotatedRulerRisesToTheRight() {
        let r = RulerGeometry(center: .zero, angle: 30)
        #expect(r.direction.dy < 0)
        let p = r.project(CGPoint(x: 100, y: 0), onto: .top)
        // On the top edge: 64 pt from the centre line, on the upper side.
        #expect(abs(r.offset(of: p) + 64) < 0.001)
        #expect(abs(r.along(p) - r.along(CGPoint(x: 100, y: 0))) < 0.001)
    }

    /// The dial reads 178, 169, 160, 155 while tilting clockwise.
    @Test func dialAngleCountsAsSpecified() {
        #expect(RulerGeometry(center: .zero, angle: 0).displayAngle == 0)
        #expect(RulerGeometry(center: .zero, angle: -25).displayAngle == 155)
        #expect(RulerGeometry(center: .zero, angle: -2).displayAngle == 178)
        #expect(RulerGeometry(center: .zero, angle: 30).displayAngle == 30)
        #expect(RulerGeometry(center: .zero, angle: 180).displayAngle == 0)
        #expect(RulerGeometry(center: .zero, angle: -190).displayAngle == 170)
    }

    /// The turn goes around the fingers' midpoint, so the point under them stays put.
    @Test func turnsAroundTheFingers() {
        let start = RulerGeometry(center: CGPoint(x: 100, y: 0))
        let g = RulerGeometry.turned(start, by: 90, around: .zero)
        #expect(abs(g.angle - 90) < 0.001)
        // Counterclockwise on screen: the centre right of the pivot ends up above it.
        #expect(abs(g.center.x) < 0.001 && abs(g.center.y + 100) < 0.001)
        let moved = RulerGeometry.turned(start, by: 0, around: .zero, translation: CGVector(dx: 5, dy: 7))
        #expect(moved.center == CGPoint(x: 105, y: 7))
    }

    @Test func unitsAndTicks() {
        // A Letter page 490 pt wide (zoom 490 / 612): 30.566 pt per cm on screen.
        #expect(abs(RulerGeometry.pointsPerUnit(.centimeters, zoom: 490 / 612) - 30.566) < 0.03)
        #expect(RulerGeometry.tickClass(0, units: .centimeters) == 0)
        #expect(RulerGeometry.tickClass(2, units: .centimeters) == 1)
        #expect(RulerGeometry.tickClass(3, units: .centimeters) == 2)
        #expect(RulerGeometry.tickClass(4, units: .inches) == 2)
        #expect(RulerGeometry.tickClass(3, units: .inches) == 3)
        #expect(RulerGeometry.tickClass(-8, units: .inches) == 1)
    }

    @Test func typedAngles() {
        #expect(RulerGeometry.parseAngle("30") == 30)
        #expect(RulerGeometry.parseAngle(" 45° ") == 45)
        #expect(RulerGeometry.parseAngle("370") == 10)
        #expect(RulerGeometry.parseAngle("270") == -90)
        #expect(RulerGeometry.parseAngle("12,5") == 12.5)
        #expect(RulerGeometry.parseAngle("angle") == nil)
        #expect(RulerGeometry.snappedRotation(44) == 45)
        #expect(RulerGeometry.snappedRotation(40) == 40)
    }
}

@Suite struct TimeKeeperClockTests {
    @Test func timerCountsDownAndAddsMinutes() {
        var c = TimeKeeperClock(duration: 300)
        #expect(TimeKeeperClock.format(c.display(at: 0)) == "05:00")
        c.start(at: 10)
        #expect(c.display(at: 70) == 240)
        c.addMinute()
        #expect(c.display(at: 70) == 300)
        c.pause(at: 70)
        #expect(c.display(at: 1000) == 300)
        c.start(at: 1000)
        #expect(!c.isFinished(at: 1299))
        #expect(c.isFinished(at: 1300))
        let r4 = c.finish(at: 1300)
        #expect(r4 == .focus)
        #expect(!c.isRunning)
        #expect(c.display(at: 1300) == 300)
    }

    @Test func breakFollowsTheTimerUnlessSkipped() {
        var c = TimeKeeperClock(duration: 60, breakDuration: 30)
        c.start(at: 0)
        let r5 = c.finish(at: 60)
        #expect(r5 == .focus)
        #expect(c.phase == .rest && c.isRunning)
        #expect(c.display(at: 70) == 20)
        let r6 = c.finish(at: 90)
        #expect(r6 == .rest)
        #expect(c.phase == .focus && !c.isRunning)

        var s = TimeKeeperClock(duration: 60, breakDuration: 30, skipBreak: true)
        s.start(at: 0)
        s.finish(at: 60)
        #expect(s.phase == .focus && !s.isRunning)
    }

    @Test func stopwatchLaps() {
        var c = TimeKeeperClock(mode: .stopwatch)
        c.start(at: 0)
        c.lap(at: 12.5)
        c.lap(at: 20)
        #expect(c.laps == [12.5, 7.5])
        c.addMinute()
        #expect(c.display(at: 30) == 30)
        #expect(TimeKeeperClock.formatLap(72.345) == "01:12.34")
        #expect(TimeKeeperClock.format(3725) == "1:02:05")
    }

    /// Looking at the Stopwatch keeps a running timer; each mode keeps its own count.
    @Test func switchingModesKeepsEachCount() {
        var c = TimeKeeperClock(duration: 300)
        c.start(at: 0)
        c.addMinute()
        c.setMode(.stopwatch)
        #expect(!c.isRunning && c.display(at: 50) == 0)
        #expect(c.isParkedTimerRunning)
        c.start(at: 50)
        c.setMode(.timer)
        #expect(c.isRunning)
        #expect(c.display(at: 60) == 300)
        c.setMode(.stopwatch)
        #expect(c.isRunning && c.display(at: 70) == 20)
        #expect(c.finishParkedTimer(at: 100) == nil)
        #expect(c.finishParkedTimer(at: 360) == .focus)
        #expect(!c.isParkedTimerRunning)
        c.setMode(.timer)
        #expect(!c.isRunning && c.display(at: 400) == 300)
    }
}

@Suite struct PresentationModeTests {
    @Test func wordingMatchesTheShareMenu() {
        #expect(PresentationMode.allCases.map(\.title) == ["Whole Screen", "Your View", "Full Page"])
        #expect(PresentationMode.default == .mirrorPresenterPage)
        #expect(PresentationMode.mirrorFullPage.subtitle == "The whole page, no tools or zoom")
        #expect(!PresentationMode.mirrorEntireScreen.drawsOwnView)
        #expect(PresentationMode.mirrorPresenterPage.followsZoom && !PresentationMode.mirrorFullPage.followsZoom)
    }

    @Test func fitCentresTheVisibleRect() {
        let f = presentationFit(visible: CGRect(x: 100, y: 50, width: 400, height: 300), into: CGSize(width: 1600, height: 900))
        #expect(f.scale == 3)
        // 1200 wide content centred in 1600: 200 each side.
        #expect(abs(100 * f.scale + f.offset.x - 200) < 0.001)
        #expect(abs(50 * f.scale + f.offset.y) < 0.001)
    }
}
