import UIKit

/// Tab pictures (`PaperPicture.pin`): the paper pictures of the pages on screen are kept for this editor's tab when it
/// is left for another tab or Home, so coming back shows them in the first pass (a heavy PDF page was bare paper
/// colour for about 170 ms after the switch on the iPad). A closed tab keeps nothing.
extension EditorViewController {
    func keepTabPictures(for exit: EditorExit) {
        switch exit {
        case .home, .switchTo:
            PaperPicture.pin(visiblePaperKeys(), for: tabID)
        case .closeTab, .openFailed, .newWindow, .replace, .switchKind:
            PaperPicture.unpin(tabID)
        }
    }

    /// Keys of the pages on screen whose paper is drawn from a file, the current page first.
    private func visiblePaperKeys() -> [PaperPicture.Key] {
        guard let session, hasShownDocument, !session.pages.isEmpty else { return [] }
        let current = min(stack.currentIndex, session.pages.count - 1)
        var keys: [PaperPicture.Key] = []
        for i in [current, current - 1, current + 1] where session.pages.indices.contains(i) {
            guard let slot = stack.slot(for: session.pages[i].id), slot.window != nil, !slot.isHidden else { continue }
            let r = slot.convert(slot.bounds, to: stack).intersection(stack.bounds)
            guard !r.isNull, r.width > 1, r.height > 1, let key = slot.paper.tabPictureKey, !keys.contains(key) else { continue }
            keys.append(key)
        }
        return keys
    }
}
