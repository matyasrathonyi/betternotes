import UIKit
import NibEditing

/// One finger on the page with Pencil Only on (fingers do not draw).
///
/// The page waits a moment to tell a finger tap from a drag: a drag moves the canvas, a tap selects
/// the object.
///
/// - A finger tap on an object selects it whatever the tool (`objectTapped`, Object Selection).
/// - A finger drag that starts on an object that is not selected scrolls the page, as a drag anywhere else
///   does: nothing is selected and nothing moves. (Before, such a drag selected the object
///   and moved it.)
/// - A finger drag that starts on the selection (its content, see `fingerTakes`, or its handles) moves or resizes it with the
///   overlay's own drag.
///
/// This recognizer only begins on the selection; the scroll view's pan waits for it to fail, so a drag
/// anywhere else (on an object or not) scrolls and decelerates as usual. With finger drawing on, a finger
/// draws, as before.
extension ObjectsController: UIGestureRecognizerDelegate {
    func installObjectPan() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(objectPanned(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        stack.addGestureRecognizer(pan)
        stack.objectsScroll.panGestureRecognizer.require(toFail: pan)
        objectPan = pan
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === objectPan, let pan = g as? UIPanGestureRecognizer else { return true }
        objectPanPage = nil
        #if targetEnvironment(macCatalyst)
        return false
        #else
        guard !isBlocked, !isSuspended, !stack.fingerDraws, editing == nil, drag == nil else { return false }
        // Where the finger went down, not where the pan was recognised.
        let t = pan.translation(in: stack)
        let at = pan.location(in: stack)
        guard mode == .lasso, let sel = selection, !isSelectionLocked(sel),
              let (pageID, p) = page(at: CGPoint(x: at.x - t.x, y: at.y - t.y), in: stack), sel.pageID == pageID,
              let overlay = stack.objectsSlot(for: pageID)?.overlay,
              overlay.grab(at: p) != nil || fingerTakes(sel, p) else { return false }
        objectPanPage = pageID
        return true
        #endif
    }

    /// Where a finger drag takes the selection: on its content, not anywhere in its box. A lasso selection's
    /// box can be mostly blank (two words far apart); a drag across the blank part scrolls.
    /// Ink counts by each selected stroke's box and objects by their frames, 8 pt around both; a selection of
    /// objects only (a tap) keeps the whole box, as before.
    func fingerTakes(_ sel: Selection, _ p: CGPoint) -> Bool {
        guard !sel.strokes.isEmpty, let session, let i = session.index(of: sel.pageID) else { return contains(sel, p) }
        let page = session.pages[i]
        let pad: CGFloat = 8
        if let d = ink(of: page) {
            for k in sel.strokes where d.strokes.indices.contains(k) {
                if d.strokes[k].bounds.insetBy(dx: -pad, dy: -pad).contains(p) { return true }
            }
        }
        if let o = page.objects {
            for id in sel.objectIDs where objectsBounds([id], o)?.insetBy(dx: -pad, dy: -pad).contains(p) == true {
                return true
            }
        }
        return false
    }

    @objc func objectPanned(_ g: UIPanGestureRecognizer) {
        guard let pageID = objectPanPage, let overlay = stack.objectsSlot(for: pageID)?.overlay else { return }
        var q = g.location(in: overlay)
        if g.state == .began {
            let t = g.translation(in: overlay)
            q = CGPoint(x: q.x - t.x, y: q.y - t.y)
        }
        self.overlay(overlay, pan: g.state, at: overlay.page(q))
        if g.state == .ended || g.state == .cancelled || g.state == .failed { objectPanPage = nil }
    }
}
