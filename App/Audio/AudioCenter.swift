import AVFoundation
import UIKit
import NibFormat
import NibStore

/// The one recording of the app (one clip at a time, and it keeps recording
/// while the user switches notebooks or apps). Audio goes to a crash-safe staging file (ADTS, FORMAT.md
/// section 12) and is moved into the notebook on Stop, or on the next open after a crash.
@MainActor
final class AudioCenter {
    static let shared = AudioCenter()
    /// Posted on the main queue whenever recording state changes (and twice a second while recording).
    static let changed = Notification.Name("NibAudioChanged")
    /// `userInfo["notebookID"]`: a recording of that notebook was saved, renamed or deleted.
    static let listChanged = Notification.Name("NibAudioListChanged")

    enum State: Equatable { case idle, recording, paused }

    struct Active {
        var staged: RecordingStaging.State
        var folder: URL
        var recorder: AVAudioRecorder
        /// Audio seconds before the current span.
        var committed: Double
        /// Wall clock (Unix seconds) when the current span began, nil while paused.
        var spanStart: Double?
        /// The system paused us (call, Siri, another app's audio).
        var interrupted = false
    }

    private(set) var active: Active?
    var state: State { active == nil ? .idle : active?.spanStart == nil ? .paused : .recording }
    /// Seconds recorded so far.
    var elapsed: Double {
        guard let a = active else { return 0 }
        return a.committed + (a.spanStart.map { Date().timeIntervalSince1970 - $0 } ?? 0)
    }
    /// The seconds every clock shows (toolbar pill, Audio row, Stop button), read once
    /// per change notification, so two views refreshed a moment apart never show 0:04 and 0:05.
    private(set) var clockElapsed: Double = 0
    var recordingNotebookID: String? { active?.staged.notebookID }
    var recordingTitle: String? { active?.staged.title }

    /// One `NotebookAudio` per package path, shared by the editor, the recorder and recovery.
    private var stores: [String: NotebookAudio] = [:]
    private var timer: Timer?
    private var ticks = 0
    private var observers: [NSObjectProtocol] = []
    private var recovered = false
    /// Quick Record: start recording as soon as this notebook's editor is ready.
    var pendingAutoStart: URL?
    /// Message for the user (shown by the editor that is on screen).
    var onMessage: ((String) -> Void)?

    static var support: URL {
        URL.applicationSupportDirectory.appending(path: "Nib", directoryHint: .isDirectory)
    }

    private init() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
            let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let rawOptions = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            MainActor.assumeIsolated {
                AudioCenter.shared.interruption(rawType.flatMap(AVAudioSession.InterruptionType.init),
                                                options: AVAudioSession.InterruptionOptions(rawValue: rawOptions ?? 0))
            }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                guard AudioCenter.shared.active != nil else { return }
                AudioCenter.shared.onMessage?("Recording stopped because the system's audio restarted. What was recorded is saved.")
                Task { await AudioCenter.shared.stop() }
            }
        })
        observers.append(nc.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AudioCenter.shared.terminate() }
        })
    }

    func store(for url: URL) -> NotebookAudio {
        let key = url.standardizedFileURL.path
        if let s = stores[key] { return s }
        let s = NotebookAudio(url: url)
        stores[key] = s
        return s
    }

    private func post() {
        clockElapsed = elapsed
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    func postListChanged(_ notebookID: String) {
        NotificationCenter.default.post(name: Self.listChanged, object: nil, userInfo: ["notebookID": notebookID])
    }

    // MARK: Start, pause, stop

    enum StartError: Error { case denied, busy(String), failed(String) }

    /// Starts recording into the notebook at `packageURL`. One recording at a time.
    func start(packageURL: URL, notebookID: String, page: PageID?) async throws {
        if let active {
            if active.staged.notebookID == notebookID { return }
            throw StartError.busy("Betternotes records one clip at a time. Stop the recording in the other notebook first.")
        }
        recoverOnce()
        switch AVAudioApplication.shared.recordPermission {
        case .denied: throw StartError.denied
        case .undetermined:
            guard await AVAudioApplication.requestRecordPermission() else { throw StartError.denied }
        default: break
        }
        // Free space for at least an hour of audio (about 29 MB) on top of the reserve.
        if let free = FreeSpace.available(at: Self.support), free < FreeSpace.reserve + Self.bytesPerHour {
            throw StartError.failed("There is not enough free space to record (\(FreeSpace.describe(free)) free). Free up space in Settings > General > Storage.")
        }
        let audio = store(for: packageURL)
        let list = (try? await audio.load()) ?? AudioIndex()
        guard active == nil else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
            try session.setActive(true)
        } catch {
            throw StartError.failed("The microphone could not be started: \(error.localizedDescription)")
        }
        var staged = RecordingStaging.State(notebookID: notebookID, packagePath: packageURL.path, title: list.nextTitle())
        if let page { staged.pageMarks = [AudioPageMark(t: 0, pageId: page)] }
        let folder: URL
        let recorder: AVAudioRecorder
        do {
            folder = try RecordingStaging.create(staged, support: Self.support)
            recorder = try AVAudioRecorder(url: folder.appending(path: RecordingStaging.audioName), settings: Self.settings)
        } catch {
            throw StartError.failed("Recording could not start: \(error.localizedDescription)")
        }
        guard recorder.prepareToRecord(), recorder.record() else {
            try? FileManager.default.removeItem(at: folder)
            throw StartError.failed("Recording could not start. Another app may be using the microphone.")
        }
        let now = Date().timeIntervalSince1970
        staged.spans = [AudioSpan(start: now, offset: 0, duration: 0)]
        active = Active(staged: staged, folder: folder, recorder: recorder, committed: 0, spanStart: now)
        saveState()
        ticks = 0
        startTimer()
        post()
    }

    /// AAC-LC mono at 64 kbit/s, written as ADTS frames (the `.aac` extension).
    private static let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                                                  AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000,
                                                  AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue]
    private static let bytesPerHour: Int64 = 30 * 1_048_576

    func pause() {
        guard var a = active, let start = a.spanStart else { return }
        a.recorder.pause()
        let d = max(0, Date().timeIntervalSince1970 - start)
        a.committed += d
        if !a.staged.spans.isEmpty { a.staged.spans[a.staged.spans.count - 1].duration = d }
        a.spanStart = nil
        active = a
        saveState()
        // Battery (AUDIT 7.2): nothing changes while paused, so the ticker rests. The state is saved above and Resume
        // starts the ticker again with a save of its own. A page turned while paused gets its timeline mark on Resume
        // (the same audio time as before); one turned just before Stop gets none (no audio was recorded on it).
        stopTimer()
        post()
    }

    func resume() {
        guard var a = active, a.spanStart == nil else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        guard a.recorder.record() else {
            onMessage?("Recording could not resume. Another app may be using the microphone.")
            return
        }
        let now = Date().timeIntervalSince1970
        a.staged.spans.append(AudioSpan(start: now, offset: a.committed, duration: 0))
        a.spanStart = now
        a.interrupted = false
        active = a
        saveState()
        startTimer()
        post()
    }

    /// Stops and saves into the notebook. A notebook that cannot take it now (locked again, moved,
    /// full) keeps it in staging; it is added the next time the notebook opens.
    @discardableResult
    func stop() async -> AudioRecording? {
        guard active != nil else { return nil }
        if state == .recording { pause() }
        guard var a = active else { return nil }
        a.recorder.stop()
        a.staged.isOpen = false
        active = a
        saveState()
        active = nil
        stopTimer()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        post()
        let item = RecordingStaging.Item(folder: a.folder, state: a.staged)
        let url = URL(filePath: a.staged.packagePath)
        do {
            let outcome = try await RecordingStaging.finish(item, into: store(for: url))
            postListChanged(a.staged.notebookID)
            if case .saved(let r) = outcome { return r }
        } catch {
            onMessage?("The recording is kept on this device and will be added to the notebook the next time it opens.")
        }
        return nil
    }

    // MARK: Page marks

    /// The user is on `page` of the notebook being recorded: a timeline dot from now on.
    func noteCurrentPage(_ page: PageID, notebookID: String) {
        guard var a = active, a.staged.notebookID == notebookID, a.staged.pageMarks.last?.pageId != page else { return }
        a.staged.pageMarks.append(AudioPageMark(t: (elapsed * 10).rounded() / 10, pageId: page))
        active = a
        saveState()
    }

    // MARK: Ticks, interruptions, termination

    private func startTimer() {
        timer?.invalidate()
        // `ticks` goes on across a pause (set to 0 at the start): a pause and resume more often than every 30 s still
        // gets the free space check and the 10 s saves.
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated {
                EnergyRegistry.fired("audioRecord")
                AudioCenter.shared.tick()
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard var a = active else { return }
        ticks += 1
        if let start = a.spanStart, !a.staged.spans.isEmpty {
            a.staged.spans[a.staged.spans.count - 1].duration = max(0, Date().timeIntervalSince1970 - start)
            active = a
        }
        if ticks % 20 == 0 { saveState() }   // every 10 s
        if ticks % 60 == 0, let free = FreeSpace.available(at: Self.support), free < FreeSpace.reserve + 20 * 1_048_576 {
            onMessage?("Recording stopped: storage is almost full (\(FreeSpace.describe(free)) free). What was recorded is saved.")
            Task { await stop() }
            return
        }
        post()
    }

    private func saveState() {
        guard let a = active else { return }
        try? RecordingStaging.save(a.staged, in: a.folder)
    }

    private func interruption(_ type: AVAudioSession.InterruptionType?, options: AVAudioSession.InterruptionOptions) {
        guard active != nil else { return }
        switch type {
        case .began:
            if state == .recording {
                pause()
                active?.interrupted = true
                onMessage?("Recording paused while another app uses audio.")
            }
        case .ended:
            if active?.interrupted == true, options.contains(.shouldResume) { resume() }
        default: break
        }
    }

    /// The app is quitting: close the file and save the state; the next launch finishes it.
    private func terminate() {
        guard active != nil else { return }
        if state == .recording { pause() }
        active?.recorder.stop()
        active?.staged.isOpen = false
        saveState()
    }

    // MARK: Recovery

    /// Finishes recordings left by a crash or a stop that could not save. `notebookID` limits it to
    /// one notebook (it just opened, so it is unlocked); without it, every unlocked notebook whose
    /// package is still where it was.
    func recoverStaged(notebookID: String? = nil, packageURL: URL? = nil) async {
        let items = RecordingStaging.list(support: Self.support).filter { $0.state.id != active?.staged.id }
        for item in items {
            if let notebookID, item.state.notebookID != notebookID { continue }
            let url = packageURL ?? URL(filePath: item.state.packagePath)
            guard FileManager.default.fileExists(atPath: url.path),
                  !PackageFiles.needsUnlock(url.appending(path: NibFormat.manifestFileName)) else { continue }
            if (try? await RecordingStaging.finish(item, into: store(for: url))) != nil {
                postListChanged(item.state.notebookID)
            }
        }
    }

    /// Once per launch, the first time audio is used.
    func recoverOnce() {
        guard !recovered else { return }
        recovered = true
        Task { await recoverStaged() }
    }
}
