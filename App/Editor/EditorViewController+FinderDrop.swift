import UIKit
import UniformTypeIdentifiers
import NibStore

/// The Mac: a PDF dragged from Finder onto an open notebook adds its pages after the current page (Add Page >
/// After > Import's path, `insertPDF`; a protected PDF asks for its password). Only while the notebook can take
/// pages; otherwise the drag shows the no-drop cursor.
extension EditorViewController {
    func installFinderPDFDrop() {
        guard LibraryFinder.isOn else { return }
        objects.acceptsPDFDrop = { [weak self] in
            guard let self else { return false }
            return canEditPages && !isClosing && topBar.addPageButton.isEnabled
        }
        objects.dropPDFs = { [weak self] providers in self?.insertDroppedPDFs(providers) }
    }

    /// The pages of each PDF, in the order dropped, after the page current at the drop.
    func insertDroppedPDFs(_ providers: [NSItemProvider]) {
        guard !providers.isEmpty else { return }
        let at = stack.currentIndex + 1
        Task { @MainActor [weak self] in
            var files: [(data: Data, name: String)] = []
            for provider in providers {
                let name = provider.suggestedName.map { ($0 as NSString).deletingPathExtension } ?? "PDF"
                let data: Data? = await withCheckedContinuation { done in
                    _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.pdf.identifier) { data, _ in
                        done.resume(returning: data)
                    }
                }
                if let data { files.append((data, name)) }
            }
            guard let self else { return }
            if files.count < providers.count { showError("Betternotes could not read that PDF.") }
            // In the order dropped, each after the pages of the one before; a protected one waits for its password
            // (skipped when cancelled).
            var index = at
            for file in files {
                var data = file.data
                if PDFInspector.needsPassword(data) {
                    guard let unlocked = await unlockedPDF(data, name: file.name) else { continue }
                    data = unlocked
                }
                let before = session?.pages.count ?? 0
                await insertPDF(data, name: file.name, at: index)
                index += max(0, (session?.pages.count ?? 0) - before)
            }
        }
    }

    /// A copy of a protected PDF without its password, asked for until it is right; nil when cancelled.
    private func unlockedPDF(_ data: Data, name: String) async -> Data? {
        var wrong = false
        while true {
            guard let password = await askPassword(for: name, wrong: wrong) else { return nil }
            if let copy = await Task.detached(operation: { try? PDFInspector.unlockedCopy(of: data, password: password, name: name) }).value {
                return copy
            }
            wrong = true
        }
    }

    /// The password, or nil when cancelled, when there is no window to ask in, or when the alert goes away
    /// without an answer (the notebook closed): the drop never waits for ever.
    private func askPassword(for name: String, wrong: Bool) async -> String? {
        guard view.window != nil, !isClosing else { return nil }
        return await withCheckedContinuation { done in
            let once = OnceAnswer { done.resume(returning: $0) }
            let alert = GoneAlert(
                title: wrong ? "Wrong Password" : "Password Required",
                message: "\u{201C}\(name)\u{201D} is protected with a password. Enter it to import the PDF.", preferredStyle: .alert)
            alert.addTextField { f in
                f.placeholder = "Password"
                f.isSecureTextEntry = true
                f.textContentType = .password
            }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in once.answer(nil) })
            alert.addAction(UIAlertAction(title: "Import", style: .default) { [weak alert] _ in
                once.answer(alert?.textFields?.first?.text ?? "")
            })
            // Gone without a button (the notebook closed): no answer. A button's handler may run only after the alert
            // has left, so this waits a moment and the first answer counts.
            alert.onGone = { once.answer(nil) }
            presentOnTop(alert)
        }
    }
}

/// The first answer to an alert, passed on once.
@MainActor
private final class OnceAnswer {
    private var answered = false
    private let resume: (String?) -> Void
    init(_ resume: @escaping (String?) -> Void) { self.resume = resume }
    func answer(_ value: String?) {
        guard !answered else { return }
        answered = true
        resume(value)
    }
}

/// An alert that says, a moment after it has left the screen, that it is gone.
private final class GoneAlert: UIAlertController {
    var onGone: (@MainActor () -> Void)?
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // The callback itself, not the alert: it runs even when the alert is freed in the meantime.
        guard let gone = onGone else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            gone()
        }
    }
}
