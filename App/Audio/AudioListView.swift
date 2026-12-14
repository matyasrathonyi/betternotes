import UIKit
import NibFormat

/// The Audio tab's content, inside `AudioSidebarView` above its Record
/// button: the notebook's recordings (newest first) and, once one is picked, the player card with
/// the timeline (page dots), elapsed and remaining time, speed, back and forward 10 seconds, play,
/// and Note Replay. While recording, the live clip is the first row and Record turns into Stop.
final class AudioListView: UIView, UITableViewDataSource, UITableViewDelegate {
    struct Actions {
        var select: (AudioRecording) -> Void
        var rename: (AudioRecording) -> Void
        var export: (AudioRecording, UIView) -> Void
        var delete: (AudioRecording) -> Void
        var seekToMark: (AudioPageMark) -> Void
    }

    var actions: Actions?
    /// The notebook this list shows (to tell whether the live recording belongs here).
    var notebookID: String?
    private(set) var recordings: [AudioRecording] = []
    private let table = UITableView(frame: .zero, style: .plain)
    let player = AudioPlayerCard()
    private var tableBottomToPlayer: NSLayoutConstraint!
    private var tableBottomToEnd: NSLayoutConstraint!
    private var showsLive = false
    /// The Outlines tab's empty-state style, so an empty Audio tab is not a blank panel.
    private let empty = UILabel()
    /// Line and wash still above the empty text: a microphone on its stand.
    private let emptyArt = InkStillView(asset: "lock-audio-empty", accessibilityLabel: "")

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "audio.list"
        table.backgroundColor = .clear
        table.separatorInset = UIEdgeInsets(top: 0, left: 24, bottom: 0, right: 0)
        table.separatorColor = UIColor(white: 0.5, alpha: 0.25)
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 64
        table.register(AudioRowCell.self, forCellReuseIdentifier: "row")
        table.tableFooterView = UIView()
        table.accessibilityIdentifier = "audio.table"
        empty.text = "No recordings yet.\nTap Record to start one."
        empty.textColor = EditorPalette.ink(0.55)
        empty.font = .preferredFont(forTextStyle: .subheadline)
        empty.numberOfLines = 0
        empty.textAlignment = .center
        empty.accessibilityIdentifier = "audio.empty"
        empty.isHidden = true
        emptyArt.isHidden = true
        for v in [table, player, emptyArt, empty] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        player.isHidden = true
        tableBottomToPlayer = table.bottomAnchor.constraint(equalTo: player.topAnchor, constant: -8)
        tableBottomToEnd = table.bottomAnchor.constraint(equalTo: bottomAnchor)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: topAnchor),
            table.leadingAnchor.constraint(equalTo: leadingAnchor),
            table.trailingAnchor.constraint(equalTo: trailingAnchor),
            tableBottomToEnd,
            player.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            player.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            player.bottomAnchor.constraint(equalTo: bottomAnchor),
            emptyArt.topAnchor.constraint(equalTo: topAnchor, constant: 32),
            emptyArt.centerXAnchor.constraint(equalTo: centerXAnchor),
            emptyArt.widthAnchor.constraint(equalToConstant: 80),
            emptyArt.heightAnchor.constraint(equalToConstant: 88),
            empty.topAnchor.constraint(equalTo: emptyArt.bottomAnchor, constant: 14),
            empty.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 32),
            empty.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -32),
        ])
    }

    private func updateEmpty() {
        empty.isHidden = !(recordings.isEmpty && !showsLive)
        emptyArt.isHidden = empty.isHidden
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ list: [AudioRecording]) {
        recordings = list.sorted { $0.createdAt > $1.createdAt }
        table.reloadData()
        updateEmpty()
    }

    /// Recording state or playback changed.
    func refresh() {
        let live = AudioCenter.shared.state != .idle && AudioCenter.shared.recordingNotebookID == notebookID
        if live != showsLive {
            showsLive = live
            table.reloadData()
            updateEmpty()
        } else if live, let cell = table.cellForRow(at: IndexPath(row: 0, section: 0)) as? AudioRowCell {
            cell.showLive()
        }
        let playback = AudioPlayback.shared
        let mine = playback.isLoaded && playback.notebookID == notebookID
        player.isHidden = !mine
        tableBottomToEnd.isActive = !mine
        tableBottomToPlayer.isActive = mine
        if mine { player.update() }
        for case let cell as AudioRowCell in table.visibleCells { cell.setSelectedRecording(cell.recordingID == playback.recording?.id && mine) }
    }

    // MARK: Table

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        recordings.count + (showsLive ? 1 : 0)
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath) as! AudioRowCell
        if showsLive && indexPath.row == 0 {
            cell.showLive()
            cell.accessibilityIdentifier = "audio.row.live"
            return cell
        }
        let i = indexPath.row - (showsLive ? 1 : 0)
        let r = recordings[i]
        cell.show(r, index: i) { [weak self, weak cell] in
            guard let self, let cell else { return }
            // `...` opens the dark row popover; a long press keeps the system menu.
            DarkRowMenuPopover.present(self.menuItems(for: r, cell: cell), from: cell.moreButton, arrow: [.left, .up])
        }
        cell.setSelectedRecording(AudioPlayback.shared.recording?.id == r.id && AudioPlayback.shared.notebookID == notebookID)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let i = indexPath.row - (showsLive ? 1 : 0)
        guard recordings.indices.contains(i) else { return }
        actions?.select(recordings[i])
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        let i = indexPath.row - (showsLive ? 1 : 0)
        guard recordings.indices.contains(i), let cell = tableView.cellForRow(at: indexPath) else { return nil }
        let r = recordings[i]
        // The Mac: the app's own menu at the pointer (`.nib`); elsewhere the system's.
        return .nib(from: tableView, at: point, actionProvider: { [weak self] _ in self?.menu(for: r, cell: cell) })
    }

    private func menuItems(for r: AudioRecording, cell: UIView) -> [DarkRowMenuItem] {
        [DarkRowMenuItem(id: "audio.menu.rename", title: "Rename", symbol: "character.cursor.ibeam") { [weak self] in
            self?.actions?.rename(r)
         },
         DarkRowMenuItem(id: "audio.menu.export", title: "Export Audio", symbol: "square.and.arrow.up") { [weak self, weak cell] in
            guard let cell else { return }
            self?.actions?.export(r, cell)
         },
         DarkRowMenuItem(id: "audio.menu.delete", title: "Delete", symbol: "trash", destructive: true) { [weak self] in
            self?.actions?.delete(r)
         }]
    }

    private func menu(for r: AudioRecording, cell: UIView) -> UIMenu {
        let rename = UIAction(title: "Rename", image: NibIcon.image("character.cursor.ibeam")) { [weak self] _ in self?.actions?.rename(r) }
        let export = UIAction(title: "Export Audio", image: NibIcon.image("square.and.arrow.up")) { [weak self, weak cell] _ in
            guard let cell else { return }
            self?.actions?.export(r, cell)
        }
        let delete = UIAction(title: "Delete", image: NibIcon.image("trash"), attributes: .destructive) { [weak self] _ in
            self?.actions?.delete(r)
        }
        return UIMenu(children: [UIMenu(options: .displayInline, children: [rename, export]),
                                 UIMenu(options: .displayInline, children: [delete])])
    }
}

/// One recording: title, then date and length; `...` for Rename, Export Audio, Delete.
final class AudioRowCell: UITableViewCell {
    private let title = UILabel()
    private let detail = UILabel()
    private let icon = UIImageView()
    private let more = UIButton(type: .system)
    private(set) var recordingID: String?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        let bg = UIView()
        bg.backgroundColor = UIColor(white: 0.5, alpha: 0.18)
        selectedBackgroundView = bg
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        title.textColor = .label
        detail.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        detail.textColor = .secondaryLabel
        icon.contentMode = .scaleAspectFit
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        more.setImage(NibIcon.image("ellipsis"), for: .normal)
        more.tintColor = .secondaryLabel
        more.addAction(UIAction { [weak self] _ in self?.onMore?() }, for: .primaryActionTriggered)
        more.accessibilityLabel = "More"
        let text = UIStackView(arrangedSubviews: [title, detail])
        text.axis = .vertical
        text.spacing = 2
        for v in [icon, text, more] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(v)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
            icon.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 24),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 14),
            text.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: more.leadingAnchor, constant: -8),
            more.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
            more.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            more.widthAnchor.constraint(equalToConstant: 44),
            more.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private static let dateFormat: Date.FormatStyle = .dateTime.month(.abbreviated).day().year().hour().minute()

    /// The `...` button, the popover's anchor.
    var moreButton: UIView { more }
    private var onMore: (() -> Void)?

    func show(_ r: AudioRecording, index: Int, onMore: @escaping () -> Void) {
        recordingID = r.id
        title.text = r.title
        detail.text = "\(r.createdAt.formatted(Self.dateFormat))  \(audioClock(r.duration))"
        icon.image = NibIcon.image("audio")
        icon.tintColor = .secondaryLabel
        more.isHidden = false
        self.onMore = onMore
        more.accessibilityIdentifier = "audio.row.more.\(index)"
        accessibilityIdentifier = "audio.row.\(index)"
        accessibilityLabel = "\(r.title), \(audioClock(r.duration))"
    }

    /// The clip being recorded right now.
    func showLive() {
        recordingID = nil
        let center = AudioCenter.shared
        title.text = center.recordingTitle ?? "Recording"
        // No clock here; the toolbar pill shows the one clock while recording.
        detail.text = center.state == .paused ? "Paused" : "Recording"
        icon.image = NibIcon.image(center.state == .paused ? "pause.circle.fill" : "record.circle.fill")
        icon.tintColor = .systemRed
        more.isHidden = true
        accessibilityLabel = "\(title.text ?? ""), \(detail.text ?? "")"
    }

    func setSelectedRecording(_ on: Bool) {
        title.textColor = on ? .tintColor : .label
        icon.image = recordingID == nil ? icon.image : NibIcon.image(on ? "waveform.circle.fill" : "audio")
        icon.tintColor = recordingID == nil ? .systemRed : on ? .tintColor : .secondaryLabel
    }
}

/// The player: title and close, the timeline with page dots, times, then speed, back 10,
/// play or pause, forward 10, Note Replay.
final class AudioPlayerCard: UIView {
    private let title = UILabel()
    private lazy var close = button("xmark", id: "audio.player.close", label: "Close Player", size: 13) { AudioPlayback.shared.stop() }
    let slider = UISlider()
    private let dots = UIView()
    private let elapsed = UILabel()
    private let remaining = UILabel()
    private lazy var speed: UIButton = {
        let b = UIButton(type: .system)
        b.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        b.accessibilityIdentifier = "audio.player.speed"
        b.accessibilityLabel = "Playback Speed"
        b.addAction(UIAction { _ in AudioPlayback.shared.nextRate() }, for: .primaryActionTriggered)
        return b
    }()
    private lazy var back = button("gobackward.10", id: "audio.player.back", label: "Back 10 Seconds", size: 20) { AudioPlayback.shared.skip(-10) }
    private lazy var play = button("play.fill", id: "audio.player.play", label: "Play", size: 26) { AudioPlayback.shared.toggle() }
    private lazy var forward = button("goforward.10", id: "audio.player.forward", label: "Forward 10 Seconds", size: 20) { AudioPlayback.shared.skip(10) }
    private lazy var replay = button("writing", id: "audio.player.replay", label: "Note Replay", size: 18) {
        AudioPlayback.shared.replay.toggle()
    }
    var onSeekToMark: ((AudioPageMark) -> Void)?
    private var markButtons: [(UIButton, AudioPageMark)] = []
    private var shownMarksFor: String?
    private var scrubbing = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "audio.player"
        backgroundColor = UIColor(white: 0.5, alpha: 0.14)
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = .label
        title.accessibilityIdentifier = "audio.player.title"
        for l in [elapsed, remaining] {
            l.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            l.textColor = .secondaryLabel
        }
        slider.minimumTrackTintColor = .tintColor
        slider.accessibilityIdentifier = "audio.player.scrubber"
        slider.accessibilityLabel = "Timeline"
        slider.setThumbImage(Self.thumb(), for: .normal)
        slider.addAction(UIAction { [weak self] _ in self?.scrubbing = true; self?.scrubbed(live: true) }, for: .valueChanged)
        slider.addAction(UIAction { [weak self] _ in self?.scrubbing = false; self?.scrubbed(live: false) },
                         for: [.touchUpInside, .touchUpOutside, .touchCancel])
        dots.isUserInteractionEnabled = true
        let top = UIStackView(arrangedSubviews: [title, close])
        top.alignment = .center
        let times = UIStackView(arrangedSubviews: [elapsed, UIView(), remaining])
        let controls = UIStackView(arrangedSubviews: [speed, back, play, forward, replay])
        controls.distribution = .equalSpacing
        controls.alignment = .center
        for v in [top, dots, slider, times, controls] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            top.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            top.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            close.widthAnchor.constraint(equalToConstant: 36),
            close.heightAnchor.constraint(equalToConstant: 32),
            slider.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 10),
            slider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            slider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            dots.leadingAnchor.constraint(equalTo: slider.leadingAnchor),
            dots.trailingAnchor.constraint(equalTo: slider.trailingAnchor),
            dots.bottomAnchor.constraint(equalTo: slider.topAnchor, constant: 4),
            dots.heightAnchor.constraint(equalToConstant: 14),
            times.topAnchor.constraint(equalTo: slider.bottomAnchor, constant: 2),
            times.leadingAnchor.constraint(equalTo: slider.leadingAnchor),
            times.trailingAnchor.constraint(equalTo: slider.trailingAnchor),
            controls.topAnchor.constraint(equalTo: times.bottomAnchor, constant: 6),
            controls.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            controls.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            speed.widthAnchor.constraint(equalToConstant: 52),
            play.widthAnchor.constraint(equalToConstant: 48),
            play.heightAnchor.constraint(equalToConstant: 48),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func button(_ symbol: String, id: String, label: String, size: CGFloat, _ action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setImage(NibIcon.image(symbol, configuration: UIImage.SymbolConfiguration(pointSize: size)), for: .normal)
        b.tintColor = .label
        b.accessibilityIdentifier = id
        b.accessibilityLabel = label
        b.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        b.widthAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        return b
    }

    private static func thumb() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 14, height: 14)).image { _ in
            UIColor.white.setFill()
            UIBezierPath(ovalIn: CGRect(x: 1, y: 1, width: 12, height: 12)).fill()
        }
    }

    private func scrubbed(live: Bool) {
        let p = AudioPlayback.shared
        let t = Double(slider.value) * p.duration
        elapsed.text = audioClock(t)
        remaining.text = "-" + audioClock(p.duration - t)
        if !live || !p.isPlaying { p.seek(to: t) }
    }

    func update() {
        let p = AudioPlayback.shared
        guard let r = p.recording else { return }
        title.text = r.title
        if !scrubbing {
            slider.value = p.duration > 0 ? Float(p.currentTime / p.duration) : 0
            elapsed.text = audioClock(p.currentTime)
            remaining.text = "-" + audioClock(max(0, p.duration - p.currentTime))
        }
        play.setImage(NibIcon.image(p.isPlaying ? "pause.fill" : "play.fill",
                              configuration: UIImage.SymbolConfiguration(pointSize: 26)), for: .normal)
        play.accessibilityLabel = p.isPlaying ? "Pause" : "Play"
        speed.setTitle(AudioPlayback.rateTitle(p.rate), for: .normal)
        replay.setImage(NibIcon.image("writing", pointSize: 18, selected: p.replay), for: .normal)
        replay.tintColor = p.replay ? .tintColor : .secondaryLabel
        replay.accessibilityValue = p.replay ? "On" : "Off"
        let key = "\(r.id)-\(r.pageMarks.count)-\(Int(dots.bounds.width))"
        if shownMarksFor != key { layoutMarks(r) ; shownMarksFor = key }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let r = AudioPlayback.shared.recording { layoutMarks(r) }
    }

    /// Timeline dots: where the writing moved to another page (tap to play from there).
    private func layoutMarks(_ r: AudioRecording) {
        markButtons.forEach { $0.0.removeFromSuperview() }
        markButtons = []
        let d = max(r.duration, AudioPlayback.shared.duration)
        guard d > 0, dots.bounds.width > 0 else { return }
        for (i, m) in r.pageMarks.enumerated() {
            let b = UIButton(type: .custom)
            let x = 7 + CGFloat(m.t / d) * (dots.bounds.width - 14)
            b.frame = CGRect(x: x - 7, y: 0, width: 14, height: 14)
            let dot = UIView(frame: CGRect(x: 4, y: 4, width: 6, height: 6))
            dot.backgroundColor = .systemOrange
            dot.layer.cornerRadius = 3
            dot.isUserInteractionEnabled = false
            b.addSubview(dot)
            b.accessibilityIdentifier = "audio.player.mark.\(i)"
            b.accessibilityLabel = "Page change at \(audioClock(m.t))"
            b.addAction(UIAction { [weak self] _ in self?.onSeekToMark?(m) }, for: .primaryActionTriggered)
            dots.addSubview(b)
            markButtons.append((b, m))
        }
    }
}
