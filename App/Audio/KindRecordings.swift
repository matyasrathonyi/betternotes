import UIKit
import NibFormat
import NibStore

/// The recordings list with playback for whiteboards and text
/// documents, built from the notebook's pieces: `AudioSidebarView` (blue `Record`, red `Stop`
/// while recording) holding `AudioListView` (rows with Rename, Export Audio, Delete and the
/// player card). Recording itself stays with `KindAudio`: Record here presses the tool row's
/// microphone, so both buttons start and stop the same clip.
///
/// Entry points: on a whiteboard, the boards sidebar's second segment (the same page
/// and microphone glyph as the notebook's Audio tab); on a text document, the second segment
/// of its sidebar (TextDocSidebar.swift). On both, the recording pill's time opens the
/// list, as in notebooks.
@MainActor
final class KindRecordings {
    private weak var host: KindEditorController?
    private let notebookID: () async -> String?
    /// A page mark was tapped in the player (a board id on whiteboards).
    var onPageMark: ((PageID) -> Void)?
    let tab = AudioSidebarView()
    let list = AudioListView()
    private var audio: NotebookAudio?
    private var id: String?
    private var observers: [NSObjectProtocol] = []
    private var recordDefault: UIButton.Configuration?
    /// The tool row's microphone (Record and Stop go through it).
    weak var recordButton: UIButton?

    init(host: KindEditorController, notebookID: @escaping () async -> String?) {
        self.host = host
        self.notebookID = notebookID
        tab.accessibilityIdentifier = "kind.audio"
        recordDefault = tab.recordButton.configuration
        tab.onRecord = { [weak self] _ in self?.recordButton?.sendActions(for: .primaryActionTriggered) }
        list.translatesAutoresizingMaskIntoConstraints = false
        tab.addSubview(list)
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: tab.topAnchor, constant: 12),
            list.leadingAnchor.constraint(equalTo: tab.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: tab.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: tab.recordButton.topAnchor, constant: -16),
        ])
        list.actions = .init(select: { [weak self] r in self?.select(r) },
                             rename: { [weak self] r in self?.rename(r) },
                             export: { [weak self] r, anchor in self?.export(r, anchor: anchor) },
                             delete: { [weak self] r in self?.delete(r) },
                             seekToMark: { [weak self] m in self?.seek(to: m) })
        list.player.onSeekToMark = { [weak self] m in self?.seek(to: m) }
        // Note Replay fades notebook ink by time; boards and text documents have no such view.
        Self.find(id: "audio.player.replay", in: list.player)?.isHidden = true

        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AudioCenter.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        observers.append(nc.addObserver(forName: AudioCenter.listChanged, object: nil, queue: .main) { [weak self] note in
            let changed = note.userInfo?["notebookID"] as? String
            MainActor.assumeIsolated {
                guard let self, changed == nil || changed == self.id else { return }
                Task { await self.reload() }
            }
        })
        Task { await start() }
    }

    isolated deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    private func start() async {
        guard let host else { return }
        for _ in 0..<100 {
            if let id = await notebookID() {
                self.id = id
                list.notebookID = id
                audio = AudioCenter.shared.store(for: host.url)
                #if DEBUG
                await debugSeed()
                #endif
                await reload()
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-NibKindRecordings") {
                    try? await Task.sleep(for: .milliseconds(600))
                    onDebugShow?()
                }
                #endif
                return
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// DEBUG: opens the list once it is loaded (`-NibKindRecordings`, screenshot scenes).
    var onDebugShow: (() -> Void)?

    #if DEBUG
    /// `-NibAudioSeed` (as in notebooks, AudioDebug.swift): two recordings when there are none.
    private func debugSeed() async {
        guard ProcessInfo.processInfo.arguments.contains("-NibAudioSeed"), let audio,
              ((try? await audio.load()) ?? AudioIndex()).recordings.isEmpty else { return }
        let lecture = AudioRecording(title: "Lecture", createdAt: Date.nibNow().addingTimeInterval(-3600), duration: 90,
                                     spans: [AudioSpan(start: Date().timeIntervalSince1970 - 3600, offset: 0, duration: 90)])
        let second = AudioRecording(title: "Recording 2", createdAt: Date.nibNow().addingTimeInterval(-600), duration: 42,
                                    spans: [AudioSpan(start: Date().timeIntervalSince1970 - 600, offset: 0, duration: 42)])
        for (r, seconds) in [(lecture, 90.0), (second, 42.0)] {
            guard let data = await AudioDebug.tone(seconds: seconds) else { continue }
            try? await audio.add(r, audio: data)
        }
    }
    #endif

    func reload() async {
        guard let audio else { return }
        let index = (try? await audio.load()) ?? AudioIndex()
        list.show(index.recordings)
        refresh()
    }

    func refresh() {
        list.refresh()
        let center = AudioCenter.shared
        let here = center.state != .idle && id != nil && center.recordingNotebookID == id
        guard let c = recordDefault else { return }
        // Record stays in place, dimmed while this document records; the toolbar
        // pill owns the clock, pause and stop.
        tab.recordButton.configuration = c
        tab.recordButton.isEnabled = !here
        tab.recordButton.accessibilityLabel = "Record"
    }

    // MARK: List actions (as in the notebook's Audio tab)

    private func select(_ r: AudioRecording) {
        guard let audio, let id else { return }
        let playback = AudioPlayback.shared
        if playback.recording?.id == r.id, playback.notebookID == id {
            playback.toggle()
            return
        }
        if AudioCenter.shared.state == .recording {
            host?.showError("Stop recording to play a recording.")
            return
        }
        Task {
            do {
                let data = try await audio.audioData(r.id)
                try AudioPlayback.shared.load(r, data: data, notebookID: id)
                AudioPlayback.shared.play()
            } catch {
                host?.showError("This recording could not be played. It may not have downloaded yet.")
            }
        }
    }

    private func seek(to m: AudioPageMark) {
        AudioPlayback.shared.seek(to: m.t)
        onPageMark?(m.pageId)
    }

    private func rename(_ r: AudioRecording) {
        let alert = UIAlertController(title: "Rename Recording", message: nil, preferredStyle: .alert)
        alert.addTextField { f in
            f.text = r.title
            f.clearButtonMode = .always
            f.accessibilityIdentifier = "audio.rename.field"
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        let renameAction = UIAlertAction(title: "Rename", style: .default) { [weak self, weak alert] _ in
            guard let self, let audio, let title = alert?.textFields?.first?.text else { return }
            Task {
                do {
                    try await audio.rename(r.id, to: title)
                    AudioPlayback.shared.renamed(r.id, to: title.trimmingCharacters(in: .whitespacesAndNewlines))
                    await self.reload()
                } catch {
                    self.host?.showError("The recording could not be renamed: \(error.localizedDescription)")
                }
            }
        }
        alert.addAction(renameAction)
        // The confirm button reads as enabled (bold, blue) like the other rename alerts.
        alert.preferredAction = renameAction
        host?.presentOnTop(alert)
    }

    private func delete(_ r: AudioRecording) {
        let alert = UIAlertController(title: "Delete \u{201C}\(r.title)\u{201D}?",
                                      message: "This recording will be deleted from the document.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            guard let self, let audio else { return }
            if AudioPlayback.shared.recording?.id == r.id { AudioPlayback.shared.stop() }
            Task {
                do {
                    try await audio.delete(r.id)
                    await self.reload()
                } catch {
                    self.host?.showError("The recording could not be deleted: \(error.localizedDescription)")
                }
            }
        })
        host?.presentOnTop(alert)
    }

    private func export(_ r: AudioRecording, anchor: UIView) {
        guard let audio else { return }
        Task {
            do {
                let folder = FileManager.default.temporaryDirectory.appending(path: "Export-\(UUID().uuidString)", directoryHint: .isDirectory)
                let file = try await audio.exportFile(r.id, to: folder)
                let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
                share.popoverPresentationController?.sourceView = anchor
                share.popoverPresentationController?.sourceRect = anchor.bounds
                share.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: folder) }
                host?.presentOnTop(share)
            } catch {
                host?.showError("The recording could not be exported: \(error.localizedDescription)")
            }
        }
    }

    static func find(id: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == id { return view }
        for sub in view.subviews { if let v = find(id: id, in: sub) { return v } }
        return nil
    }

    static func find<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
        for sub in view.subviews {
            if let t = sub as? T { return t }
            if let t = find(type, in: sub) { return t }
        }
        return nil
    }
}

// MARK: Whiteboards: the boards sidebar's second segment

extension BoardsSidebar {
    /// Puts `recordings.tab` over the boards list while the second segment is chosen, and titles the
    /// sidebar `Audio` there (the notebook's Audio tab title).
    func installRecordings(_ recordings: KindRecordings) {
        let tab = recordings.tab
        tab.backgroundColor = backgroundColor
        tab.isHidden = true
        tab.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tab)
        NSLayoutConstraint.activate([
            tab.topAnchor.constraint(equalTo: segments.bottomAnchor, constant: 0),
            tab.leadingAnchor.constraint(equalTo: leadingAnchor),
            tab.trailingAnchor.constraint(equalTo: trailingAnchor),
            tab.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        segments.setEnabled(true, forSegmentAt: 1)
        segments.accessibilityIdentifier = "whiteboard boards"
        let title = subviews.compactMap { $0 as? UILabel }.first { $0.text == "Boards" }
        segments.addAction(UIAction { [weak self, weak tab, weak title] _ in
            guard let self, let tab else { return }
            let audio = segments.selectedSegmentIndex == 1
            tab.isHidden = !audio
            title?.text = audio ? "Audio" : "Boards"
            if audio { recordings.refresh() }
        }, for: .valueChanged)
    }

    /// Shows the Audio segment (the recording pill's time).
    func showRecordings() {
        segments.selectedSegmentIndex = 1
        segments.sendActions(for: .valueChanged)
    }
}

extension WhiteboardViewController {
    /// Hook (WhiteboardViewController.configureChrome, after `kindAudio.install()`).
    func installRecordings() {
        let recordings = KindRecordings(host: self, notebookID: { [weak self] in await self?.package?.manifest.id })
        recordings.recordButton = topBar.button(for: .record)
        recordings.onPageMark = { [weak self] page in
            guard let self, boards.contains(where: { $0.id == page.rawValue }) else { return }
            sidebarSelect(page.rawValue)
        }
        sidebar.installRecordings(recordings)
        let show = { [weak self] in
            guard let self else { return }
            if !isSidebarShown { setSidebar(shown: true) }
            sidebar.showRecordings()
        }
        kindAudio.pill.onOpenAudio = show
        recordings.onDebugShow = show
    }
}
