import UIKit

/// The on-screen keyboard and the box being typed in: when the keyboard
/// comes up or the box grows under it, the pages scroll so the box (and its floating bar above it)
/// stays above the keyboard. The scroll view gets the keyboard's height as extra bottom inset while
/// it is up, so a box on the last page can scroll clear too.
extension ObjectsController {
    func installKeyboardAvoidance() {
        let center = NotificationCenter.default
        keyboardObservers = [
            center.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { [weak self] note in
                let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                MainActor.assumeIsolated { self?.keyboardFrameChanged(frame) }
            },
            center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.keyboardFrameChanged(nil) }
            },
        ]
    }

    /// How much of the host view the keyboard covers (0 when it is hidden, floating or undocked).
    func keyboardFrameChanged(_ screenFrame: CGRect?) {
        var overlap: CGFloat = 0
        if let f = screenFrame, let window = hostView.window, f.height > 0 {
            let local = hostView.convert(f, from: window.screen.coordinateSpace)
            // A docked keyboard reaches the bottom edge; a floating one does not push anything.
            if local.maxY >= hostView.bounds.maxY - 1, local.intersects(hostView.bounds) {
                overlap = max(0, hostView.bounds.maxY - local.minY)
            }
        }
        guard overlap != keyboardOverlap else { return }
        keyboardOverlap = overlap
        stack.objectsScroll.contentInset.bottom = stack.bottomInset + overlap
        stack.objectsScroll.verticalScrollIndicatorInsets.bottom = overlap
        keepEditingVisible(animated: true)
        followCoaches()
    }

    /// Scrolls the box being edited above the keyboard, keeping its floating bar under the toolbar.
    func keepEditingVisible(animated: Bool) {
        guard keyboardOverlap > 0, let e = editing, let slot = stack.objectsSlot(for: e.pageID) else { return }
        let r = slot.overlay.convert(e.textView.frame, to: hostView)
        let keyboardTop = hostView.bounds.maxY - keyboardOverlap
        let below = r.maxY + 16 - keyboardTop
        guard below > 0 else { return }
        // The bar sits about 56 pt over the box; keep it under the tool row (top chrome ~110 pt).
        let topLimit = hostView.safeAreaInsets.top + 110
        let room = (r.minY - 56) - topLimit
        // A box taller than the space shows its bottom (where the caret usually is).
        let shift = r.height + 72 <= keyboardTop - topLimit ? min(below, max(room, 0)) : below
        guard shift > 0.5 else { return }
        var offset = stack.objectsScroll.contentOffset
        offset.y += shift
        stack.objectsScroll.setContentOffset(offset, animated: animated)
    }

    #if DEBUG
    /// `-NibHideSoftwareKeyboard`: showcase scenes show typing states as with a hardware keyboard (no
    /// on-screen keyboard): the text view stays first responder with
    /// an empty input view.
    static let hidesSoftwareKeyboard = ProcessInfo.processInfo.arguments.contains("-NibHideSoftwareKeyboard")
    #endif

    /// Called for each text view that starts editing.
    func prepareKeyboard(for tv: UITextView) {
        #if DEBUG
        if Self.hidesSoftwareKeyboard {
            tv.inputView = UIView(frame: .zero)
            tv.inputAccessoryView = nil
        }
        #endif
    }
}
