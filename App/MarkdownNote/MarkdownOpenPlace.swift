import UIKit
import NibSearch

/// A library search hit in a Markdown note: the note opens with the system find bar on
/// the hit's words, every match highlighted, and the match on the hit's line current, so next and previous (the bar's
/// arrows, Command-G and Shift-Command-G) step on from there.
extension MarkdownNoteViewController {
    override func showPendingPlace() {
        guard !loading, !isParked, !isExiting, view.window != nil, let place = pendingPlace else { return }
        pendingPlace = nil
        guard let match = place.match, let find = textView.findInteraction else { return }
        let text = textView.textStorage.string
        let start = match.line.flatMap { OpenPlace.lineStart($0, in: text) } ?? 0
        let hit = OpenPlace.firstMatch(of: match.findText, in: text, from: start)
        // The find bar starts at the first match after the selection: the caret goes to the hit's start.
        textView.selectedRange = NSRange(location: hit?.lowerBound ?? start, length: 0)
        find.searchText = match.findText
        FindAtOpen.keepKeyboardDown(in: textView)
        find.presentFindNavigator(showingReplace: false)
        if let hit { FindAtOpen.centre(NSRange(location: hit.lowerBound, length: hit.count), in: textView) }
    }
}
