import NibFormat
import SwiftUI

enum SidebarSection: String, Hashable, CaseIterable, Identifiable {
    /// `trash` is not a sidebar row (the Trash Bin is in the app menu); it stays a
    /// case so `-NibScene library-trash` can open the Trash Bin at launch.
    case documents, favorites, trash
    /// Documents opened or edited lately (`LibraryStore.recentLibraryItems`), after Favorites.
    case recents
    /// Folders opened as vaults (`OpenVaults`): a row only while one is open.
    case vaults
    /// The phone companion's search, the tab bar's trailing button (`PhoneCompanion.library`); never a sidebar row.
    case search
    /// The items carrying one tag (the Mac sidebar's tag rows; which tag is the window's own state).
    case tag
    var id: String { rawValue }

    /// The rows the sidebar shows, in order.
    static let rows: [SidebarSection] = [.documents, .favorites, .recents]

    var title: String {
        switch self {
        case .documents: "Documents"
        case .favorites: "Favorites"
        case .recents: "Recents"
        case .trash: "Trash Bin"
        case .vaults: "Vaults"
        case .search: "Search"
        case .tag: "Tags"
        }
    }
}

/// App root: sidebar plus the selected section. Owns the editor seam.
struct RootView: View {
    @Bindable var store: LibraryStore
    let storage: StorageSession
    @State private var showsStorage = DebugScene.take(.settings)
    @State private var section: SidebarSection
    @State private var showsTrash: Bool
    @State private var showsAbout = false
    @State private var showsLockSetup = false
    /// The Documents tab's folder stack (folder paths and the search page).
    @State private var path: [String] = DebugScene.initialPath
    /// The Favorites tab's stack (favourite folders open inside it).
    @State private var favoritesPath: [String] = []
    /// The Recents tab's stack (folders opened from it; Recents lists documents only, so mostly empty).
    @State private var recentsPath: [String] = []
    /// The phone companion's Search tab stack (folders opened from its results).
    @State private var searchPath: [String] = []
    /// The tag the Tags page shows, and its stack (folders opened from it).
    @State private var tag = ""
    @State private var tagPath: [String] = []
    @State private var seam = EditorSeam()
    /// Open in New Window: the notebook this window was made for (StorageGate sets it).
    @Environment(\.pendingNotebookOpen) private var pendingNotebookOpen
    @State private var registered = false
    /// This window's id, kept with the scene, the key of its tabs in window-tabs.json.
    @SceneStorage("nib.windowID") private var windowID = ""
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Bindable private var importCenter = LibraryImportCenter.shared
    /// Mac: this window's scene, for its title (`MacWindows`).
    @State private var windowScene: UIWindowScene?
    /// Mac library tree: Back and Forward through the places this window showed.
    @State private var navigator = LibraryNavigator()
    /// Mac library tree: the sidebar shown or collapsed (its toggle on the window buttons' row, View > Show Sidebar).
    @State private var treeColumns: NavigationSplitViewVisibility = .all
    @State private var treeSidebarHidden = false
    /// The editor's full-screen cover is up, from the moment the editor shows until the cover's dismissal ends: this
    /// window's library counts as hidden meanwhile (`LibraryStore.setLibraryShown`).
    @State private var coverUp = false
    /// Mac: the window is on screen and not fully covered (AppKit's occlusion state, `MacWindows.isVisible`).
    @State private var windowVisible = true

    init(store: LibraryStore, storage: StorageSession) {
        self.store = store
        self.storage = storage
        // DEBUG scenes: the search page with `-NibSearchText` (the text is read before the flag).
        let searchText = DebugScene.takeSearchText()
        if DebugScene.take(.search) {
            LibrarySearchPage.initialText = searchText
            _path = State(initialValue: [LibraryRoute.search])
        }
        let initial = DebugScene.initialSection
        _section = State(initialValue: initial == .trash ? .documents : initial)
        _showsTrash = State(initialValue: initial == .trash)
    }

    var body: some View {
        // The system's sidebar-adaptable tab view (the Apple TV app on iPadOS). With the sidebar
        // shown it lists Documents and Favorites; hidden, they become tabs in a bar at the top, and
        // the same system control brings the sidebar back. Each tab keeps its own folder stack.
        sections
        // After a move, what moved and where, with Undo, for a few seconds.
        .overlay(alignment: .bottom) { MoveUndoToast(store: store) }
        #if DEBUG
        .background { DebugSidebarVisibility() }
        #endif
        // iCloud mode: another device changed the library or a download finished.
        .modifier(LibraryMonitorReloads(store: store))
        .modifier(VaultsGoneFallback(section: $section))
        // The Settings sheet (Storage today) and About, from the app menu.
        .sheet(isPresented: $showsStorage) {
            // Settings at its sheet size; Document Privacy's Setup Password Protection opens
            // the lock flow over it.
            SettingsView(store: store, storage: storage)
                .settingsWindowSizing()
                .environment(\.setupPasswordProtection) { showsLockSetup = true }
                .sheet(isPresented: $showsLockSetup) { DocumentLockSheet(store: store, item: nil) }
        }
        // About is a 580 x 660 sheet at y 87 like Settings (it was 680 from 77).
        .sheet(isPresented: $showsAbout) { AboutView().settingsSheetSizing() }
        // The Trash Bin modal, opened from the app menu, not the sidebar.
        .trashBinSheet(isPresented: $showsTrash, store: store)
        .task {
            OpenVaults.shared.use(store.root) // folders opened as vaults, before tabs naming their notes come back
            LibraryPerf.markLaunchTaskStart()
            FrameMonitor.startIfRequested()
            // The saved listing first (a few ms), then the real scan and date checks behind it.
            await store.publishCatalog()
            if windowID.isEmpty { windowID = UUID().uuidString }
            if !store.items.isEmpty {
                LibraryPerf.markLibraryLoaded(itemCount: store.items.count, source: "catalog")
                // Restored tabs that show the editor come back with the saved listing, while the scan runs (after
                // the scan, the editor showed about 340 ms later on a Mac). Only when each
                // tab's file is there: a document gone or renamed since would open a missing file until the scan's
                // reconcile drops or renames its tab; those windows wait for the scan as before.
                if store.savedTabsReady(windowID: windowID) {
                    store.register(seam, windowID: windowID)
                    registered = true
                }
            }
            await store.reload()
            LibraryPerf.markLibraryLoaded(itemCount: store.items.count, source: "scan")
            if !registered {
                store.register(seam, windowID: windowID)
                registered = true
            }
            openWindowNotebook()
            await store.openNotebookFromLaunchArguments(in: seam)
            importCenter.checkForInterruptedRun(store)
            OnboardingCenter.shared.begin(store) // first run: App/Onboarding (replaces the welcome sheet)
            importCenter.startFromLaunchArguments(store)
            await importCenter.openIncomingFromLaunchArguments(store, seam: seam)
            await DebugScene.runSteps()
        }
        .task { ImportedPens.shared.watch(store) } // pens from imported notes into saved pen styles
        .onOpenURL { url in
            if SystemRequests.shared.handle(url) { return } // nib:// links (widget)
            Task {
                if await TemplateLibrary.shared.receive(url) { return } // .nibtemplate files
                await store.openIncoming(url, in: seam, folder: openFolder)
            }
        }
        // The notebook import (LibraryImport.swift): first-run offer, interrupted runs, progress and report.
        .sheet(isPresented: Binding(get: { [shows = importCenter.showsSheet && !OnboardingCenter.shared.hidesImportSheet] in shows },
                                    set: { importCenter.showsSheet = $0 })) { LibraryImportSheet(store: store) }
        .onboarding(store: store, seam: seam) // first-run cover, screens A and C (App/Onboarding)
        // Onboarding screen D: what came over (App/Onboarding/SummaryScreen.swift).
        .importSummarySheet(store: store, seam: seam)
        .onChange(of: pendingNotebookOpen?.relativePath) { openWindowNotebook() }
        // Mac: the title bar and the Window menu name what this window shows.
        .background {
            if MacWindows.isOn {
                WindowSceneReader { found in
                    seam.windowScene = found
                    MacWindows.contentAppeared(in: found)
                    if windowScene !== found { windowScene = found }
                }
            }
        }
        .onChange(of: windowTitle, initial: true) { MacWindows.setTitle(windowTitle, of: windowScene) }
        .onChange(of: windowScene.map(ObjectIdentifier.init)) { MacWindows.setTitle(windowTitle, of: windowScene) }
        .environment(seam)
        .modifier(OpenNotebookActivity(seam: seam)) // Handoff
        // Face ID or the password for a locked notebook, asked in this window.
        .sheet(item: Binding(get: { seam.unlockRequest }, set: { seam.unlockRequest = $0 })) { request in
            UnlockSheet(store: store, request: request)
        }
        .fullScreenCover(isPresented: Binding(get: { seam.showsEditor }, set: { seam.showsEditor = $0 }),
                         onDismiss: {
                             // The library shows again: the listing left stale under the editor is read first, so the
                             // rescan below reads it too (one read, one rescan).
                             let up = seam.showsEditor
                             coverUp = up
                             store.setLibraryShown(libraryVote(coverUp: up), in: seam)
                             Task { await store.reload() }
                         }) {
            // Editor seam: the only place the library hands notebooks to the editor. One live
            // notebook session per window; the other tabs are closed until switched to.
            EditorScreen(seam: seam, store: store)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { store.saveTabsNow(seam) }
            if phase == .background { store.listingCatchUp() }
        }
        // Battery: the iCloud listing is read per batch only while some window shows its library.
        .onChange(of: seam.editorShown, initial: true) { _, shown in
            if shown { coverUp = true; return }
            // The cover's dismissal ends this (`onDismiss`); this only catches one that never reports.
            Task {
                try? await Task.sleep(for: .seconds(2))
                if !seam.showsEditor, coverUp { coverUp = false }
            }
        }
        .onChange(of: libraryVote(coverUp: coverUp), initial: true) { _, shown in store.setLibraryShown(shown, in: seam) }
        .onReceive(NotificationCenter.default.publisher(for: MacWindows.occlusionChanged)) { _ in
            guard MacWindows.isOn, !LibraryStore.listingWhileHidden else { return }
            let visible = MacWindows.isVisible(windowScene)
            if visible != windowVisible { windowVisible = visible }
        }
        .alert("Cannot Open Notebook", isPresented: Binding(
            get: { seam.message != nil },
            set: { if !$0 { seam.message = nil } })) {
            Button("OK", role: .cancel) { seam.message = nil }
        } message: {
            Text(seam.message ?? "")
        }
        .alert("Something Went Wrong", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK", role: .cancel) { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
    }

    /// This window shows its library: no editor cover, the scene not in the background, on the Mac the window visible.
    private func libraryVote(coverUp: Bool) -> Bool {
        !coverUp && scenePhase != .background && windowVisible
    }

    /// Mac: the window's title, the active document's name while the editor shows, else the library page's.
    private var windowTitle: String {
        guard MacWindows.isOn else { return "" }
        if seam.showsEditor, let title = seam.activeTab?.title, !title.isEmpty { return title }
        let stack = section == .documents ? path : section == .recents ? recentsPath : section == .tag ? tagPath : favoritesPath
        if stack.last == LibraryRoute.search { return "Search" }
        if let folder = stack.last, !folder.isEmpty { return (folder as NSString).lastPathComponent }
        if section == .tag { return "#" + tag }
        return section.title
    }

    /// Mac library tree: the sidebar's toggle and View > Show Sidebar.
    private func toggleTreeSidebar() {
        let hide = !treeSidebarHidden
        treeSidebarHidden = hide
        withAnimation(NibMotion.curve(NibMotion.panel)) { treeColumns = hide ? .detailOnly : .all }
    }

    /// What the window shows, for Back and Forward (`LibraryNavigator`).
    private var place: LibraryPlace {
        switch section {
        case .documents: LibraryPlace(section: .documents, path: path)
        case .favorites: LibraryPlace(section: .favorites, path: favoritesPath)
        case .recents: LibraryPlace(section: .recents, path: recentsPath)
        // The tag rides first in the path; the folders opened from the page follow.
        case .tag: LibraryPlace(section: .tag, path: [tag] + tagPath)
        default: LibraryPlace(section: section, path: [])
        }
    }

    /// The folder the Documents tab shows ("" at the top): where a shared notebook from another app lands.
    private var openFolder: String {
        section == .documents ? (path.last { $0 != LibraryRoute.search } ?? "") : ""
    }

    /// Opens the notebook this window was made for (Open in New Window), once registered.
    private func openWindowNotebook() {
        guard registered, let (path, page) = pendingNotebookOpen?.take() else { return }
        // A note of an opened vault comes as its `vault://` tab path.
        // A Markdown note is a file (Open Note, Quick Note), everything else a package folder.
        if let url = store.vaultURL(ofTab: path) {
            store.open(url: url, in: seam, page: page)
            return
        }
        // The path can come from a link any web page or message carries (`nib://open?path=`) or from a window's saved
        // state: only an item inside the library opens (no `..`, no absolute path, no symlink out).
        guard ContainedPath.url(path, in: store.root.documents) != nil else {
            store.errorMessage = "That item is not in your library."
            return
        }
        store.open(url: store.itemURL(path), in: seam, page: page)
    }

    /// What the app menu button (in the top-right capsule) opens.
    private var appMenu: AppMenuActions {
        // The notebook import: the importer's own sheet (the page Settings pushes, and the sheet the onboarding's
        // progress and the summary open).
        AppMenuActions(settings: { if SettingsWindow.isOn { SettingsWindow.open() } else { showsStorage = true } }, trashBin: { showsTrash = true }, about: { showsAbout = true },
                       importLibrary: { importCenter.showsSheet = true }, showSection: { section = $0 },
                       openVault: { OpenVaults.shared.pickFolder { _ in section = .vaults } })
    }

    /// The sidebar and the selected section: the system's sidebar-adaptable tab view (iPad, iPhone, and the Mac with
    /// `-NibMacLibraryTree NO`), or on the Mac the folder tree (`MacLibraryTree`).
    @ViewBuilder private var sections: some View {
        if MacLibraryTree.isOn {
            NavigationSplitView(columnVisibility: $treeColumns) {
                MacLibrarySidebar(store: store, section: $section, path: $path, showsTrash: $showsTrash, tag: $tag, tagPath: $tagPath,
                                  toggleSidebar: toggleTreeSidebar)
                    .navigationSplitViewColumnWidth(min: MacLibraryTree.minWidth, ideal: MacLibraryTree.width,
                                                    max: MacLibraryTree.maxWidth)
                    .toolbar(removing: .sidebarToggle)
                    .toolbar(.hidden, for: .navigationBar)
            } detail: {
                Group {
                    switch section {
                    case .favorites: libraryStack(.favorites, path: $favoritesPath)
                    case .recents: libraryStack(.recents, path: $recentsPath)
                    case .tag: libraryStack(.tag, path: $tagPath).id(tag) // a new stack for each tag
                    case .vaults: VaultsPage(store: store, seam: seam)
                    default: libraryStack(.documents, path: $path)
                    }
                }
            }
            // Collapsed: the toggle comes right after the window buttons, on their row (the split view reports its
            // own visibility values, so the sidebar's state is read from the toggle's own flag).
            .overlay(alignment: .topLeading) {
                if treeSidebarHidden {
                    // 8 Mac points of air after the zoom button, as before Home in the editors' row.
                    MacSidebarToggle(action: toggleTreeSidebar)
                        .padding(.leading, (78 / MacWindows.macScale).rounded())
                        .frame(height: MacTitleBar.tabRowHeight)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .ignoresSafeArea(.container, edges: .top)
                }
            }
            .onChange(of: treeColumns) { _, now in treeSidebarHidden = now == .detailOnly }
            .toolbar(removing: .sidebarToggle)
            .environment(\.libraryNavigator, navigator)
            .onChange(of: place, initial: true) { _, now in navigator.arrived(at: now) }
            .onChange(of: store.folders.map(\.entry.relativePath)) { _, now in navigator.forget(foldersNotIn: Set(now)) }
            .onChange(of: windowScene.map(ObjectIdentifier.init), initial: true) { navigator.attach(to: windowScene) }
            .onAppear {
                let seam = seam
                navigator.covered = { seam.showsEditor }
                navigator.toggleSidebar = toggleTreeSidebar
                navigator.show = { place in
                    section = place.section
                    switch place.section {
                    case .documents: path = place.path
                    case .favorites: favoritesPath = place.path
                    case .recents: recentsPath = place.path
                    case .tag:
                        tag = place.path.first ?? ""
                        tagPath = Array(place.path.dropFirst())
                    default: break
                    }
                }
            }
        } else {
            TabView(selection: tabChoice) {
                Tab(value: TabChoice.section(.documents)) {
                    libraryStack(.documents, path: $path)
                } label: {
                    SidebarSection.documents.tabLabel(active: section == .documents, scheme: colorScheme)
                }
                .accessibilityIdentifier("sidebar.documents")
                Tab(value: TabChoice.section(.favorites)) {
                    libraryStack(.favorites, path: $favoritesPath)
                } label: {
                    SidebarSection.favorites.tabLabel(active: section == .favorites, scheme: colorScheme)
                }
                .accessibilityIdentifier("sidebar.favorites")
                Tab(value: TabChoice.section(.recents)) {
                    libraryStack(.recents, path: $recentsPath)
                } label: {
                    SidebarSection.recents.tabLabel(active: section == .recents, scheme: colorScheme)
                }
                .accessibilityIdentifier("sidebar.recents")
                if !OpenVaults.shared.vaults.isEmpty {
                    Tab(value: TabChoice.section(.vaults)) {
                        VaultsPage(store: store, seam: seam)
                    } label: {
                        SidebarSection.vaults.tabLabel(active: section == .vaults, scheme: colorScheme)
                    }
                    .accessibilityIdentifier("sidebar.vaults")
                }
                // iPhone companion (proposal iPhone row 1): search at the bottom, the tab bar's trailing button.
                if PhoneCompanion.library {
                    Tab(value: TabChoice.section(.search), role: .search) {
                        NavigationStack(path: $searchPath) {
                            LibrarySearchPage(store: store, path: $searchPath, fieldAtBottom: true)
                                .navigationDestination(for: String.self) { value in
                                    LibraryBrowser(store: store, mode: .folder(value), path: $searchPath, menu: appMenu)
                                }
                        }
                    }
                    .accessibilityIdentifier("sidebar.search")
                }
                // The iPad's sidebar ends with the library's tags, each with its count, as the Mac's does.
                // Not on the phone: its tab bar keeps the companion's tabs; its tags head the Search tab.
                if !PhoneLayout.isOn, !store.tagRows.isEmpty {
                    TabSection("Tags") {
                        ForEach(store.tagRows) { t in
                            Tab(value: TabChoice.tag(t.name)) {
                                if section == .tag && tag == t.name { libraryStack(.tag, path: $tagPath) } else { Color.clear }
                            } label: {
                                Label(t.name, systemImage: "number")
                            }
                            .badge(t.count)
                            .accessibilityIdentifier("sidebar.tag.\(t.name)")
                        }
                    }
                    .defaultVisibility(.hidden, for: .tabBar)
                }
            }
            .tabViewStyle(.sidebarAdaptable)
            // The phone's tab bar: the selected tab's label and the system Search glyph in the accent, as its icon (the
            // bar drew them system blue; the window's accent tint does not reach it). The iPad's sidebar is unchanged.
            .tint(PhoneLayout.isOn ? Color(uiColor: NibPalette.accent) : nil)
        }
    }

    /// The system sidebar's selection: a section, or one of the Tags rows (the tag the Tags page shows).
    private enum TabChoice: Hashable {
        case section(SidebarSection)
        case tag(String)
    }

    private var tabChoice: Binding<TabChoice> {
        Binding {
            section == .tag ? .tag(tag) : .section(section)
        } set: { choice in
            switch choice {
            case .section(let s): section = s
            case .tag(let t):
                // Another tag starts at its own page, not inside a folder opened from the last one.
                if t != tag { tagPath = [] }
                tag = t
                section = .tag
            }
        }
    }

    /// One tab's page: its navigation stack with the library browser at the root.
    private func libraryStack(_ tab: SidebarSection, path: Binding<[String]>) -> some View {
        NavigationStack(path: path) {
            LibraryBrowser(store: store, mode: tab == .favorites ? .favorites : tab == .recents ? .recents
                           : tab == .tag ? .tag(tag) : .folder(""),
                           path: path, menu: appMenu)
                .safeAreaInset(edge: .top) { StorageBanner(store: store) { showsStorage = true } }
                .safeAreaInset(edge: .top) { ImportBanner(store: store) } // onboarding: import progress, summary offer
                .safeAreaInset(edge: .top) { FirstSyncBanner(store: store) } // the first sync from iCloud on this device
                .navigationDestination(for: String.self) { value in
                    if value == LibraryRoute.search {
                        LibrarySearchPage(store: store, path: path)
                    } else {
                        LibraryBrowser(store: store, mode: .folder(value), path: path, menu: appMenu)
                            // Mac library tree: folders are opened from the sidebar as often as the top; the first
                            // sync's bar shows on every page.
                            .safeAreaInset(edge: .top) { if MacLibraryTree.isOn { FirstSyncBanner(store: store) } }
                    }
                }
        }
        .background { SidebarSelectionStyle() } // grey selected row, no system-blue capsule
    }
}

extension SidebarSection {
    /// Recents' icon: the page with a clock of the Add Page panel's recent templates (a document used lately).
    static let recentsIcon = "addPage.recentTemplates"

    /// The sidebar row and top tab: Nib's line icon, the solid one when active, in its
    /// colours (an accent folder for Documents, a red bookmark for Favorites, white when
    /// inactive). Drawn in their colours so the system row does not tint them with the accent.
    @ViewBuilder func tabLabel(active: Bool, scheme: ColorScheme) -> some View {
        let name = self == .favorites ? "favorites" : self == .recents ? Self.recentsIcon : "folder"
        // The phone's tab bar: every selected tab in the accent, icon and label alike (the red bookmark stays on the iPad).
        let color: UIColor = !active ? (scheme == .dark ? .white : .black)
            : self == .favorites && !PhoneLayout.isOn ? UIColor(red: 0.95, green: 0.27, blue: 0.29, alpha: 1)
            : NibPalette.accent
        Label {
            Text(title)
        } icon: {
            if let icon = NibIcon.image(active ? name + ".fill" : name, pointSize: 20) {
                Image(uiImage: icon.withTintColor(color, renderingMode: .alwaysOriginal))
            } else {
                Image(nib: name)
            }
        }
    }
}

#if DEBUG
/// DEBUG launches start with the library sidebar shown, or hidden with `-NibSidebarHidden YES`
/// (the system restores the last state, which left captures and UI tests in either). Set once.
private struct DebugSidebarVisibility: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) {}

    final class Probe: UIView {
        private static var applied = false
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, !Self.applied, let hidden = DebugScene.sidebarStartsHidden else { return }
            // The tab view's controller sits below this view's own host: look down from the root.
            DispatchQueue.main.async { [weak self] in
                guard let root = self?.window?.rootViewController, let tabs = Self.find(in: root) else { return }
                Self.applied = true
                tabs.sidebar.isHidden = hidden
            }
        }

        private static func find(in controller: UIViewController) -> UITabBarController? {
            if let tabs = controller as? UITabBarController { return tabs }
            for child in controller.children {
                if let tabs = find(in: child) { return tabs }
            }
            return nil
        }
    }
}
#endif

/// The sidebar's selected row keeps one look whether or not the sidebar list has focus: the
/// grey `librarySidebarSelection` fill with label-coloured text. The system drew a
/// system-blue capsule with white text right after launch, while the list held focus, and grey later.
/// The styler sits in front of the delegate SwiftUI installed and forwards everything else to it.
private struct SidebarSelectionStyle: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) {}

    final class Probe: UIView {
        /// The tab controller keeps its styler alive (the sidebar's delegate is weak, and these probes come
        /// and go with the tabs' pages).
        nonisolated(unsafe) private static var stylerKey: UInt8 = 0
        private var attempts = 0

        override func didMoveToWindow() {
            super.didMoveToWindow()
            isUserInteractionEnabled = false
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in self?.install() }
        }

        /// Retried on every layout: at launch the tab controller may not be reachable yet when the probe
        /// first lands in the window, and SwiftUI may set its own sidebar delegate again later (the
        /// selected row came back system blue on some launches).
        override func layoutSubviews() {
            super.layoutSubviews()
            install()
        }

        private func install() {
            guard let root = window?.rootViewController, let tabs = Self.find(in: root) else {
                if window != nil, attempts < 20 {
                    attempts += 1
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.install() }
                }
                return
            }
            if let styler = tabs.sidebar.delegate as? SidebarSelectionStyler {
                styler.attachHover(to: tabs)
                return
            }
            let styler = SidebarSelectionStyler(original: tabs.sidebar.delegate)
            objc_setAssociatedObject(tabs, &Self.stylerKey, styler, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            tabs.sidebar.delegate = styler
            for tab in tabs.tabs { tabs.sidebar.reconfigureItem(for: tab) }
            styler.attachHover(to: tabs)
        }

        private static func find(in controller: UIViewController) -> UITabBarController? {
            if let tabs = controller as? UITabBarController { return tabs }
            for child in controller.children {
                if let tabs = find(in: child) { return tabs }
            }
            return nil
        }
    }
}

final class SidebarSelectionStyler: NSObject, UITabBarController.Sidebar.Delegate {
    nonisolated(unsafe) private weak var original: NSObject?

    init(original: (any UITabBarController.Sidebar.Delegate)?) {
        self.original = original as? NSObject
    }

    nonisolated override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false)
    }

    nonisolated override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let original, original.responds(to: aSelector) { return original }
        return super.forwardingTarget(for: aSelector)
    }

    /// The Mac (pointer first): the title of the row under the pointer, which gets the shared hover tint. The
    /// system sidebar stays; only its row background changes.
    private var hoveredTitle: String?
    private weak var hoverList: UICollectionView?
    private weak var hoverTabs: UITabBarController?

    /// The Mac: a hover recognizer on the system sidebar's list, once. The iPad and iPhone are unchanged.
    func attachHover(to tabs: UITabBarController) {
        guard InputStyleMode.isPointerFirst, hoverList == nil,
              let list = Self.sidebarList(in: tabs.view, excluding: tabs.selectedViewController?.view) else { return }
        hoverTabs = tabs
        hoverList = list
        list.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
        // The Mac's Tab ring: the sidebar is one stop, ringed on its selected row; Up and Down pick the row above or
        // below, as a click on it does.
        list.macTabStop = MacTabStop(region: .sidebar, cornerRadius: 10, arrows: { [weak list] key in
            guard let list, key == .up || key == .down, let at = list.indexPathsForSelectedItems?.first else { return }
            let down = key == .down
            let row = at.item + (down ? 1 : -1)
            guard row >= 0, row < list.numberOfItems(inSection: at.section) else { return }
            let path = IndexPath(item: row, section: at.section)
            guard list.delegate?.collectionView?(list, shouldSelectItemAt: path) ?? true else { return }
            list.selectItem(at: path, animated: false, scrollPosition: [])
            list.delegate?.collectionView?(list, didSelectItemAt: path)
        }, rect: { [weak list] in
            guard let list, let at = list.indexPathsForSelectedItems?.first else { return nil }
            return list.layoutAttributesForItem(at: at)?.frame
        })
    }

    @objc private func hover(_ recognizer: UIHoverGestureRecognizer) {
        guard let list = hoverList else { return }
        var title: String?
        if recognizer.state == .began || recognizer.state == .changed,
           let path = list.indexPathForItem(at: recognizer.location(in: list)), let cell = list.cellForItem(at: path) {
            title = (cell.contentConfiguration as? UIListContentConfiguration)?.text ?? cell.accessibilityLabel
        }
        guard title != hoveredTitle else { return }
        hoveredTitle = title
        guard let tabs = hoverTabs else { return }
        for tab in tabs.tabs { tabs.sidebar.reconfigureItem(for: tab) }
    }

    /// The sidebar's collection view: the one outside the selected tab's page.
    private static func sidebarList(in view: UIView, excluding page: UIView?) -> UICollectionView? {
        if view === page { return nil }
        if let list = view as? UICollectionView { return list }
        for sub in view.subviews {
            if let list = sidebarList(in: sub, excluding: page) { return list }
        }
        return nil
    }

    func tabBarController(_ tabBarController: UITabBarController, sidebar: UITabBarController.Sidebar,
                          update item: UITabSidebarItem) {
        (original as? UITabBarController.Sidebar.Delegate)?.tabBarController?(tabBarController, sidebar: sidebar, update: item)
        guard case .tab(let tab) = item.content else { return }
        var background = item.defaultBackgroundConfiguration()
        if item.configurationState.isSelected {
            background.backgroundColor = NibPalette.librarySidebarSelection
            background.backgroundColorTransformer = nil
        } else if let hoveredTitle, tab.title == hoveredTitle {
            background.backgroundColor = PointerChrome.hoverFillRow  // rows take the row tint (hover rule set)
            background.backgroundColorTransformer = nil
        }
        item.backgroundConfiguration = background
        if var content = item.contentConfiguration as? UIListContentConfiguration {
            content.textProperties.color = .label
            content.textProperties.colorTransformer = nil
            item.contentConfiguration = content
        }
    }
}

/// "Moved X to Y" with Undo at the bottom of the library after a move. It goes
/// after five seconds, when the editor opens, or when Undo is tapped.
private struct MoveUndoToast: View {
    let store: LibraryStore
    @State private var shown: LibraryMoveRecord?

    var body: some View {
        ZStack {
            if let record = shown {
                HStack(spacing: 16) {
                    Text(record.message)
                        .font(.system(size: 15))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Undo") {
                        shown = nil
                        Task { await store.undoLastMove() }
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityIdentifier("move.undo")
                }
                .padding(.leading, 20)
                .padding(.trailing, 16)
                .frame(minHeight: 44)
                .background(Capsule().fill(.regularMaterial))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
                .transition(.opacity)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("move.toast")
            }
        }
        .animation(NibMotion.curve(NibMotion.panel), value: shown?.id)
        .onChange(of: store.lastMove?.id) { shown = store.lastMove }
        .task(id: shown?.id) {
            guard let id = shown?.id else { return }
            try? await Task.sleep(for: .seconds(5))
            if shown?.id == id {
                shown = nil
                if store.lastMove?.id == id { store.lastMove = nil }
            }
        }
    }
}

/// The app menu's actions, the offline rows:
/// Settings (a sheet, Storage today), Trash Bin (a modal) and About.
struct AppMenuActions {
    var settings: () -> Void
    var trashBin: () -> Void
    var about: () -> Void
    /// The library menu's import row.
    var importLibrary: () -> Void = {}
    /// The Go menu's Library and Favorites (Mac menu bar, iPad Command menu).
    var showSection: (SidebarSection) -> Void = { _ in }
    /// Open Vault Folder: the folder panel, then the Vaults section.
    var openVault: () -> Void = {}
}

/// The iCloud listing's changes: a rescan when the library changed (items, downloads, conflicts, the first gather);
/// upload progress alone (a new library uploading) only updates the badges, with no rescan; the dates
/// of documents open here alone wait for the library to show.
private struct LibraryMonitorReloads: ViewModifier {
    let store: LibraryStore

    func body(content: Content) -> some View {
        content
            .onChange(of: store.monitor?.structureRevision) {
                if LibraryStore.listingWhileHidden { store.scheduleReload() } else { store.scheduleMonitorReload() }
            }
            // The app's own saves (dates of documents open here): rescanned when the library shows (`ownDatesChanged`).
            .onChange(of: store.monitor?.ownDatesRevision) { store.ownDatesChanged() }
            // Another device changed its favourites: read them again (`FavoritesFiles`).
            .onChange(of: store.monitor?.favoritesRevision) { store.reloadFavorites() }
            .onChange(of: store.monitor?.entries) { store.applyUploadStates() }
            .onChange(of: store.monitor?.gather) {
                store.scheduleReload()
                store.reloadFavorites()
            }
    }
}

/// The last vault removed from the sidebar takes the Vaults row with it: Documents shows, and becomes the section, so
/// the window title says Documents too.
private struct VaultsGoneFallback: ViewModifier {
    @Binding var section: SidebarSection

    func body(content: Content) -> some View {
        content.onChange(of: OpenVaults.shared.vaults.isEmpty) { _, empty in
            if empty, section == .vaults { section = .documents }
        }
    }
}
