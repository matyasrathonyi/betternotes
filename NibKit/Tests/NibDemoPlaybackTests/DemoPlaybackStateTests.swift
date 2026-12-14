import Testing
@testable import NibDemoPlayback

/// A ready guide screen: PiP supported and possible, video playable.
private func ready(reduceMotion: Bool = false) -> DemoPlaybackState {
    var s = DemoPlaybackState(reduceMotion: reduceMotion)
    _ = s.handle(.supportChecked(true))
    _ = s.handle(.categoryReady)
    _ = s.handle(.possibleChanged(true))
    _ = s.handle(.videoLoaded(playable: true))
    return s
}

@Suite struct DemoPlaybackStateTests {
    @Test func inlineAutoplaysWithoutTouchingTheAudioSession() {
        var s = DemoPlaybackState(reduceMotion: false)
        _ = s.handle(.supportChecked(true))
        #expect(s.handle(.videoLoaded(playable: true)) == [.play])
        #expect(s.isPlaying)
        #expect(!s.sessionActive)
    }

    @Test func reduceMotionShowsThePosterAndDoesNotPlay() {
        var s = DemoPlaybackState(reduceMotion: true)
        _ = s.handle(.supportChecked(true))
        #expect(s.handle(.videoLoaded(playable: true)) == [.showPoster])
        #expect(!s.isPlaying)
        #expect(s.handle(.inlinePlayTapped) == [.play])
        #expect(s.handle(.inlinePauseTapped) == [.pause])
    }

    @Test func tapActivatesSessionThenStartsPiP() {
        var s = ready()
        #expect(s.presentation.mainButton == .watch(enabled: true))
        #expect(s.handle(.mainButtonTapped) == [.activatePlaybackSession, .startPictureInPicture])
        #expect(s.phase == .starting)
        #expect(s.presentation.mainButton == .watch(enabled: false))
        // A second tap while starting does nothing.
        #expect(s.handle(.mainButtonTapped) == [])
        _ = s.handle(.willStart)
        #expect(s.handle(.didStart) == [])
        let p = s.presentation
        #expect(p.mainButton == .showStepsHere(enabled: true))
        #expect(p.body == .followAlong)
        #expect(p.visual == .pictureInPictureInk)
        #expect(p.mainButtonTitle == DemoPresentation.showStepsTitle)
    }

    @Test func tapFromPausedPosterPlaysBeforeStartingPiP() {
        var s = ready(reduceMotion: true)
        #expect(s.handle(.mainButtonTapped) == [.activatePlaybackSession, .play, .startPictureInPicture])
    }

    @Test func showStepsHereStopsPiPAndReturnsInlinePlaying() {
        var s = ready()
        _ = s.handle(.mainButtonTapped)
        _ = s.handle(.willStart)
        _ = s.handle(.didStart)
        #expect(s.handle(.mainButtonTapped) == [.stopPictureInPicture])
        #expect(s.presentation.mainButton == .showStepsHere(enabled: false))
        _ = s.handle(.willStop)
        #expect(s.handle(.didStop) == [.releaseSession, .play])
        #expect(s.phase == .inline)
        #expect(s.presentation == DemoPresentation(mainButton: .watch(enabled: true), body: .standard, visual: .video, note: nil))
    }

    @Test func closingTheWindowUnderReduceMotionLeavesThePoster() {
        var s = ready(reduceMotion: true)
        _ = s.handle(.mainButtonTapped)
        _ = s.handle(.didStart)
        _ = s.handle(.willStop)
        #expect(s.handle(.didStop) == [.releaseSession, .pause, .showPoster])
        #expect(!s.isPlaying)
    }

    @Test func returnFromWindowRestoresInterface() {
        var s = ready()
        _ = s.handle(.mainButtonTapped)
        _ = s.handle(.didStart)
        #expect(s.handle(.restoreRequested) == [.restoreInterface])
        // The card shows the video again before PiP animates back into it; the button waits.
        #expect(s.presentation.visual == .video)
        #expect(s.presentation.mainButton == .showStepsHere(enabled: false))
        _ = s.handle(.willStop)
        #expect(s.presentation.visual == .video)
        #expect(s.handle(.didStop) == [.releaseSession, .play])
        #expect(!s.isRestoring)
        #expect(s.presentation.visual == .video)
    }

    @Test func automaticStartFromInlineActivatesSession() {
        var s = ready()
        // The person leaves Nib while the inline video plays; the system starts PiP without a tap.
        #expect(s.handle(.willStart) == [.activatePlaybackSession])
        _ = s.handle(.didStart)
        #expect(s.phase == .active)
        #expect(s.handle(.didStop) == [.releaseSession, .play])
    }

    // MARK: Failure ladder

    @Test func unsupportedHidesTheButtonAndSaysFollowTheSteps() {
        var s = DemoPlaybackState(reduceMotion: false)
        _ = s.handle(.supportChecked(false))
        _ = s.handle(.videoLoaded(playable: true))
        let p = s.presentation
        #expect(p.mainButton == .hidden)
        #expect(p.body == .noPictureInPicture)
        #expect(p.visual == .video)
        #expect(p.note == nil)
        #expect(s.handle(.mainButtonTapped) == [])
    }

    @Test func busyDisablesTheButtonWithANoteAndRecovers() {
        var s = ready()
        _ = s.handle(.possibleChanged(false))
        #expect(s.presentation == DemoPresentation(mainButton: .watch(enabled: false), body: .standard, visual: .video,
                                                   note: DemoPresentation.busyNote))
        #expect(s.handle(.mainButtonTapped) == [])
        _ = s.handle(.possibleChanged(true))
        #expect(s.presentation.mainButton == .watch(enabled: true))
        #expect(s.presentation.note == nil)
    }

    @Test func failedToStartStaysInlineWithOneLine() {
        var s = ready()
        _ = s.handle(.mainButtonTapped)
        #expect(s.handle(.failedToStart) == [.releaseSession, .play])
        let p = s.presentation
        #expect(p.mainButton == .hidden)
        #expect(p.body == .noPictureInPicture)
        #expect(p.visual == .video)
        #expect(p.note == DemoPresentation.failedNote)
        // A later possible = true does not bring the button back on this screen.
        _ = s.handle(.possibleChanged(true))
        #expect(s.presentation.mainButton == .hidden)
    }

    @Test func unplayableVideoGivesTheDrawnFallback() {
        var s = DemoPlaybackState(reduceMotion: false)
        _ = s.handle(.supportChecked(true))
        _ = s.handle(.possibleChanged(true))
        #expect(s.handle(.videoLoaded(playable: false)) == [])
        let p = s.presentation
        #expect(p.visual == .drawnFallback)
        #expect(p.mainButton == .hidden)
        #expect(p.body == .noPictureInPicture)
        #expect(s.handle(.mainButtonTapped) == [])
        #expect(s.handle(.inlinePlayTapped) == [])
    }

    @Test func buttonIsDisabledNotHiddenWhileLoading() {
        let s = DemoPlaybackState(reduceMotion: false)
        #expect(s.presentation.mainButton == .watch(enabled: false))
        #expect(s.presentation.note == nil)
        var t = DemoPlaybackState(reduceMotion: false)
        _ = t.handle(.supportChecked(true))
        _ = t.handle(.possibleChanged(false))
        // Video still loading: no busy note yet.
        #expect(t.presentation.note == nil)
    }

    // MARK: Reduce Motion live, shut down

    @Test func reduceMotionTurnedOnPausesInlineButNotPiP() {
        var s = ready()
        #expect(s.handle(.reduceMotionChanged(true)) == [.pause, .showPoster])
        #expect(s.handle(.reduceMotionChanged(false)) == [.play])
        _ = s.handle(.mainButtonTapped)
        _ = s.handle(.didStart)
        #expect(s.handle(.reduceMotionChanged(true)) == [])
        #expect(s.isPlaying)
    }

    @Test func shutDownDuringPiPStopsEverythingOnce() {
        var s = ready()
        _ = s.handle(.mainButtonTapped)
        _ = s.handle(.didStart)
        #expect(s.handle(.shutDown) == [.stopPictureInPicture, .pause, .releaseSession, .restoreCategory])
        // Delegate calls arriving afterwards change nothing.
        #expect(s.handle(.didStop) == [])
        #expect(s.handle(.mainButtonTapped) == [])
        #expect(!s.sessionActive)
    }

    @Test func shutDownInlineWithoutSessionOnlyPauses() {
        var s = ready()
        #expect(s.handle(.shutDown) == [.pause, .restoreCategory])
    }

    // MARK: Possibility (on a device, PiP never became possible under SoloAmbient)

    @Test func supportPreparesThePlaybackCategoryOnceWithoutActivating() {
        var s = DemoPlaybackState(reduceMotion: false)
        #expect(s.handle(.supportChecked(true)) == [.preparePlaybackCategory])
        #expect(s.categoryPrepared)
        #expect(!s.sessionActive)
        #expect(s.handle(.supportChecked(true)) == [])
        var u = DemoPlaybackState(reduceMotion: false)
        #expect(u.handle(.supportChecked(false)) == [])
        #expect(!u.categoryPrepared)
        #expect(u.handle(.shutDown) == [])
    }

    @Test func piPIsNotOfferedBeforeTheCategoryIsReady() {
        var s = DemoPlaybackState(reduceMotion: false)
        _ = s.handle(.supportChecked(true))
        _ = s.handle(.possibleChanged(true))
        _ = s.handle(.videoLoaded(playable: true))
        // The category call is still running off the main thread.
        #expect(!s.canStartPictureInPicture)
        #expect(s.presentation.mainButton == .watch(enabled: false))
        #expect(s.handle(.mainButtonTapped) == [])
        _ = s.handle(.categoryReady)
        #expect(s.presentation.mainButton == .watch(enabled: true))
        #expect(s.handle(.mainButtonTapped) == [.activatePlaybackSession, .startPictureInPicture])
    }

    @Test func categoryReadyWithoutAPreparedCategoryIsIgnored() {
        var s = DemoPlaybackState(reduceMotion: false)
        _ = s.handle(.supportChecked(false))
        _ = s.handle(.categoryReady)
        #expect(!s.categoryReady)
        var t = ready()
        _ = t.handle(.shutDown)
        #expect(!t.categoryReady)
    }

    @Test func notYetPossibleIsDisabledWithoutANote() {
        var s = DemoPlaybackState(reduceMotion: false)
        _ = s.handle(.supportChecked(true))
        _ = s.handle(.categoryReady)
        _ = s.handle(.videoLoaded(playable: true))
        _ = s.handle(.possibleChanged(false)) // the KVO initial value
        #expect(s.possibility == .notYet)
        #expect(s.presentation == DemoPresentation(mainButton: .watch(enabled: false), body: .standard, visual: .video,
                                                   note: nil))
        _ = s.handle(.possibleChanged(true))
        #expect(s.presentation.mainButton == .watch(enabled: true))
    }

    @Test func neverPossibleSaysNotAvailableNotBusy() {
        var s = DemoPlaybackState(reduceMotion: false)
        _ = s.handle(.supportChecked(true))
        _ = s.handle(.categoryReady)
        _ = s.handle(.videoLoaded(playable: true))
        _ = s.handle(.possibleChanged(false))
        _ = s.handle(.possibleWaitExpired)
        #expect(s.possibility == .notAvailable)
        #expect(s.presentation.note == DemoPresentation.notAvailableNote)
        #expect(s.presentation.mainButton == .watch(enabled: false))
        #expect(s.handle(.mainButtonTapped) == [])
        // A later false stays "not available", it does not become "busy".
        _ = s.handle(.possibleChanged(false))
        #expect(s.possibility == .notAvailable)
        // Possible later: enabled, note gone.
        _ = s.handle(.possibleChanged(true))
        #expect(s.presentation == DemoPresentation(mainButton: .watch(enabled: true), body: .standard, visual: .video,
                                                   note: nil))
    }

    @Test func waitExpiringAfterPossibleChangesNothing() {
        var s = ready()
        _ = s.handle(.possibleWaitExpired)
        #expect(s.possibility == .possible)
        #expect(s.presentation.note == nil)
    }

    @Test func busyOnlyAfterHavingBeenPossible() {
        var s = ready()
        _ = s.handle(.possibleChanged(false))
        #expect(s.possibility == .busyElsewhere)
        _ = s.handle(.possibleWaitExpired)
        #expect(s.possibility == .busyElsewhere)
        _ = s.handle(.possibleChanged(false))
        #expect(s.presentation.note == DemoPresentation.busyNote)
    }
}

@Suite struct DemoPlaybackConfigTests {
    @Test func defaultsAreThePlansChoices() {
        let c = DemoPlaybackConfig.fromArguments(["Nib"])
        #expect(c == DemoPlaybackConfig(loopMode: .looper, mixWithOthers: true, startsAutomaticallyFromInline: true,
                                        mutesInline: true))
    }

    @Test func launchArgumentsOverride() {
        let c = DemoPlaybackConfig.fromArguments(["Nib", "-NibDemoLoop", "seek", "-NibDemoMix", "NO",
                                                  "-NibDemoAutoPiP", "0", "-NibDemoMuteInline", "false"])
        #expect(c == DemoPlaybackConfig(loopMode: .seek, mixWithOthers: false, startsAutomaticallyFromInline: false,
                                        mutesInline: false))
    }

    @Test func unknownValuesKeepDefaults() {
        let c = DemoPlaybackConfig.fromArguments(["-NibDemoLoop", "forever", "-NibDemoMix", "maybe", "-NibDemoAutoPiP"])
        #expect(c == .default)
    }
}

@Suite struct DemoLoopPolicyTests {
    @Test func seekModeRestartsOnlyWhilePlaying() {
        #expect(DemoLoopPolicy.itemEnded(mode: .seek, isPlaying: true) == .seekToStartAndPlay)
        #expect(DemoLoopPolicy.itemEnded(mode: .seek, isPlaying: false) == .nothing)
        #expect(DemoLoopPolicy.itemEnded(mode: .looper, isPlaying: true) == .nothing)
        #expect(DemoLoopPolicy.itemEnded(mode: .once, isPlaying: true) == .nothing)
    }

    @Test func onlyAFailedLooperFallsBack() {
        #expect(DemoLoopPolicy.looperStatusChanged(.failed) == .fallBackToSeek)
        #expect(DemoLoopPolicy.looperStatusChanged(.cancelled) == .nothing)
        #expect(DemoLoopPolicy.looperStatusChanged(.ready) == .nothing)
        #expect(DemoLoopPolicy.looperStatusChanged(.unknown) == .nothing)
    }

    @Test func resumeTimeFoldsIntoOneLoop() {
        #expect(DemoLoopPolicy.resumeTime(current: 30.2, duration: 26.2) == 30.2 - 26.2)
        #expect(DemoLoopPolicy.resumeTime(current: 12, duration: 26.2) == 12)
        #expect(DemoLoopPolicy.resumeTime(current: .nan, duration: 26.2) == 0)
        #expect(DemoLoopPolicy.resumeTime(current: 5, duration: 0) == 0)
        #expect(DemoLoopPolicy.resumeTime(current: -1, duration: 26.2) == 0)
    }
}
