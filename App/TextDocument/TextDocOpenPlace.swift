import UIKit
import NibEditing
import NibSearch

/// A library search hit in a Document or Hybrid Document: the document opens with its find
/// bar (`TextDocFinder`) on the hit's words, every match highlighted, and the first match in the hit's block current,
/// so next and previous (the bar's arrows, Command-G and Shift-Command-G) step on from there.
extension TextDocumentViewController {
    override func showPendingPlace() {
        guard !loading, !isParked, !isExiting, view.window != nil, let place = pendingPlace else { return }
        pendingPlace = nil
        guard let match = place.match else { return }
        let doc = currentDocument()
        let starts = blockStarts()
        let block = match.itemId.flatMap { id in doc.blocks.firstIndex { $0.id == id } } ?? 0
        // The find bar starts at the first match after the selection (`TextDocFinder.selectedTextRange`).
        if block < starts.count { textView.selectedRange = NSRange(location: starts[block], length: 0) }
        // As the find bar sees them (`TextDocFinder.visibleMatches`): none inside a collapsed toggle.
        let found = TextFind.matches(of: match.findText, in: doc, options: TextFindOptions()).filter {
            $0.place.block < starts.count && !isHiddenParagraph(at: starts[$0.place.block])
        }
        let first = found.first(where: { $0.place.block >= block }) ?? found.first
        findInteraction.searchText = match.findText
        FindAtOpen.keepKeyboardDown(in: textView)
        findInteraction.presentFindNavigator(showingReplace: false)
        guard let first else { return }
        if case .text(let b) = first.place, b < starts.count {
            let range = NSRange(location: starts[b] + first.range.lowerBound, length: first.range.count)
            FindAtOpen.centre(range, in: textView)
            // The page view pushes blocks to the next sheet in a pass after the open, which moves the text: centred
            // again after each pass in the next two seconds (`pageViewApplied`).
            openPlaceCentre = (range, Date().addingTimeInterval(2))
        } else {
            scrollToFound(first, starts: starts)
        }
    }
}

/// The find bar a search hit opens with (Documents and Markdown notes).
@MainActor
enum FindAtOpen {
    /// Puts `range` of the text view's text in the middle of what shows: now, and again once the find bar has made
    /// its own scroll to the current match (which only brings it to the bottom edge, under the bar).
    static func centre(_ range: NSRange, in textView: UITextView) {
        place(range, in: textView)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak textView] in
            if let textView { place(range, in: textView) }
        }
    }

    /// Touch without a hardware keyboard: the find bar's field brings up the full keyboard, which covers the match;
    /// it goes at once and the bar stays at the bottom with its arrows (checked: OpenAtMatchUITests). A hardware
    /// keyboard (only the small bar comes up) and the Mac keep the field focused for typing and Command-G.
    static func keepKeyboardDown(in textView: UITextView) {
        let box = ObserverBox()
        let scene = textView.window?.windowScene
        box.token = NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil,
                                                           queue: .main) { note in
            let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            MainActor.assumeIsolated {
                box.stop()
                // Only the find bar's field in this item's window: never text the person is typing in elsewhere.
                if frame.height > 150 { dropFindKeyboard(textView, scene: scene) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { box.stop() }
        // The keyboard may be up already (it stayed from the library's search field): no new notice comes, so its height
        // in this view decides, once the find bar has taken the focus.
        for delay in [0.35, 0.9] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak textView] in
                guard let textView, textView.window != nil,
                      textView.keyboardLayoutGuide.layoutFrame.height > 150 else { return }
                dropFindKeyboard(textView, scene: scene)
            }
        }
    }

    /// Resigns the find bar's field when it is the first responder in `scene` (never the text view itself).
    private static func dropFindKeyboard(_ textView: UITextView, scene: UIWindowScene?) {
        guard let responder = FirstResponder.current as? UIView, responder !== textView, !(responder is UITextView),
              responder.window?.windowScene === scene else { return }
        responder.resignFirstResponder()
    }

    /// The first responder now (the responder chain's own answer to an action sent to nil).
    @MainActor private enum FirstResponder {
        static var current: UIResponder? {
            FirstResponderSink.found = nil
            UIApplication.shared.sendAction(#selector(UIResponder.nibOpenPlaceFindResponder(_:)), to: nil, from: nil, for: nil)
            return FirstResponderSink.found
        }
    }

    /// Where `nibOpenPlaceFindResponder` leaves the responder it ran on.
    enum FirstResponderSink { nonisolated(unsafe) static weak var found: UIResponder? }

    private final class ObserverBox: @unchecked Sendable {
        var token: NSObjectProtocol?
        func stop() {
            if let token { NotificationCenter.default.removeObserver(token) }
            token = nil
        }
    }

    static func place(_ range: NSRange, in textView: UITextView) {
        guard NSMaxRange(range) <= textView.textStorage.length else { return }
        // TextKit 2 lays out lazily: text far down has estimated heights until laid out.
        if let tlm = textView.textLayoutManager,
           let end = tlm.location(tlm.documentRange.location, offsetBy: NSMaxRange(range)),
           let upTo = NSTextRange(location: tlm.documentRange.location, end: end) {
            tlm.ensureLayout(for: upTo)
        }
        guard let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
              let end = textView.position(from: start, offset: range.length),
              let text = textView.textRange(from: start, to: end) else { return }
        let rect = textView.firstRect(for: text)
        guard !rect.isNull, !rect.isInfinite else { return }
        let inset = textView.adjustedContentInset
        let shown = textView.bounds.height - inset.top - inset.bottom
        let maxY = max(-inset.top, textView.contentSize.height - textView.bounds.height + inset.bottom)
        let y = min(max(-inset.top, rect.midY - inset.top - shown / 2), maxY)
        textView.setContentOffset(CGPoint(x: textView.contentOffset.x, y: y), animated: false)
    }
}

extension UIResponder {
    /// `FindAtOpen.FirstResponder`: the responder that receives an action sent to nil.
    @objc fileprivate func nibOpenPlaceFindResponder(_ sender: Any?) {
        FindAtOpen.FirstResponderSink.found = self
    }
}
