import Foundation
import Testing
@testable import NibTips

/// L8: the first writing pause (`FirstPause`).
@MainActor @Suite struct FirstPauseTests {
    /// `count` strokes, each pen down then up, 0.5 s apart.
    private func write(_ rig: Rig, _ count: Int) {
        for _ in 0..<count {
            rig.center.penDown()
            rig.scheduler.advance(0.3)
            rig.center.penUp()
            rig.scheduler.advance(0.2)
        }
    }

    @Test func showsAfterFiveStrokesAndARest() {
        let rig = Rig()
        write(rig, FirstPause.strokes)
        #expect(rig.presenter.shown.isEmpty)
        rig.scheduler.advance(FirstPause.rest)
        // No Pencil Pro seen: the record tip, the first of the rest of the list.
        #expect(rig.presenter.shownIDs == [.record])
        #expect(rig.records == [.shown(.record, forced: false, trigger: FirstPause.trigger)])
        #expect(TipFieldRecord.shown(.record, forced: false, trigger: FirstPause.trigger).fields["trigger"] as? String
            == "firstPause")
        #expect(TipFieldRecord.shown(.record, forced: false).fields["trigger"] == nil)
    }

    @Test func notAfterFourStrokes() {
        let rig = Rig()
        write(rig, FirstPause.strokes - 1)
        rig.scheduler.advance(60)
        #expect(rig.presenter.shown.isEmpty)
    }

    @Test func notWhenThePenComesDownBeforeTheRest() {
        let rig = Rig()
        write(rig, FirstPause.strokes)
        rig.scheduler.advance(FirstPause.rest - 1)
        rig.center.penDown()
        rig.scheduler.advance(FirstPause.rest + 1)
        #expect(rig.presenter.shown.isEmpty)
        // Lifted again, the next rest shows it.
        rig.center.penUp()
        rig.scheduler.advance(FirstPause.rest)
        #expect(rig.presenter.shownIDs == [.record])
    }

    @Test func notAfterATipAlreadyShowedThisSession() {
        let rig = Rig(arguments: ["-NibTips", "all"]) // no session limit: the pause's own rule holds
        rig.center.request(.tape)
        rig.center.dismiss(.gotIt)
        write(rig, FirstPause.strokes)
        rig.scheduler.advance(FirstPause.rest)
        #expect(rig.presenter.shownIDs == [.tape])
    }

    @Test func onlyOncePerSession() {
        let rig = Rig(arguments: ["-NibTips", "all"])
        write(rig, FirstPause.strokes)
        rig.scheduler.advance(FirstPause.rest)
        rig.center.dismiss(.gotIt)
        write(rig, FirstPause.strokes)
        rig.scheduler.advance(FirstPause.rest)
        #expect(rig.presenter.shownIDs == [.record])
    }

    @Test func squeezeOnlyWithAPencilPro() {
        let rig = Rig()
        rig.center.pencil = .squeeze
        write(rig, FirstPause.strokes)
        rig.scheduler.advance(FirstPause.rest)
        #expect(rig.presenter.shownIDs == [.pencilSqueeze])
    }

    @Test func skipsADoneTip() {
        let rig = Rig()
        rig.center.used(.record)
        write(rig, FirstPause.strokes)
        rig.scheduler.advance(FirstPause.rest)
        #expect(rig.presenter.shownIDs == [.searchInk])
    }

    @Test func skipsATipWhoseAnchorIsNotOnScreen() {
        let rig = Rig()
        rig.presenter.anchors = [.searchInk]
        write(rig, FirstPause.strokes)
        rig.scheduler.advance(FirstPause.rest)
        #expect(rig.presenter.shownIDs == [.searchInk])
    }

    @Test func nothingWhileAnOverlayIsUp() {
        let rig = Rig()
        rig.center.conditions.overlayUp = true
        write(rig, FirstPause.strokes)
        rig.scheduler.advance(FirstPause.rest)
        #expect(rig.presenter.shown.isEmpty)
    }

    @Test func anEmptyListNeverFires() {
        let rig = Rig()
        rig.center.firstPauseTips = []
        write(rig, 50)
        rig.scheduler.advance(60)
        #expect(rig.presenter.shown.isEmpty)
    }
}
