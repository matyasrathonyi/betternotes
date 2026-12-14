import UIKit
import NibSearch

/// A library search hit in a whiteboard: the board's own search runs the hit's words with
/// its find bar and highlights, the hit's match current (on its board). A place without a match shows its board.
extension WhiteboardViewController {
    override func showPendingPlace() {
        guard current != nil, !isParked, !isExiting, view.window != nil, let place = pendingPlace else { return }
        pendingPlace = nil
        if let match = place.match { return search.showMatch(match, page: place.page) }
        if let page = place.page, page.rawValue != current?.id, let meta = boards.first(where: { $0.id == page.rawValue }) {
            Task { await show(board: meta) }
        }
    }
}
