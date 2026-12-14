import UIKit

/// A finished file, staged whole in a temporary folder, saved where the person picks: the system's save panel on the
/// Mac, Files' export sheet on the iPad and the iPhone (`UIDocumentPickerViewController(forExporting:asCopy:)`). The
/// system copies the file; replacing one that exists is its question. The temporary folder is removed when the panel
/// closes, saved or not. Used by File > Convert (`TextConverter`) and File > Export As (`TextDocExchange`).
@MainActor
enum SavePanel {
    /// `folder`: where the panel starts (nil: where it was last). `scratch`: removed when the panel closes.
    static func present(_ file: URL, startingIn folder: URL? = nil, removing scratch: URL?, from host: UIViewController) {
        let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
        if let folder { picker.directoryURL = folder }
        picker.shouldShowFileExtensions = true
        let cleanup: @Sendable () -> Void = { if let scratch { try? FileManager.default.removeItem(at: scratch) } }
        DocumentPickerDelegate.attach(DocumentPickerDelegate(cancelled: cleanup) { _ in cleanup() }, to: picker)
        show(picker, on: host)
    }

    /// Presents `controller` over the top of `host`'s stack, after a panel that is still closing has gone.
    static func show(_ controller: UIViewController, on host: UIViewController, attempt: Int = 0) {
        var top = host
        while let next = top.presentedViewController {
            if next.isBeingDismissed {
                if let coordinator = next.transitionCoordinator,
                   coordinator.animate(alongsideTransition: nil, completion: { _ in show(controller, on: host, attempt: attempt + 1) }) {
                    return
                }
                // No transition to wait on: try again on the next turn of the run loop (a few times).
                if attempt < 20 {
                    DispatchQueue.main.async { show(controller, on: host, attempt: attempt + 1) }
                    return
                }
                break
            }
            top = next
        }
        top.present(controller, animated: true)
    }

    /// An alert whose answer is awaited: `cancel` is the answer when it goes without one (its window closed).
    static func ask(_ alert: UIAlertController, actions: [(String, UIAlertAction.Style, Int)], cancel: Int,
                    on host: UIViewController) async -> Int {
        await withCheckedContinuation { done in
            let once = Once { done.resume(returning: $0) }
            for (title, style, answer) in actions {
                alert.addAction(UIAlertAction(title: title, style: style) { _ in once.answer(answer) })
            }
            objc_setAssociatedObject(alert, &onceKey, OnDeinit { once.answer(cancel) }, .OBJC_ASSOCIATION_RETAIN)
            show(alert, on: host)
        }
    }
}

nonisolated(unsafe) private var onceKey = 0

/// Calls its closure with the first answer only (SavePanel.ask).
nonisolated private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var body: (@Sendable (Int) -> Void)?
    init(_ body: @escaping @Sendable (Int) -> Void) { self.body = body }
    func answer(_ value: Int) {
        lock.lock()
        let run = body
        body = nil
        lock.unlock()
        run?(value)
    }
}

nonisolated private final class OnDeinit {
    let run: @Sendable () -> Void
    init(_ run: @escaping @Sendable () -> Void) { self.run = run }
    deinit { run() }
}

/// A document picker's delegate, kept alive by the picker; answers once, and counts a picker that goes away without
/// an answer (its window closed) as cancelled.
final class DocumentPickerDelegate: NSObject, UIDocumentPickerDelegate {
    nonisolated(unsafe) private static var key = 0
    private let picked: ([URL]) -> Void
    private let cancelled: @Sendable () -> Void
    private let lock = NSLock()
    private var answered = false

    init(cancelled: @escaping @Sendable () -> Void = {}, picked: @escaping ([URL]) -> Void) {
        self.picked = picked
        self.cancelled = cancelled
    }

    @MainActor static func attach(_ delegate: DocumentPickerDelegate, to picker: UIDocumentPickerViewController) {
        picker.delegate = delegate
        objc_setAssociatedObject(picker, &key, delegate, .OBJC_ASSOCIATION_RETAIN)
    }

    private func first() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if answered { return false }
        answered = true
        return true
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if first() { picked(urls) }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        if first() { cancelled() }
    }

    deinit {
        if first() { cancelled() }
    }
}
