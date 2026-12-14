import UIKit
import NibSearch

/// A library search hit in a notebook: the notebook opens at the hit's page and its own
/// search runs the hit's words with the find bar and highlights (no panel), the hit's match current, so next and
/// previous (the bar's arrows, Command-G and Shift-Command-G) step on from there.
extension EditorViewController {
    func showPlace(_ place: OpenPlace) {
        pendingPlace = place
        showPendingPlace()
    }

    /// Shows `pendingPlace` once the notebook's pages are placed and the editor is in a window, shown (not parked) and
    /// not closing; a parked editor shows it when its tab comes back (`unpark`).
    func showPendingPlace() {
        guard openSettled, !isParked, !isClosing, !didFinish, let s = session, view.window != nil,
              let place = pendingPlace else { return }
        pendingPlace = nil
        if let page = place.page, let i = s.index(of: page), i != stack.currentIndex { show(page: i) }
        if let match = place.match { search.showMatch(match, page: place.page) }
    }
}
