import AVFoundation
import AVKit
import NibDemoPlayback
import os
import SwiftUI
import UIKit

/// Onboarding: plays the backup demo (the clip `demo.json` names) inline on the guide screen and in Picture in
/// Picture.
///
/// The guide screen owns one `DemoPlayer` for as long as it is shown and reads `presentation` for its main
/// button, body line, visual and note. It shows the video with `DemoVideoCard(player:)` and calls:
/// - `mainButtonTapped()` from the main button (starts PiP from the person's tap; App Review rejects programmatic
///   starts; or stops it again: "Show steps here again"),
/// - `playInline()` / `pauseInline()` from the system play button shown under Reduce Motion,
/// - `shutDown()` when the screen goes away (a file arrived, Not now, Start fresh). After that the player is dead.
/// It sets `onRestore` to bring the guide screen forward when the person taps return in the PiP window.
///
/// Keep `DemoVideoCard` in the view hierarchy for the whole life of the guide screen, also while
/// `presentation.visual` is `.pictureInPictureInk`: draw the ink visual over the card instead of swapping the card
/// out. PiP animates back into the player layer when it closes, and `isPictureInPicturePossible` needs the layer on
/// screen. `presentation.visual` turns back to `.video` as soon as a restore starts.
///
/// The decisions live in `DemoPlaybackState` (NibKit `NibDemoPlayback`, unit-tested). This class only feeds it
/// events from AVFoundation and AVKit and runs the effects it returns.
///
/// Apple facts used (developer.apple.com): PiP needs the `.playback` category and the `audio`
/// background mode (Config/Info.plist has it; the category is set, not activated, as soon as PiP is supported,
/// because AVKit never reports PiP possible under the default SoloAmbient, checked on an iPad); `isPictureInPictureSupported()` false means the controller is nil;
/// `isPictureInPicturePossible` is false while another app (FaceTime) shows PiP and is KVO-observable; the controller
/// must be held strongly; AVFoundation stops vending frames to the inline layer while PiP is active; the restore
/// delegate call must end with `completionHandler(true)` once the interface is back; `mixWithOthers` is allowed with
/// `.playback`. Not documented, checked on an iPad: PiP with
/// `mixWithOthers` and a silent track, looping in PiP, lock and suspension.
///
/// Every `AVAudioSession` call (category, activation, the diagnostic read) runs on `audio`, one serial queue off the
/// main thread: they are synchronous calls to the media server and held the main thread for about 0.7 s when PiP
/// started (measured on device). The PiP controller is made only after the category call
/// has finished (`categoryReady`), so PiP is never offered under the default category.
@MainActor
@Observable
final class DemoPlayer: NSObject {
    /// What the guide screen shows. Changes are animated by the screen, not here.
    private(set) var presentation: DemoPresentation
    /// The state machine, readable for tests and the debug scene.
    private(set) var state: DemoPlaybackState
    let config: DemoPlaybackConfig
    let posterTime: Double

    /// Called when the person taps return in the PiP window. Bring the guide screen forward with the video card in
    /// place, then return true. Return false if the guide screen is gone (PiP then just closes).
    @ObservationIgnored var onRestore: (@MainActor () async -> Bool)?

    /// The loop count, for the device check readout (`AVPlayerLooper.loopCount`, or the seek loop's own count).
    private(set) var loopCount = 0
    /// The loop mode in use (the configured one, or `seek` after the looper failed).
    private(set) var activeLoopMode: DemoPlaybackConfig.LoopMode
    /// Last event names, newest last, for the device check readout.
    private(set) var log: [String] = []

    /// The view whose layer is the `AVPlayerLayer`. Owned here so the layer, the PiP controller and the playhead
    /// survive SwiftUI re-renders, rotation and the wide/narrow layout switch.
    @ObservationIgnored let videoView = DemoVideoView()
    @ObservationIgnored private let player = AVQueuePlayer()
    @ObservationIgnored private var looper: AVPlayerLooper?
    @ObservationIgnored private var templateItem: AVPlayerItem?
    @ObservationIgnored private var duration: Double = 0
    @ObservationIgnored private var pip: AVPictureInPictureController?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []
    @ObservationIgnored private var busyDebounce: Task<Void, Never>?
    @ObservationIgnored private var possibleWait: Task<Void, Never>?
    @ObservationIgnored private var savedCategory: SavedCategory?
    @ObservationIgnored private let audio = DemoAudioQueue()
    /// The last audio session readout from the audio queue (category, mix, other audio), for `diagnosticLine`.
    @ObservationIgnored private var audioLine = "cat ? | otherAudio ?"
    /// When the person tapped "Watch while I do it", for the tap-to-PiP field event.
    @ObservationIgnored private var tapTime: CFTimeInterval?
    @ObservationIgnored private var tapHandlerMs: Double = 0
    @ObservationIgnored private let born = Date()
    @ObservationIgnored private static let logger = Logger(subsystem: "com.matyasrathonyi.nib", category: "DemoPlayer")
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    /// The bundled demo clip: the file the bundled manifest names (nil without one).
    static var bundledVideoURL: URL? {
        guard let file = DemoManifest.bundled?.video.file else { return nil }
        let name = (file as NSString).deletingPathExtension, ext = (file as NSString).pathExtension
        return Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Demo")
            ?? Bundle.main.url(forResource: name, withExtension: ext)
    }

    /// - Parameters:
    ///   - videoURL: the clip; nil or unplayable gives the drawn fallback.
    ///   - posterTime: the still shown under Reduce Motion (`demo.json` `video.posterTime`).
    ///   - config: the device-check switches; defaults from the launch arguments.
    init(videoURL: URL? = DemoPlayer.bundledVideoURL, posterTime: Double = 0,
         config: DemoPlaybackConfig = .fromArguments(ProcessInfo.processInfo.arguments)) {
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let s = DemoPlaybackState(reduceMotion: reduceMotion)
        self.state = s
        self.presentation = s.presentation
        self.config = config
        self.posterTime = posterTime
        self.activeLoopMode = config.loopMode
        super.init()
        videoView.playerLayer.player = player
        videoView.playerLayer.videoGravity = .resizeAspect
        player.isMuted = config.mutesInline
        tokens.append(NotificationCenter.default.addObserver(
            forName: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.send(.reduceMotionChanged(UIAccessibility.isReduceMotionEnabled))
            }
        })
        tokens.append(NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            // Compared by identity only, so the item itself does not cross into the main actor's closure.
            let item = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { self?.itemEnded(item) }
        })
        tokens.append(NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == 1 ? "began" : "ended"
            MainActor.assumeIsolated { self?.note("audio interruption \(type)") }
        })
        tokens.append(NotificationCenter.default.addObserver(
            forName: AVAudioSession.silenceSecondaryAudioHintNotification, object: nil, queue: .main) { [weak self] note in
            let begin = (note.userInfo?[AVAudioSessionSilenceSecondaryAudioHintTypeKey] as? UInt) == 1
            MainActor.assumeIsolated { self?.note("other audio \(begin ? "started" : "stopped")") }
        })
        note("player built: \(diagnosticLine)")
        audio.run({ Self.audioReadout() }, then: { [weak self] line in self?.audioLine = line })
        guard let videoURL else {
            send(.videoLoaded(playable: false))
            return
        }
        loadTask = Task { [weak self] in await self?.load(videoURL) }
    }

    // MARK: Guide screen calls

    func mainButtonTapped() {
        let start = CACurrentMediaTime()
        let starts = state.canStartPictureInPicture
        send(.mainButtonTapped)
        if starts {
            tapTime = start
            tapHandlerMs = (CACurrentMediaTime() - start) * 1000
        }
    }
    func playInline() { send(.inlinePlayTapped) }
    func pauseInline() { send(.inlinePauseTapped) }

    /// Stops PiP, playback and the audio session. Call once when the guide screen goes away for good.
    func shutDown() {
        send(.shutDown)
        loadTask?.cancel()
        busyDebounce?.cancel()
        possibleWait?.cancel()
        observations.forEach { $0.invalidate() }
        observations.removeAll()
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens.removeAll()
        looper?.disableLooping()
        looper = nil
        pip?.delegate = nil
        pip = nil
    }

    // MARK: Loading

    private func load(_ url: URL) async {
        let asset = AVURLAsset(url: url)
        do {
            let (playable, time) = try await asset.load(.isPlayable, .duration)
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            guard !Task.isCancelled else { return }
            guard playable, !videoTracks.isEmpty, time.isNumeric, time.seconds > 0 else {
                send(.videoLoaded(playable: false))
                return
            }
            duration = time.seconds
            let item = AVPlayerItem(asset: asset)
            templateItem = item
            installLoop(mode: config.loopMode, item: item, at: 0)
            setUpPictureInPicture()
            if state.reduceMotion { seekToPoster() }
            send(.videoLoaded(playable: true))
        } catch {
            guard !Task.isCancelled else { return }
            note("load failed: \(error.localizedDescription)")
            send(.videoLoaded(playable: false))
        }
    }

    private func installLoop(mode: DemoPlaybackConfig.LoopMode, item: AVPlayerItem, at time: Double) {
        activeLoopMode = mode
        player.removeAllItems()
        switch mode {
        case .looper:
            player.actionAtItemEnd = .advance
            let l = AVPlayerLooper(player: player, templateItem: item)
            looper = l
            observations.append(l.observe(\.status, options: [.new]) { [weak self] l, _ in
                let status: DemoLoopPolicy.LooperStatus = switch l.status {
                case .ready: .ready
                case .failed: .failed
                case .cancelled: .cancelled
                default: .unknown
                }
                Self.onMain { self?.looperStatusChanged(status) }
            })
            observations.append(l.observe(\.loopCount, options: [.new]) { [weak self] l, _ in
                let n = l.loopCount
                Self.onMain { self?.loopCount = n }
            })
        case .seek, .once:
            player.actionAtItemEnd = mode == .seek ? .none : .pause
            player.insert(AVPlayerItem(asset: item.asset), after: nil)
        }
        if time > 0 {
            player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    private func looperStatusChanged(_ status: DemoLoopPolicy.LooperStatus) {
        note("looper \(status)")
        guard DemoLoopPolicy.looperStatusChanged(status) == .fallBackToSeek, let templateItem else { return }
        let resume = DemoLoopPolicy.resumeTime(current: player.currentTime().seconds, duration: duration)
        looper?.disableLooping()
        looper = nil
        installLoop(mode: .seek, item: templateItem, at: resume)
        if state.isPlaying { player.play() }
    }

    private func itemEnded(_ item: ObjectIdentifier?) {
        guard let item, let current = player.currentItem, item == ObjectIdentifier(current) else { return }
        switch DemoLoopPolicy.itemEnded(mode: activeLoopMode, isPlaying: state.isPlaying) {
        case .seekToStartAndPlay:
            loopCount += 1
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] done in
                guard done else { return }
                Self.onMain {
                    guard let self, self.state.isPlaying else { return }
                    self.player.play()
                }
            }
        case .nothing, .fallBackToSeek:
            if activeLoopMode == .once { note("ended once") }
        }
    }

    // MARK: Picture in Picture

    private func setUpPictureInPicture() {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            send(.supportChecked(false))
            return
        }
        // Sets the playback category first (the state machine's preparePlaybackCategory, off the main thread); the
        // controller is made in `categoryDone` once that call has finished.
        send(.supportChecked(true))
    }

    /// The playback category call finished (or was left to a recording): PiP may be offered now.
    private func categoryDone() {
        guard !state.isShutDown, pip == nil else { return }
        send(.categoryReady)
        makePictureInPictureController()
    }

    private func makePictureInPictureController() {
        let source = AVPictureInPictureController.ContentSource(playerLayer: videoView.playerLayer)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = config.startsAutomaticallyFromInline
        pip = controller
        observations.append(controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] c, _ in
            let possible = c.isPictureInPicturePossible
            Self.onMain { self?.possibleChanged(possible) }
        })
        possibleWait = Task { [weak self] in
            try? await Task.sleep(for: .seconds(DemoPlaybackState.possibleWait))
            guard !Task.isCancelled, let self else { return }
            self.note("wait \(DemoPlaybackState.possibleWait) s over: \(self.diagnosticLine)")
            self.send(.possibleWaitExpired)
        }
    }

    /// A true is passed on at once. A false before PiP was ever possible is passed on at once too (it only keeps
    /// "not yet"). A false after it was possible waits 0.6 s, so a short dip (PiP closing) does not flash "busy".
    private func possibleChanged(_ possible: Bool) {
        busyDebounce?.cancel()
        note("isPictureInPicturePossible \(possible): \(diagnosticLine)")
        if possible || state.possibility == .notYet || state.possibility == .notAvailable {
            send(.possibleChanged(possible))
            return
        }
        busyDebounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self, self.pip?.isPictureInPicturePossible == false else { return }
            self.send(.possibleChanged(false))
        }
    }

    // MARK: State machine plumbing

    private func send(_ event: DemoPlaybackState.Event) {
        note("\(event)")
        let effects = state.handle(event)
        for effect in effects { run(effect) }
        let p = state.presentation
        if p != presentation { presentation = p }
    }

    private func run(_ effect: DemoPlaybackState.Effect) {
        switch effect {
        case .preparePlaybackCategory:
            guard AudioCenter.shared.state == .idle else {
                note("category left to recording")
                categoryDone()
                return
            }
            let options: AVAudioSession.CategoryOptions = config.mixWithOthers ? [.mixWithOthers] : []
            audio.run({
                let session = AVAudioSession.sharedInstance()
                let saved = SavedCategory(session)
                let start = CACurrentMediaTime()
                var error: String?
                do {
                    // Not activated: setting a category does not interrupt other audio. With mixWithOthers an
                    // implicit activation by the inline player mixes with music instead of stopping it.
                    try session.setCategory(.playback, mode: .moviePlayback, options: options)
                } catch let e {
                    error = e.localizedDescription
                }
                Self.fieldEvent("prepareCategory", start: start, error: error)
                return (saved, error, Self.audioReadout())
            }, then: { [weak self] result in
                guard let self else { return }
                self.savedCategory = result.0
                self.audioLine = result.2
                if let error = result.1 { self.note("setCategory failed: \(error)") }
                self.note("category set: \(self.diagnosticLine)")
                self.categoryDone()
            })
        case .restoreCategory:
            guard let saved = savedCategory, AudioCenter.shared.state == .idle else { return }
            savedCategory = nil
            audio.run({
                let session = AVAudioSession.sharedInstance()
                // A recording that took the session meanwhile keeps its own category.
                guard session.category == .playback, session.mode == .moviePlayback else { return }
                try? session.setCategory(saved.category, mode: saved.mode, options: saved.options)
            })
        case .activatePlaybackSession:
            // PiP shows the video's own sound state; the clip is silent, so unmuting changes nothing audible.
            player.isMuted = false
            guard AudioCenter.shared.state == .idle else { note("session left to recording"); return }
            let options: AVAudioSession.CategoryOptions = config.mixWithOthers ? [.mixWithOthers] : []
            // Off the main thread. PiP is started right after on main: the category is already `.playback`
            // (`categoryReady`), and the player activates the session itself when it plays.
            audio.run({
                let session = AVAudioSession.sharedInstance()
                let start = CACurrentMediaTime()
                var error: String?
                do {
                    try session.setCategory(.playback, mode: .moviePlayback, options: options)
                    try session.setActive(true)
                } catch let e {
                    error = e.localizedDescription
                }
                Self.fieldEvent("activate", start: start, error: error)
                return (error, Self.audioReadout())
            }, then: { [weak self] result in
                guard let self else { return }
                self.audioLine = result.1
                if let error = result.0 { self.note("setActive failed: \(error)") }
                self.note("session active: \(self.diagnosticLine)")
            })
        case .releaseSession:
            player.isMuted = config.mutesInline
            guard AudioCenter.shared.state == .idle else { return }
            audio.run({
                let session = AVAudioSession.sharedInstance()
                // Only our own playback session; a recording that started meanwhile keeps its session.
                guard session.category == .playback, session.mode == .moviePlayback else { return }
                let start = CACurrentMediaTime()
                var error: String?
                do {
                    try session.setActive(false, options: .notifyOthersOnDeactivation)
                } catch let e {
                    error = e.localizedDescription
                }
                Self.fieldEvent("release", start: start, error: error)
            })
        case .startPictureInPicture:
            pip?.startPictureInPicture()
        case .stopPictureInPicture:
            pip?.stopPictureInPicture()
        case .play:
            player.play()
        case .pause:
            player.pause()
        case .showPoster:
            seekToPoster()
        case .restoreInterface:
            break // answered in the delegate call, which owns the completion handler
        }
    }

    private func seekToPoster() {
        player.seek(to: CMTime(seconds: posterTime, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Category, options, activation-relevant facts and PiP facts in one line, for the check scene and the log. The
    /// audio part is the last readout from the audio queue (never read on the main thread).
    var diagnosticLine: String {
        let possible = pip.map { $0.isPictureInPicturePossible ? "yes" : "no" } ?? "no controller"
        let layer = videoView.playerLayer
        return "\(audioLine) | possible \(possible)"
            + " (\(state.possibility)) | layer \(layer.superlayer == nil ? "detached" : "attached")"
            + " window \(videoView.window == nil ? "no" : "yes") ready \(layer.isReadyForDisplay ? "yes" : "no")"
            + " | rate \(player.rate)"
    }

    /// The audio session's category, mix option and other audio, read on the audio queue.
    nonisolated private static func audioReadout() -> String {
        let session = AVAudioSession.sharedInstance()
        let category = session.category.rawValue.replacingOccurrences(of: "AVAudioSessionCategory", with: "")
        let mix = session.categoryOptions.contains(.mixWithOthers) ? "mix" : "solo"
        return "cat \(category) \(mix) | otherAudio \(session.isOtherAudioPlaying ? "yes" : "no")"
    }

    /// One field event per audio session call, with how long the media server took (any thread).
    nonisolated private static func fieldEvent(_ op: String, start: CFTimeInterval, error: String?) {
        #if NIB_INK
        InkFieldRecorder.event("demoAudio", ["op": op, "seconds": CACurrentMediaTime() - start,
                                             "ok": error == nil])
        #endif
    }

    /// Tap on "Watch while I do it" to PiP started (or failed), plus how long the tap held the main thread.
    private func recordPictureInPictureStart(started: Bool) {
        guard let tap = tapTime else { return }
        tapTime = nil
        let seconds = CACurrentMediaTime() - tap
        note(String(format: "PiP %@ %.3f s after the tap (tap handler %.1f ms)", started ? "started" : "failed",
                    seconds, tapHandlerMs))
        #if NIB_INK
        InkFieldRecorder.event("demoPiPStart", ["started": started, "tapToStartSeconds": seconds,
                                                "tapHandlerMs": tapHandlerMs])
        #endif
    }

    private func note(_ line: String) {
        let stamped = String(format: "%6.2f ", Date().timeIntervalSince(born)) + line
        Self.logger.notice("\(stamped, privacy: .public)")
        log.append(stamped)
        if log.count > 60 { log.removeFirst(log.count - 60) }
    }

    /// AVKit and KVO do not promise the main thread; hop if needed, run at once if already there.
    nonisolated private static func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            DispatchQueue.main.async { work() }
        }
    }
}

extension DemoPlayer: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Self.onMain { [weak self] in self?.send(.willStart) }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Self.onMain { [weak self] in
            self?.send(.didStart)
            self?.recordPictureInPictureStart(started: true)
        }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: any Error) {
        let message = error.localizedDescription
        Self.onMain { [weak self] in
            self?.note("failedToStart: \(message)")
            self?.send(.failedToStart)
            self?.recordPictureInPictureStart(started: false)
        }
    }

    nonisolated func pictureInPictureControllerWillStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Self.onMain { [weak self] in self?.send(.willStop) }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Self.onMain { [weak self] in self?.send(.didStop) }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping @Sendable (Bool) -> Void
    ) {
        Self.onMain { [weak self] in
            guard let self else { completionHandler(false); return }
            self.send(.restoreRequested)
            guard let onRestore = self.onRestore else { completionHandler(true); return }
            Task { @MainActor in completionHandler(await onRestore()) }
        }
    }
}

/// The category that was there before the demo set `.playback`, put back on shut down.
nonisolated private struct SavedCategory: Sendable {
    let category: AVAudioSession.Category
    let mode: AVAudioSession.Mode
    let options: AVAudioSession.CategoryOptions

    init(_ session: AVAudioSession) {
        category = session.category
        mode = session.mode
        options = session.categoryOptions
    }
}

/// The view that hosts the player layer. Rounded card corners are the guide screen's (it clips this view).
final class DemoVideoView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer } // swiftlint:disable:this force_cast

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = false // the guide screen gives the card one element with the step list as its text
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// SwiftUI host for the player's video view. Shows the same `UIView` every time, so the layer keeps its playhead and
/// its PiP controller through layout changes.
struct DemoVideoCard: UIViewRepresentable {
    let player: DemoPlayer

    func makeUIView(context: Context) -> DemoVideoContainer {
        let c = DemoVideoContainer()
        c.host(player.videoView)
        return c
    }

    func updateUIView(_ view: DemoVideoContainer, context: Context) {
        view.host(player.videoView)
    }
}

/// Wraps the shared video view, so SwiftUI can create and drop containers while the video view moves between them.
final class DemoVideoContainer: UIView {
    func host(_ video: UIView) {
        guard video.superview !== self else { return }
        video.removeFromSuperview()
        video.frame = bounds
        video.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(video)
    }
}
