/// The demo player's switches. Each one exists because Apple's documentation is silent on the point and
/// a check on an iPad decides it. The defaults are the planned choices.
public struct DemoPlaybackConfig: Equatable, Sendable {
    /// How the clip loops.
    public enum LoopMode: String, Equatable, Sendable, CaseIterable {
        /// `AVPlayerLooper` on an `AVQueuePlayer`.
        case looper
        /// A plain `AVPlayer` that seeks to zero when the item ends. The fallback if the looper's item switch breaks
        /// the PiP window on the device; also taken automatically when the looper reports `failed`.
        case seek
        /// Play once and hold the last frame (for the device check: shows whether PiP itself ends the session).
        case once
    }

    public var loopMode: LoopMode
    /// `.playback` with `mixWithOthers` (music keeps playing) when true, plain `.playback` when false.
    public var mixWithOthers: Bool
    /// `canStartPictureInPictureAutomaticallyFromInline`: the backstop for someone who leaves Nib while the inline
    /// video plays. The flow never relies on it.
    public var startsAutomaticallyFromInline: Bool
    /// Mute the inline video. The clip's audio track is silent either way; this only matters if the device check
    /// shows that unmuted inline play takes the audio route from music.
    public var mutesInline: Bool

    public init(loopMode: LoopMode = .looper, mixWithOthers: Bool = true, startsAutomaticallyFromInline: Bool = true,
                mutesInline: Bool = true) {
        self.loopMode = loopMode
        self.mixWithOthers = mixWithOthers
        self.startsAutomaticallyFromInline = startsAutomaticallyFromInline
        self.mutesInline = mutesInline
    }

    public static let `default` = DemoPlaybackConfig()

    /// Reads launch arguments of the form `-NibDemoLoop seek` (`-Name value` pairs, as `UserDefaults` reads them).
    /// - `-NibDemoLoop looper|seek|once`
    /// - `-NibDemoMix YES|NO`
    /// - `-NibDemoAutoPiP YES|NO`
    /// - `-NibDemoMuteInline YES|NO`
    /// Unknown values keep the default.
    public static func fromArguments(_ arguments: [String]) -> DemoPlaybackConfig {
        func value(_ name: String) -> String? {
            guard let i = arguments.firstIndex(of: "-" + name), i + 1 < arguments.count else { return nil }
            return arguments[i + 1]
        }
        func bool(_ name: String) -> Bool? {
            switch value(name)?.lowercased() {
            case "yes", "true", "1", "on": true
            case "no", "false", "0", "off": false
            default: nil
            }
        }
        var c = DemoPlaybackConfig.default
        if let m = value("NibDemoLoop").flatMap(LoopMode.init(rawValue:)) { c.loopMode = m }
        if let b = bool("NibDemoMix") { c.mixWithOthers = b }
        if let b = bool("NibDemoAutoPiP") { c.startsAutomaticallyFromInline = b }
        if let b = bool("NibDemoMuteInline") { c.mutesInline = b }
        return c
    }
}

/// What the player does when the clip reaches its end or the looper reports a status.
public enum DemoLoopPolicy {
    public enum Action: Equatable, Sendable {
        case nothing
        /// Seek to zero and keep playing (seek mode).
        case seekToStartAndPlay
        /// The looper failed or was cancelled: rebuild the player in seek mode at the current time.
        case fallBackToSeek
    }

    /// The current item played to its end.
    public static func itemEnded(mode: DemoPlaybackConfig.LoopMode, isPlaying: Bool) -> Action {
        switch mode {
        case .looper, .once: .nothing // the looper queues the next replica itself; once holds the last frame
        case .seek: isPlaying ? .seekToStartAndPlay : .nothing
        }
    }

    /// Mirror of `AVPlayerLooper.Status`, so this file needs no AVFoundation.
    public enum LooperStatus: Equatable, Sendable {
        case unknown, ready, failed, cancelled
    }

    /// `AVPlayerLooper.status` changed. Apple sets `cancelled` only after `disableLooping()`, which only the player
    /// itself calls (shut down, rebuild), so only `failed` falls back.
    public static func looperStatusChanged(_ status: LooperStatus) -> Action {
        status == .failed ? .fallBackToSeek : .nothing
    }

    /// Where to resume after a rebuild: the old time folded into one loop of the clip.
    public static func resumeTime(current: Double, duration: Double) -> Double {
        guard duration > 0, current.isFinite, current > 0 else { return 0 }
        let t = current.truncatingRemainder(dividingBy: duration)
        return t.isFinite ? t : 0
    }
}
