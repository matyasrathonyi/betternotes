import UIKit
import NibFormat

/// Record on whiteboards and text documents. The clip goes to the document's own `audio/` folder through
/// `AudioCenter` (FORMAT.md section 12, the same as a notebook's); the tool row's microphone turns red
/// while this document records, and the recording pill (time, pause, stop) sits at the bottom right.
/// Tapping Record again stops. A recordings list with playback for these kinds is not built yet.
@MainActor
final class KindAudio {
    private weak var host: KindEditorController?
    private weak var button: UIButton?
    private let notebookID: () async -> String?
    private let page: () -> PageID?
    let pill = AudioPill()
    private var id: String?
    private var observer: NSObjectProtocol?
    private var red = false
    private var wrapped: UIButton.ConfigurationUpdateHandler?

    init(host: KindEditorController, button: UIButton?, notebookID: @escaping () async -> String?, page: @escaping () -> PageID?) {
        self.host = host
        self.button = button
        self.notebookID = notebookID
        self.page = page
    }

    /// Adds the pill to the host's view, above `bottomAnchor` (the board keeps its zoom capsule at
    /// the bottom left, so the pill stays at the right as in notebooks).
    func install() {
        guard let host else { return }
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.onStop = { Task { _ = await AudioCenter.shared.stop() } }
        pill.onOpenAudio = nil
        host.view.addSubview(pill)
        NSLayoutConstraint.activate([
            pill.trailingAnchor.constraint(equalTo: host.view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            pill.bottomAnchor.constraint(equalTo: host.view.safeAreaLayoutGuide.bottomAnchor, constant: -20),
        ])
        observer = NotificationCenter.default.addObserver(forName: AudioCenter.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        AudioCenter.shared.recoverOnce()
        Task { id = await notebookID(); refresh() }
    }

    isolated deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private var recordingHere: Bool {
        let c = AudioCenter.shared
        return c.state != .idle && id != nil && c.recordingNotebookID == id
    }

    func recordTapped() {
        if recordingHere {
            Task { _ = await AudioCenter.shared.stop() }
            return
        }
        guard let host else { return }
        AudioCenter.shared.onMessage = { [weak host] m in host?.showError(m) }
        if AudioPlayback.shared.isPlaying { AudioPlayback.shared.pause() }
        let url = host.url
        let page = page()
        Task {
            guard let id = await notebookID() else { return }
            self.id = id
            do {
                try await AudioCenter.shared.start(packageURL: url, notebookID: id, page: page)
            } catch AudioCenter.StartError.denied {
                let alert = UIAlertController(title: "Microphone Access Is Off",
                                              message: "To record audio in your notes, allow Betternotes to use the microphone in Settings.",
                                              preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
                alert.addAction(UIAlertAction(title: "Open Settings", style: .default) { _ in
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                })
                host.presentOnTop(alert)
            } catch AudioCenter.StartError.busy(let m), AudioCenter.StartError.failed(let m) {
                host.showError(m)
            } catch {
                host.showError(error.localizedDescription)
            }
        }
    }

    private func refresh() {
        let here = recordingHere
        pill.update(recordingHere: here, playingHere: false)
        if here, let page = page(), let id { AudioCenter.shared.noteCurrentPage(page, notebookID: id) }
        guard let b = button, red != here else { return }
        red = here
        if b.configuration != nil {
            // The tool row's own handler sets the icon colour; this one runs after it.
            if wrapped == nil {
                wrapped = b.configurationUpdateHandler ?? { _ in }
                b.configurationUpdateHandler = { [weak self] b in
                    self?.wrapped?(b)
                    guard self?.red == true, b.isEnabled else { return }
                    var c = b.configuration
                    c?.baseForegroundColor = .systemRed
                    b.configuration = c
                }
            }
            b.setNeedsUpdateConfiguration()
        } else {
            b.tintColor = here ? .systemRed : nil
        }
    }
}
