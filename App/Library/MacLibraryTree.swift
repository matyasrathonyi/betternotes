import SwiftUI
import UIKit
import NibStore
import NibEditing
import UniformTypeIdentifiers

/// Mac library with its folders as a tree in the sidebar: the sidebar lists Documents with its folders (folders inside folders,
/// opened and closed by their arrows, Right and Left), then Favorites, Vaults and Trash, at the density of Finder's
/// sidebar; the library pages have no large title. A click on a row shows it; items dragged onto a folder row
/// move into it, files from Finder import into it; a folder row's right-click menu is the grid's. The iPad keeps the
/// system sidebar.
///
/// The Mac's default library; `-NibMacLibraryTree NO` (any build,
/// Mac only) is the one way back to the system sidebar and the large title.
@MainActor
enum MacLibraryTree {
    static var isOn: Bool { MacWindows.isOn && wanted }

    private static let wanted = UserDefaults.standard.object(forKey: "NibMacLibraryTree") == nil
        || UserDefaults.standard.bool(forKey: "NibMacLibraryTree")

    // MARK: Kept per device (UserDefaults, never synced)

    private static let expandedKey = "nib.mac.libraryTree.expanded"
    private static let widthKey = "nib.mac.libraryTree.sidebarWidth"

    /// The open folders (Documents is `""`); Documents alone the first time.
    static var expanded: Set<String> {
        get { (UserDefaults.standard.array(forKey: expandedKey) as? [String]).map(Set.init) ?? [""] }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: expandedKey) }
    }

    /// The sidebar's width in app points: 220 Mac points the first time, then what the divider was dragged to.
    static let minWidth: CGFloat = (170 / MacWindows.macScale).rounded()
    static let maxWidth: CGFloat = (400 / MacWindows.macScale).rounded()
    static var width: CGFloat {
        get {
            let kept = UserDefaults.standard.double(forKey: widthKey)
            return kept > 0 ? min(max(CGFloat(kept), minWidth), maxWidth) : (220 / MacWindows.macScale).rounded()
        }
        set { UserDefaults.standard.set(Double(newValue), forKey: widthKey) }
    }
}

/// The sidebar of `MacLibraryTree`: the outline (`LibraryOutlineView`) with the item menus and the trash confirm of the
/// grid (`ItemActionsScope`).
struct MacLibrarySidebar: View {
    @Bindable var store: LibraryStore
    @Binding var section: SidebarSection
    @Binding var path: [String]
    @Binding var showsTrash: Bool
    /// The tag the Tags page shows (`SidebarSection.tag`), and its stack (folders opened from it).
    @Binding var tag: String
    @Binding var tagPath: [String]
    @Environment(EditorSeam.self) private var seam
    @Environment(\.libraryNavigator) private var navigator
    /// The toggle on the window buttons' row.
    var toggleSidebar: () -> Void = {}

    private var folderPaths: [String] { store.folders.map(\.entry.relativePath) }

    /// The folder the Documents page shows ("" at the top).
    private var shownFolder: String { path.last(where: { $0 != LibraryRoute.search }) ?? "" }

    /// The row for what the window shows.
    private var current: LibraryOutline.Row {
        if showsTrash { return .trash }
        switch section {
        case .favorites: return .favorites
        case .recents: return .recents
        case .vaults: return .vaults
        case .tag: return .tag(tag)
        default: return .of(folder: shownFolder)
        }
    }

    var body: some View {
        ItemActionsScope(store: store, open: open) { actions in
            VStack(spacing: 0) {
                // The window buttons' row (`MacTitleBar`): the sidebar's toggle at its trailing end, centred on them.
                HStack {
                    Spacer(minLength: 0)
                    MacSidebarToggle(action: toggleSidebar).padding(.trailing, 8)
                }
                .frame(height: MacTitleBar.tabRowHeight)
                LibraryOutlineRepresentable(
                    folders: folderPaths, showsVaults: !OpenVaults.shared.vaults.isEmpty, tags: store.tagCounts, current: current,
                    select: select, item: { store.item(at: $0) }, actions: actions,
                    rename: rename, drop: drop, navigator: navigator)
            }
        }
        .ignoresSafeArea(.container, edges: [.top, .bottom])
        // The divider's position is kept for the next launch.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if width >= MacLibraryTree.minWidth - 1 { MacLibraryTree.width = width }
        }
        // The folder shown went (moved to the Trash, renamed, moved away): the nearest folder still there shows.
        .onChange(of: folderPaths) { _, now in
            guard store.hasLoaded, section == .documents, !shownFolder.isEmpty else { return }
            let have = Set(now)
            guard !have.contains(shownFolder) else { return }
            let kept = LibraryFolderTree.chain(to: shownFolder).last(where: have.contains) ?? ""
            path = LibraryFolderTree.chain(to: kept)
        }
    }

    /// Shows what a row stands for. Rows are not the split view's list selection: in a split view the sidebar list's
    /// selection resets the detail column's navigation stack, which dropped the folder just opened.
    private func select(_ row: LibraryOutline.Row) {
        switch row {
        case .trash: showsTrash = true
        case .favorites: section = .favorites
        case .recents: section = .recents
        case .vaults: section = .vaults
        case .documents:
            section = .documents
            path = []
        case .folder(let f):
            section = .documents
            path = LibraryFolderTree.chain(to: f)
        case .tag(let name):
            // Another tag starts at its own page, not inside a folder opened from the last one.
            if name != tag { tagPath = [] }
            tag = name
            section = .tag
        case .tagsHeader:
            break
        }
    }

    /// The item menus' Open: a folder shows, a document opens.
    private func open(_ item: LibraryItem) {
        if item.isFolder { select(.folder(item.entry.relativePath)) } else { store.open(url: item.url, in: seam) }
    }

    /// A folder renamed in the sidebar: the store's rename, then the page and the open folders follow the new name.
    private func rename(_ folder: String, _ name: String) {
        guard let item = store.item(at: folder), item.isFolder else { return }
        // Read before the rename: the page falls back to the nearest folder still there while the old one is gone
        // (`onChange` below).
        let showing = section == .documents ? shownFolder : nil
        let parent = LibraryFolderTree.parent(of: folder)
        let before = Set(store.children(of: parent).filter(\.isFolder).map(\.entry.relativePath))
        Task {
            await store.rename(item, to: name)
            // The new folder is the one folder that came in beside it (the store may have cleaned the name); none when
            // the rename failed (a name taken: the store shows why), and then nothing follows.
            let after = Set(store.children(of: parent).filter(\.isFolder).map(\.entry.relativePath))
            guard store.item(at: folder) == nil, case let added = after.subtracting(before), added.count == 1,
                  let new = added.first else { return }
            MacLibraryTree.expanded = LibraryOutline.renamed(MacLibraryTree.expanded, from: folder, to: new)
            // The page follows only if it still shows the renamed folder or the fallback above it (not a place opened
            // since).
            guard let showing, section == .documents,
                  shownFolder == showing || shownFolder.isEmpty || showing.hasPrefix(shownFolder + "/"),
                  let moved = LibraryFolderTree.replacingPrefix(folder, with: new, in: showing) else { return }
            path = LibraryFolderTree.chain(to: moved)
        }
    }

    /// Library items dropped on `folder` move into it (the grid's rules, `LibraryMoveRules`); Finder files import.
    private func drop(_ providers: [NSItemProvider], on folder: String) -> Bool {
        LibraryFinder.dropOnFolder(providers, move: { paths in
            let moving = paths.compactMap { store.item(at: $0) }.filter {
                LibraryMoveRules.canMove(itemPath: $0.entry.relativePath, isFolder: $0.isFolder, into: folder)
            }
            guard !moving.isEmpty else { return }
            Task { await store.move(moving, to: folder) }
        }, importFiles: { urls in
            Task { await store.importDropped(urls, in: folder) }
        })
    }
}

private struct LibraryOutlineRepresentable: UIViewRepresentable {
    let folders: [String]
    let showsVaults: Bool
    let tags: [(name: String, count: Int)]
    let current: LibraryOutline.Row
    let select: (LibraryOutline.Row) -> Void
    let item: (String) -> LibraryItem?
    let actions: ItemActions
    let rename: (String, String) -> Void
    let drop: ([NSItemProvider], String) -> Bool
    let navigator: LibraryNavigator?

    func makeUIView(context: Context) -> LibraryOutlineView { LibraryOutlineView() }

    func updateUIView(_ view: LibraryOutlineView, context: Context) {
        view.onSelect = select
        view.item = item
        view.actions = actions
        view.onRename = rename
        view.onDrop = drop
        view.navigator = navigator
        view.update(folders: folders, showsVaults: showsVaults, tags: tags, current: current)
    }
}

// MARK: - The outline

/// The sidebar's rows in a collection view: Finder's row height (27 Mac points) and text (13), an arrow before each
/// folder that holds folders. The arrow opens and closes its folder and leaves the row shown alone. Keys while the
/// sidebar has them (a click on a row, or Tab to it): Up and Down show the row above or below; Right opens a folder,
/// then goes into it; Left closes it, then goes to the folder it is in; Return renames the folder; Command-Delete moves
/// it to the Trash (the grid's confirm); Space or Command-Down opens the Trash row.
@MainActor
final class LibraryOutlineView: UIView, UICollectionViewDelegate, UICollectionViewDropDelegate {
    var onSelect: (LibraryOutline.Row) -> Void = { _ in }
    var item: (String) -> LibraryItem? = { _ in nil }
    var actions: ItemActions?
    var onRename: (String, String) -> Void = { _, _ in }
    var onDrop: ([NSItemProvider], String) -> Bool = { _, _ in false }
    weak var navigator: LibraryNavigator?

    private(set) var folders: [String] = []
    private var showsVaults = false
    private var tags: [(name: String, count: Int)] = []
    /// What the window shows.
    private(set) var current: LibraryOutline.Row = .documents
    /// The Trash row reached with the arrows: drawn selected, opened with Space or Command-Down only (it is a sheet).
    private var keyboardRow: LibraryOutline.Row?
    private var expanded = MacLibraryTree.expanded {
        didSet { if expanded != oldValue { MacLibraryTree.expanded = expanded } }
    }
    private var lines: [LibraryOutline.Line] = []
    /// The folder whose name is a text field.
    private var renaming: String?
    var isRenaming: Bool { renaming != nil }
    /// The folder row under a drag.
    private var dropRow: LibraryOutline.Row?

    let list: LibraryOutlineList
    private var source: UICollectionViewDiffableDataSource<Int, LibraryOutline.Row>!

    /// Row height and the layout's other sizes, in app points (the scaled iPad idiom draws them at 77 %).
    static let rowHeight: CGFloat = 35
    static let indent: CGFloat = 18

    init() {
        let rowHeight = Self.rowHeight
        let layout = UICollectionViewCompositionalLayout { _, _ in
            let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(rowHeight))
            let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
            let section = NSCollectionLayoutSection(group: group)
            section.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 12, trailing: 0)
            return section
        }
        list = LibraryOutlineList(frame: .zero, collectionViewLayout: layout)
        super.init(frame: .zero)
        list.backgroundColor = .clear
        list.allowsFocus = false
        list.alwaysBounceVertical = false
        // The row above (the window buttons' row) keeps the list clear of the hidden title bar.
        list.contentInsetAdjustmentBehavior = .never
        list.accessibilityIdentifier = "sidebar.tree"
        list.delegate = self
        list.dropDelegate = self
        list.outline = self
        addSubview(list)
        list.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            list.leadingAnchor.constraint(equalTo: leadingAnchor), list.trailingAnchor.constraint(equalTo: trailingAnchor),
            list.topAnchor.constraint(equalTo: topAnchor), list.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        let cell = UICollectionView.CellRegistration<LibraryOutlineCell, LibraryOutline.Row> { [weak self] cell, _, row in
            self?.configure(cell, row)
        }
        source = UICollectionViewDiffableDataSource(collectionView: list) { list, path, row in
            list.dequeueConfiguredReusableCell(using: cell, for: path, item: row)
        }
        // The Tab ring: the sidebar is one stop that takes the keys itself, before the page's.
        list.macTabStop = MacTabStop(region: .sidebar, enter: { [weak self] in self?.takeKeys() },
                                     holdsKeyboard: { [weak self] in self?.list.isFirstResponder == true })
        // A folder row's right-click menu: the grid's item menu, with Rename in place.
        list.pointerContextMenuItems = { [weak self] point in
            guard let self, let path = list.indexPathForItem(at: point), let row = source.itemIdentifier(for: path),
                  case .folder(let folder) = row, let item = item(folder), let actions else { return nil }
            return DocumentMenuItems.pointerItems(item: item, actions: actions, rename: { [weak self] in self?.startRename(folder) })
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: State

    func update(folders: [String], showsVaults: Bool, tags: [(name: String, count: Int)], current: LibraryOutline.Row) {
        let moved = current != self.current
        let tagsChanged = !tags.elementsEqual(self.tags) { $0.name == $1.name && $0.count == $1.count }
        let changed = folders != self.folders || showsVaults != self.showsVaults || tagsChanged
        self.folders = folders
        self.showsVaults = showsVaults
        self.tags = tags
        self.current = current
        if moved {
            keyboardRow = nil
            // A folder shown from the grid or a breadcrumb: the tree opens along it.
            if let folder = current.folderPath { expanded = LibraryOutline.revealing(folder, in: expanded) }
        }
        if renaming.map({ !folders.contains($0) }) == true { renaming = nil }
        if moved || changed || lines.isEmpty { reload(animated: !lines.isEmpty && changed && !moved) } else { refreshCells() }
    }

    private func reload(animated: Bool) {
        lines = LibraryOutline.lines(folders: folders, expanded: expanded, showsVaults: showsVaults, tags: tags)
        var snapshot = NSDiffableDataSourceSnapshot<Int, LibraryOutline.Row>()
        snapshot.appendSections([0])
        snapshot.appendItems(lines.map(\.row))
        source.apply(snapshot, animatingDifferences: animated)
        refreshCells()
        if let row = selectedRow, let path = source.indexPath(for: row),
           !list.indexPathsForVisibleItems.contains(path) {
            list.scrollToItem(at: path, at: [], animated: false)
        }
    }

    private func refreshCells() {
        for path in list.indexPathsForVisibleItems {
            guard let row = source.itemIdentifier(for: path), let cell = list.cellForItem(at: path) as? LibraryOutlineCell else { continue }
            configure(cell, row)
        }
    }

    /// The row drawn selected: the Trash row reached with the arrows, else what the window shows, or the row of the
    /// closed folder it is in.
    private var selectedRow: LibraryOutline.Row? { keyboardRow ?? LibraryOutline.visible(current, in: lines) }

    private func configure(_ cell: LibraryOutlineCell, _ row: LibraryOutline.Row) {
        guard let line = lines.first(where: { $0.row == row }) else { return }
        let selected = row == selectedRow
        cell.configure(line: line, title: title(row), icon: icon(row, selected: selected), selected: selected,
                       heading: row == .tagsHeader,
                       focused: selected && list.isFirstResponder, dropTarget: row == dropRow,
                       renaming: row.folderPath.map { $0 == renaming && !$0.isEmpty } ?? false)
        cell.toggle = { [weak self] in self?.toggle(row) }
        cell.finishRename = { [weak self] name in self?.finishRename(row, name) }
        cell.accessibilityIdentifier = identifier(row)
    }

    private func title(_ row: LibraryOutline.Row) -> String {
        switch row {
        case .documents: SidebarSection.documents.title
        case .folder(let path): LibraryFolderTree.name(path)
        case .favorites: SidebarSection.favorites.title
        case .recents: SidebarSection.recents.title
        case .vaults: SidebarSection.vaults.title
        case .trash: "Trash"
        case .tagsHeader: "Tags"
        case .tag(let name): name
        }
    }

    /// The system sidebar's icons (`SidebarSection.tabLabel`): the solid one in its colour for the open section.
    private func icon(_ row: LibraryOutline.Row, selected: Bool) -> (UIImage?, UIColor) {
        switch row {
        case .documents, .vaults:
            return (NibIcon.image(selected ? "folder.fill" : "folder", pointSize: 19), selected ? NibPalette.accent : .label)
        case .favorites:
            return (NibIcon.image(selected ? "favorites.fill" : "favorites", pointSize: 19),
                    selected ? UIColor(red: 0.95, green: 0.27, blue: 0.29, alpha: 1) : .label)
        case .recents:
            return (NibIcon.image(SidebarSection.recentsIcon, pointSize: 19, selected: selected), selected ? NibPalette.accent : .label)
        case .folder: return (NibIcon.image("folder", pointSize: 19), .label)
        case .trash: return (NibIcon.image("trash", pointSize: 19), .label)
        case .tagsHeader: return (nil, .label)
        case .tag:
            // The mark for a tag.
            return (NibIcon.image("number", pointSize: 17), selected ? NibPalette.accent : .label)
        }
    }

    private func identifier(_ row: LibraryOutline.Row) -> String {
        switch row {
        case .documents: "sidebar.documents"
        case .folder(let path): "sidebar.folder.\(path)"
        case .favorites: "sidebar.favorites"
        case .recents: "sidebar.recents"
        case .vaults: "sidebar.vaults"
        case .trash: "sidebar.trash"
        case .tagsHeader: "sidebar.tagsHeader"
        case .tag(let name): "sidebar.tag.\(name)"
        }
    }

    // MARK: Actions

    /// The arrow: opens or closes the folder; what the window shows stays.
    func toggle(_ row: LibraryOutline.Row) {
        guard let path = row.folderPath else { return }
        if expanded.contains(path) { expanded.remove(path) } else { expanded.insert(path) }
        reload(animated: true)
    }

    private func choose(_ row: LibraryOutline.Row, fromKeys: Bool) {
        if row == .trash && fromKeys {
            keyboardRow = .trash
            refreshCells()
            return
        }
        keyboardRow = nil
        if row != current || row == .trash { onSelect(row) } else { refreshCells() }
    }

    /// The sidebar takes the keys (a click on a row, Tab).
    func takeKeys() {
        if let focus = window?.windowScene?.focusSystem { focus.requestFocusUpdate(to: list) }
        list.becomeFirstResponder()
        refreshCells()
    }

    func key(_ key: LibraryOutlineList.Key) {
        guard renaming == nil else { return }
        let from = selectedRow ?? current
        switch key {
        case .up, .down, .left, .right:
            let k: LibraryOutline.Key = key == .up ? .up : key == .down ? .down : key == .left ? .left : .right
            let move = LibraryOutline.key(k, from: from, folders: folders, expanded: expanded, showsVaults: showsVaults, tags: tags)
            if move.expanded != expanded {
                expanded = move.expanded
                reload(animated: true)
            }
            if let row = move.select {
                choose(row, fromKeys: true)
                if let path = source.indexPath(for: row) { list.scrollToItem(at: path, at: [], animated: false) }
            }
        case .rename:
            if case .folder(let folder) = from { startRename(folder) }
        case .open:
            if from == .trash { choose(.trash, fromKeys: false) }
        case .trash:
            if case .folder(let folder) = from, let item = item(folder), let actions { actions.trash([item]) }
        case .back: navigator?.back()
        case .forward: navigator?.forward()
        }
    }

    func startRename(_ folder: String) {
        renaming = folder
        refreshCells()
    }

    private func finishRename(_ row: LibraryOutline.Row, _ name: String?) {
        guard case .folder(let folder) = row, renaming == folder else { return }
        renaming = nil
        refreshCells()
        takeKeys()
        if let name, !name.isEmpty, name != LibraryFolderTree.name(folder) { onRename(folder, name) }
    }

    /// A click elsewhere keeps the name typed so far, as Finder does when its name field loses focus.
    private func commitRename(_ folder: String) {
        guard let path = source.indexPath(for: .folder(folder)),
              let cell = list.cellForItem(at: path) as? LibraryOutlineCell else { renaming = nil; return }
        cell.endRename(keep: true)
    }

    fileprivate func focusChanged() { refreshCells() }

    // MARK: UICollectionViewDelegate

    /// A click shows the row (Finder's sidebar acts on the press) and gives the sidebar the keys; the list's own
    /// selection is not used.
    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        guard let row = source.itemIdentifier(for: indexPath), row != .tagsHeader else { return false }
        if let folder = renaming, row.folderPath != folder { commitRename(folder) }
        choose(row, fromKeys: false)
        takeKeys()
        return false
    }

    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        source.itemIdentifier(for: indexPath) != .tagsHeader
    }

    // MARK: Drops

    private func folder(at destination: IndexPath?) -> String? {
        guard let destination, let row = source.itemIdentifier(for: destination) else { return nil }
        return row.folderPath
    }

    func collectionView(_ collectionView: UICollectionView, canHandle session: UIDropSession) -> Bool {
        session.hasItemsConforming(toTypeIdentifiers: [LibraryFinder.libraryItemType, UTType.fileURL.identifier,
                                                       LibraryFinder.finderNodeType])
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidUpdate session: UIDropSession,
                        withDestinationIndexPath destinationIndexPath: IndexPath?) -> UICollectionViewDropProposal {
        let folder = self.folder(at: destinationIndexPath)
        let row = folder.map(LibraryOutline.Row.of(folder:))
        if row != dropRow {
            dropRow = row
            refreshCells()
        }
        guard folder != nil else { return UICollectionViewDropProposal(operation: .cancel) }
        // Finder files none of which imports: the no-drop cursor (`LibraryFinder.accepts`).
        guard LibraryFinder.accepts(session.items.map(\.itemProvider)) else {
            return UICollectionViewDropProposal(operation: .forbidden)
        }
        return UICollectionViewDropProposal(operation: session.localDragSession != nil ? .move : .copy,
                                            intent: .insertIntoDestinationIndexPath)
    }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        let folder = self.folder(at: coordinator.destinationIndexPath)
        dropRow = nil
        refreshCells()
        guard let folder else { return }
        _ = onDrop(coordinator.items.map(\.dragItem.itemProvider), folder)
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidExit session: UIDropSession) { clearDrop() }
    func collectionView(_ collectionView: UICollectionView, dropSessionDidEnd session: UIDropSession) { clearDrop() }

    private func clearDrop() {
        guard dropRow != nil else { return }
        dropRow = nil
        refreshCells()
    }
}

/// The outline's collection view: it holds the sidebar's keys.
final class LibraryOutlineList: UICollectionView {
    enum Key { case up, down, left, right, rename, open, trash, back, forward }

    weak var outline: LibraryOutlineView?

    override var canBecomeFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        outline?.focusChanged()
        return took
    }

    override func resignFirstResponder() -> Bool {
        let gave = super.resignFirstResponder()
        outline?.focusChanged()
        return gave
    }

    /// True while the sidebar's list has the keys in `window`: a page shown then leaves them there
    /// (`LibraryPointerState.takeKeyboard`).
    static func holdsKeyboard(in window: UIWindow?) -> Bool {
        guard let view = FirstResponder.find() as? UIView, view.window === window else { return false }
        var cur: UIView? = view
        while let c = cur {
            if c is LibraryOutlineList { return true }
            cur = c.superview
        }
        return false
    }

    override var keyCommands: [UIKeyCommand]? {
        // A row's name field is inside the list: its Return, arrows and Space are the field's.
        guard outline?.isRenaming != true else { return nil }
        func command(_ input: String, _ flags: UIKeyModifierFlags = [], repeats: Bool = false, _ title: String? = nil) -> UIKeyCommand {
            let c = UIKeyCommand(input: input, modifierFlags: flags, action: #selector(key(_:)))
            c.wantsPriorityOverSystemBehavior = true
            if !repeats { c.repeatBehavior = .nonRepeatable }
            if let title { c.discoverabilityTitle = title }
            return c
        }
        var out = [
            command(UIKeyCommand.inputUpArrow, repeats: true), command(UIKeyCommand.inputDownArrow, repeats: true),
            command(UIKeyCommand.inputLeftArrow, repeats: true), command(UIKeyCommand.inputRightArrow, repeats: true),
            command("\r", [], "Rename"), command(" ", [], "Open"), command(UIKeyCommand.inputDownArrow, .command, "Open"),
            command("[", .command, "Back"), command("]", .command, "Forward"),
        ]
        // File > Move to Trash's key from the command table (the menu leaves it to the view that has the keys).
        if let item = AppMenu.allItems.first(where: { $0.action == .moveToTrash }), let key = item.key {
            out.append(command(key, LibraryKeyTarget.KeyTargetView.flags(item.modifiers), item.title))
        }
        return out
    }

    @objc private func key(_ command: UIKeyCommand) {
        guard let outline else { return }
        let cmd = command.modifierFlags.contains(.command)
        switch command.input {
        case UIKeyCommand.inputUpArrow: outline.key(.up)
        case UIKeyCommand.inputDownArrow: outline.key(cmd ? .open : .down)
        case UIKeyCommand.inputLeftArrow: outline.key(.left)
        case UIKeyCommand.inputRightArrow: outline.key(.right)
        case "\r": outline.key(.rename)
        case " ": outline.key(.open)
        case "[": outline.key(.back)
        case "]": outline.key(.forward)
        default: if cmd { outline.key(.trash) }
        }
    }

    /// File > Open (Command-O) while the sidebar has the keys: the Trash row reached with the arrows opens.
    @objc func nibOpenFiles(_ sender: Any?) { outline?.key(.open) }
}

/// One row: indent, the arrow (folders holding folders), the icon and the name; the selected row on the sidebar's
/// grey, with the Tab ring's accent ring while the sidebar has the keys.
final class LibraryOutlineCell: UICollectionViewCell, UITextFieldDelegate {
    var toggle: () -> Void = {}
    var finishRename: (String?) -> Void = { _ in }

    private let fill = UIView()
    private let ring = CAShapeLayer()
    private let arrow = UIButton(type: .custom)
    private let iconView = UIImageView()
    private let label = UILabel()
    /// A tag row's count, at the trailing end.
    private let countLabel = UILabel()
    private var field: InlineNameField?
    private var heading = false
    private var depth = 0
    private var expandedArrow = false
    /// Hover (the Mac): the selection's own shape in the soft tint, on rows that are not selected or a drop target.
    private let hoverFill = UIView()
    private var hovered = false
    private var hoverAllowed = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        fill.layer.cornerRadius = 8
        fill.layer.cornerCurve = .continuous
        fill.isUserInteractionEnabled = false
        hoverFill.layer.cornerRadius = 8
        hoverFill.layer.cornerCurve = .continuous
        hoverFill.isUserInteractionEnabled = false
        hoverFill.backgroundColor = PointerChrome.hoverFillRow
        hoverFill.alpha = 0
        contentView.addSubview(hoverFill)
        contentView.addSubview(fill)
        if InputStyleMode.isPointerFirst { addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hoverChanged(_:)))) }
        ring.fillColor = nil
        ring.lineWidth = 3
        fill.layer.addSublayer(ring)
        let chevron = UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        arrow.setImage(chevron, for: .normal)
        arrow.tintColor = .secondaryLabel
        arrow.addAction(UIAction { [weak self] _ in self?.toggle() }, for: .primaryActionTriggered)
        arrow.isPointerInteractionEnabled = false
        arrow.accessibilityLabel = "Show Folders"
        contentView.addSubview(arrow)
        iconView.contentMode = .center
        contentView.addSubview(iconView)
        label.font = .systemFont(ofSize: 17)
        label.lineBreakMode = .byTruncatingTail
        contentView.addSubview(label)
        countLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        countLabel.textColor = .secondaryLabel
        countLabel.textAlignment = .right
        contentView.addSubview(countLabel)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(line: LibraryOutline.Line, title: String, icon: (UIImage?, UIColor), selected: Bool, heading: Bool = false,
                   focused: Bool, dropTarget: Bool, renaming: Bool) {
        depth = line.depth
        label.text = title
        // The Tags heading: Finder's section label, smaller, semibold and secondary, with no icon.
        self.heading = heading
        label.font = heading ? .systemFont(ofSize: 14, weight: .semibold) : .systemFont(ofSize: 17)
        label.textColor = heading ? .secondaryLabel : .label
        countLabel.text = line.count.map(String.init)
        countLabel.isHidden = line.count == nil
        iconView.image = icon.0?.withRenderingMode(.alwaysTemplate)
        iconView.tintColor = icon.1
        arrow.isHidden = !line.hasChildren
        arrow.accessibilityLabel = line.isExpanded ? "Hide Folders" : "Show Folders"
        if expandedArrow != line.isExpanded {
            expandedArrow = line.isExpanded
            let turn = { self.arrow.transform = line.isExpanded ? CGAffineTransform(rotationAngle: .pi / 2) : .identity }
            if window != nil { UIView.animate(withDuration: 0.15, animations: turn) } else { turn() }
        }
        fill.backgroundColor = dropTarget ? NibPalette.accent.withAlphaComponent(0.25)
            : selected ? NibPalette.librarySidebarSelection : .clear
        hoverAllowed = !selected && !dropTarget && !heading
        if !hoverAllowed { hoverFill.alpha = 0 }
        ring.isHidden = !focused
        ring.strokeColor = UIColor.tintColor.withAlphaComponent(0.7).resolvedColor(with: traitCollection).cgColor
        accessibilityLabel = line.count.map { "\(title), \($0) \($0 == 1 ? "item" : "items")" } ?? title
        accessibilityTraits = heading ? .header : selected ? [.button, .selected] : .button
        if renaming, field == nil {
            let f = InlineNameField()
            f.text = title
            f.font = label.font
            f.borderStyle = .none
            f.backgroundColor = .systemBackground
            f.layer.cornerRadius = 4
            f.layer.borderWidth = 2
            f.layer.borderColor = NibPalette.accent.withAlphaComponent(0.6).cgColor
            f.autocorrectionType = .no
            f.spellCheckingType = .no
            f.returnKeyType = .done
            f.accessibilityIdentifier = "sidebar.renameField"
            f.delegate = self
            f.onEscape = { [weak self] in self?.endRename(keep: false) }
            f.onRemove = { [weak self] in self?.endRename(keep: true) }
            field = f
            contentView.addSubview(f)
            setNeedsLayout()
        } else if !renaming, let f = field {
            field = nil
            f.onRemove = {}
            f.removeFromSuperview()
        }
        label.isHidden = field != nil
    }

    #if DEBUG
    /// MacProbe `sidebarcolors`: what this row draws, resolved for its own traits: text and fill (RGBA 0-255), any
    /// compositing filter on the text (the window server's vibrancy), the window's active state, and the text's
    /// contrast over the fill laid on the window background (WCAG ratio).
    var probeColors: String {
        let traits = traitCollection
        func rgba(_ c: UIColor?) -> (Double, Double, Double, Double) {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            (c ?? .clear).resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
            return (Double(r), Double(g), Double(b), Double(a))
        }
        func text(_ c: (Double, Double, Double, Double)) -> String {
            String(format: "%d,%d,%d,%.2f", Int(c.0 * 255), Int(c.1 * 255), Int(c.2 * 255), c.3)
        }
        func lum(_ c: (Double, Double, Double)) -> Double {
            func ch(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * ch(c.0) + 0.7152 * ch(c.1) + 0.0722 * ch(c.2)
        }
        let back = rgba(NibPalette.librarySidebar), fillC = rgba(fill.backgroundColor), textC = rgba(label.textColor)
        let under = (back.0 + (fillC.0 - back.0) * fillC.3, back.1 + (fillC.1 - back.1) * fillC.3, back.2 + (fillC.2 - back.2) * fillC.3)
        let l1 = lum((textC.0, textC.1, textC.2)), l2 = lum(under)
        let ratio = (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
        let filter = label.layer.compositingFilter.map { "\($0)" } ?? "none"
        let active = traits.activeAppearance == .active ? "active" : traits.activeAppearance == .inactive ? "inactive" : "unspecified"
        return "row \(label.text ?? "-") text \(text(textC)) fill \(text(fillC)) filter \(filter) layerFilters \(label.layer.filters?.count ?? 0) "
            + "\(traits.userInterfaceStyle == .dark ? "dark" : "light") \(active) key \(window?.isKeyWindow == true) contrast \(String(format: "%.2f", ratio))"
    }
    #endif

    @objc private func hoverChanged(_ g: UIHoverGestureRecognizer) {
        let on = g.state == .began || g.state == .changed
        guard on != hovered else { return }
        hovered = on
        PointerChrome.fade(hoverFill, in: on && hoverAllowed)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        hovered = false
        hoverFill.alpha = 0
        // A row scrolled away while its name was edited: the name typed is kept, as when the field loses the keys.
        endRename(keep: true)
        label.isHidden = false
    }

    func endRename(keep: Bool) {
        guard let f = field else { return }
        field = nil
        f.onRemove = {}
        let name = (f.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        f.removeFromSuperview()
        label.isHidden = false
        finishRename(keep ? name : nil)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        endRename(keep: true)
        return false
    }

    /// The field lost the keys (a click in the page): the name typed is kept, as in Finder. Lost right after it took
    /// them (the page shown by the same click taking the keys), it takes them back once, as the grid's field does.
    func textFieldDidEndEditing(_ textField: UITextField) {
        guard let f = field, f === textField else { return }
        if !f.retried, CACurrentMediaTime() - f.began < 0.6 {
            f.retried = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak f] in
                guard let f, f.window != nil else { return }
                f.becomeFirstResponder()
                f.selectAll(nil)
            }
            return
        }
        endRename(keep: true)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height
        fill.frame = bounds.insetBy(dx: 10, dy: 1)
        hoverFill.frame = fill.frame
        ring.frame = fill.bounds
        ring.path = UIBezierPath(roundedRect: fill.bounds.insetBy(dx: 1.5, dy: 1.5), cornerRadius: 7).cgPath
        var x = 14 + CGFloat(depth) * LibraryOutlineView.indent
        arrow.frame = CGRect(x: x, y: 0, width: 20, height: h)
        x += 20
        iconView.frame = CGRect(x: x, y: 0, width: 24, height: h)
        x += 24 + 7
        if heading { x = 14 + 6 }
        var trailing: CGFloat = 16
        if !countLabel.isHidden {
            let w = ceil(countLabel.sizeThatFits(CGSize(width: 80, height: h)).width)
            countLabel.frame = CGRect(x: bounds.width - 22 - w, y: 0, width: w, height: h)
            trailing = 22 + w + 8
        }
        let textFrame = CGRect(x: x, y: 0, width: max(0, bounds.width - x - trailing), height: h)
        label.frame = textFrame
        field?.frame = textFrame.insetBy(dx: -4, dy: 5)
    }
}

// MARK: - Back and Forward

/// A place a library window shows: a section (its raw value) and its folder stack.
nonisolated struct LibraryPlace: Hashable, Sendable {
    let sectionID: String
    let path: [String]
}

extension LibraryPlace {
    init(section: SidebarSection, path: [String]) { self.init(sectionID: section.rawValue, path: path) }
    var section: SidebarSection { SidebarSection(rawValue: sectionID) ?? .documents }
}

/// Back and Forward through the places a library window showed (`MacLibraryTree`): Command-[ and Command-] on the
/// page and in the sidebar, and Go > Back and Forward (the document menus' items, which the library's key views answer
/// too). One per window (`RootView`); nil in the environment without the tree.
@MainActor @Observable
final class LibraryNavigator {
    private(set) var history = LibraryHistory<LibraryPlace>()
    @ObservationIgnored var show: (LibraryPlace) -> Void = { _ in }
    /// True while the window shows a document (its editor has the Go menu).
    @ObservationIgnored var covered: () -> Bool = { false }
    /// View > Show Sidebar and Control-Command-S.
    @ObservationIgnored var toggleSidebar: () -> Void = {}

    /// The library windows' navigators, by window scene.
    private static let byScene = NSMapTable<UIWindowScene, LibraryNavigator>.weakToWeakObjects()

    func attach(to scene: UIWindowScene?) {
        guard let scene else { return }
        Self.byScene.setObject(self, forKey: scene)
    }

    /// Go > Back or Forward for the key window's library, when it shows the library.
    static func inKeyWindow(for command: MacMenuBar.Command) -> LibraryNavigator? {
        guard [.back, .forward, .toggleSidebar].contains(command), let scene = MacMenu.keyWindowScene(),
              let navigator = byScene.object(forKey: scene), !navigator.covered() else { return nil }
        // Not behind a sheet (Move to Folder, the Trash confirm).
        if scene.keyWindow?.rootViewController?.presentedViewController != nil { return nil }
        return navigator
    }

    var canGoBack: Bool { history.canGoBack }
    var canGoForward: Bool { history.canGoForward }

    func arrived(at place: LibraryPlace) { history.arrived(at: place) }

    func back() { if let place = history.goBack() { show(place) } }
    func forward() { if let place = history.goForward() { show(place) } }

    /// Folders that went (moved to the Trash, renamed) leave the record.
    func forget(foldersNotIn folders: Set<String>) {
        history.removeAll { place in
            // A tag page's path starts with its tag, not a folder.
            let stack = place.section == .tag ? Array(place.path.dropFirst()) : place.path
            return stack.contains { $0 != LibraryRoute.search && !folders.contains($0) }
        }
    }

    /// Go > Back and Forward for a key view that has the keys.
    func canRun(_ command: MacMenuBar.Command) -> Bool {
        command == .back ? canGoBack : command == .forward ? canGoForward : command == .toggleSidebar
    }

    func run(_ command: MacMenuBar.Command) {
        if command == .back { back() } else if command == .forward { forward() } else if command == .toggleSidebar { toggleSidebar() }
    }
}

extension EnvironmentValues {
    @Entry var libraryNavigator: LibraryNavigator?
}

// MARK: - Breadcrumb

/// The page's place in the library's top band (`MacLibraryTree`), in place of a large title and a back button:
/// Documents > School > Year 9. Every crumb but the last is a button to that folder and a drop target (library items
/// move into it, Finder files import, as on a sidebar row). When the path does not fit, the middle folders fold into
/// an ellipsis menu (root > ... > last two), then everything but the last crumb does (... > last).
struct LibraryBreadcrumb: View {
    let root: String
    /// The root is a folder (Documents, `""`), not Favorites.
    let rootIsFolder: Bool
    @Binding var path: [String]
    /// The width the crumbs may take (the page's width less the bar's buttons).
    let room: CGFloat
    /// Items dropped on a crumb's folder (relative path).
    let drop: ([NSItemProvider], String) -> Bool

    fileprivate struct Crumb: Identifiable {
        let id: Int
        let title: String
        /// The stack the crumb shows.
        let stack: [String]
        /// The folder a drop on it goes into, or nil (Favorites, Search).
        let folder: String?
    }

    private var crumbs: [Crumb] {
        var out = [Crumb(id: 0, title: root, stack: [], folder: rootIsFolder ? "" : nil)]
        for (i, value) in path.enumerated() {
            let search = value == LibraryRoute.search
            out.append(Crumb(id: i + 1, title: search ? "Search" : LibraryFolderTree.name(value),
                             stack: Array(path.prefix(i + 1)), folder: search ? nil : value))
        }
        return out
    }

    var body: some View {
        // The full path when it fits, else the middle folded, else the last crumb. Measured: a toolbar item gets no
        // width to choose by (`ViewThatFits` always took the shortest).
        let all = crumbs
        let folded = all.count > 3 ? Array(all[1..<(all.count - 2)]) : []
        let short = folded.isEmpty ? all : [all[0]] + Array(all.suffix(2))
        Group {
            if width(all, folded: false) <= room {
                row(all, folded: [])
            } else if width(short, folded: !folded.isEmpty) <= room {
                row(short, folded: folded)
            } else {
                // The narrowest: every folder above in the menu, then the last crumb.
                row(Array(all.suffix(1)), folded: Array(all.dropLast()))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.breadcrumb")
    }

    /// The row's width: the names at their fonts, the separators and spacing.
    private func width(_ list: [Crumb], folded: Bool) -> CGFloat {
        let regular = UIFont.systemFont(ofSize: 17), bold = UIFont.systemFont(ofSize: 17, weight: .semibold)
        var w: CGFloat = 12
        for (i, crumb) in list.enumerated() {
            let font = i == list.count - 1 ? bold : regular
            w += (crumb.title as NSString).size(withAttributes: [.font: font]).width + 8
            if i > 0 { w += 20 }
        }
        return w + (folded ? 48 : 0)
    }

    private func row(_ list: [Crumb], folded: [Crumb]) -> some View {
        let lastID = crumbs.count - 1
        let foldFirst = !folded.isEmpty && list.first?.id != 0
        return HStack(spacing: 2) {
            if foldFirst {
                foldMenu(folded)
                separator
            }
            ForEach(Array(list.enumerated()), id: \.element.id) { index, crumb in
                if index > 0 {
                    if index == 1 && !folded.isEmpty && !foldFirst {
                        separator
                        foldMenu(folded)
                    }
                    separator
                }
                if crumb.id == lastID {
                    Text(crumb.title)
                        .font(.system(size: 17, weight: .semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("library.breadcrumb.current")
                } else {
                    BreadcrumbButton(crumb: crumb, path: $path, drop: drop)
                }
            }
        }
        .fixedSize()
        .padding(.horizontal, 4)
    }

    /// The folded middle folders as a menu.
    @ViewBuilder private func foldMenu(_ folded: [Crumb]) -> some View {
        let label = Text("\u{2026}").font(.system(size: 17)).foregroundStyle(.secondary).padding(.horizontal, 4)
        if PointerMenu.isOn {
            PointerMenuButton(id: "library.breadcrumb.more", items: {
                folded.map { crumb in .action(crumb.title, icon: "folder") { path = crumb.stack } }
            }) { label }
            .buttonStyle(.plain)
            .help("Folders Between")
        } else {
            Menu {
                ForEach(folded) { crumb in Button(crumb.title) { path = crumb.stack } }
            } label: { label }
            .menuStyle(.button)
            .buttonStyle(.plain)
        }
    }

    private var separator: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }
}

/// One crumb: a button to its folder, tinted while something is dragged over it.
private struct BreadcrumbButton: View {
    let crumb: LibraryBreadcrumb.Crumb
    @Binding var path: [String]
    let drop: ([NSItemProvider], String) -> Bool
    @State private var targeted = false

    var body: some View {
        Button { path = crumb.stack } label: {
            Text(crumb.title)
                .font(.system(size: 17))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(NibPalette.accent).opacity(targeted ? 0.25 : 0)))
                // Hover: the drop tint's own shape.
                .pointerHoverFill(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library.breadcrumb.\(crumb.id)")
        .help("Go to \(crumb.title)")
        .onDrop(of: LibraryFinder.dropTypes,
                delegate: LibraryDropDelegate(targeted: $targeted, enabled: crumb.folder != nil) { providers in
            guard let folder = crumb.folder else { return false }
            return drop(providers, folder)
        })
    }
}

// MARK: - Sidebar toggle

/// The library's sidebar toggle on the window buttons' row (`MacTitleBar`): a plain icon with the pointer's hover
/// fill, as the editors' Home and tab row buttons, at the sidebar's trailing edge, or right after the window buttons
/// while the sidebar is collapsed.
struct MacSidebarToggle: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(barIcon: "sidebar", pointSize: 21)
                .foregroundStyle(.secondary)
                .frame(width: 36, height: 30)
                // Hover: the editors' Home square (28 pt, corner 8), faded on the rule set's timing.
                .pointerHoverIcon(side: HoverShape.Size.tabRowIcon)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sidebar")
        .accessibilityIdentifier("library.sidebarToggle")
        .help("Show or Hide Sidebar")
        .macTabStop(region: .sidebar, cornerRadius: 7, activate: action)
    }
}
