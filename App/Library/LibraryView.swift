import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import NibFormat
import NibSearch
import NibStore
import NibEditing

/// Navigation values of the library's stack: folder paths (relative to Documents) and the search
/// page. Folder paths never contain U+0001, so the search route cannot collide with a folder.
enum LibraryRoute {
    static let search = "\u{1}search"
}

/// Documents (a folder of the library), Favorites or Recents: control row, then a grid or list of items.
/// Large title, the Search and app-menu capsule at the
/// top right, a control row with `Filter`, `+ New` and the grouped view options.
struct LibraryBrowser: View {
    enum Mode: Hashable {
        /// Relative folder path, `""` for the library root.
        case folder(String)
        case favorites
        /// Documents opened or edited lately, most recent first (`LibraryStore.recentLibraryItems`): no sort, no
        /// filter, no New; the same tiles, rows, menus and keys as the other pages.
        case recents
        /// The items carrying a tag (or one nested below it), from every folder (`LibraryStore.items(tagged:)`).
        case tag(String)
    }

    /// Documents or one of its folders: the page that has New, Search and the filter's Folders.
    private var isFolderPage: Bool { if case .folder = mode { true } else { false } }

    let store: LibraryStore
    let mode: Mode
    @Binding var path: [String]
    let menu: AppMenuActions

    @Environment(\.horizontalSizeClass) private var sizeClass
    /// `.compact` on a phone in landscape: the companion's New and Scan are smaller (`companionStartBar`).
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// `.topBar` while the library's sidebar is hidden (its sections are tabs at the top of the window).
    @Environment(\.tabBarPlacement) private var tabBarPlacement
    @Environment(EditorSeam.self) private var seam
    @State private var filter: LibraryFilter = .all
    @State private var selecting = DebugScene.take(.select)
    @State private var selection: Set<URL> = []
    @State private var showNewNotebook = DebugScene.take(.newNotebook)
    @State private var showNewFolder = DebugScene.take(.newFolder)
    @State private var showImporter = false
    @State private var showPhotos = false
    /// New from Template (`TemplateChooser`).
    @State private var showTemplates = false
    @State private var templateChoice: TemplateChoice?
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var importing = false
    /// The New Notebook sheet's notebook being made: opened once the sheet is gone (`NewNotebookSheet.onCreating`).
    @State private var creation: Task<URL?, Never>?
    /// Opens when the New Notebook sheet is gone: the made notebook's editor waits for it (`startOpening`).
    @State private var creationGate: PresentGate?
    /// The New Notebook sheet asked for a whiteboard: made and opened once the sheet is gone.
    @State private var whiteboardAfterSheet = false
    /// The sheet is gone and its notebook is still being made.
    @State private var makingNotebook = false
    @State private var scrollPosition = ScrollPosition(edge: .top)
    /// The Mac's Page Up and Page Down: where the page is scrolled to and how much of it shows.
    @State private var scrollGeometry = PageScroll()
    @State private var showNewPanel = false
    /// Where the app menu's panel finds its bar button (`LibraryMenuAnchor`).
    @State private var menuProbe = LibraryMenuProbe()
    @State private var capture = LibraryCapture()
    /// File > Rename... for the one selected item (Mac menus).
    @State private var renameItem: LibraryItem?
    @State private var renameText = ""
    /// The Mac's Finder-style state for this page (rename in place); given to the cells on pointer-first devices only.
    @State private var pointer = LibraryPointerState()
    /// Mac library tree: the page's width, for the breadcrumb's room.
    @State private var pageWidth: CGFloat = 600
    /// Mac library tree: Back and Forward (`LibraryNavigator`); nil elsewhere.
    @Environment(\.libraryNavigator) private var navigator

    var folder: String {
        if case .folder(let f) = mode { return f }
        return ""
    }

    var title: String {
        switch mode {
        case .favorites: "Favorites"
        case .recents: "Recents"
        case .tag(let t): "#" + t
        case .folder(let f): f.isEmpty ? "Documents" : (f as NSString).lastPathComponent
        }
    }

    var visibleItems: [LibraryItem] {
        let base: [LibraryItem]
        switch mode {
        case .folder(let f): base = store.children(of: f)
        case .favorites: base = store.favoriteItems
        case .tag(let t): base = store.items(tagged: t)
        case .recents: return store.recentLibraryItems().filter(filter.includes) // kept in recency order
        }
        return store.sorted(base.filter(filter.includes))
    }

    var body: some View {
        ItemActionsScope(store: store, open: open, finished: stopSelecting) { actions in
            page(actions)
        }
        .modifier(PointerStateScope(state: pointer))
    }

    private func page(_ actions: ItemActions) -> some View {
        scroller(actions)
            .background(LibraryMenuAnchor(probe: menuProbe))
            .background { if InputStyleMode.isPointerFirst { LibraryBarTooltips(state: "\(seam.tabLabels.count) \(seam.showsEditor) \(selecting)").accessibilityHidden(true) } }
            .background {
                if InputStyleMode.isPointerFirst {
                    LibraryKeyTarget(state: pointer, navigator: navigator) { key in pointerKey(key, actions) }
                        .frame(width: 1, height: 1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        // A page shown (launch, a folder opened, back from search) takes the keys, as Finder's
                        // file area does; a click on the sidebar gives them to the sidebar.
                        .task {
                            try? await Task.sleep(for: .milliseconds(150))
                            // Not under the onboarding cover, which keeps the keys for its own buttons.
                            if !seam.showsEditor, !OnboardingCenter.shared.isCoverShown { pointer.takeKeyboard(fromSidebar: false) }
                        }
                        // The onboarding cover went: the page takes the keys it held.
                        .onChange(of: OnboardingCenter.shared.isCoverShown) { _, shown in
                            if !shown, !seam.showsEditor { pointer.takeKeyboard(fromSidebar: false) }
                        }
                        .accessibilityHidden(true)
                }
            }
            .alert("Rename", isPresented: Binding(get: { renameItem != nil }, set: { if !$0 { renameItem = nil } })) {
                TextField("Name", text: $renameText)
                    .accessibilityIdentifier("rename.field")
                Button("Cancel", role: .cancel) { renameItem = nil }
                Button("Rename") {
                    if let item = renameItem {
                        actions.renameTo(item, renameText)
                        stopSelecting()
                    }
                    renameItem = nil
                }
                .accessibilityIdentifier("rename.confirm")
            }
    }

    private func scroller(_ actions: ItemActions) -> some View {
        // The grid's columns come from the scroll view's width (inside the sidebar's
        // safe area; the same width the control row had) read during layout. A width kept in @State
        // from `onGeometryChange` could be lost: rotating to portrait with the sidebar shown, the
        // page's first update dropped the write of 834 pt and the grid kept the 890 pt default
        // (4 columns at a 46 pt gap), which cut the right column off.
        GeometryReader { proxy in
            ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // The control row at y 146, the first covers at y 209.
                    controlRow
                        .padding(.leading, 20)
                        .padding(.trailing, 20)
                        .padding(.top, 8)
                        .padding(.bottom, 8)
                    content(actions, columns: gridColumns(width: proxy.size.width, tile: gridTile))
                        // The Mac's Tab ring: the items are one stop (their own menu buttons are not stops);
                        // landing there gives the page the keys (arrows, Return) and selects the first item when
                        // nothing is selected.
                        .macTabStop(enter: {
                            pointer.takeKeyboard()
                            if pointer.selected.isEmpty { pointer.move(by: 0, order: visibleItems) }
                        }, holdsKeyboard: MacLibraryTree.isOn ? { pointer.keyTarget?.isFirstResponder == true } : nil)
                        .libraryArrival(count: visibleItems.count) // onboarding: imported tiles fade in
                        .environment(\.libraryCellWidth, Self.gridLayout(width: proxy.size.width, tile: gridTile).cell)
                }
                // Exactly the offered width, never the grid's. A pushed folder is first laid
                // out at the full window width (1210 pt); its fixed 5-column grid then held the page at
                // 1210 pt, centred on the 930 pt column, which cut off + New and the first cover and hid
                // the filter row under the sidebar. `minWidth: 0` stops the content widening the page.
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                // The Mac: a click outside every item selects nothing (Finder).
                .background {
                    if pointerClicks {
                        Color.clear.contentShape(Rectangle()).gesture(PointerClick { _ in pointer.clickBackground() })
                    }
                }
            }
            .scrollPosition($scrollPosition)
            .onScrollGeometryChange(for: PageScroll.self) { g in
                PageScroll(offset: g.contentOffset.y + g.contentInsets.top, visible: g.containerSize.height,
                           content: g.contentSize.height + g.contentInsets.top + g.contentInsets.bottom)
            } action: { _, new in
                if pointerClicks { scrollGeometry = new }
            }
            // The Mac: the arrow keys keep the selected item in view; the grid's columns move up and down by a row.
            .onChange(of: pointer.revealed) { _, id in
                if let id { reader.scrollTo(id) }
            }
            .onChange(of: Self.gridLayout(width: proxy.size.width, tile: gridTile).columns, initial: true) { _, n in
                pointer.columns = store.viewMode == .grid ? n : 1
            }
            .onChange(of: MacLibraryTree.isOn ? visibleItems.map(\.id) : [], initial: true) {
                if MacLibraryTree.isOn { pointer.order = visibleItems }
            }
            .onChange(of: store.viewMode) { _, mode in
                pointer.columns = mode == .grid ? Self.gridLayout(width: proxy.size.width, tile: gridTile).columns : 1
            }
            // Field log: frames and hitches of each library scroll (FieldPerf.libraryScrolling).
            .onScrollPhaseChange { _, phase in
                FieldPerf.libraryScrolling(phase != .idle)
                LaunchPrewarm.libraryScrolling(phase != .idle)
            }
            .task { await autoScrollIfRequested() }
            .scrollBounceBehavior(.basedOnSize)
            }
        }
        .background(Color(.systemBackground))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if MacLibraryTree.isOn { pageWidth = $0 } }
        .navigationTitle(title)
        // Inside a folder the folder name is centred in the bar.
        // Opening + New does not fold the large title: nothing
        // in the library moves when a panel opens.
        .navigationBarTitleDisplayMode(inlineTitle || MacLibraryTree.isOn ? .inline : .large)
        // With the sidebar hidden the tab bar takes the bar's centre and the system moves an
        // inline title to a second row under it (the page 53 pt lower). The title then stays in the
        // bar's one row: back, name, capsule.
        // Mac folder tree (`MacLibraryTree`): the window's title row names the page, the bar does not repeat it.
        .toolbar(removing: titleBesideBack || MacLibraryTree.isOn ? .title : nil)
        // Mac library tree: the breadcrumb names the page and goes back, Command-[ and Go > Back too.
        .navigationBarBackButtonHidden(selecting || MacLibraryTree.isOn)
        .safeAreaInset(edge: .top, spacing: 0) {
            if selecting && !PhoneLayout.isOn { selectActionRow(actions) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if PhoneCompanion.library && !selecting { companionStartBar(buttons: isFolderPage) }
        }
        .toolbar { toolbar(actions) }
        // iPhone: select mode's actions sit in a bottom bar in place of the tab bar, as in Files.
        .toolbar(PhoneLayout.isOn && selecting ? .hidden : .automatic, for: .tabBar)
        .onChange(of: path) { stopSelecting() }
        .sheet(isPresented: $showTemplates, onDismiss: {
            guard let choice = templateChoice else { return }
            templateChoice = nil
            Task { await choice.create(store: store, in: folder, seam: seam) }
        }) {
            TemplateChooser(store: store, picked: $templateChoice)
        }
        .sheet(isPresented: $showNewNotebook, onDismiss: {
            if let made = creation {
                // Field log: Create to the sheet's dismissal finishing. The editor cannot be presented before it ends;
                // `SheetRelease` ends it about one frame after the notebook is saved (it used to end about
                // 200 ms later, held by the presenter's dimming animator, with the sheet still on screen).
                FieldPerf.markCreate("sheetGone")
                creation = nil
                let gate = creationGate
                creationGate = nil
                // The notebook has been opening since it was made (`onCreating`); its editor may be presented now.
                gate?.open()
                let store = store, seam = seam
                Task {
                    // Usually made before the sheet finished closing; a slow make (iCloud gathering, a large template)
                    // shows a spinner after a moment instead of a library that seems to do nothing.
                    let spinner = Task { try? await Task.sleep(for: .milliseconds(250)); if !Task.isCancelled { makingNotebook = true } }
                    let url = await made.value
                    spinner.cancel()
                    makingNotebook = false
                    if gate == nil, let url {
                        FieldPerf.mark("made")
                        store.open(url: url, in: seam, isNew: true)
                    }
                }
            } else if whiteboardAfterSheet {
                whiteboardAfterSheet = false
                let store = store, folder = folder, seam = seam
                Task { await store.createWhiteboard(in: folder, seam: seam) }
            }
        }) {
            NewNotebookSheet(store: store, folder: folder, onWhiteboard: { whiteboardAfterSheet = true }) { made in
                creation = made
                creationGate = startOpening(made)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NewNotebookSheet.debugShow)) { _ in
            #if DEBUG
            showNewNotebook = true
            #endif
        }
        // The New Folder page is full screen.
        .fullScreenCover(isPresented: $showNewFolder) {
            NewFolderSheet(store: store, folder: folder)
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: LibraryStore.importTypes,
                      allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            importPicked(urls)
        }
        // Mac: files dragged from Finder import here (`LibraryFinder`).
        .modifier(FinderFileDrop(isOn: LibraryFinder.isOn && !selecting) { importDropped($0) })
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: nil,
                      selectionBehavior: .ordered, matching: .images, preferredItemEncoding: .compatible)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            importPhotos(items)
        }
        .overlay {
            if importing || makingNotebook {
                ProgressView(importing ? "Importing\u{2026}" : "Creating\u{2026}")
                    .padding(20)
                    .background(RoundedRectangle(cornerRadius: 16).fill(.regularMaterial))
                    .accessibilityIdentifier("library.importing")
            }
        }
        .background { keyboardShortcuts }
        .focusedSceneValue(\.nibMenuTarget, seam.showsEditor ? editorMenuTarget : menuTarget(actions))
    }

    /// The Mac with a document open: File > Export and File > Print go to the open editor (`nibExportDocument:` and
    /// `nibPrintDocument:` up the responder chain). The iPad publishes nothing while the editor covers the library, as
    /// before.
    private var editorMenuTarget: NibMenuTarget? {
        guard InputStyleMode.isPointerFirst else { return nil }
        let store = store, seam = seam, folder = folder
        let toEditor = { (action: AppMenu.Action) in
            let selector = action == .print ? "nibPrintDocument:" : "nibExportDocument:"
            UIApplication.shared.sendAction(NSSelectorFromString(selector), to: nil, from: nil, for: nil)
        }
        // New Document, Hybrid Document and Markdown Note (Command-N) work with a document open too: the new one goes
        // into the library's current folder and opens in a new tab. New Notebook and New Folder need the library's
        // sheets.
        return NibMenuTarget(actions: AppMenu.openDocumentActions.union([.newDocument, .newHybridDocument,
                                                                         .newMarkdownNote])) { action in
            switch action {
            case .newDocument, .newHybridDocument:
                let hybrid = action == .newHybridDocument
                Task { await store.createTextDocument(in: folder, seam: seam, markdownTyping: hybrid) }
            case .newMarkdownNote:
                Task { await store.createMarkdownNote(in: folder, seam: seam) }
            case .export, .print:
                toEditor(action)
            case .quickOpen:
                QuickSwitcher.presentOpen(store: store, seam: seam)
            case .commandPalette:
                QuickSwitcher.presentCommands(target: NibMenuTarget(actions: AppMenu.documentCommands) { toEditor($0) })
            default:
                break
            }
        }
    }

    /// The menus (File, Go): what this library page can do. Select mode adds Move to and
    /// Export for the picked items. Not published while the editor covers the library.
    private func menuTarget(_ actions: ItemActions) -> NibMenuTarget {
        var offered: Set<AppMenu.Action> = [.library, .favorites, .settings, .about, .search, .quickOpen, .commandPalette]
        if isFolderPage && !selecting { offered.formUnion([.newNotebook, .newDocument, .newHybridDocument, .newMarkdownNote, .newFolder, .importDocument]) }
        if !selecting { offered.insert(.openVaultFolder) }
        // The Mac: outside select mode the items selected by clicks (Finder) take the same File menu actions.
        let picked = selecting ? selectedItems : (pointerClicks ? pointer.selectedItems(in: visibleItems) : [])
        let picking = selecting || pointerClicks
        if picking && !picked.isEmpty { offered.insert(.moveTo) }
        // Rename needs one item; outside select mode the iPad grid has no focused item.
        if picking && picked.count == 1 { offered.insert(.rename) }
        // File > Move to Trash with the trash's own confirm (`ItemActions.trash`); Go > Enclosing Folder in a folder.
        if picking && !picked.isEmpty { offered.insert(.moveToTrash) }
        if hasEnclosingFolder { offered.insert(.enclosingFolder) }
        if picking && picked.contains(where: \.isNotebook) { offered.insert(.export) }
        // File > Print with one item selected (`LibraryPrint`).
        if picking && picked.count == 1, let one = picked.first, LibraryPrint.offers(one) { offered.insert(.print) }
        return NibMenuTarget(actions: offered) { action in
            switch action {
            case .newNotebook: showNewNotebook = true
            case .newMarkdownNote:
                let store = store, folder = folder, seam = seam
                Task { await store.createMarkdownNote(in: folder, seam: seam) }
            case .newDocument, .newHybridDocument:
                let store = store, folder = folder, seam = seam, hybrid = action == .newHybridDocument
                Task { await store.createTextDocument(in: folder, seam: seam, markdownTyping: hybrid) }
            case .newFolder: showNewFolder = true
            case .importDocument: showImporter = true
            case .openVaultFolder: menu.openVault()
            case .search: path.append(LibraryRoute.search)
            case .quickOpen: QuickSwitcher.presentOpen(store: store, seam: seam)
            case .commandPalette: QuickSwitcher.presentCommands(target: menuTarget(actions))
            case .library: menu.showSection(.documents)
            case .favorites: menu.showSection(.favorites)
            case .settings: menu.settings()
            case .about: menu.about()
            case .moveTo: actions.move(picked)
            case .rename:
                if let item = picked.first {
                    if InputStyleMode.isPointerFirst {
                        // The Mac: the name is edited in place on its tile or row, as in Finder.
                        stopSelecting()
                        pointer.startRename(item)
                    } else {
                        renameText = item.title
                        renameItem = item
                    }
                }
            case .export: actions.export(picked)
            case .print:
                if let item = picked.first {
                    let store = store, seam = seam
                    store.withUnlocked([item], in: seam, message: "Enter your password to print it.") {
                        LibraryPrint.print(item, root: store.root) { store.errorMessage = $0 }
                    }
                }
            case .moveToTrash: actions.trash(picked)
            case .enclosingFolder: goToEnclosingFolder()
            default: break
            }
        }
    }

    // MARK: Toolbar

    /// The title sits in the bar's row (a folder, or select mode), not as a large title.
    private var inlineTitle: Bool { selecting || !folder.isEmpty }

    /// The inline title is drawn as a leading item while the tab bar holds the bar's centre.
    private var titleBesideBack: Bool { inlineTitle && tabBarPlacement == .topBar }

    @ToolbarContentBuilder private func toolbar(_ actions: ItemActions) -> some ToolbarContent {
        if selecting {
            ToolbarItem(placement: .topBarLeading) {
                let all = selection.count == visibleItems.count && !visibleItems.isEmpty
                Button(all ? "Deselect All" : "Select All") {
                    selection = all ? [] : Set(visibleItems.map(\.id))
                }
                .accessibilityIdentifier("selection.all")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .confirm) { stopSelecting() } label: {
                    Label("Done", systemImage: "checkmark")
                }
                .tint(Color.nibConfirm) // a pale check, not the filled accent
                .accessibilityIdentifier("selection.done")
            }
        } else {
            // The floating capsule: Search, Menu.
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !seam.tabLabels.isEmpty {
                    openTabsMenu
                }
                // The phone companion: search is the tab bar's trailing button instead (`PhoneCompanion.library`).
                if isFolderPage && !PhoneCompanion.library {
                    Button {
                        path.append(LibraryRoute.search)
                    } label: {
                        // Compact glyph controls in one capsule: a custom-symbol Label showed
                        // its title as a text pill. The search glyph is 20 x 20 pt (default drew 16.5).
                        Image(barIcon: "search", pointSize: 20.5)
                    }
                    .accessibilityLabel("Search")
                    .accessibilityIdentifier("library.search")
                    .help("Search")
                }
                appMenuButton
            }
        }
        if selecting && PhoneLayout.isOn {
            ToolbarItemGroup(placement: .bottomBar) { phoneSelectActions(actions) }
        }
        // Mac library tree: where the page is, in place of the large title and the back button.
        if MacLibraryTree.isOn && !selecting {
            ToolbarItem(placement: .topBarLeading) {
                LibraryBreadcrumb(root: isFolderPage ? "Documents" : title, rootIsFolder: isFolderPage,
                                  path: $path, room: max(80, pageWidth - 200)) { providers, folder in
                    LibraryFinder.dropOnFolder(providers, folder: folder, actions: actions)
                }
            }
            .sharedBackgroundVisibility(.hidden)
        }
        // After Select All in select mode; right after the back button in a folder.
        if titleBesideBack && !MacLibraryTree.isOn {
            ToolbarItem(placement: .topBarLeading) {
                // Its own width: a toolbar item is otherwise squeezed to "Sc..." beside the tab bar.
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("library.inlineTitle")
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }

    /// Home keeps the window's document tabs: back to any of them from here.
    @ViewBuilder private var openTabsMenu: some View {
        if PointerMenu.isOn {
            PointerMenuButton(id: "library.openTabs", items: {
                seam.tabs.tabs.map { tab in
                    .action(tab.title, icon: "rectangle.stack") { LibrarySlide.present(seam) { $0.activate(tab.id) } }
                }
            }) {
                Image(barIcon: "rectangle.stack")
            }
            .accessibilityLabel("Open Tabs")
            .accessibilityIdentifier("library.openTabs")
            .help("Open Tabs")
        } else {
            systemOpenTabsMenu
        }
    }

    private var systemOpenTabsMenu: some View {
        Menu {
            ForEach(seam.tabLabels) { tab in
                Button(tab.title) {
                    LibrarySlide.present(seam) { $0.activate(tab.id) }
                }
            }
        } label: {
            Image(barIcon: "rectangle.stack")
        }
        .accessibilityLabel("Open Tabs")
        .accessibilityIdentifier("library.openTabs")
        .help("Open Tabs")
    }

    /// The app menu, offline rows only. The button shows
    /// Nib's glyph: there is no account. Nib's own panel hanging from the button (`LibraryMenuPanel`).
    @ViewBuilder
    private var appMenuButton: some View {
        if LibraryMenuPanel.systemMenu {
            systemAppMenu
        } else if PointerMenu.isOn {
            // The Mac: the panel's rows as the app's menu at pointer size.
            PointerMenuButton(id: "library.menu", items: {
                LibraryMenuPanel.pointerItems(menu, offersImport: LibraryMenuPanel.offersImport(store))
            }) {
                Image(barIcon: "ellipsis.circle")
            }
            .accessibilityLabel("Menu")
            .accessibilityIdentifier("library.menu")
            .help("More")
        } else {
            Button {
                LibraryMenuPanel.toggle(menu, offersImport: LibraryMenuPanel.offersImport(store), near: menuProbe.view)
            } label: {
                Image(barIcon: "ellipsis.circle")
            }
            .accessibilityLabel("Menu")
            .accessibilityIdentifier("library.menu")
            .help("More")
        }
    }

    /// DEBUG `-NibSystemLibraryMenu`: the system menu as it was before the panel (before and after runs).
    private var systemAppMenu: some View {
        Menu {
            Section {
                Button(action: menu.settings) { Label("Settings", nib: "sliders") }
                    .accessibilityIdentifier("menu.settings")
                Button(action: menu.trashBin) { Label("Trash Bin", nib: "trash") }
                    .accessibilityIdentifier("menu.trash")
            }
            Section {
                Button(action: menu.about) { Label("About", nib: "info.circle") }
                    .accessibilityIdentifier("menu.about")
            }
        } label: {
            Image(barIcon: "ellipsis.circle")
        }
        .accessibilityLabel("Menu")
        .accessibilityIdentifier("library.menu")
    }

    // MARK: Control row

    private var filterLabel: some View {
        HStack(spacing: 10) {
            Image(nib: "line.3.horizontal.decrease")
                .font(.system(size: 20, weight: .regular))
            Text(filter.title)
                .font(.system(size: 17))
        }
        .foregroundStyle(.primary)
        // Hover (the Mac): a 32 pt tall rounded rectangle around the icon and title, the row's height unchanged.
        .pointerHoverFill(RoundedRectangle(cornerRadius: HoverShape.Size.iconCorner, style: .continuous),
                          outset: CGSize(width: 8, height: 4))
        .frame(minHeight: 44)
    }

    /// The Show menu: the iPad's system menu; the Mac's own menu (`PointerMenu`) with the choices checked.
    @ViewBuilder private var filterMenu: some View {
        if PointerMenu.isOn {
            PointerMenuButton(id: "library.filter", items: {
                LibraryFilter.options(favorites: mode == .favorites).map { f in
                    .action(f.title, icon: f.menuSymbol, checked: f == filter, id: "library.filter.\(f.rawValue)") { filter = f }
                }
            }) { filterLabel }
            .buttonStyle(.plain)
        } else {
            Menu {
                Picker("Show", selection: $filter) {
                    ForEach(LibraryFilter.options(favorites: mode == .favorites)) { f in
                        Text(f.title).tag(f).accessibilityIdentifier("library.filter.\(f.rawValue)")
                    }
                }
            } label: {
                filterLabel
            }
            .tint(.primary)
        }
    }

    private var controlRow: some View {
        HStack(spacing: 0) {
            // Recents lists documents only, in one order: nothing to filter.
            if mode != .recents {
                filterMenu
                .accessibilityLabel("Filter, \(filter.title)")
                .accessibilityIdentifier("library.filter")
                .help("Show")
            }

            Spacer(minLength: 8)

            // The phone companion: Scan and New sit at the bottom (`companionStartBar`).
            if isFolderPage && !PhoneCompanion.library {
                if PhoneLayout.isOn && !InputStyleMode.isPointerFirst { scanButton }
                // + New ends 4 pt before the view button's 44 pt box.
                newMenu
                    .padding(.trailing, 4)
            }
            viewOptionsMenu
        }
        // 53 pt of trailing space on this row puts + New and the view button
        // inset, and the view menu opens inset from the screen edge instead of against it.
        // iPhone: no gap; the view button's 44 pt box ends at the grid's
        // edge (the row's own 20 pt padding minus 4 lines its glyph up with the right cover).
        .padding(.trailing, PhoneLayout.isOn ? -4 : 53)
        .frame(height: 44)
    }

    /// The `+ New` button opening the New panel (`NewPanel`, a popover hanging from the button). The page
    /// stays still while the panel is open. The Mac (pointer first): a native menu with the panel's rows in
    /// the same groups (`NewPanelMenuItems`), driven by the arrow keys, Return and Escape like any Mac menu.
    @ViewBuilder private var newMenu: some View {
        if PointerMenu.isOn {
            // The Mac: the app's own menu with the panel's icons and groups.
            PointerMenuButton(id: "library.new", items: {
                NewPanelMenuItems.pointerItems { item in
                    prepare(item)
                    create(item)
                }
            }) {
                newLabel
            }
            .buttonStyle(.plain)
            .accessibilityLabel("New")
            .accessibilityIdentifier("library.new")
            .help("New")
        } else if InputStyleMode.isPointerFirst {
            Menu {
                NewPanelMenuItems { item in
                    prepare(item)
                    create(item)
                }
            } label: {
                newLabel
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .accessibilityLabel("New")
            .accessibilityIdentifier("library.new")
        } else {
            newPanelButton
        }
    }

    /// iPhone: Scan is the phone's own job, one tap from the library. The New panel's Scan
    /// Document (the document camera, a notebook with a page per sheet, opened). Available exactly when the New panel's
    /// row is.
    private var scanButton: some View {
        Button {
            create(.scan)
        } label: {
            Image(nib: "doc.viewfinder")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!NewPanelItem.scan.isAvailable)
        .accessibilityLabel("Scan Document")
        .accessibilityIdentifier("library.scan")
        .padding(.trailing, 4)
    }

    /// The phone companion (proposal iPhone row 1): what starts something sits at the bottom, at the trailing end
    /// where a right thumb rests. New is one round button: a tap makes a Markdown Note at once (typed capture; the
    /// phone does not draw), touch and hold opens the New sheet with every kind. Scan stays one tap, beside it.
    /// Nothing of the list ever rests under these buttons or the tab pill: they are a solid row of their own above the
    /// tab bar, and the strip behind the tab bar is solid too, so the list ends at the row. Landscape (short) takes
    /// smaller buttons. Not in the tab bar's own row: the system tab bar takes touches across the whole width there.
    /// Favorites (`buttons` false) keeps the solid strip behind the tab bar, without the row.
    @ViewBuilder private func companionStartBar(buttons: Bool) -> some View {
        if buttons {
            let short = verticalSizeClass == .compact
            HStack(spacing: 12) {
                Spacer(minLength: 0)
                companionScan(side: short ? 44 : 48)
                companionNew(side: short ? 44 : 56)
            }
            .padding(.trailing, 16)
            .padding(.vertical, short ? 4 : 6)
            .background(Color(.systemBackground).ignoresSafeArea(edges: .bottom))
        } else {
            Color.clear
                .frame(height: 0)
                .background(alignment: .top) { Color(.systemBackground).ignoresSafeArea(edges: .bottom) }
        }
    }

    private func companionScan(side: CGFloat) -> some View {
        Button {
            create(.scan)
        } label: {
            Image(nib: "doc.viewfinder")
                .font(.system(size: 21, weight: .regular))
                .foregroundStyle(.primary)
                .frame(width: side, height: side)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Circle())
        .disabled(!NewPanelItem.scan.isAvailable)
        .accessibilityLabel("Scan Document")
        .accessibilityIdentifier("library.scan")
    }

    private func companionNew(side: CGFloat) -> some View {
        Image(systemName: "plus")
            .font(.system(size: side > 50 ? 24 : 20, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .glassEffect(.regular.tint(Color.nibAccent).interactive(), in: Circle())
            .contentShape(Circle())
            // New makes a Document on the iPhone; every other kind is a touch and hold away.
            .onTapGesture { create(.textDoc) }
            .onLongPressGesture(minimumDuration: 0.35) {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                showNewPanel = true
            }
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("New Document")
            .accessibilityHint("Touch and hold for every kind of document.")
            .accessibilityAction(.default) { create(.textDoc) }
            .accessibilityAction(named: "More New Options") { showNewPanel = true }
            .accessibilityIdentifier("library.new")
            .background(NewPanelPresenter(isPresented: $showNewPanel, prepare: { item in prepare(item) }) { item in create(item) })
    }

    private var newPanelButton: some View {
        Button {
            showNewPanel = true
        } label: {
            newLabel
        }
        .buttonStyle(.plain)
        // + New stays live in select mode.
        .accessibilityLabel("New")
        .accessibilityIdentifier("library.new")
        // The panel's UIKit popover, anchored on the button (NewPanelPresenter).
        .background(NewPanelPresenter(isPresented: $showNewPanel, prepare: { item in prepare(item) }) { item in create(item) })
    }

    private var newLabel: some View {
        HStack(spacing: 7) {
            Image(systemName: "plus")
                .font(.system(size: 17, weight: .light))
            Text("New")
                .font(.system(size: 17))
        }
        .foregroundStyle(.white)
        // 91 x 36 pt (18 pt sides drew 95).
        .padding(.horizontal, 16)
        .frame(minWidth: 91, minHeight: 36)
        // Hover (the Mac): the capsule deepens its own fill.
        .pointerDeepenedFill(Capsule(), color: NibPalette.accent)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    /// Runs a New panel choice once the panel is gone (a sheet or a picker cannot come up while
    /// the popover closes).
    /// New Notebook's Done: the notebook opens as soon as it is made (and saved), while the sheet's dismissal
    /// finishes; its editor is presented when the sheet is gone (the returned gate opens in the sheet's onDismiss).
    private func startOpening(_ made: Task<URL?, Never>) -> PresentGate? {
        #if DEBUG
        if LibraryStore.createCutOld { return nil }
        #endif
        let gate = PresentGate()
        let store = store, seam = seam
        Task {
            guard let url = await made.value else { return }
            FieldPerf.mark("made")
            store.open(url: url, in: seam, isNew: true, after: gate)
        }
        return gate
    }

    /// A New panel row was tapped (its choice runs once the panel is gone): Quick Note starts making its notebook now.
    private func prepare(_ item: NewPanelItem) {
        #if DEBUG
        if ActTiming.oldLogic { return }
        #endif
        if item == .quickNote, NewDefault.current == .notebook { store.startQuickNote() }
    }

    private func create(_ item: NewPanelItem) {
        switch item {
        case .notebook: showNewNotebook = true
        // Whiteboard and Text Doc (LibraryStore+Documents in WhiteboardConvert.swift).
        case .whiteboard: Task { await store.createWhiteboard(in: folder, seam: seam) }
        case .textDoc: Task { await store.createTextDocument(in: folder, seam: seam, markdownTyping: false) }
        case .hybridDoc: Task { await store.createTextDocument(in: folder, seam: seam, markdownTyping: true) }
        case .markdownNote: Task { await store.createMarkdownNote(in: folder, seam: seam) }
        case .importFiles: showImporter = true
        case .convertFile: TextConverter.startAny()
        case .openVault: menu.openVault()
        case .quickNote where NewDefault.current == .document:
            Task { await store.createQuickDocument(seam: seam) }
        case .quickNote:
            // The row's tap began the event (`NewPanelPresenter.picked`); the note may already be made by now.
            if FieldPerf.action != "create" { FieldPerf.beginCreate("quickNote", opens: true) }
            let made = store.takeQuickNote()
            Task {
                if let url = await made.value { store.open(url: url, in: seam, isNew: true) }
            }
        case .scan, .takePhoto:
            let target = folder
            capture.start(item, title: item == .scan ? "Scanned Document" : "Photo", onStart: { importing = true }, onPDF: { pdf, title in
                FieldPerf.beginCreate(item == .scan ? "scan" : "photo", opens: true)
                Task {
                    importing = true
                    let url = await store.importPDFData(pdf, title: title, in: target)
                    importing = false
                    if let url { store.open(url: url, in: seam, isNew: true) }
                }
            }, onError: {
                importing = false
                store.errorMessage = $0
            })
        case .image: showPhotos = true
        case .folder: showNewFolder = true
        case .quickRecord: Task { await store.quickRecord(in: folder, seam: seam) } // App/Audio/QuickRecord.swift
        case .studySet: Task { await store.createStudySet(in: folder, seam: seam) } // App/StudySets/StudySetLibrary.swift
        case .fromTemplate: showTemplates = true // TemplateChooser.swift
        }
    }

    /// `Grouped Options: Sorting, View Mode, Select`. The checked sort row shows a
    /// chevron for the direction; tapping it again flips the direction.
    private var viewOptionsLabel: some View {
        // An 18 x 18 pt glyph (20 pt drew 19.5).
        Image(nib: store.viewMode == .grid ? "square.grid.2x2" : "list.bullet")
            .font(.system(size: 18.5))
            .foregroundStyle(.primary)
            .frame(width: 44, height: 44)
            .pointerHoverIcon()
    }

    /// The Mac's own menu (`PointerMenu`): Select; Grid and List; the sorts, the current one checked with its
    /// direction (a second click on it flips the direction, as on the iPad).
    private var viewOptionsItems: [PointerMenuItem] {
        let view: [PointerMenuItem] = [
            .action("Grid", icon: "square.grid.2x2", checked: store.viewMode == .grid, id: "library.view.grid") { store.viewMode = .grid },
            .action("List", icon: "list.bullet", checked: store.viewMode == .list, id: "library.view.list") { store.viewMode = .list },
        ]
        let sorts: [PointerMenuItem] = LibrarySort.allCases.map { s in
            .action(s.title, icon: PointerMenuIcons.symbol(for: s.title) ?? "arrow.up.arrow.down",
                    shortcut: store.sort == s ? (store.sortChevron == "chevron.up" ? "\u{2191}" : "\u{2193}") : nil,
                    checked: store.sort == s, id: "library.sort.\(s.rawValue)") { store.selectSort(s) }
        }
        var groups: [(header: String?, rows: [PointerMenuItem])] = [
            (nil, [.action("Select", icon: "checkmark.circle", enabled: !visibleItems.isEmpty, id: "library.select") { selecting = true }]),
            ("View", view),
        ]
        if mode != .recents { groups.append(("Sort By", sorts)) } // Recents keep their recency order
        return PointerMenuItem.sections(groups)
    }

    @ViewBuilder private var viewOptionsMenu: some View {
        if PointerMenu.isOn {
            PointerMenuButton(id: "library.viewOptions", items: { viewOptionsItems }) { viewOptionsLabel }
                .buttonStyle(.plain)
                .accessibilityLabel("View Options")
                .accessibilityIdentifier("library.viewOptions")
                .help("View Options")
        } else {
            systemViewOptionsMenu
        }
    }

    private var systemViewOptionsMenu: some View {
        Menu {
            Button {
                selecting = true
            } label: { Label("Select", nib: "checkmark.circle") }
                .disabled(visibleItems.isEmpty)
                .accessibilityIdentifier("library.select")
            Section {
                Picker("View", selection: Binding(get: { store.viewMode }, set: { store.viewMode = $0 })) {
                    Label("Grid", nib: "square.grid.2x2").tag(LibraryViewMode.grid)
                    Label("List", nib: "list.bullet").tag(LibraryViewMode.list)
                }
                .pickerStyle(.inline)
            }
            if mode != .recents { // Recents keep their recency order
            Section {
                ForEach(LibrarySort.allCases) { s in
                    Toggle(isOn: Binding(get: { store.sort == s }, set: { _ in store.selectSort(s) })) {
                        if store.sort == s {
                            Label(s.title, systemImage: store.sortChevron)
                        } else {
                            Text(s.title)
                        }
                    }
                    .accessibilityIdentifier("library.sort.\(s.rawValue)")
                }
            }
            }
        } label: {
            // An 18 x 18 pt glyph (20 pt drew 19.5).
            Image(nib: store.viewMode == .grid ? "square.grid.2x2" : "list.bullet")
                .font(.system(size: 18.5))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
        }
        .tint(.primary)
        .menuActionDismissBehavior(.automatic)
        .accessibilityLabel("View Options")
        .accessibilityIdentifier("library.viewOptions")
        .help("View Options")
    }

    // MARK: Selection

    /// The select mode action row: four buttons, icon over label, at a 124 pt
    /// pitch under the navigation bar, a hairline below; as tall as the large title it replaces.
    private func selectActionRow(_ actions: ItemActions) -> some View {
        let picked = selectedItems
        let notebooks = picked.filter(\.isNotebook)
        return VStack(spacing: 0) {
            HStack(spacing: 60) {
                actionButton("Export", symbol: "square.and.arrow.up", id: "selection.export",
                             enabled: !notebooks.isEmpty) { actions.export(notebooks) }
                actionButton("Duplicate", symbol: "duplicate", id: "selection.duplicate",
                             enabled: !notebooks.isEmpty) { actions.duplicate(notebooks) }
                actionButton("Move", symbol: "move", id: "selection.move",
                             enabled: !picked.isEmpty) { actions.move(picked) }
                actionButton("Trash", symbol: "trash", id: "selection.trash", destructive: true,
                             enabled: !picked.isEmpty) { actions.trash(picked) }
            }
            .frame(maxWidth: .infinity)
            // Exactly the large title's band, so the control row and the grid stay where they
            // were when select mode folds the title into the bar.
            .frame(height: 52)
            Divider()
        }
        .background(Color(.systemBackground))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(selection.isEmpty ? "Select" : "\(selection.count) Selected")
        .accessibilityIdentifier("selection.count")
    }

    /// iPhone: the same four actions as `selectActionRow`, in the bottom bar (icons; the labels are read out). The
    /// toolbar draws nothing for a custom symbol named by `Image(_:)`, so the icons are `Image(barIcon:)`.
    @ViewBuilder private func phoneSelectActions(_ actions: ItemActions) -> some View {
        let picked = selectedItems
        let notebooks = picked.filter(\.isNotebook)
        Button { actions.export(notebooks) } label: { Label { Text("Export") } icon: { Image(barIcon: "square.and.arrow.up") } }
            .disabled(notebooks.isEmpty)
            .accessibilityIdentifier("selection.export")
        Spacer()
        Button { actions.duplicate(notebooks) } label: { Label { Text("Duplicate") } icon: { Image(barIcon: "duplicate") } }
            .disabled(notebooks.isEmpty)
            .accessibilityIdentifier("selection.duplicate")
        Spacer()
        Button { actions.move(picked) } label: { Label { Text("Move") } icon: { Image(barIcon: "move") } }
            .disabled(picked.isEmpty)
            .accessibilityIdentifier("selection.move")
        Spacer()
        Button(role: .destructive) { actions.trash(picked) } label: { Label { Text("Trash") } icon: { Image(barIcon: "trash") } }
            .tint(.red)
            .disabled(picked.isEmpty)
            .accessibilityIdentifier("selection.trash")
    }

    /// The four buttons stay bright while nothing is selected (they do nothing then).
    private func actionButton(_ title: String, symbol: String, id: String, destructive: Bool = false,
                              enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(nib: symbol)
                    .font(.system(size: 22, weight: .regular))
                    .frame(height: 26)
                Text(title)
                    .font(.system(size: 13))
            }
            .foregroundStyle(destructive && enabled ? Color.red : Color.primary)
            .frame(width: 64, height: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityIdentifier(id)
    }

    private var selectedItems: [LibraryItem] {
        visibleItems.filter { selection.contains($0.id) }
    }

    private func stopSelecting() {
        selecting = false
        selection = []
    }

    // MARK: Content

    /// Columns: 180 pt cells, 16 pt side insets, the gaps spread evenly (landscape with
    /// the sidebar: 4 columns, 46 pt gaps; portrait with the sidebar: 2 columns; portrait without:
    /// 4 columns, 27 pt gaps), 287 pt row pitch.
    /// iPhone: never one column. Where two 180 pt cells do not fit (under 412 pt: every iPhone in
    /// portrait but the largest), the cells narrow to fit two with a 16 pt gap (164 pt at 375); the covers keep their
    /// size (126 pt at most), only the title's line gets shorter. iPad never narrows them.
    /// `tile`: the tile size (`LibraryTileSize`, View > Zoom In and Zoom Out) times the default.
    static func gridLayout(width: CGFloat, tile: CGFloat = 1) -> (columns: Int, spacing: CGFloat, cell: CGFloat) {
        let inset: CGFloat = 16, cell = (LibraryGridCell.width * tile).rounded(), minGap: CGFloat = 20
        let available = max(cell, width - inset * 2)
        let n = max(1, Int((available + minGap) / (cell + minGap)))
        if n == 1 && PhoneLayout.isOn {
            let gap: CGFloat = 16
            let narrow = min(cell, ((width - inset * 2 - gap) / 2).rounded(.down))
            return (2, max(gap, width - inset * 2 - narrow * 2), narrow)
        }
        let spacing = n > 1 ? (available - CGFloat(n) * cell) / CGFloat(n - 1) : 0
        return (n, spacing, cell)
    }

    /// The grid's tile size (`LibraryStore.tileScale`); the list and its bookmarked pages keep the default.
    private var gridTile: CGFloat { store.viewMode == .grid ? store.tileScale : 1 }

    private func gridColumns(width: CGFloat, tile: CGFloat) -> [GridItem] {
        let layout = Self.gridLayout(width: width, tile: tile)
        return Array(repeating: GridItem(.fixed(layout.cell), spacing: layout.spacing, alignment: .top),
                     count: layout.columns)
    }

    /// Favorites: bookmarked pages, listed below the favorite notebooks.
    var visiblePages: [PageBookmarkItem] {
        guard mode == .favorites, filter.includesPages else { return [] }
        return store.bookmarkedPages
    }

    @ViewBuilder private func content(_ actions: ItemActions, columns gridColumns: [GridItem]) -> some View {
        let _ = FrameMonitor.count("browser")
        let items = visibleItems
        let pages = visiblePages
        if items.isEmpty && pages.isEmpty {
            emptyState
                .frame(maxWidth: .infinity)
                .padding(.top, 80)
        } else if items.isEmpty && store.viewMode == .list {
            // Favorites with bookmarked pages only: no empty notebook list above them.
            EmptyView()
        } else if store.viewMode == .grid {
            LazyVGrid(columns: gridColumns, alignment: .center, spacing: 20) {
                if mode == .favorites {
                    // Bookmarked pages sit in the same grid as the favourite
                    // documents, no section header, in the grid's date order.
                    ForEach(FavoriteEntry.merged(items, pages, sort: store.sort, reversed: store.sortReversed)) { entry in
                        switch entry {
                        case .item(let item):
                            gridCell(item, actions)
                        case .page(let bookmark):
                            BookmarkedPageCell(bookmark: bookmark) { openPage(bookmark) }
                        }
                    }
                } else {
                    ForEach(items) { item in
                        gridCell(item, actions)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 40)
            .environment(\.libraryTileScale, gridTile)
            .onAppear { LibraryPerf.signposter.emitEvent("library.gridAppeared") }
        } else {
            LazyVStack(spacing: 0) {
                ForEach(items) { item in
                    // An 84 pt pitch; the hairline lies on the row's bottom edge
                    // (a Divider below it made 84.5) and starts 18 pt in.
                    LibraryListRow(store: store, item: item, actions: actions, selecting: selecting,
                                   selected: selection.contains(item.id),
                                   pointerSelected: pointerClicks && pointer.selected.contains(item.id), onTap: { tap(item) },
                                   onClick: pointerClicks ? { pointerClick(item, $0, onTitle: $1) } : nil)
                        .overlay(alignment: .bottom) { Divider().padding(.leading, 2) }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 40)
        }
        if !pages.isEmpty && store.viewMode == .list {
            BookmarkedPagesSection(pages: pages, columns: gridColumns, compact: sizeClass == .compact, open: openPage)
        }
    }

    private func gridCell(_ item: LibraryItem, _ actions: ItemActions) -> some View {
        LibraryGridCell(store: store, item: item, actions: actions, selecting: selecting,
                        selected: selection.contains(item.id),
                        pointerSelected: pointerClicks && pointer.selected.contains(item.id), onTap: { tap(item) },
                        onClick: pointerClicks ? { pointerClick(item, $0, onTitle: $1) } : nil)
            .transition(LibraryArrival.tileTransition)
    }

    /// Files picked with Import (or File > Open), or dropped from Finder on the Mac, into this page's folder.
    /// Files dropped from Finder on this page (`LibraryStore.importDropped`): one document or note made opens, as
    /// after Import; a folder does not.
    private func importDropped(_ urls: [URL]) {
        let target = folder
        Task {
            importing = true
            let made = await store.importDropped(urls, in: target, animated: urls.count > 1)
            importing = false
            if made.count == 1, store.item(at: store.relativePath(of: made[0]))?.isFolder == false {
                store.open(url: made[0], in: seam, isNew: true)
            }
        }
    }

    private func importPicked(_ urls: [URL]) {
        let target = folder
        FieldPerf.beginCreate("fileImport", opens: urls.count == 1)
        FieldPerf.set("files", Double(urls.count))
        Task {
            importing = true
            // One file opens in the editor at once: its tile is listed without motion under the slide up.
            let made = await store.importFiles(urls, in: target, animated: urls.count > 1)
            importing = false
            if made.count == 1 { store.open(url: made[0], in: seam, isNew: true) }
        }
    }

    // MARK: Pointer (the Mac)

    /// The Mac outside select mode: a click selects, a double click opens, as in Finder. Select mode keeps the iPad's
    /// tap to pick.
    private var pointerClicks: Bool { InputStyleMode.isPointerFirst && !selecting }

    private func pointerClick(_ item: LibraryItem, _ modifiers: UIKeyModifierFlags, onTitle: Bool) {
        if pointer.click(item, modifiers: modifiers, order: visibleItems, onTitle: onTitle) == .open { open(item) }
    }

    /// The library's keys on the Mac (Finder): the arrows move the selection, Return renames the selected item,
    /// Space, Command-O and Command-Down open it, Command-Delete moves the selection to the Trash after the same
    /// question the iPad asks.
    private func pointerKey(_ key: LibraryKeyTarget.Key, _ actions: ItemActions) {
        // File > Open in select mode or while renaming: the open panel (the selection is not Finder's then).
        if key == .openFiles, !seam.showsEditor, !pointerClicks || pointer.renaming != nil { return showImporter = true }
        guard pointerClicks, !seam.showsEditor, pointer.renaming == nil else { return }
        let items = visibleItems
        let picked = pointer.selectedItems(in: items)
        switch key {
        case .left: if store.viewMode == .grid { pointer.move(by: -1, order: items) }
        case .right: if store.viewMode == .grid { pointer.move(by: 1, order: items) }
        case .up: pointer.move(by: -max(1, pointer.columns), order: items)
        case .down: pointer.move(by: max(1, pointer.columns), order: items)
        case .extendLeft: if store.viewMode == .grid { pointer.move(by: -1, order: items, extend: true) }
        case .extendRight: if store.viewMode == .grid { pointer.move(by: 1, order: items, extend: true) }
        case .extendUp: pointer.move(by: -max(1, pointer.columns), order: items, extend: true)
        case .extendDown: pointer.move(by: max(1, pointer.columns), order: items, extend: true)
        case .selectAll: pointer.selectAll(items)
        // Finder: Home, End and the Page keys scroll; the selection stays.
        case .home: withAnimation(.easeOut(duration: 0.2)) { scrollPosition.scrollTo(edge: .top) }
        case .end: withAnimation(.easeOut(duration: 0.2)) { scrollPosition.scrollTo(edge: .bottom) }
        case .pageUp, .pageDown:
            let page = max(40, scrollGeometry.visible - 40) * (key == .pageUp ? -1 : 1)
            let y = min(max(0, scrollGeometry.offset + page), max(0, scrollGeometry.content - scrollGeometry.visible))
            withAnimation(.easeOut(duration: 0.2)) { scrollPosition.scrollTo(y: y) }
        case .rename: if picked.count == 1 { pointer.startRename(picked[0]) }
        case .open: if picked.count == 1 { open(picked[0]) }
        // File > Open (Command-O) with nothing selected: the Mac open panel.
        case .openFiles: if picked.count == 1 { open(picked[0]) } else if picked.isEmpty { showImporter = true }
        case .trash: if !picked.isEmpty { actions.trash(picked) }
        case .parent: goToEnclosingFolder()
        case .back: navigator?.back()
        case .forward: navigator?.forward()
        case .clear: pointer.clearSelection()
        case .typeSelect(let typed):
            if let i = TypeSelect.match(typed, in: items.map(\.title)) { pointer.select(items[i]) }
        }
    }

    /// Go > Enclosing Folder (Command-Up): the folder this one is in; nothing at the top of Documents or in Favorites.
    private var hasEnclosingFolder: Bool { !folder.isEmpty && path.contains(folder) }

    private func goToEnclosingFolder() {
        guard hasEnclosingFolder, let i = path.lastIndex(of: folder) else { return }
        path.removeSubrange(i...)
    }

    @ViewBuilder private var emptyState: some View {
        if mode == .favorites {
            ContentUnavailableView {
                // Line and wash: a notebook with a star on its corner, in place of the star symbol.
                VStack(spacing: 18) {
                    InkStill("library-no-favorites", accessibilityLabel: "")
                        .frame(width: 132, height: 176)
                    Text("No Favorites")
                        .font(.title2.bold())
                }
            } description: {
                Text("\(InputStyleMode.isPointerFirst ? "Click" : "Tap") the star on a document or a folder, or bookmark a page, to add it here.")
            }
                .accessibilityIdentifier("library.empty")
        } else if case .tag(let t) = mode {
            ContentUnavailableView {
                Text("No Items Tagged \u{201C}#\(t)\u{201D}")
                    .font(.title2.bold())
            } description: {
                Text("Add a tag from a document\u{2019}s menu with Tags.")
            }
                .accessibilityIdentifier("library.empty")
        } else if mode == .recents {
            ContentUnavailableView {
                // The search page's Recently Opened still (a notebook and a clock).
                VStack(spacing: 18) {
                    InkStill("libsearch-recents-empty", accessibilityLabel: "")
                        .frame(width: 170, height: 133)
                    Text("No Recents")
                        .font(.title2.bold())
                }
            } description: {
                Text("Documents you open or edit appear here.")
            }
                .accessibilityIdentifier("library.empty")
        } else if !folder.isEmpty {
            // Line and wash: an open folder with one sheet half slid in.
            VStack(spacing: 0) {
                InkStill("library-empty-folder", accessibilityLabel: "")
                    .frame(width: 220, height: 176)
                    .padding(.bottom, 40)
                Text("This Folder is Empty")
                    .font(.system(size: 16, weight: .semibold))
                    .padding(.bottom, 14)
                Text("Create a new document or move existing ones here.")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
            }
            // A narrow window wraps the line: centred and clear of the edges.
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .padding(.top, 60)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("library.empty")
        } else if store.hasLoaded {
            // Every kind counts (notebooks, whiteboards, text docs, folders). An ink line drawn once,
            // and the way to import.
            EmptyLibraryState()
        }
    }

    /// Hardware keyboard: Cmd-N New (a notebook on the iPad, a Document on the iPhone), Shift-Cmd-N new folder (Documents only), Cmd-F search.
    private var keyboardShortcuts: some View {
        ZStack {
            if isFolderPage && !selecting {
                // Command-N makes this device's default kind (`NewDefault`); on the Mac the File menu binds it itself.
                if NewDefault.current == .notebook {
                    Button("New Notebook") { showNewNotebook = true }
                        .keyboardShortcut("n", modifiers: .command)
                } else if !NewDefault.menuOwnsKey {
                    Button("New Document") { create(.textDoc) }
                        .keyboardShortcut("n", modifiers: .command)
                }
                Button("New Folder") { showNewFolder = true }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Search") { path.append(LibraryRoute.search) }
                    .keyboardShortcut("f", modifiers: .command)
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    /// `-NibAutoScroll` (with `-NibFrameMonitor`): scrolls the Documents grid down and back up at a
    /// steady speed without synthesized touches, so the frame log measures the grid itself.
    /// XCTest-driven swipes read the whole accessibility tree on the main thread and
    /// would be counted as hitches.
    private func autoScrollIfRequested() async {
        guard ProcessInfo.processInfo.arguments.contains("-NibAutoScroll"), mode == .folder(""), folder.isEmpty
        else { return }
        try? await Task.sleep(for: .seconds(3))
        let rows = (visibleItems.count + 3) / 4
        let distance = CGFloat(rows) * 287
        LibraryPerf.report("autoscroll.start", ms: 0, detail: "rows=\(rows) points=\(Int(distance))")
        withAnimation(.linear(duration: 10)) { scrollPosition.scrollTo(y: distance) }
        try? await Task.sleep(for: .seconds(11))
        withAnimation(.linear(duration: 10)) { scrollPosition.scrollTo(y: 0) }
        try? await Task.sleep(for: .seconds(11))
        LibraryPerf.report("autoscroll.end", ms: 0)
    }

    private func importPhotos(_ items: [PhotosPickerItem]) {
        let target = folder
        Task {
            importing = true
            defer { importing = false }
            var images: [(data: Data, name: String)] = []
            for (index, item) in items.enumerated() {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    images.append((data, "Image \(index + 1)"))
                }
            }
            guard !images.isEmpty else { return }
            if let url = await store.importImages(images, title: "Untitled Notebook", in: target) {
                store.open(url: url, in: seam)
            }
        }
    }

    private func openPage(_ bookmark: PageBookmarkItem) {
        guard !selecting else { return }
        store.open(url: bookmark.item.url, in: seam, page: bookmark.page.id)
    }

    private func tap(_ item: LibraryItem) {
        if selecting {
            if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
        } else {
            open(item)
        }
    }

    private func open(_ item: LibraryItem) {
        if item.isFolder {
            path.append(item.entry.relativePath)
        } else {
            store.open(item, in: seam)
        }
    }
}

/// Stable accessibility identifier for an item: `notebook.<title>` or `folder.<title>`.
func itemIdentifier(_ item: LibraryItem) -> String {
    "\(item.isFolder ? "folder" : "notebook").\(item.title)"
}

extension Image {
    /// A Nib icon for a SwiftUI toolbar item: the toolbar drew nothing for a custom symbol
    /// named by `Image(_:)` (and fell back to the Label's title), so it gets the UIKit image.
    init(barIcon name: String) {
        // Template, so the bar tints it (as original it drew black on the dark glass).
        self.init(uiImage: (NibIcon.image(name) ?? UIImage()).withRenderingMode(.alwaysTemplate))
        self = self.renderingMode(.template)
    }

    /// The same at `pointSize`: for icons beside text in a drawn button, where SwiftUI's own
    /// button styles also drew nothing for `Image(_:)` (study set header).
    init(barIcon name: String, pointSize: CGFloat) {
        self.init(uiImage: (NibIcon.image(name, pointSize: pointSize) ?? UIImage()).withRenderingMode(.alwaysTemplate))
        self = self.renderingMode(.template)
    }
}

/// A scroll view's offset, visible height and content height, for the Page keys on the Mac.
struct PageScroll: Equatable {
    var offset: CGFloat = 0
    var visible: CGFloat = 0
    var content: CGFloat = 0
}

extension LibraryFilter {
    /// The Show menu's icons on the Mac (`PointerMenu`).
    var menuSymbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .notebooks: "notebook"
        case .pages: "page"
        case .folders: "folder"
        }
    }
}
