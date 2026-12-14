import UIKit
import NibEditing

extension EditorViewController {
    /// Settings changed (`EditorPreferences` posts this after every save, with the old and new
    /// values): the toolbar layout, Automatic Screen Lock and Single Finger Panning.
    @objc func preferencesChanged(_ note: Notification) {
        let new = (note.userInfo?[EditorPreferences.newKey] as? EditorPreferences) ?? EditorPreferences.current
        applyChromeLayout(ChromeLayout(new))
        applyScreenLock()
        // `Single Finger Panning` (with Apple Pencil) and the editor's own `Pencil Only` are one
        // setting: a change in Settings turns finger drawing off or on here.
        if let old = note.userInfo?[EditorPreferences.oldKey] as? EditorPreferences, old.fingerPans != new.fingerPans,
           tools.fingerDraws == new.fingerPans, !EditorTestHooks.forceAnyInput {
            var t = tools
            t.fingerDraws = !new.fingerPans
            apply(t)
        }
    }

    /// The other way round: `Pencil Only` in the editor is written back to Settings.
    func syncFingerPanning(fingerDraws: Bool) {
        guard !EditorTestHooks.forceAnyInput, EditorPreferences.current.fingerPans == fingerDraws else { return }
        EditorPreferences.update { p in
            if !fingerDraws { p.smartStylus = .applePencil }
            p.singleFingerPanning = !fingerDraws
        }
    }

    /// `Automatic Screen Lock` off: the iPad does not dim or lock while a notebook is on screen.
    func applyScreenLock() {
        UIApplication.shared.isIdleTimerDisabled = view.window != nil && !EditorPreferences.current.automaticScreenLock
    }

    /// Toolbar Customization, Tool Position and Undo and Redo Position
    /// from Settings.
    func applyChromeLayout(_ stored: ChromeLayout) {
        // iPhone: one bottom row with the tools the phone keeps (`PhoneChrome`), whatever Settings say.
        let layout = PhoneLayout.isOn ? PhoneChrome.row(stored) : stored
        let old = chromeLayout
        chromeLayout = layout
        topBar.layout = layout
        options.writingTools = layout.writingTools
        if layout.toolsAtBottom != topBar.toolsAtBottom {
            NSLayoutConstraint.deactivate(dockConstraints.top + dockConstraints.bottom)
            topBar.setToolsAtBottom(layout.toolsAtBottom, in: view)
            NSLayoutConstraint.activate(layout.toolsAtBottom ? dockConstraints.bottom : dockConstraints.top)
            subBarDock.toolsAtBottom = layout.toolsAtBottom
            placePagePill()
            // The capsule floats over the page edge it docks to: room for it above the first page at the
            // top, below the last page at the bottom.
            stack.topInset = layout.toolsAtBottom ? 16 : 61
            stack.bottomInset = layout.toolsAtBottom ? 61 : 40
            view.bringSubviewToFront(options)
        }
        if layout.undoOnRight != old.undoOnRight || undoConstraints.left.first?.isActive != !layout.undoOnRight {
            NSLayoutConstraint.deactivate(undoConstraints.left + undoConstraints.right)
            NSLayoutConstraint.activate(layout.undoOnRight ? undoConstraints.right : undoConstraints.left)
            subBarDock.apply() // the top-docked bar's clearance follows undo
        }
        view.setNeedsLayout()
    }
}
