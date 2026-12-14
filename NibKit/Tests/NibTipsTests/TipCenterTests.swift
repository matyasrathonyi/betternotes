import Foundation
import Testing
@testable import NibTips

@MainActor @Suite struct TipCenterTests {
    // MARK: Showing and the ledger

    @Test func aRequestShowsTheTipAndRecordsIt() {
        let rig = Rig()
        #expect(rig.center.request(.tape) == .show)
        #expect(rig.presenter.shownIDs == [.tape])
        #expect(rig.center.current == .tape)
        #expect(rig.center.ledger[.tape].shownAt == rig.clock.now)
        #expect(rig.records == [.shown(.tape, forced: false)])
    }

    @Test func nothingShowsWithoutARequest() {
        // Never by a timer or at launch: creating the center, becoming active and time passing show nothing.
        let rig = Rig()
        rig.center.appDidBecomeActive()
        rig.scheduler.advance(3600)
        rig.center.penUp()
        rig.scheduler.advance(10)
        #expect(rig.presenter.shown.isEmpty)
    }

    @Test func neverTwice() {
        let rig = Rig(arguments: ["-NibTips", "all"])
        rig.center.request(.tape)
        rig.center.dismiss(.gotIt)
        #expect(rig.center.request(.tape) == .never(.done))
        // Not even in a later launch.
        rig.scheduler.advance(86_400 * 3)
        #expect(rig.relaunch().center.request(.tape) == .never(.done))
    }

    @Test func doingTheThingFirstMarksItLearned() {
        let rig = Rig()
        rig.center.used(.lasso)
        #expect(rig.center.ledger[.lasso].learnedAt != nil)
        #expect(rig.records == [.learned(.lasso)])
        #expect(rig.center.request(.lasso) == .never(.done))
        #expect(rig.presenter.shown.isEmpty)
        // Learned does not count towards the limits.
        #expect(rig.center.request(.tape) == .show)
    }

    @Test func usingTheControlPutsTheShownTipAway() {
        let rig = Rig()
        rig.center.request(.tape)
        rig.clock.advance(4)
        rig.center.used(.tape)
        #expect(rig.center.current == nil)
        #expect(rig.presenter.hidden.map(\.1) == [.usedControl])
        #expect(rig.center.ledger[.tape].dismissed == .usedControl)
        #expect(rig.records.last == .dismissed(.tape, reason: .usedControl, after: 4))
        #expect(rig.center.ledger[.tape].learnedAt == nil)
    }

    @Test func dismissRecordsTheReason() {
        for reason in [TipDismissReason.gotIt, .tapOutside, .anchorGone] {
            let rig = Rig()
            rig.center.request(.tabs)
            rig.clock.advance(2.5)
            rig.center.dismiss(reason)
            #expect(rig.center.ledger[.tabs].dismissed == reason)
            #expect(rig.center.ledger[.tabs].dismissedAt == rig.clock.now)
            #expect(rig.presenter.hidden.first?.1 == reason)
            #expect(rig.records.last == .dismissed(.tabs, reason: reason, after: 2.5))
        }
    }

    @Test func noAnchorShowsNothingAndRecordsNothing() {
        let rig = Rig()
        rig.presenter.anchors = []
        #expect(rig.center.request(.lasso) == .never(.noAnchor))
        #expect(rig.center.ledger[.lasso].isDone == false)
        #expect(rig.records.isEmpty)
        // The session's one tip was not used up.
        rig.presenter.anchors = nil
        #expect(rig.center.request(.lasso) == .show)
    }

    @Test func fieldRecordFields() {
        #expect(TipFieldRecord.shown(.tape, forced: true).name == "tip.shown")
        #expect(TipFieldRecord.shown(.tape, forced: true).fields["tip"] as? String == "tape")
        #expect(TipFieldRecord.shown(.tape, forced: true).fields["forced"] as? Bool == true)
        let d = TipFieldRecord.dismissed(.lasso, reason: .penDown, after: 3.14159)
        #expect(d.name == "tip.dismissed")
        #expect(d.fields["reason"] as? String == "penDown")
        #expect(d.fields["seconds"] as? Double == 3.1)
        #expect(TipFieldRecord.learned(.tabs).name == "tip.learned")
    }

    // MARK: One at a time, session and day limits

    @Test func oneTipOnScreenAtATime() {
        let rig = Rig(arguments: ["-NibTips", "all"])
        rig.center.request(.tape)
        #expect(rig.center.request(.tabs) == .wait(.tipOnScreen))
        #expect(rig.presenter.shownIDs == [.tape])
        // The waiting tip shows once the first goes.
        rig.center.dismiss(.gotIt)
        #expect(rig.presenter.shownIDs == [.tape, .tabs])
    }

    @Test func oneTipPerSession() {
        let rig = Rig()
        rig.center.request(.tape)
        rig.center.dismiss(.gotIt)
        #expect(rig.center.request(.tabs) == .never(.sessionLimit))
        // A short trip to the background keeps the session.
        rig.center.appDidEnterBackground()
        rig.clock.advance(29 * 60)
        rig.center.appDidBecomeActive()
        #expect(rig.center.request(.tabs) == .never(.sessionLimit))
        // Thirty minutes away starts a new one.
        rig.center.appDidEnterBackground()
        rig.clock.advance(30 * 60)
        rig.center.appDidBecomeActive()
        #expect(rig.center.request(.tabs) == .show)
    }

    @Test func aRelaunchSoonAfterIsTheSameSession() {
        let rig = Rig()
        rig.center.request(.tape)
        rig.center.dismiss(.gotIt)
        rig.center.appDidEnterBackground()
        rig.clock.advance(5 * 60)
        let again = rig.relaunch()
        #expect(again.center.request(.tabs) == .never(.sessionLimit))
    }

    @Test func aRelaunchLongAfterOrWithoutABackgroundIsANewSession() {
        let rig = Rig()
        rig.center.request(.tape)
        rig.center.dismiss(.gotIt)
        rig.center.appDidEnterBackground()
        rig.clock.advance(31 * 60)
        let later = rig.relaunch()
        withExtendedLifetime(later) { #expect(later.center.request(.tabs) == .show) }

        // No background seen (a crash): the launch starts a new session.
        let other = Rig()
        other.center.request(.tape)
        other.center.dismiss(.gotIt)
        other.clock.advance(60)
        let crashed = other.relaunch()
        withExtendedLifetime(crashed) { #expect(crashed.center.request(.tabs) == .show) }
    }

    @Test func twoTipsPerDay() {
        let rig = Rig()
        func newSession() {
            rig.center.appDidEnterBackground()
            rig.clock.advance(31 * 60)
            rig.center.appDidBecomeActive()
        }
        rig.center.request(.tape)
        rig.center.dismiss(.gotIt)
        newSession()
        rig.center.request(.tabs)
        rig.center.dismiss(.gotIt)
        newSession()
        #expect(rig.center.request(.lasso) == .never(.dayLimit))
        // The next calendar day (UTC in the rig) allows tips again.
        let startOfNextDay = Rig.utc.startOfDay(for: rig.clock.now).addingTimeInterval(86_400)
        rig.center.appDidEnterBackground()
        rig.clock.now = startOfNextDay
        rig.center.appDidBecomeActive()
        #expect(rig.center.request(.lasso) == .show)
    }

    @Test func allLiftsTheSessionAndDayLimitsButNotNeverTwice() {
        let rig = Rig(arguments: ["-NibTips", "all"])
        for id in [TipID.tape, .tabs, .convertText, .studyCard] {
            #expect(rig.center.request(id) == .show)
            rig.center.dismiss(.gotIt)
        }
        #expect(rig.center.request(.tape) == .never(.done))
    }

    // MARK: Never while writing

    @Test func waitsUntilThePenHasBeenUpForOneAndAHalfSeconds() {
        let rig = Rig()
        rig.center.penDown()
        #expect(rig.center.request(.tape) == .wait(.writing))
        rig.scheduler.advance(5)
        #expect(rig.presenter.shown.isEmpty)
        rig.center.penUp()
        rig.scheduler.advance(1)
        #expect(rig.presenter.shown.isEmpty)
        rig.scheduler.advance(0.5)
        #expect(rig.presenter.shownIDs == [.tape])
    }

    @Test func aRequestJustAfterThePenLiftsWaitsTheRest() {
        let rig = Rig()
        rig.center.penDown()
        rig.center.penUp()
        rig.scheduler.advance(1)
        #expect(rig.center.request(.tape) == .wait(.writing))
        rig.scheduler.advance(0.5)
        #expect(rig.presenter.shownIDs == [.tape])
    }

    @Test func writingAgainKeepsTheTipWaiting() {
        let rig = Rig()
        rig.center.penUp()
        rig.center.request(.tape)
        rig.scheduler.advance(1)
        rig.center.penDown()
        rig.scheduler.advance(1)
        #expect(rig.presenter.shown.isEmpty)
        rig.center.penUp()
        rig.scheduler.advance(1.5)
        #expect(rig.presenter.shownIDs == [.tape])
    }

    @Test func penDownPutsAShownTipAwayAsSeen() {
        let rig = Rig()
        rig.center.request(.tape)
        rig.center.penDown()
        #expect(rig.center.current == nil)
        #expect(rig.presenter.hidden.map(\.1) == [.penDown])
        #expect(rig.center.ledger[.tape].isDone)
        #expect(rig.center.ledger[.tape].dismissed == .penDown)
    }

    @Test func overlaysKeyboardAndScrollingHoldATipBack() {
        let cases: [(WritableKeyPath<TipConditions, Bool>, TipWait)] = [
            (\.overlayUp, .overlay), (\.keyboardUp, .keyboard), (\.scrolling, .scrolling),
            (\.onboardingCover, .onboarding),
        ]
        for (path, wait) in cases {
            let rig = Rig()
            rig.center.conditions[keyPath: path] = true
            #expect(rig.center.request(.tabs) == .wait(wait))
            #expect(rig.presenter.shown.isEmpty)
            rig.clock.advance(3)
            rig.center.conditions[keyPath: path] = false
            #expect(rig.presenter.shownIDs == [.tabs])
        }
    }

    @Test func aWaitingTipLosesItsMomentAfterThirtySeconds() {
        let rig = Rig()
        rig.center.conditions.keyboardUp = true
        rig.center.request(.tabs)
        rig.clock.advance(31)
        rig.center.conditions.keyboardUp = false
        #expect(rig.presenter.shown.isEmpty)
        #expect(rig.center.pending == nil)
        // It can trigger again later.
        #expect(rig.center.request(.tabs) == .show)
    }

    @Test func aWaitingTipExpiresOnTimeWithoutAnEvent() {
        let rig = Rig()
        rig.center.conditions.keyboardUp = true
        rig.center.request(.tabs)
        rig.scheduler.advance(29)
        #expect(rig.center.pending == .tabs)
        rig.scheduler.advance(2)
        #expect(rig.center.pending == nil)
        #expect(rig.presenter.shown.isEmpty)
    }

    @Test func aNewerWaitingTipKeepsItsOwnLifetime() {
        let rig = Rig()
        rig.center.conditions.overlayUp = true
        rig.center.request(.tabs)
        rig.scheduler.advance(20)
        rig.center.request(.tape)
        // The first tip's expiry does not drop the newer one.
        rig.scheduler.advance(15)
        #expect(rig.center.pending == .tape)
        rig.scheduler.advance(16)
        #expect(rig.center.pending == nil)
    }

    @Test func aNewerRequestTakesTheWaitingSlot() {
        let rig = Rig()
        rig.center.conditions.overlayUp = true
        rig.center.request(.tabs)
        rig.center.request(.tape)
        #expect(rig.center.pending == .tape)
        rig.center.conditions.overlayUp = false
        #expect(rig.presenter.shownIDs == [.tape])
    }

    @Test func aBlockedTipDoesNotWait() {
        let rig = Rig()
        rig.center.request(.tape)
        rig.center.dismiss(.gotIt)
        rig.center.conditions.overlayUp = true
        #expect(rig.center.request(.tabs) == .never(.sessionLimit))
        #expect(rig.center.pending == nil)
    }

    // MARK: Where tips never show

    @Test func externalScreenAllowsOnlyTheLaserTip() {
        let rig = Rig(arguments: ["-NibTips", "all"])
        rig.center.conditions.externalPresentation = true
        #expect(rig.center.request(.tabs) == .never(.presenting))
        #expect(rig.center.request(.presentLaser) == .show)
    }

    @Test func settingsSwitchOffShowsNothing() {
        let rig = Rig()
        rig.defaults.set(false, forKey: TipSettings.enabledKey)
        #expect(rig.center.request(.tape) == .never(.disabled))
        rig.defaults.set(true, forKey: TipSettings.enabledKey)
        #expect(rig.center.request(.tape) == .show)
    }

    @Test func settingsSwitchIsOnByDefault() {
        let defaults = UserDefaults(suiteName: "NibTipsTests-\(UUID().uuidString)")!
        #expect(TipSettings.isEnabled(in: defaults))
    }

    @Test func uiTestsShowNothingUnlessTurnedOn() {
        let rig = Rig(arguments: ["-NibStorageRoot", "x", "-NibTestHooks"])
        #expect(rig.center.request(.tape) == .never(.uiTests))
        let on = Rig(arguments: ["-NibStorageRoot", "x", "-NibTips", "on"])
        #expect(on.center.request(.tape) == .show)
    }

    @Test func offArgumentShowsNothing() {
        let rig = Rig(arguments: ["-NibTips", "off"])
        #expect(rig.center.request(.tape) == .never(.disabled))
        // The Settings switch is not changed.
        #expect(TipSettings.isEnabled(in: rig.defaults))
    }

    @Test func importPathSkipsTipsThatWorkTheSame() {
        let rig = Rig(arguments: ["-NibTips", "all"], path: .imported)
        for id in [TipID.lasso, .shapeHold, .drawShape, .zoomWindow, .tabs, .pullToAdd, .tape] {
            #expect(rig.center.request(id) == .never(.importPath))
        }
        #expect(rig.center.request(.searchInk) == .show)
    }

    @Test func introPathAndNoPathShowEveryTip() {
        for path in [OnboardingPath.intro, nil] {
            let rig = Rig(path: path)
            #expect(rig.center.request(.lasso) == .show)
        }
    }

    @Test func pathIsReadFromTheSharedKey() {
        let defaults = UserDefaults(suiteName: "NibTipsTests-\(UUID().uuidString)")!
        #expect(OnboardingPath.key == "nib.onboarding.path")
        defaults.set("goodnotes", forKey: "nib.onboarding.path")
        #expect(OnboardingPath.stored(in: defaults) == .imported)
        defaults.set("something", forKey: "nib.onboarding.path")
        #expect(OnboardingPath.stored(in: defaults) == nil)
    }

    // MARK: Launch arguments

    @Test func resetForgetsTheLedgerAtLaunch() {
        let rig = Rig()
        rig.center.request(.tape)
        rig.center.used(.lasso)
        let again = rig.relaunch(arguments: ["-NibTips", "reset"])
        withExtendedLifetime(again) {
            #expect(again.center.ledger[.tape].isDone == false)
            #expect(again.center.ledger[.lasso].isDone == false)
            #expect(again.center.request(.tape) == .show)
        }
    }

    @Test func restoreLessonsTakesEffectAtOnce() {
        let rig = Rig()
        rig.center.request(.tape)
        rig.center.dismiss(.gotIt)
        // What Troubleshooting > Restore Lessons does: remove the ledger key.
        rig.defaults.removeObject(forKey: TipLedger.key)
        #expect(rig.center.request(.tape) == .show)
    }

    @Test func forcedTipShowsAtOnceAndBypassesEveryRule() {
        let rig = Rig(arguments: ["-NibStorageRoot", "x", "-NibTip", "lasso"], path: .imported)
        rig.defaults.set(false, forKey: TipSettings.enabledKey)
        rig.center.penDown()
        rig.center.conditions.overlayUp = true
        #expect(rig.center.forced == .lasso)
        #expect(rig.center.request(.lasso) == .show)
        #expect(rig.presenter.shown.first?.0 == .lasso)
        #expect(rig.presenter.shown.first?.1 == true)
        #expect(rig.records == [.shown(.lasso, forced: true)])
        // Not written to the ledger.
        #expect(rig.center.ledger[.lasso].isDone == false)
        // Once per launch.
        rig.center.dismiss(.gotIt)
        #expect(rig.center.request(.lasso) == .never(.disabled))
    }

    @Test func forcedTipReplacesAShownOne() {
        let rig = Rig(arguments: ["-NibTip", "tabs"])
        rig.center.request(.tape)
        rig.center.request(.tabs)
        #expect(rig.presenter.hidden.map(\.1) == [.replaced])
        #expect(rig.center.current == .tabs)
    }

    @Test func launchOptionsParse() {
        #expect(TipLaunchOptions(arguments: ["-NibTips", "off"]).off)
        let combined = TipLaunchOptions(arguments: ["-NibTips", "reset,all"])
        #expect(combined.reset && combined.noLimits && combined.allowsTips)
        #expect(TipLaunchOptions(arguments: ["-NibTip", "searchInk"]).forced == .searchInk)
        #expect(TipLaunchOptions(arguments: ["-NibTip", "nope"]).forced == nil)
        #expect(TipLaunchOptions(arguments: ["-NibTip"]).forced == nil)
        #expect(TipLaunchOptions(arguments: []).allowsTips)
        #expect(!TipLaunchOptions(arguments: ["-NibSeedLibrary", "showcase"]).allowsTips)
        #expect(!TipLaunchOptions(arguments: ["-NibTips", "off", "-NibTestHooks"]).allowsTips)
    }

    // MARK: Triggers through the center

    @Test func aCountedTriggerRequestsItsTip() {
        let rig = Rig()
        rig.center.handle(.toolTapped(pencil: .squeeze))
        rig.clock.advance(30)
        rig.center.handle(.toolTapped(pencil: .squeeze))
        #expect(rig.presenter.shown.isEmpty)
        rig.clock.advance(30)
        rig.center.handle(.toolTapped(pencil: .squeeze))
        #expect(rig.presenter.shownIDs == [.pencilSqueeze])
    }

    @Test func aNewSessionForgetsTheCounts() {
        let rig = Rig()
        rig.center.handle(.shapeLiftedWithoutHold)
        rig.center.appDidEnterBackground()
        rig.clock.advance(31 * 60)
        rig.center.appDidBecomeActive()
        rig.center.handle(.shapeLiftedWithoutHold)
        #expect(rig.presenter.shown.isEmpty)
        rig.center.handle(.shapeLiftedWithoutHold)
        #expect(rig.presenter.shownIDs == [.shapeHold])
    }

    @Test func studyCardWaitsForTheLassoTip() {
        let rig = Rig()
        rig.center.handle(.lassoSelectedHandwriting)
        rig.center.handle(.lassoSelectedHandwriting)
        #expect(rig.presenter.shown.isEmpty)
        rig.center.used(.lasso)
        rig.center.handle(.lassoSelectedHandwriting)
        rig.center.handle(.lassoSelectedHandwriting)
        #expect(rig.presenter.shownIDs == [.studyCard])
    }
}
