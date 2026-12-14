import UIKit

/// Field log (FieldPerf): what the page an open, tab switch, new page or jump ends on shows now.
extension EditorViewController: FieldPageProbe {
    func fieldReadiness(page: Int?) -> FieldPageReadiness? {
        guard let s = session, openSettled, !didFinish, view.window != nil else { return nil }
        let i = page ?? stack.currentIndex
        guard s.pages.indices.contains(i), let slot = stack.slot(for: s.pages[i].id), slot.window != nil else { return nil }
        let paper = slot.paper.fieldTiles
        // Ink: the page's drawing is loaded (an empty layer before that would count as shown) and presented.
        let ink = s.pages[i].ink != nil && slot.surface.fieldInkShown
        return FieldPageReadiness(firstTile: paper.any, paper: paper.covered, paperShown: paper.shown,
                                  paperSharp: slot.paper.fieldPaperSharp, ink: ink,
                                  inkFinal: ink && slot.surface.fieldInkFinal,
                                  drawable: slot.canvas.isUserInteractionEnabled && !slot.canvas.isHidden
                                      && slot.canvas.window != nil)
    }

    /// Sharp tab switch: the current page's drawing is loaded (read during the old tab's save, or after).
    var currentPageLoaded: Bool {
        guard let s = session, s.pages.indices.contains(stack.currentIndex) else { return false }
        return s.pages[stack.currentIndex].ink != nil
    }
}
