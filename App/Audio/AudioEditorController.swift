import AVFoundation
import UIKit
import NibFormat
import NibStore

/// Audio in one notebook editor. Gives the tool row's `Record` button and the `Show Recordings`
/// accessory their actions, fills the sidebar's Audio tab (`AudioSidebarView`) with the recordings and the
/// player, shows the recording pill, notes page changes while recording, and runs Note Replay.
@MainActor
final class AudioEditorController {
    private weak var editor: EditorViewController?
    let pill = AudioPill()
    private(set) lazy var replay = NoteReplay(editor: editor!)
    private var list: AudioListView?
    private weak var audioTab: AudioSidebarView?
    private var pillTop: NSLayoutConstraint?
    /// The sub-bar keeps clear of the pill while both share the row under the tool row
    /// (the pill covered the sub-bar's right end).
    private var subBarClear: NSLayoutConstraint?
    private var observers: [NSObjectProtocol] = []
    private var audio: NotebookAudio?
    private var notebookID: String?
    private var packageURL: URL?
    private var recordDefaultConfig: UIButton.Configuration?
    private var recordRed = false
    private var wrappedRecordHandler: UIButton.ConfigurationUpdateHandler?
    private static var byHost: [ObjectIdentifier: Weak] = [:]
    private struct Weak { weak var value: AudioEditorController? }

    init(editor: EditorViewController) {
        self.editor = editor
    }

    func install() {
        guard let editor else { return }
        editor.topBar.setAction({ [weak self] in self?.recordTapped() }, for: .record)
        editor.topBar.setAccessoryAction({ [weak self] in self?.showRecordings() }, for: .showRecordings)
        AudioSidebarView.recorder = { anchor in AudioEditorController.controller(containing: anchor)?.sidebarRecordTapped() }
        Self.byHost = Self.byHost.filter { $0.value.value != nil }
        Self.byHost[ObjectIdentifier(editor.view)] = Weak(value: self)

        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.onOpenAudio = { [weak self] in self?.showRecordings() }
        pill.onStop = { [weak self] in self?.stopRecording() }
        editor.view.addSubview(pill)
        // Top right under the tool row, the Time Keeper's anchor, and under
        // the Time Keeper while it shows (`pillTop` is set in `refresh`).
        pillTop = pill.topAnchor.constraint(equalTo: editor.topBar.bottomAnchor, constant: AudioPill.topGap)
        NSLayoutConstraint.activate([
            // 16 pt from the screen edge like the other floating capsules.
            pill.trailingAnchor.constraint(equalTo: editor.view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            pillTop!,
        ])
        // Above the sub-bar's centring (750): it moves left only as far as the pill needs.
        subBarClear = editor.options.trailingAnchor.constraint(lessThanOrEqualTo: pill.leadingAnchor, constant: -12)
            .withPriority(UILayoutPriority(760))
        let sentinel = WindowSentinel()
        sentinel.onWindow = { [weak self] in self?.windowChanged($0) }
        editor.view.addSubview(sentinel)
        installList()

        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AudioCenter.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        observers.append(nc.addObserver(forName: AudioCenter.listChanged, object: nil, queue: .main) { [weak self] note in
            let id = note.userInfo?["notebookID"] as? String
            MainActor.assumeIsolated {
                guard let self, id == nil || id == self.notebookID else { return }
                Task { await self.reloadList() }
            }
        })
        AudioCenter.shared.recoverOnce()
        Task { await waitForSession() }
    }

    static func controller(containing view: UIView) -> AudioEditorController? {
        var v: UIView? = view
        while let current = v {
            if let c = byHost[ObjectIdentifier(current)]?.value { return c }
            v = current.superview
        }
        return nil
    }

    /// The Audio tab view inside the sidebar (found once; it is a private view of `PagesSidebar`).
    private func installList() {
        guard let editor, let tab = Self.find(AudioSidebarView.self, in: editor.sidebar) else { return }
        audioTab = tab
        recordDefaultConfig = tab.recordButton.configuration
        let list = AudioListView()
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
        self.list = list
    }

    private static func find<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
        for sub in view.subviews {
            if let t = sub as? T { return t }
            if let t = find(type, in: sub) { return t }
        }
        return nil
    }

    // MARK: Session

    private func waitForSession() async {
        for _ in 0..<300 {
            guard let editor else { return }
            if let session = editor.session {
                await sessionReady(session)
                return
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func sessionReady(_ session: NotebookSession) async {
        let url = await session.package.url
        notebookID = session.notebookID
        packageURL = url
        list?.notebookID = session.notebookID
        audio = AudioCenter.shared.store(for: url)
        await AudioCenter.shared.recoverStaged(notebookID: session.notebookID, packageURL: url)
        await reloadList()
        #if DEBUG
        await AudioDebug.apply(to: self, session: session)
        #endif
        if let pending = AudioCenter.shared.pendingAutoStart,
           pending.standardizedFileURL.path == editor?.notebookURL.standardizedFileURL.path {
            AudioCenter.shared.pendingAutoStart = nil
            startRecording()
        }
        refresh()
    }

    func reloadList() async {
        guard let audio else { return }
        let index = (try? await audio.load()) ?? AudioIndex()
        list?.show(index.recordings)
        refresh()
    }

    var notebookAudio: NotebookAudio? { audio }
    var listView: AudioListView? { list }

    // MARK: Recording

    /// The tool row's `Record`: starts recording; while this notebook records, opens the
    /// Audio tab where the live clip and Stop are.
    func recordTapped() {
        if AudioCenter.shared.state != .idle, AudioCenter.shared.recordingNotebookID == notebookID {
            showRecordings()
        } else {
            startRecording()
        }
    }

    /// The Audio tab's blue `Record`, which turns into a red `Stop` while recording.
    func sidebarRecordTapped() {
        if AudioCenter.shared.state != .idle, AudioCenter.shared.recordingNotebookID == notebookID {
            stopRecording()
        } else {
            startRecording()
        }
    }

    func startRecording() {
        guard let editor, let session = editor.session, let url = packageURL else { return }
        AudioCenter.shared.onMessage = { [weak editor] m in editor?.showError(m) }
        if AudioPlayback.shared.isPlaying { AudioPlayback.shared.pause() }
        let page = session.pages.indices.contains(editor.stack.currentIndex) ? session.pages[editor.stack.currentIndex].id : nil
        Task {
            do {
                try await AudioCenter.shared.start(packageURL: url, notebookID: session.notebookID, page: page)
            } catch AudioCenter.StartError.denied {
                microphoneDenied()
            } catch AudioCenter.StartError.busy(let m), AudioCenter.StartError.failed(let m) {
                editor.showError(m)
            } catch {
                editor.showError(error.localizedDescription)
            }
        }
    }

    func stopRecording() {
        Task { _ = await AudioCenter.shared.stop() }
    }

    private func microphoneDenied() {
        let alert = UIAlertController(title: "Microphone Access Is Off",
                                      message: "To record audio in your notes, allow Betternotes to use the microphone in Settings.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Open Settings", style: .default) { _ in
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        })
        editor?.presentOnTop(alert)
    }

    /// Accessories > `Show Recordings`: the sidebar on its Audio tab.
    func showRecordings() {
        guard let editor else { return }
        if !editor.isSidebarShown { editor.setSidebar(shown: true) }
        editor.sidebar.select(tab: 2)
        refresh()
    }

    // MARK: List actions

    private func select(_ r: AudioRecording) {
        guard let audio, let notebookID else { return }
        if AudioPlayback.shared.recording?.id == r.id, AudioPlayback.shared.notebookID == notebookID {
            AudioPlayback.shared.toggle()
            return
        }
        if AudioCenter.shared.state == .recording {
            editor?.showError("Stop recording to play a recording.")
            return
        }
        Task {
            do {
                let data = try await audio.audioData(r.id)
                try AudioPlayback.shared.load(r, data: data, notebookID: notebookID)
                AudioPlayback.shared.play()
            } catch {
                editor?.showError("This recording could not be played. It may not have downloaded yet.")
            }
        }
    }

    func load(_ r: AudioRecording, at fraction: Double, play: Bool) async {
        guard let audio, let notebookID, let data = try? await audio.audioData(r.id) else { return }
        try? AudioPlayback.shared.load(r, data: data, notebookID: notebookID)
        AudioPlayback.shared.seek(to: AudioPlayback.shared.duration * fraction)
        if play { AudioPlayback.shared.play() }
    }

    private func seek(to m: AudioPageMark) {
        AudioPlayback.shared.seek(to: m.t)
        guard let editor, let i = editor.session?.index(of: m.pageId) else { return }
        editor.stack.scrollTo(page: i, animated: true)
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
                    await self.reloadList()
                } catch {
                    self.editor?.showError("The recording could not be renamed: \(error.localizedDescription)")
                }
            }
        }
        alert.addAction(renameAction)
        // The confirm button reads as enabled (bold, blue) like the other rename alerts.
        alert.preferredAction = renameAction
        editor?.presentOnTop(alert)
    }

    private func delete(_ r: AudioRecording) {
        let alert = UIAlertController(title: "Delete \u{201C}\(r.title)\u{201D}?",
                                      message: "This recording will be deleted from the notebook.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            guard let self, let audio else { return }
            if AudioPlayback.shared.recording?.id == r.id { AudioPlayback.shared.stop() }
            Task {
                do {
                    try await audio.delete(r.id)
                    await self.reloadList()
                } catch {
                    self.editor?.showError("The recording could not be deleted: \(error.localizedDescription)")
                }
            }
        })
        editor?.presentOnTop(alert)
    }

    /// One recording as an `.m4a` through the share sheet.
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
                editor?.presentOnTop(share)
            } catch {
                editor?.showError("The recording could not be exported: \(error.localizedDescription)")
            }
        }
    }

    // MARK: State

    private func windowChanged(_ window: UIWindow?) {
        if window == nil {
            replay.end()
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard let self else { return }
                // The editor left the screen for good (closed, not a tab switch): pause its playback.
                if self.editor?.view.window == nil, AudioPlayback.shared.notebookID == self.notebookID {
                    AudioPlayback.shared.pause()
                }
            }
        } else {
            refresh()
        }
    }

    func refresh() {
        guard let editor else { return }
        let center = AudioCenter.shared
        let here = center.state != .idle && center.recordingNotebookID == notebookID && notebookID != nil
        let playback = AudioPlayback.shared
        let playingHere = playback.isLoaded && playback.notebookID == notebookID && notebookID != nil
        let audioTabShown = editor.isSidebarShown && audioTab.map { !$0.isHidden } == true
        pill.update(recordingHere: here, playingHere: playingHere && !audioTabShown)
        // The time read black on the dark capsule; the pill follows the editor's chrome.
        pill.overrideUserInterfaceStyle = editor.chromeStyle
        let timeKeeper = editor.accessories.isTimeKeeperShown
        pillTop?.constant = AudioPill.topGap
            + (timeKeeper ? AudioPill.timeKeeperStep + editor.accessories.timeKeeper.rowOffset : 0)
        let shareRow = !pill.isHidden && !timeKeeper
        if subBarClear?.isActive != shareRow { subBarClear?.isActive = shareRow }
        if here, let session = editor.session, session.pages.indices.contains(editor.stack.currentIndex) {
            center.noteCurrentPage(session.pages[editor.stack.currentIndex].id, notebookID: session.notebookID)
        }
        list?.refresh()
        updateRecordButtons(recordingHere: here)
        replay.update()
    }

    private func updateRecordButtons(recordingHere: Bool) {
        if let b = editor?.topBar.button(for: .record), recordRed != recordingHere {
            recordRed = recordingHere
            // The tool row's handler sets the icon colour; ours runs after it and turns the microphone red.
            if wrappedRecordHandler == nil {
                wrappedRecordHandler = b.configurationUpdateHandler ?? { _ in }
                b.configurationUpdateHandler = { [weak self] b in
                    self?.wrappedRecordHandler?(b)
                    guard self?.recordRed == true, b.isEnabled else { return }
                    var c = b.configuration
                    c?.baseForegroundColor = .systemRed
                    b.configuration = c
                }
            }
            b.accessibilityValue = recordingHere ? "Recording" : nil
            b.setNeedsUpdateConfiguration()
        }
        guard let button = audioTab?.recordButton, let c = recordDefaultConfig else { return }
        // The Audio tab keeps its Record button in place; while
        // this notebook records it is dimmed, and the toolbar pill owns the clock, pause and stop (a
        // red Stop with its own clock here made two stop controls and three clocks on one screen).
        button.configuration = c
        button.isEnabled = !recordingHere
        button.accessibilityLabel = "Record"
    }
}

/// Tells the audio controller when the editor's view enters or leaves a window.
private final class WindowSentinel: UIView {
    var onWindow: ((UIWindow?) -> Void)?
    override init(frame: CGRect) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindow?(window)
    }
}

// MARK: Hooks from the editor

extension EditorViewController {
    /// Hook (EditorViewController.swift, viewDidLoad): Record, Show Recordings, the Audio tab.
    func installAudio() {
        audio.install()
    }
}
