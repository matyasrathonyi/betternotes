import UIKit

/// Menu commands that must beat the system menu. On Mac Catalyst (and the iPadOS 26 menu bar)
/// File > Close owns Cmd-W and wins over the editor's own key command, so the app replaces that
/// menu item with one that asks the responder chain first: an open editor closes its notebook
/// (closes the tab), anything else closes the window as before.
@MainActor
enum EditorMenu {
    static func close() {
        let action = #selector(EditorViewController.closeNotebookFromMenu(_:))
        if UIApplication.shared.sendAction(action, to: nil, from: nil, for: nil) { return }
        guard let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive })
        else { return }
        UIApplication.shared.requestSceneSessionDestruction(scene.session, options: nil)
    }
}
