import SwiftUI
import UIKit

/// Open in New Window (document menu) through `WindowOpener`: a new
/// window of Nib's one WindowGroup, which opens the notebook as its first tab once its library is
/// ready (`RootView`, `\.pendingNotebookOpen`).
///
/// A notebook can be open in one window at a time (two live sessions on one package would turn each
/// other's saves into conflict pages, see `LibraryStore.open(url:in:)`), so a notebook that already
/// has a tab in some window is refused here with the same message, and no empty window is made.
@MainActor
enum LibraryWindows {
    /// The system can show more than one Nib window (iPad, Mac; not iPhone).
    static var supportsNewWindows: Bool { WindowOpener.supportsMultipleWindows }

    static func openInNewWindow(_ item: LibraryItem, store: LibraryStore, from seam: EditorSeam) {
        let path = item.entry.relativePath
        if let owner = store.owner(notebookID: item.notebookID, path: path, except: nil) {
            // Mac: its window comes to the front, showing it.
            if MacWindows.focus(owner) {
                store.open(item, in: owner)
                return
            }
            let place = owner === seam ? "this window" : owner.windowDescription
            seam.message = "\u{201C}\(item.title)\u{201D} is already open as a tab in \(place). "
                + "A notebook can be open in one window at a time: close its tab there first."
            return
        }
        WindowOpener.openNotebook(relativePath: path)
    }
}
