import AVFoundation
import UIKit
import NibFormat

/// Playback of one recording at a time, from memory (a locked notebook's audio is
/// never written out in plain). Posts `AudioCenter.changed` while it plays.
@MainActor
final class AudioPlayback: NSObject, AVAudioPlayerDelegate {
    static let shared = AudioPlayback()

    private(set) var recording: AudioRecording?
    private(set) var notebookID: String?
    private var player: AVAudioPlayer?
    private var timer: Timer?
    /// The playback speeds.
    static let rates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]
    private(set) var rate: Float = 1
    /// Note Replay follows the audio with the ink.
    var replay = true { didSet { post() } }

    var isLoaded: Bool { player != nil }
    var isPlaying: Bool { player?.isPlaying ?? false }
    var currentTime: Double { player?.currentTime ?? 0 }
    var duration: Double { player?.duration ?? recording?.duration ?? 0 }

    func load(_ recording: AudioRecording, data: Data, notebookID: String) throws {
        stop()
        let p = try AVAudioPlayer(data: data)
        p.enableRate = true
        p.rate = rate
        p.delegate = self
        p.prepareToPlay()
        player = p
        self.recording = recording
        self.notebookID = notebookID
        post()
    }

    func play() {
        guard let player, AudioCenter.shared.state == .idle || AudioCenter.shared.state == .paused else { return }
        if AudioCenter.shared.state == .idle {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        }
        try? AVAudioSession.sharedInstance().setActive(true)
        if player.currentTime >= player.duration - 0.05 { player.currentTime = 0 }
        player.play()
        startTimer()
        post()
    }

    func pause() {
        player?.pause()
        stopTimer()
        post()
    }

    func toggle() { isPlaying ? pause() : play() }

    func seek(to t: Double) {
        guard let player else { return }
        player.currentTime = min(max(0, t), player.duration)
        post()
    }

    func skip(_ seconds: Double) { seek(to: currentTime + seconds) }

    func setRate(_ r: Float) {
        rate = r
        player?.rate = r
        post()
    }

    /// The next speed in `rates`' order, wrapping around.
    func nextRate() {
        let i = Self.rates.firstIndex(of: rate) ?? 2
        setRate(Self.rates[(i + 1) % Self.rates.count])
    }

    /// Unloads (the recording was deleted, the notebook closed).
    func stop() {
        player?.stop()
        player = nil
        recording = nil
        notebookID = nil
        stopTimer()
        if AudioCenter.shared.state == .idle {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        post()
    }

    /// A rename changed the loaded recording's title.
    func renamed(_ id: String, to title: String) {
        guard recording?.id == id else { return }
        recording?.title = title
        post()
    }

    static func rateTitle(_ r: Float) -> String {
        String(format: "%gx", Double(r))
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated {
                EnergyRegistry.fired("audioPlay")
                AudioPlayback.shared.post()
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func post() {
        NotificationCenter.default.post(name: AudioCenter.changed, object: nil)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            AudioPlayback.shared.stopTimer()
            AudioPlayback.shared.post()
        }
    }
}

/// `1:05`, `12:04`, `1:02:09`.
func audioClock(_ seconds: Double) -> String {
    let s = Int(max(0, seconds).rounded(.down))
    if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) }
    return String(format: "%d:%02d", s / 60, s % 60)
}
