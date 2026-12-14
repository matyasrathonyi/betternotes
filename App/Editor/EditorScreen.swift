import SwiftUI
import NibEditing

/// The editor seam used by the library: a full-screen view with the window's document tabs and one
/// live notebook. It leaves (back to the library) only after the live notebook saved and closed.
struct EditorScreen: View {
    let seam: EditorSeam
    let store: LibraryStore
    /// Settings > Document Editing > Status Bar, followed live.
    @State private var showsStatusBar = EditorPreferences.current.showsStatusBar

    /// Search stays the library's (a `nib://search` link waits for the library); the editor's own
    /// Cmd-F finds in the notebook.
    static let menuTarget = NibMenuTarget(actions: [.jumpToPage, .toggleSidebar]) { action in
        EditorMenuBarSender.send(.app(action))
    }

    /// The editor's menu target plus Quick Open and the command palette.
    private var target: NibMenuTarget {
        let store = store, seam = seam
        return NibMenuTarget(actions: Self.menuTarget.actions.union([.quickOpen, .commandPalette])) { action in
            switch action {
            case .quickOpen: QuickSwitcher.presentOpen(store: store, seam: seam)
            case .commandPalette: QuickSwitcher.presentCommands(target: Self.menuTarget)
            default: EditorMenuBarSender.send(.app(action))
            }
        }
    }

    var body: some View {
        EditorTabsRepresentable(seam: seam, store: store)
            .ignoresSafeArea()
            .statusBarHidden(!showsStatusBar)
            // The menu bar's editor commands, Jump to Page and Show Sidebar (AppCommands).
            .focusedSceneValue(\.nibMenuTarget, target)
            // The Mac: Escape dismissed the full-screen cover with the whole editor (no save through Home, and a
            // debug assertion). Escape now closes popups only; Home closes the editor.
            .interactiveDismissDisabled(InputStyleMode.isPointerFirst)
            .onReceive(NotificationCenter.default.publisher(for: EditorPreferences.didChange)) { _ in
                showsStatusBar = EditorPreferences.current.showsStatusBar
            }
    }
}

private struct EditorTabsRepresentable: UIViewControllerRepresentable {
    let seam: EditorSeam
    let store: LibraryStore

    func makeUIViewController(context: Context) -> EditorTabsController {
        EditorTabsController(seam: seam, store: store)
    }

    func updateUIViewController(_ controller: EditorTabsController, context: Context) {}

    /// The editor can go away without Home (the cover dismissed from outside, the window closed).
    /// It still saves and closes its session.
    static func dismantleUIViewController(_ controller: EditorTabsController, coordinator: ()) {
        controller.teardown()
    }
}
