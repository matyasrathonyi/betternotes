import UIKit

/// The floating capsule over the page while recording (red dot, time,
/// pause or resume, stop) or, with the Audio tab closed, while a recording plays (play or pause,
/// time, close). Tapping the time opens the Audio tab. It has the same capsule style as the undo
/// pill.
final class AudioPill: UIView {
    enum Mode: Equatable { case hidden, recording, playing }
    /// Under the tool row as the Time Keeper (8 pt), and one Time Keeper pill (45) plus 8 lower when
    /// it shows.
    static let topGap: CGFloat = 8
    static let timeKeeperStep: CGFloat = 53
    private(set) var mode: Mode = .hidden
    var onOpenAudio: (() -> Void)?
    var onStop: (() -> Void)?

    private let dot = UIView()
    private let time = UIButton(type: .system)
    private lazy var pauseButton = button("pause.fill", id: "audio.pill.pause", label: "Pause Recording") { [weak self] in self?.pauseTapped() }
    private lazy var stopButton = button("stop.fill", id: "audio.pill.stop", label: "Stop Recording") { [weak self] in self?.onStop?() }
    private lazy var playButton = button("play.fill", id: "audio.pill.play", label: "Play") { AudioPlayback.shared.toggle() }
    private lazy var closeButton = button("xmark", id: "audio.pill.close", label: "Close Player") { AudioPlayback.shared.stop() }
    private let stack = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "audio.pill"
        backgroundColor = EditorPalette.capsule
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = EditorPalette.capsuleBorder.cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 2)
        dot.backgroundColor = .systemRed
        dot.layer.cornerRadius = 5
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 10).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 10).isActive = true
        time.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
        time.tintColor = .label
        time.setTitleColor(.label, for: .normal)
        time.accessibilityIdentifier = "audio.pill.time"
        time.addAction(UIAction { [weak self] _ in self?.onOpenAudio?() }, for: .primaryActionTriggered)
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 6)
        for v in [dot, time, pauseButton, stopButton, playButton, closeButton] as [UIView] { stack.addArrangedSubview(v) }
        stack.setCustomSpacing(10, after: dot)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            heightAnchor.constraint(equalToConstant: 44),
        ])
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        layer.borderColor = EditorPalette.capsuleBorder.resolvedColor(with: traitCollection).cgColor
    }

    private func button(_ symbol: String, id: String, label: String, _ action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setImage(NibIcon.image(symbol, configuration: UIImage.SymbolConfiguration(pointSize: 15)), for: .normal)
        b.tintColor = .label
        b.accessibilityIdentifier = id
        b.accessibilityLabel = label
        b.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        b.widthAnchor.constraint(equalToConstant: 40).isActive = true
        b.heightAnchor.constraint(equalToConstant: 40).isActive = true
        return b
    }

    private func pauseTapped() {
        let c = AudioCenter.shared
        c.state == .paused ? c.resume() : c.pause()
    }

    /// `recordingHere`: this notebook is being recorded. `playingHere`: one of its recordings is loaded
    /// and the Audio tab is not showing it.
    func update(recordingHere: Bool, playingHere: Bool) {
        let c = AudioCenter.shared
        let next: Mode = recordingHere ? .recording : playingHere ? .playing : .hidden
        mode = next
        isHidden = next == .hidden
        dot.isHidden = next != .recording
        pauseButton.isHidden = next != .recording
        stopButton.isHidden = next != .recording
        playButton.isHidden = next != .playing
        closeButton.isHidden = next != .playing
        switch next {
        case .recording:
            let paused = c.state == .paused
            // No crossfade, so the pill never shows the previous second next to
            // the Audio tab's new one (a system button animates title changes).
            UIView.performWithoutAnimation {
                time.setTitle(audioClock(c.clockElapsed), for: .normal)
                time.layoutIfNeeded()
            }
            dot.alpha = paused ? 0.35 : 1
            pauseButton.setImage(NibIcon.image(paused ? "record.circle.fill" : "pause.fill",
                                         configuration: UIImage.SymbolConfiguration(pointSize: 15)), for: .normal)
            pauseButton.tintColor = paused ? .systemRed : .label
            pauseButton.accessibilityLabel = paused ? "Resume Recording" : "Pause Recording"
            accessibilityValue = paused ? "Paused" : "Recording"
        case .playing:
            let p = AudioPlayback.shared
            UIView.performWithoutAnimation {
                time.setTitle(audioClock(p.currentTime) + " / " + audioClock(p.duration), for: .normal)
                time.layoutIfNeeded()
            }
            playButton.setImage(NibIcon.image(p.isPlaying ? "pause.fill" : "play.fill",
                                        configuration: UIImage.SymbolConfiguration(pointSize: 15)), for: .normal)
            playButton.accessibilityLabel = p.isPlaying ? "Pause" : "Play"
            accessibilityValue = p.isPlaying ? "Playing" : "Paused"
        case .hidden:
            break
        }
    }
}
