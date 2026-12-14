import SwiftUI
import UIKit
import CoreSpotlight
import NibEditing
import NibFormat
import NibSearch
import NibStore

/// Requests from outside a window: Shortcuts and Siri (App Intents), Home Screen
/// quick actions, `nib://` links from the widget, Spotlight results and Handoff. Each lands here and
/// the active window's `StorageGate` carries it out: opening a notebook through the window's
/// `\.pendingNotebookOpen` (RootView opens it), an action through the window's `NibMenuTarget` (the
/// library's New Notebook, New Folder and Search).
@MainActor @Observable
final class SystemRequests {
    static let shared = SystemRequests()

    enum Request: Equatable {
        /// A notebook by its library path.
        case open(path: String)
        /// A notebook by its manifest id (a `nib://open?id=` link, which outlives renames and moves).
        case openID(String)
        /// A Spotlight result (system search): an item by its key, at a page when the result was a page.
        case spotlight(SystemSearch.Target)
        /// A library menu action: `newNotebook`, `newFolder`, `search`, `favorites`.
        case action(AppMenu.Action)
        /// New Quick Note: a new Markdown note in Inbox, opened with the keyboard up.
        case quickNote
    }

    var pending: Request?

    static let scheme = "nib"
    /// Actions a `nib://<action>` link or a quick action may ask for.
    static let linkActions: [String: AppMenu.Action] = [
        "new-notebook": .newNotebook, "new-document": .newDocument, "new-folder": .newFolder, "search": .search, "favorites": .favorites,
    ]

    /// `nib://new-notebook`, `nib://new-document`, `nib://new-folder`, `nib://search`, `nib://favorites`, `nib://quick-note`,
    /// `nib://open?path=<library path>`, `nib://open?id=<manifest id>` (the Favorites widget).
    /// A Spotlight result the user picked (`CSSearchableItemActionType`).
    func continueSpotlight(_ activity: NSUserActivity) {
        if let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
           let target = SystemSearch.Target(identifier: id) {
            pending = .spotlight(target)
        }
    }

    /// True when the URL was one of Nib's links.
    func handle(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == Self.scheme else { return false }
        let host = url.host()?.lowercased() ?? ""
        #if DEBUG
        // Test libraries only (`-NibStorageRoot`): a Debug install on a device never takes it from another app.
        if host == "append", !DebugIsolation.suffix.isEmpty {
            // UI tests: Append to Note's work (`QuickCapture.append`) without Shortcuts (NibUITests/QuickNoteUITests.swift).
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if let path = query.first(where: { $0.name == "path" })?.value,
               let text = query.first(where: { $0.name == "text" })?.value {
                Task { try? await QuickCapture.append(text, toNote: path) }
            }
            return true
        }
        #endif
        if host == "open" {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if let path = query.first(where: { $0.name == "path" })?.value, !path.isEmpty {
                pending = .open(path: path)
            } else if let id = query.first(where: { $0.name == "id" })?.value, !id.isEmpty {
                pending = .openID(id)
            }
        } else if host == "quick-note" {
            pending = .quickNote
        } else if let action = Self.linkActions[host] {
            pending = .action(action)
        }
        return true
    }

    // MARK: Home Screen quick actions

    static let quickActionPrefix = "com.matyasrathonyi.nib.quick."

    func handle(_ item: UIApplicationShortcutItem) -> Bool {
        guard item.type.hasPrefix(Self.quickActionPrefix) else { return false }
        let name = String(item.type.dropFirst(Self.quickActionPrefix.count))
        if name == "open", let path = item.userInfo?["path"] as? String {
            pending = .open(path: path)
        } else if let action = Self.linkActions[name] {
            pending = .action(action)
        } else {
            return false
        }
        return true
    }

    /// The Home Screen menu: New (a notebook on the iPad, a Document on the iPhone: `NewDefault`), Search, then the two
    /// most recently opened notebooks. New and Search used to be static Info.plist items; a static item
    /// cannot differ by device.
    static func updateQuickActions(recents: [(title: String, path: String)]) {
        let document = NewDefault.current == .document
        let fixed = [
            UIApplicationShortcutItem(type: quickActionPrefix + (document ? "new-document" : "new-notebook"),
                                      localizedTitle: document ? "New Document" : "New Notebook", localizedSubtitle: nil,
                                      icon: UIApplicationShortcutIcon(systemImageName: "square.and.pencil")),
            UIApplicationShortcutItem(type: quickActionPrefix + "search", localizedTitle: "Search", localizedSubtitle: nil,
                                      icon: UIApplicationShortcutIcon(systemImageName: "magnifyingglass")),
        ]
        UIApplication.shared.shortcutItems = fixed + recents.prefix(2).map { r in
            UIApplicationShortcutItem(type: quickActionPrefix + "open", localizedTitle: r.title, localizedSubtitle: nil,
                                      icon: UIApplicationShortcutIcon(systemImageName: "book.closed"),
                                      userInfo: ["path": r.path as NSString])
        }
    }
}

// MARK: Scene delegate (quick actions)

/// Quick actions reach the scene delegate, which SwiftUI has no modifier for. This delegate only
/// forwards them; SwiftUI still builds and owns the window. The external display (Presentation
/// Mode) gets its own scene delegate.
/// On the Mac it is also the end of the responder chain for the menu bar (`MacMenu`): it builds the document menus
/// and closes the window when no editor takes Close.
final class NibAppDelegate: UIResponder, UIApplicationDelegate, MacMenuCommandHandling {
    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        MacMenu.build(builder)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        MacMenu.canPerform(action, handler: self) ?? super.canPerformAction(action, withSender: sender)
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        MacMenu.validate(command, handler: self)
    }

    // Command-W with no document open closes the window, as on any Mac. The zoom commands nothing before took: the
    // library's tile size, or the editor in front (`MenuZoomRoute`).
    // Go > Back and Forward that no editor took: the Mac library tree's window (`LibraryNavigator`).
    func canRunMenuCommand(_ command: MacMenuBar.Command) -> Bool {
        if let library = LibraryNavigator.inKeyWindow(for: command) { return library.canRun(command) }
        return MenuZoomRoute.canRun(command) ?? [.closeTab, .closeWindow].contains(command)
    }
    func runMenuCommand(_ command: MacMenuBar.Command) {
        if let library = LibraryNavigator.inKeyWindow(for: command) { return library.run(command) }
        if MenuZoomRoute.run(command) { return }
        if command == .closeTab, MacMenu.dismissTopSheet() { return }
        MacMenu.closeWindow()
    }
    func menuTitle(for command: MacMenuBar.Command) -> String? { command == .closeTab ? "Close" : nil }

    func applicationWillTerminate(_ application: UIApplication) {
        MacWindows.prepareForQuit()
    }

    /// File > Open (Command-O) when no library page takes it (an editor in front): the Mac open panel.
    @objc func nibOpenFiles(_ sender: Any?) { LibraryFinder.presentOpenPanel() }

    #if !targetEnvironment(macCatalyst)
    /// iPhone onboarding is portrait only (`PhoneOnboardingOrientation`); otherwise Info.plist's orientations.
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        PhoneOnboardingOrientation.supported
    }
    #endif

    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
        for session in sceneSessions { MacWindows.forget(session) }
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        #if !targetEnvironment(macCatalyst)
        if session.role == .windowExternalDisplayNonInteractive {
            let config = UISceneConfiguration(name: "Presentation", sessionRole: session.role)
            config.delegateClass = PresentationSceneDelegate.self
            return config
        }
        #endif
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = NibSceneDelegate.self
        return config
    }
}

final class NibSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        #if targetEnvironment(macCatalyst)
        if SettingsWindow.dropRestored(session, options: options) { return }
        // Mac windows never shrink below a usable library or editor, and come back where they were.
        if let windowScene = scene as? UIWindowScene, !SettingsWindow.isSettings(session) {
            MacWindows.connect(windowScene)
        }
        #endif
        #if DEBUG
        // `-NibBoldText YES` acts as if Bold Text were on (icon checks without changing the system setting).
        if UserDefaults.standard.bool(forKey: "NibBoldText") {
            (scene as? UIWindowScene)?.traitOverrides.legibilityWeight = .bold
        }
        #endif
        if let item = options.shortcutItem { _ = SystemRequests.shared.handle(item) }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        completionHandler(SystemRequests.shared.handle(shortcutItem))
    }

    // Mac: the window's frame is kept as it changes (`MacWindows`).
    func windowScene(_ windowScene: UIWindowScene, didUpdateEffectiveGeometry previousEffectiveGeometry: UIWindowScene.Geometry) {
        MacWindows.remember(windowScene)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        MacWindows.disconnected(scene)
    }

    func sceneWillResignActive(_ scene: UIScene) {
        if let windowScene = scene as? UIWindowScene { MacWindows.remember(windowScene) }
    }
}

// MARK: Carrying requests out in a window

/// On StorageGate: runs pending requests in the active window and advertises nothing itself.
struct SystemRequestsHandler: ViewModifier {
    let storage: StorageSession
    let pendingOpen: PendingNotebookOpen
    @Environment(\.scenePhase) private var scenePhase
    @FocusedValue(\.nibMenuTarget) private var menuTarget
    @State private var makingQuickNote = false
    private var requests = SystemRequests.shared

    init(storage: StorageSession, pendingOpen: PendingNotebookOpen) {
        self.storage = storage
        self.pendingOpen = pendingOpen
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: requests.pending, initial: true) { run() }
            .onChange(of: scenePhase) { run() }
            .onChange(of: menuTarget?.actions) { run() }
            .onChange(of: storage.store == nil) { run() }
            .onChange(of: storage.store?.hasLoaded) {
                run()
                // The first listing is in: Spotlight's first sweep (later ones follow `revision`).
                if let store = storage.store, store.hasLoaded { SpotlightIndex.shared.update(store, from: "loaded") }
                #if DEBUG
                SpotlightProbe.startIfRequested()
                #endif
            }
            // Spotlight result (system search): the record's identifier names the item and the page.
            .onContinueUserActivity(CSSearchableItemActionType) { requests.continueSpotlight($0) }
            // Share sheet (Share/): what the extension left in the share inbox, whenever Betternotes comes forward.
            .task(id: ShareInboxKey(active: scenePhase == .active, loaded: storage.store?.hasLoaded == true)) {
                guard scenePhase == .active, let store = storage.store, store.hasLoaded else { return }
                await ShareInboxImporter.shared.importPending(store)
            }
            .task(id: storage.store?.revision) {
                guard let store = storage.store, store.hasLoaded else { return }
                ShareInboxImporter.shared.publishFolders(store)
                ShareInboxImporter.shared.publishNotes(store)
                SpotlightIndex.shared.update(store)
                SystemRequests.updateQuickActions(recents: store.recentNotebooks)
            }
            // The Favorites widget's summary (favorites change without a library reload).
            .task(id: WidgetFavoritesKey(revision: storage.store?.revision, favorites: storage.store?.favoriteKeys)) {
                guard let store = storage.store, store.hasLoaded else { return }
                WidgetFavoritesWriter.shared.update(store)
            }
    }

    private func run() {
        guard scenePhase == .active, let store = storage.store, let request = requests.pending else { return }
        switch request {
        case .open(let path):
            requests.pending = nil
            pendingOpen.relativePath = path
        case .openID(let id):
            guard store.hasLoaded else { return }
            requests.pending = nil
            if let item = store.items.first(where: { $0.notebookID == id }) {
                pendingOpen.relativePath = item.entry.relativePath
            } else {
                // A notebook link to a notebook that is gone.
                store.errorMessage = "That notebook is no longer in your library."
            }
        case .spotlight(let target):
            guard store.hasLoaded else { return }
            requests.pending = nil
            if let item = store.spotlightItem(target.key) {
                pendingOpen.page = target.page
                pendingOpen.relativePath = item.entry.relativePath
            } else {
                // Moved to the Trash Bin, locked or deleted since Spotlight was last told (it is told within seconds).
                store.errorMessage = "That item is no longer in your library."
            }
        case .quickNote:
            guard store.hasLoaded else { return }
            requests.pending = nil
            // A second request while one is being made is the same tap twice: dropped, never kept for later.
            guard !makingQuickNote else { return }
            makingQuickNote = true
            Task {
                defer { makingQuickNote = false }
                // An empty note opens with the keyboard up (MarkdownNoteViewController).
                if let url = await store.createQuickMarkdownNote() { pendingOpen.relativePath = store.relativePath(of: url) }
            }
        case .action(let action):
            // Waits until the library shows (the editor's target does not offer these).
            guard let target = menuTarget, target.actions.contains(action) else { return }
            requests.pending = nil
            target.perform(action)
        }
    }
}

private struct ShareInboxKey: Equatable {
    let active: Bool
    let loaded: Bool
}

private struct WidgetFavoritesKey: Equatable {
    let revision: Int?
    let favorites: Set<FavoriteKey>?
}

extension LibraryStore {
    /// The most recently opened notebooks that still exist, newest first (quick actions).
    var recentNotebooks: [(title: String, path: String)] {
        var byID: [String: LibraryItem] = [:]
        // Locked notebooks never show their title on the Home Screen.
        for item in items where item.isNotebook && item.info?.locked != true {
            if let id = item.notebookID { byID[id] = item }
        }
        return recents.visible(in: Set(byID.keys), count: 2).compactMap { id in
            byID[id].map { ($0.title, $0.entry.relativePath) }
        }
    }
}

// MARK: Handoff

/// On RootView: while a notebook is open, the window advertises it for Handoff to the user's other
/// devices (same activity as Open in New Window, so StorageGate's handler opens it).
struct OpenNotebookActivity: ViewModifier {
    let seam: EditorSeam

    func body(content: Content) -> some View {
        let tab = seam.showsEditor ? seam.activeTab : nil
        content.userActivity(WindowOpener.openNotebookActivity, isActive: tab != nil) { activity in
            guard let tab else { return }
            activity.title = tab.title
            activity.userInfo = [WindowOpener.pathKey: tab.path]
            activity.targetContentIdentifier = tab.path
            activity.isEligibleForHandoff = true
            activity.isEligibleForSearch = false
        }
    }
}

extension LibraryStore {
    /// The library item a Spotlight key names (`SystemSearch.Item.key`): a Markdown note by its library path, any
    /// other document by its manifest id. Locked items are never in Spotlight; an older result for one opens nothing.
    func spotlightItem(_ key: String) -> LibraryItem? {
        if key.hasPrefix("md:") {
            let path = String(key.dropFirst(3))
            return items.first { $0.isNotebook && $0.entry.isMarkdown && $0.entry.relativePath == path }
        }
        return items.first { $0.isNotebook && $0.notebookID == key && $0.info?.locked != true }
    }
}
