import SwiftUI
import UIKit
import NibEditing

/// Mac: Settings is a window of its own, as a Mac app's settings window: Command-comma, the app
/// menu and the library's Settings row open it, or bring it to the front when it is open. Fixed size, the page list
/// as its sidebar (as macOS System Settings), no Done button: Command-W or the close button closes it. The iPad and
/// iPhone keep the sheet. The editor's More > Editor Settings row keeps the sheet on the Mac too: it carries the
/// open notebook's lock row, which belongs to that notebook's window.
@MainActor
enum SettingsWindow {
    /// The activity a new Settings window is asked for with; the `settings` scene handles it.
    static let activityType = "com.matyasrathonyi.nib.settings"
    /// The Settings window's SwiftUI scene id.
    static let role = "settings"

    static var isOn: Bool {
        #if targetEnvironment(macCatalyst)
        InputStyleMode.isPointerFirst
        #else
        false
        #endif
    }

    /// The window's size: the sheet's (`SettingsMetrics.windowSize`), fixed as macOS settings windows are.
    static var size: CGSize { SettingsMetrics.windowSize }

    /// Opens the Settings window, or brings the open one to the front.
    static func open() {
        let app = UIApplication.shared
        if let session = app.openSessions.first(where: isSettings) {
            app.requestSceneSessionActivation(session, userActivity: nil, options: nil) { error in
                NSLog("[Nib] Settings window: \(error.localizedDescription)")
            }
            return
        }
        let activity = NSUserActivity(activityType: activityType)
        activity.targetContentIdentifier = activityType
        app.requestSceneSessionActivation(nil, userActivity: activity, options: nil) { error in
            NSLog("[Nib] Settings window: \(error.localizedDescription)")
        }
    }

    /// The Settings windows' scene sessions, by id. SwiftUI rewrites a session's `userInfo`, so the mark is kept
    /// here.
    private static let sessionsKey = "nib.settingsWindow.sessions"
    private static var sessionIDs: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: sessionsKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: sessionsKey) }
    }

    static func isSettings(_ session: UISceneSession) -> Bool {
        sessionIDs.contains(session.persistentIdentifier)
    }

    /// At launch the system brings back the windows that were open, Settings too, but SwiftUI puts a restored
    /// Settings window's scene back as a library window: it is closed at once instead (Command-comma opens a new
    /// one). True when `session` was closed.
    static func dropRestored(_ session: UISceneSession, options: UIScene.ConnectionOptions) -> Bool {
        guard isOn, isSettings(session), !options.userActivities.contains(where: { $0.activityType == activityType })
        else { return false }
        sessionIDs.remove(session.persistentIdentifier)
        UIApplication.shared.requestSceneSessionDestruction(session, options: nil)
        return true
    }

    /// Closes the Settings window (a page's own close, `settingsDismiss`).
    static func close(_ scene: UIWindowScene?) {
        guard let session = scene?.session else { return }
        UIApplication.shared.requestSceneSessionDestruction(session, options: nil) { error in
            NSLog("[Nib] Settings window close: \(error.localizedDescription)")
        }
    }

    /// Prepares the window when it connects: the session's mark, title, fixed size and a plain title bar.
    static func setUp(_ scene: UIWindowScene) {
        var ids = sessionIDs
        // Sessions that are gone (closed windows) leave the list.
        let open = Set(UIApplication.shared.openSessions.map(\.persistentIdentifier))
        ids = ids.intersection(open).union([scene.session.persistentIdentifier])
        sessionIDs = ids
        scene.title = "Settings"
        scene.sizeRestrictions?.minimumSize = size
        scene.sizeRestrictions?.maximumSize = size
        #if targetEnvironment(macCatalyst)
        scene.titlebar?.titleVisibility = .hidden
        scene.titlebar?.toolbar = nil
        #endif
    }
}

/// The Settings window's content: Settings for the library once it is open.
struct SettingsWindowRoot: View {
    let storage: StorageSession
    @State private var scene: UIWindowScene?

    var body: some View {
        Group {
            if let store = storage.store {
                SettingsView(store: store, storage: storage)
                    .environment(\.settingsInWindow, true)
                    .environment(\.settingsDismiss, SettingsDismiss { SettingsWindow.close(scene) })
            } else {
                Color(uiColor: .systemGroupedBackground)
            }
        }
        .frame(minWidth: SettingsWindow.size.width, minHeight: SettingsWindow.size.height)
        .background(WindowSceneReader { found in
            guard scene !== found else { return }
            scene = found
            SettingsWindow.setUp(found)
        })
        // Restored on its own at launch (no library window to start the storage): start it here.
        .task { if storage.store == nil, !storage.isResolving { await storage.start() } }
    }
}

extension EnvironmentValues {
    /// Settings is its own Mac window (`SettingsWindow`): no Done button, Escape does not close it.
    @Entry var settingsInWindow = false
}
