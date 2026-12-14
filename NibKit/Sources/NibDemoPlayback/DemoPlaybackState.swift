import NibImportWording
/// The demo player's state machine, without AVKit so it can be
/// tested with `swift test`. `App/Onboarding/DemoPlayer.swift` feeds it events from AVFoundation and AVKit, runs the
/// effects it returns, and publishes `presentation` to the guide screen.
///
/// Failure ladder:
/// - PiP unsupported (device, Catalyst, controller nil): no main button; body
///   `ImportWording.guideNoPictureInPictureBody`.
/// - PiP not possible yet (the first moments, before AVKit reports possible): main button disabled, no note.
/// - PiP never became possible within `DemoPlaybackState.possibleWait` seconds: disabled, note "Picture in Picture is
///   not available right now." (Another app's PiP at launch also lands here: AVKit gives only a boolean, so "busy
///   elsewhere" can be told apart only after PiP was possible once.)
/// - PiP was possible and turned impossible (another app's PiP, FaceTime): disabled, note "Picture in Picture is
///   busy". Any state turns back to enabled when `isPictureInPicturePossible` turns true.
/// - `failedToStart`: stay inline, no main button, note "Could not open the small window. The steps are here."
/// - Video file missing or undecodable: drawn fallback instead of the video, no main button.
public struct DemoPlaybackState: Equatable, Sendable {
    public enum Support: Equatable, Sendable {
        /// Not decided yet (the controller is created once the video is ready and the layer is in a window).
        case unknown
        case unsupported
        case supported
    }

    public enum Video: Equatable, Sendable {
        case loading
        case playable
        case unplayable
    }

    public enum Phase: Equatable, Sendable {
        /// The video is in the guide screen's card.
        case inline
        /// `startPictureInPicture()` was called (or the system started it from inline); waiting for did start or failed.
        case starting
        /// The small window is on screen.
        case active
        /// `stopPictureInPicture()` was called or the person closed the window; waiting for did stop.
        case stopping
    }

    /// What `isPictureInPicturePossible` has said on this screen.
    public enum Possibility: Equatable, Sendable {
        /// Not possible, and never was possible yet (the layer is still appearing).
        case notYet
        case possible
        /// Was possible, then turned impossible (another app's PiP, FaceTime).
        case busyElsewhere
        /// Never became possible within `possibleWait` seconds.
        case notAvailable
    }

    /// How long the player waits for a first `isPictureInPicturePossible == true` before saying it is not available.
    public static let possibleWait: Double = 3

    public enum Event: Equatable, Sendable {
        case supportChecked(Bool)
        /// The player finished `preparePlaybackCategory` (off the main thread). Only now may PiP be offered: AVKit
        /// reports PiP possible only under `.playback`.
        case categoryReady
        case possibleChanged(Bool)
        /// `possibleWait` seconds passed since the controller was made.
        case possibleWaitExpired
        case videoLoaded(playable: Bool)
        /// The guide screen's main button ("Watch while I do it" or "Show steps here again").
        case mainButtonTapped
        case willStart
        case didStart
        case failedToStart
        case willStop
        case didStop
        /// The person tapped return in the PiP window; the guide screen must come forward before PiP stops.
        case restoreRequested
        case inlinePlayTapped
        case inlinePauseTapped
        /// Reduce Motion changed (observed live).
        case reduceMotionChanged(Bool)
        /// The guide screen goes away (file arrived, Not now, Start fresh): stop PiP, stop playing, release audio.
        case shutDown
    }

    public enum Effect: Equatable, Sendable {
        /// `setCategory(.playback, mode: .moviePlayback, options: mixWithOthers)` without activating. Needed before
        /// AVKit reports PiP possible (Apple: PiP needs the app configured for background audio playback). Setting a
        /// category does not interrupt other audio; with `mixWithOthers` an implicit activation by the inline player
        /// does not either.
        case preparePlaybackCategory
        /// Put back the category that was there before `preparePlaybackCategory` (on shut down).
        case restoreCategory
        /// `.playback` (with `mixWithOthers` unless the device check says otherwise) and `setActive(true)`.
        case activatePlaybackSession
        /// `setActive(false, options: .notifyOthersOnDeactivation)`.
        case releaseSession
        case startPictureInPicture
        case stopPictureInPicture
        case play
        case pause
        /// Show the poster frame (paused inline under Reduce Motion).
        case showPoster
        /// Bring the guide screen forward with the video inline, then answer the restore call.
        case restoreInterface
    }

    public private(set) var support: Support = .unknown
    public private(set) var possibility: Possibility = .notYet
    public var isPossible: Bool { possibility == .possible }
    public private(set) var categoryPrepared = false
    /// `preparePlaybackCategory` has finished (`categoryReady`). The main button stays disabled until then.
    public private(set) var categoryReady = false
    public private(set) var video: Video = .loading
    public private(set) var phase: Phase = .inline
    public private(set) var failedToStart = false
    public private(set) var isPlaying = false
    public private(set) var reduceMotion: Bool
    public private(set) var sessionActive = false
    public private(set) var isShutDown = false
    /// The person tapped return in the window: the card shows the video again while PiP animates back into it.
    public private(set) var isRestoring = false

    public init(reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
    }

    /// Applies one event and returns what the player must do, in order.
    public mutating func handle(_ event: Event) -> [Effect] {
        if isShutDown { return [] }
        switch event {
        case .supportChecked(let ok):
            support = ok ? .supported : .unsupported
            guard ok, !categoryPrepared else { return [] }
            categoryPrepared = true
            return [.preparePlaybackCategory]

        case .categoryReady:
            if categoryPrepared { categoryReady = true }
            return []

        case .possibleChanged(let ok):
            if ok {
                possibility = .possible
            } else if possibility == .possible || possibility == .busyElsewhere {
                possibility = .busyElsewhere
            }
            return []

        case .possibleWaitExpired:
            if possibility == .notYet { possibility = .notAvailable }
            return []

        case .videoLoaded(let playable):
            video = playable ? .playable : .unplayable
            guard playable, phase == .inline else { return [] }
            if reduceMotion { return [.showPoster] }
            isPlaying = true
            return [.play]

        case .mainButtonTapped:
            switch phase {
            case .inline:
                guard canStartPictureInPicture else { return [] }
                phase = .starting
                var effects: [Effect] = []
                if !sessionActive { sessionActive = true; effects.append(.activatePlaybackSession) }
                // PiP opens with the player's rate: start it playing so the window is not a frozen frame.
                if !isPlaying { isPlaying = true; effects.append(.play) }
                effects.append(.startPictureInPicture)
                return effects
            case .active:
                phase = .stopping
                return [.stopPictureInPicture]
            case .starting, .stopping:
                return []
            }

        case .willStart:
            // Also reached when the system starts PiP from inline (automatic start); the session must be active.
            phase = .starting
            if !sessionActive { sessionActive = true; return [.activatePlaybackSession] }
            return []

        case .didStart:
            phase = .active
            return []

        case .failedToStart:
            phase = .inline
            failedToStart = true
            var effects: [Effect] = []
            if sessionActive { sessionActive = false; effects.append(.releaseSession) }
            effects += inlineResume()
            return effects

        case .willStop:
            if phase == .active || phase == .starting { phase = .stopping }
            return []

        case .didStop:
            phase = .inline
            isRestoring = false
            var effects: [Effect] = []
            if sessionActive { sessionActive = false; effects.append(.releaseSession) }
            // The system pauses the player when the window is closed; the inline loop carries on (paused poster under
            // Reduce Motion).
            effects += inlineResume()
            return effects

        case .restoreRequested:
            isRestoring = true
            return [.restoreInterface]

        case .inlinePlayTapped:
            guard phase == .inline, video == .playable, !isPlaying else { return [] }
            isPlaying = true
            return [.play]

        case .inlinePauseTapped:
            guard phase == .inline, isPlaying else { return [] }
            isPlaying = false
            return [.pause]

        case .reduceMotionChanged(let on):
            reduceMotion = on
            // Only the inline loop follows the setting; a running PiP window is the person's own choice.
            guard phase == .inline, video == .playable else { return [] }
            if on, isPlaying { isPlaying = false; return [.pause, .showPoster] }
            if !on, !isPlaying { isPlaying = true; return [.play] }
            return []

        case .shutDown:
            var effects: [Effect] = []
            if phase == .active || phase == .starting { effects.append(.stopPictureInPicture) }
            if isPlaying { effects.append(.pause) }
            if sessionActive { effects.append(.releaseSession) }
            if categoryPrepared { effects.append(.restoreCategory) }
            isPlaying = false
            sessionActive = false
            categoryPrepared = false
            categoryReady = false
            phase = .inline
            isRestoring = false
            isShutDown = true
            return effects
        }
    }

    private mutating func inlineResume() -> [Effect] {
        guard video == .playable else { isPlaying = false; return [] }
        if reduceMotion { isPlaying = false; return [.pause, .showPoster] }
        isPlaying = true
        return [.play]
    }

    /// The main button may start PiP now.
    public var canStartPictureInPicture: Bool {
        phase == .inline && support == .supported && categoryReady && isPossible && video == .playable && !failedToStart
    }

    public var presentation: DemoPresentation {
        DemoPresentation(state: self)
    }
}

/// What the guide screen shows for a `DemoPlaybackState`. The guide screen lays these out; the strings are the
/// shown text (English literals, Nib has no localisation yet).
public struct DemoPresentation: Equatable, Sendable {
    public enum MainButton: Equatable, Sendable {
        /// No main button (unsupported, failed to start, no video). The other buttons keep their places.
        case hidden
        /// "Watch while I do it".
        case watch(enabled: Bool)
        /// "Show steps here again" (PiP is on; the tap stops it and brings the video back inline).
        case showStepsHere(enabled: Bool)
    }

    public enum Body: Equatable, Sendable {
        /// "It takes a minute. Watch the steps in a small window while you do them."
        case standard
        /// Follow along in the other app; when the backup is ready, tap Betternotes in the share sheet.
        case followAlong
        /// Follow the steps in the other app, then come back.
        case noPictureInPicture
    }

    public enum Visual: Equatable, Sendable {
        /// The demo video in its card (also while it loads).
        case video
        /// PiP is on: the card shows the ink visual of a window looping out and back.
        case pictureInPictureInk
        /// The video cannot play: the drawn step cards.
        case drawnFallback
    }

    public var mainButton: MainButton
    public var body: Body
    public var visual: Visual
    /// One line under the buttons, or nil.
    public var note: String?

    public static let watchTitle = "Watch while I do it"
    public static let showStepsTitle = "Show steps here again"
    public static let standardBody = ImportWording.guideStandardBody
    public static let followAlongBody = ImportWording.guideFollowAlongBody
    public static let noPictureInPictureBody = ImportWording.guideNoPictureInPictureBody
    public static let busyNote = "Picture in Picture is busy"
    public static let notAvailableNote = "Picture in Picture is not available right now."
    public static let failedNote = "Could not open the small window. The steps are here."

    public var mainButtonTitle: String? {
        switch mainButton {
        case .hidden: nil
        case .watch: Self.watchTitle
        case .showStepsHere: Self.showStepsTitle
        }
    }

    public var bodyText: String {
        switch body {
        case .standard: Self.standardBody
        case .followAlong: Self.followAlongBody
        case .noPictureInPicture: Self.noPictureInPictureBody
        }
    }

    public init(mainButton: MainButton, body: Body, visual: Visual, note: String?) {
        self.mainButton = mainButton
        self.body = body
        self.visual = visual
        self.note = note
    }

    public init(state s: DemoPlaybackState) {
        if s.video == .unplayable {
            self.init(mainButton: .hidden, body: .noPictureInPicture, visual: .drawnFallback, note: nil)
            return
        }
        switch s.phase {
        case .active:
            self.init(mainButton: .showStepsHere(enabled: !s.isRestoring), body: .followAlong,
                      visual: s.isRestoring ? .video : .pictureInPictureInk, note: nil)
            return
        case .stopping:
            self.init(mainButton: .showStepsHere(enabled: false), body: .followAlong,
                      visual: s.isRestoring ? .video : .pictureInPictureInk, note: nil)
            return
        case .starting:
            self.init(mainButton: .watch(enabled: false), body: .standard, visual: .video, note: nil)
            return
        case .inline:
            break
        }
        if s.failedToStart {
            self.init(mainButton: .hidden, body: .noPictureInPicture, visual: .video, note: Self.failedNote)
            return
        }
        switch s.support {
        case .unsupported:
            self.init(mainButton: .hidden, body: .noPictureInPicture, visual: .video, note: nil)
        case .unknown:
            // Disabled, not hidden, so the block does not change shape when support is decided a moment later.
            self.init(mainButton: .watch(enabled: false), body: .standard, visual: .video, note: nil)
        case .supported:
            let ready = s.video == .playable
            let note: String? = switch s.possibility {
            case .possible, .notYet: nil
            case .busyElsewhere: Self.busyNote
            case .notAvailable: Self.notAvailableNote
            }
            self.init(mainButton: .watch(enabled: ready && s.isPossible && s.categoryReady), body: .standard, visual: .video,
                      note: ready ? note : nil)
        }
    }
}
