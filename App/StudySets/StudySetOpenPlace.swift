import UIKit
import NibSearch

/// A library search hit on a study set card: the set opens scrolled to that card, marked
/// with a yellow border for two seconds.
extension StudySetViewController {
    override func showPendingPlace() {
        guard model.isLoaded, !isParked, !isExiting, view.window != nil, let place = pendingPlace else { return }
        pendingPlace = nil
        guard let id = place.match?.itemId, model.set.cards.contains(where: { $0.id == id }) else { return }
        // On the next turn: the list has its rows once the loaded set has been laid out.
        DispatchQueue.main.async { [model] in
            model.revealedCard = id
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if model.revealedCard == id { model.revealedCard = nil }
            }
        }
    }
}
