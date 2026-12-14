import NibFormat
import SwiftUI
import UIKit

/// Multiple windows. `New Window` comes from the File menu; `Open in New Window` from a
/// notebook's menu (the library adds the item and calls `WindowOpener.openNotebook(relativePath:)`).
///
/// The new window gets an `NSUserActivity` with the notebook's library path. `StorageGate` receives it
/// and puts it in the window's environment as `\.pendingNotebookOpen`; the library's RootView opens it once the
/// library is loaded (its seam, then clears the request).
@MainActor
enum WindowOpener {
    static let openNotebookActivity = "com.matyasrathonyi.nib.openNotebook"
    static let pathKey = "relativePath"

    static func newWindow() {
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: nil, options: nil) { error in
            NSLog("[Nib] New Window failed: \(error.localizedDescription)")
        }
    }

    /// Opens the notebook at `relativePath` (as `LibraryStore.relativePath(of:)` gives it) in a new window.
    static func openNotebook(relativePath: String) {
        let activity = NSUserActivity(activityType: openNotebookActivity)
        activity.userInfo = [pathKey: relativePath]
        activity.targetContentIdentifier = relativePath
        let options = UIScene.ActivationRequestOptions()
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: activity, options: options) { error in
            NSLog("[Nib] Open in New Window failed: \(error.localizedDescription)")
        }
    }

    /// Whether this device can show more than one window (iPad, Mac).
    static var supportsMultipleWindows: Bool { UIApplication.shared.supportsMultipleScenes }
}

/// A request to open a notebook in this window, set when the window was made by Open in New Window.
@MainActor @Observable
final class PendingNotebookOpen {
    var relativePath: String?
    /// The page to open at (a Spotlight result for one page); set before `relativePath`.
    var page: PageID?
    init(_ path: String? = nil) { relativePath = path }

    /// Hands the path and page to the caller once.
    func take() -> (path: String, page: PageID?)? {
        defer { relativePath = nil; page = nil }
        return relativePath.map { ($0, page) }
    }
}

extension EnvironmentValues {
    /// The library: `if let path = pendingNotebookOpen?.take(), let item = store.item(at: path) { store.open(item, in: seam) }`.
    @Entry var pendingNotebookOpen: PendingNotebookOpen? = nil
}
