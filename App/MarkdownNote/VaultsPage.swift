import SwiftUI
import QuickLook
import NibVault
import NibStore
import NibEditing

/// The sidebar's Vaults section: each opened folder as a file tree (folders first, notes
/// without `.md`, `.obsidian` and `.trash` hidden). A note opens in the Markdown editor; other files open in Quick
/// Look. New Note, Rename and Delete change the folder on disk; Remove from Sidebar only forgets it.
struct VaultsPage: View {
    let store: LibraryStore
    let seam: EditorSeam
    var vaults = OpenVaults.shared
    @State private var trees: [String: [VaultFolder.Node]] = [:]
    @State private var renaming: (vault: OpenVaults.Vault, node: VaultFolder.Node)?
    @State private var newName = ""
    @State private var deleting: (vault: OpenVaults.Vault, node: VaultFolder.Node)?
    @State private var problem: String?
    @Environment(\.scenePhase) private var scenePhase

    /// Open folders, by vault and path (`expandKey`). Folders start closed, as the outline list did.
    @State private var expanded: Set<String> = []
    /// The Mac: the page's keyboard target (`LibraryKeyTarget`), as the Documents page has.
    @State private var keys = LibraryPointerState()
    /// The Mac: the selected row (`expandKey`), moved by the arrow keys and type-to-select and set by a click, as
    /// Finder's list view. The iPad and iPhone never set it.
    @State private var selectedRow: String?
    /// The Mac: Home and End scroll here (a row's `expandKey`).
    @State private var scrollTarget: (id: String, anchor: UnitPoint)?
    /// Mac library tree: Back and Forward (`LibraryNavigator`); nil elsewhere.
    @Environment(\.libraryNavigator) private var navigator

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        controlRow
                        ForEach(vaults.vaults) { v in
                            header(v)
                            section(v)
                        }
                    }
                    .padding(.bottom, 40)
                }
                .onChange(of: selectedRow) { if let id = selectedRow { proxy.scrollTo(id) } }
                .onChange(of: scrollTarget?.id) {
                    if let t = scrollTarget { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(t.id, anchor: t.anchor) } }
                    scrollTarget = nil
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Color(.systemBackground))
            .background {
                if InputStyleMode.isPointerFirst {
                    // A page shown takes the keys from the sidebar list, as the Documents page does (Finder's file
                    // area): the sidebar then draws its selected row the same way for both (grey fill, accent icon),
                    // not the focused list's accent fill. A click on the sidebar gives the keys back to it.
                    LibraryKeyTarget(state: keys, navigator: navigator) { key($0) }
                        .frame(width: 1, height: 1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .task {
                            try? await Task.sleep(for: .milliseconds(150))
                            if !seam.showsEditor { keys.takeKeyboard(fromSidebar: false) }
                        }
                        .accessibilityHidden(true)
                }
            }
            .accessibilityIdentifier("vaults.page")
            .focusedSceneValue(\.nibMenuTarget, menuTarget)
            .navigationTitle("Vaults")
            .navigationBarTitleDisplayMode(.large)
            .refreshable { await reload() }
        }
        // The library's accent on everything the page draws (alerts and menus included), not the system blue.
        .tint(Color.nibAccent)
        .task(id: reloadKey) { await reload() }
        .onChange(of: scenePhase) { if scenePhase == .active { Task { await reload() } } }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
                .accessibilityIdentifier("vaults.rename.field")
            Button("Rename") { commitRename() }
                .accessibilityIdentifier("vaults.rename.done")
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog(deleting.map { "Delete \u{201C}\($0.node.title)\u{201D}?" } ?? "",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) { commitDelete() }
                .accessibilityIdentifier("vaults.delete.confirm")
        } message: {
            if let d = deleting { Text(deleteMessage(d.vault)) }
        }
        .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        }
    }

    // MARK: The library's look

    /// The library's control row (`LibraryBrowser.controlRow`, same paddings): the add button as the library's + New pill,
    /// where + New sits (4 pt before the view button's 44 pt slot, 53 pt in from the row's end on the iPad; none on the
    /// iPhone), so it does not move when the sidebar switches between Documents and Vaults.
    private var controlRow: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 8)
            Button { vaults.pickFolder() } label: {
                HStack(spacing: 7) {
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .light))
                    Text("Open Vault")
                        .font(.system(size: 17))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(minWidth: 91, minHeight: 36)
                .background(Capsule().fill(Color.nibAccent))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open Vault Folder")
            .accessibilityIdentifier("vaults.open")
            .help("Open Vault Folder")
            .padding(.trailing, 4)
            // The view button's slot in Documents (Vaults has one view).
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.trailing, PhoneLayout.isOn ? -4 : 53)
        .frame(height: 44)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    /// A vault's name as the library's section title (Favorites' "Pages"), its menu at the trailing end.
    private func header(_ v: OpenVaults.Vault) -> some View {
        HStack(spacing: 0) {
            Text(v.name)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            headerMenu(v)
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .padding(.top, 12)
        .frame(minHeight: 44)
    }

    @ViewBuilder private func headerMenu(_ v: OpenVaults.Vault) -> some View {
        let glyph = Image(nib: "ellipsis.circle")
            .font(.system(size: 20, weight: .light))
            .foregroundStyle(.primary)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        if PointerMenu.isOn {
            // The Mac: the app's own menu (`PointerMenu`), as the library's.
            PointerMenuButton(id: "vaults.menu.\(v.name)", items: { headerItems(v) }) { glyph }
                .buttonStyle(.plain)
                .accessibilityLabel("\(v.name) options")
                .accessibilityIdentifier("vaults.menu.\(v.name)")
                .help("More")
        } else {
            Menu {
                Button { newNote(in: v, folder: "") } label: { Label("New Note", systemImage: "square.and.pencil") }
                    .accessibilityIdentifier("vaults.newNote")
                Button { vaults.filesChanged(v) } label: { Label("Reload", systemImage: "arrow.clockwise") }
                Divider()
                Button(role: .destructive) { vaults.remove(v.id) } label: {
                    Label("Remove from Sidebar", systemImage: "minus.circle")
                }
                .accessibilityIdentifier("vaults.remove")
            } label: { glyph }
                .tint(.primary)
                .accessibilityLabel("\(v.name) options")
                .accessibilityIdentifier("vaults.menu.\(v.name)")
        }
    }

    /// The vault's rows as the library's list (`LibraryListRow`): 84 pt pitch, 16 pt sides, hairline on the bottom edge.
    @ViewBuilder private func section(_ v: OpenVaults.Vault) -> some View {
        if let nodes = trees[v.id] {
            if nodes.isEmpty {
                // The library's empty folder (`LibraryBrowser.emptyState`).
                VStack(spacing: 0) {
                    InkStill("library-empty-folder", accessibilityLabel: "")
                        .frame(width: 220, height: 176)
                        .padding(.bottom, 40)
                    Text("This Vault is Empty")
                        .font(.system(size: 16, weight: .semibold))
                        .padding(.bottom, 14)
                    Text("Make a note with New Note in the vault\u{2019}s menu.")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.vertical, 40)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("vaults.empty")
            } else {
                ForEach(visible(nodes, in: v), id: \.node.id) { entry in
                    row(entry.node, depth: entry.depth, in: v)
                        .padding(.horizontal, 16)
                }
            }
        } else {
            Text("Loading\u{2026}")
                .font(.system(size: 13))
                .foregroundStyle(Color.nibSecondaryText)
                .padding(.leading, 20)
                .frame(height: 44)
        }
    }

    private func expandKey(_ v: OpenVaults.Vault, _ node: VaultFolder.Node) -> String { v.id + "\u{0}" + node.path }

    /// The rows on screen: every node of an open folder, depth first.
    private func visible(_ nodes: [VaultFolder.Node], in v: OpenVaults.Vault, depth: Int = 0) -> [(node: VaultFolder.Node, depth: Int)] {
        var out: [(node: VaultFolder.Node, depth: Int)] = []
        for n in nodes {
            out.append((n, depth))
            if n.isFolder, expanded.contains(expandKey(v, n)), let children = n.children {
                out += visible(children, in: v, depth: depth + 1)
            }
        }
        return out
    }

    private var reloadKey: String { vaults.vaults.map(\.id).joined(separator: ",") + "#\(vaults.revision)" }

    private func reload() async {
        for v in vaults.vaults {
            let root = v.url
            let nodes = await Task.detached(priority: .userInitiated) { VaultFolder.tree(root: root) }.value
            trees[v.id] = nodes
        }
    }

    private func headerItems(_ v: OpenVaults.Vault) -> [PointerMenuItem] {
        [.action("New Note", icon: "square.and.pencil", id: "vaults.newNote") { newNote(in: v, folder: "") },
         .action("Reload", icon: "arrow.clockwise", id: "vaults.reload") { vaults.filesChanged(v) },
         .separator,
         .action("Remove from Sidebar", icon: "minus.circle", destructive: true, id: "vaults.remove") { vaults.remove(v.id) }]
    }

    @ViewBuilder private func row(_ node: VaultFolder.Node, depth: Int, in v: OpenVaults.Vault) -> some View {
        let key = expandKey(v, node)
        let isOpen = expanded.contains(key)
        let label = Button {
            if InputStyleMode.isPointerFirst {
                selectedRow = key
                keys.takeKeyboard()
            }
            if node.isFolder {
                withAnimation(.snappy(duration: 0.2)) {
                    if isOpen { expanded.remove(key) } else { expanded.insert(key) }
                }
            } else {
                open(node, in: v)
            }
        } label: {
            VaultRow(node: node, depth: depth, expanded: isOpen, selected: selectedRow == key,
                     url: v.url.appending(path: node.path, directoryHint: node.isFolder ? .isDirectory : .notDirectory))
        }
        .buttonStyle(.plain)
        .id(key)
        .accessibilityValue(node.isFolder ? (isOpen ? "expanded" : "collapsed") : "")
        .accessibilityIdentifier("vaults.row.\(node.path)")
        if PointerMenu.isOn {
            // The Mac: a right-click opens the app's own menu (`PointerMenu`); VoiceOver gets the same commands.
            let items = rowItems(node, in: v)
            let commands: [(title: String, run: () -> Void)] = items.compactMap { item in
                guard case .action(let run) = item.kind else { return nil }
                return (item.title, run)
            }
            label
                .pointerContextMenu(id: "vaults.row.\(node.path).menu") { items }
                .accessibilityActions {
                    ForEach(commands.indices, id: \.self) { i in Button(commands[i].title, action: commands[i].run) }
                }
        } else {
            label.contextMenu {
                if node.isFolder {
                    Button { newNote(in: v, folder: node.path) } label: { Label("New Note", systemImage: "square.and.pencil") }
                }
                Button {
                    newName = node.title
                    renaming = (v, node)
                } label: { Label("Rename\u{2026}", systemImage: "pencil") }
                    .accessibilityIdentifier("vaults.rename")
                Button(role: .destructive) { deleting = (v, node) } label: { Label("Delete", systemImage: "trash") }
                    .accessibilityIdentifier("vaults.delete")
            }
        }
    }

    private func rowItems(_ node: VaultFolder.Node, in v: OpenVaults.Vault) -> [PointerMenuItem] {
        var items: [PointerMenuItem] = []
        if node.isFolder {
            items.append(.action("New Note", icon: "square.and.pencil", id: "vaults.newNote") { newNote(in: v, folder: node.path) })
        }
        items.append(.action("Rename\u{2026}", icon: "pencil", id: "vaults.rename") {
            newName = node.title
            renaming = (v, node)
        })
        items.append(.separator)
        items.append(.action("Delete", icon: "trash", destructive: true, id: "vaults.delete") { deleting = (v, node) })
        return items
    }

    // MARK: Keys (the Mac, Finder's list view)

    private typealias Row = (vault: OpenVaults.Vault, node: VaultFolder.Node, depth: Int)

    /// Every row on screen, vault by vault, in order.
    private var rows: [Row] {
        vaults.vaults.flatMap { v in visible(trees[v.id] ?? [], in: v).map { (v, $0.node, $0.depth) } }
    }

    private var selected: Row? {
        guard let selectedRow else { return nil }
        return rows.first { expandKey($0.vault, $0.node) == selectedRow }
    }

    /// The folder row a row is in, if that folder is a row.
    private func parentRow(of row: Row) -> Row? {
        let parent = (row.node.path as NSString).deletingLastPathComponent
        guard !parent.isEmpty else { return nil }
        return rows.first { $0.vault.id == row.vault.id && $0.node.path == parent }
    }

    private func select(_ row: Row?) {
        if let row { selectedRow = expandKey(row.vault, row.node) }
    }

    private func setExpanded(_ row: Row, _ open: Bool) {
        let key = expandKey(row.vault, row.node)
        withAnimation(.snappy(duration: 0.2)) { if open { expanded.insert(key) } else { expanded.remove(key) } }
    }

    /// Finder's keys on the Vaults page: up and down move the selection, left closes a folder (or goes to the one the
    /// row is in), right opens it; Space, Command-Down and Command-O open a note (a folder opens or closes, another
    /// file shows in Quick Look); Return renames, Delete and Command-Delete delete (the same confirm as the menu);
    /// Command-Up goes to the enclosing folder's row; typing a name selects it; Home and End scroll.
    private func key(_ key: LibraryKeyTarget.Key) {
        guard !seam.showsEditor, renaming == nil, deleting == nil else { return }
        let all = rows
        let index = selected.flatMap { s in all.firstIndex { expandKey($0.vault, $0.node) == expandKey(s.vault, s.node) } }
        switch key {
        case .up, .extendUp:
            select(index.map { all[max(0, $0 - 1)] } ?? all.first)
        case .down, .extendDown:
            select(index.map { all[min(all.count - 1, $0 + 1)] } ?? all.first)
        case .left, .extendLeft:
            guard let row = selected else { return select(all.first) }
            if row.node.isFolder, expanded.contains(expandKey(row.vault, row.node)) { setExpanded(row, false) }
            else { select(parentRow(of: row)) }
        case .right, .extendRight:
            guard let row = selected else { return select(all.first) }
            if row.node.isFolder { setExpanded(row, true) }
        case .parent:
            if let row = selected { select(parentRow(of: row)) }
        case .open, .openFiles:
            guard let row = selected else {
                // File > Open (Command-O) with nothing selected: this page's Open, a vault folder.
                if key == .openFiles { vaults.pickFolder() }
                return
            }
            if row.node.isFolder {
                setExpanded(row, !expanded.contains(expandKey(row.vault, row.node)))
            } else {
                open(row.node, in: row.vault)
            }
        case .rename:
            guard let row = selected else { return }
            newName = row.node.title
            renaming = (row.vault, row.node)
        case .trash:
            if let row = selected { deleting = (row.vault, row.node) }
        case .typeSelect(let typed):
            if let i = TypeSelect.match(typed, in: all.map(\.node.title)) { select(all[i]) }
        case .home:
            if let first = all.first { scrollTarget = (expandKey(first.vault, first.node), .top) }
        case .end:
            if let last = all.last { scrollTarget = (expandKey(last.vault, last.node), .bottom) }
        case .back: navigator?.back()
        case .forward: navigator?.forward()
        case .clear: selectedRow = nil
        case .pageUp, .pageDown, .selectAll:
            break
        }
    }

    /// The Mac's File and Go items on this page: Open Vault Folder, and for the selected row Rename, Move to Trash
    /// (Delete here, with its confirm) and Enclosing Folder. The iPad publishes none, as before.
    private var menuTarget: NibMenuTarget? {
        guard InputStyleMode.isPointerFirst else { return nil }
        var offered: Set<AppMenu.Action> = [.openVaultFolder]
        let row = selected
        if row != nil { offered.formUnion([.rename, .moveToTrash]) }
        if let row, parentRow(of: row) != nil { offered.insert(.enclosingFolder) }
        return NibMenuTarget(actions: offered) { action in
            switch action {
            case .openVaultFolder: vaults.pickFolder()
            case .rename: key(.rename)
            case .moveToTrash: key(.trash)
            case .enclosingFolder: key(.parent)
            default: break
            }
        }
    }

    private func open(_ node: VaultFolder.Node, in v: OpenVaults.Vault) {
        let url = v.url.appending(path: node.path, directoryHint: .notDirectory)
        if node.isNote {
            store.open(url: url, in: seam)
        } else {
            VaultQuickLook.show(url)
        }
    }

    private func newNote(in v: OpenVaults.Vault, folder: String) {
        Task {
            do {
                let made = try await vaults.newNote(in: v, folder: folder)
                store.open(url: made, in: seam, isNew: true)
            } catch {
                problem = "The note could not be made."
            }
        }
    }

    private func commitRename() {
        guard let (v, node) = renaming else { return }
        renaming = nil
        let typed = newName
        Task {
            do {
                try await vaults.rename(node, in: v, to: typed, store: store)
            } catch OpenVaults.FileError.badName {
                problem = "A name cannot be empty, start with a dot, or hold / or :."
            } catch OpenVaults.FileError.exists {
                problem = "Something named \u{201C}\(typed)\u{201D} is already there."
            } catch {
                problem = "\u{201C}\(node.title)\u{201D} could not be renamed."
            }
        }
    }

    private func deleteMessage(_ v: OpenVaults.Vault) -> String {
        let option = VaultFolder.trash(appJSON: try? Data(contentsOf: v.url.appending(path: ".obsidian/app.json")))
        #if targetEnvironment(macCatalyst)
        let systemTrash = true
        #else
        let systemTrash = false
        #endif
        return option == .local || !systemTrash ? "It moves to the vault\u{2019}s .trash folder." : "It moves to the Trash."
    }

    private func commitDelete() {
        guard let (v, node) = deleting else { return }
        deleting = nil
        Task {
            do { try await vaults.delete(node, in: v) } catch { problem = "\u{201C}\(node.title)\u{201D} could not be deleted." }
        }
    }
}

/// One row of the Vaults page in the library's list design (`LibraryListRow`): an 84 pt row, the
/// thumbnail in a 56 x 60 pt box (a folder as the library's folder art, a note as its library cover), the title 13 pt
/// medium, a 10 pt second line, the hairline on the bottom edge from 2 pt in. Folders are indented 24 pt a level and
/// end with the library's folder chevron, turned down while open. The Mac: the library's hover fill.
struct VaultRow: View {
    let node: VaultFolder.Node
    let depth: Int
    let expanded: Bool
    /// The Mac: the row the keys act on (the library's selected fill).
    var selected = false
    let url: URL
    @State private var hovering = false

    static let height: CGFloat = 84
    static let indent: CGFloat = 24

    var body: some View {
        let lead = CGFloat(depth) * Self.indent
        HStack(spacing: 0) {
            thumbnail
                .frame(width: 56, height: 60)
                .padding(.bottom, 9)
                .padding(.leading, 3 + lead)
            VStack(alignment: .leading, spacing: 4) {
                Text(node.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(node.isNote || node.isFolder ? Color.primary : Color.nibSecondaryText)
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 10))
                    .foregroundStyle(Color.nibSecondaryText)
                    .lineLimit(1)
            }
            .padding(.leading, 21)
            Spacer(minLength: 0)
            Color.clear
                .frame(width: 22, height: 44)
                .overlay(alignment: .trailing) {
                    if node.isFolder {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                            .padding(.trailing, 6)
                            .accessibilityHidden(true)
                    }
                }
        }
        .frame(height: Self.height)
        .contentShape(Rectangle())
        // In a VStack, so the hairline is horizontal (an overlay of this HStack would draw a vertical one).
        .overlay(alignment: .bottom) { VStack(spacing: 0) { Divider() }.padding(.leading, 2 + lead) }
        .background { PointerHighlight(selected: selected, hovering: hovering, corner: 10) }
        .pointerHover($hovering, enabled: InputStyleMode.isPointerFirst)
    }

    @ViewBuilder private var thumbnail: some View {
        if node.isFolder {
            FolderGlyph(rgba: nil).frame(width: 46, height: 38)
                .padding(.bottom, 8)
                .frame(maxHeight: .infinity, alignment: .bottom)
        } else if node.isNote && !node.placeholder {
            let info = NotebookSummary.markdown(file: url)
            LibraryCover(title: node.title, info: info, url: url,
                         size: LibraryCover.size(for: info, fitting: CGSize(width: 42, height: 54)), showsTitle: false)
                .frame(width: 42, height: 54)
                .frame(maxHeight: .infinity, alignment: .bottom)
        } else {
            // A file that is not a note, or a note still in iCloud: a blank page with the file's icon.
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Color(.secondarySystemBackground))
                .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                .overlay(Image(systemName: node.placeholder ? "icloud.and.arrow.down" : "doc")
                    .font(.system(size: 17, weight: .light))
                    .foregroundStyle(Color.nibSecondaryText))
                .frame(width: 42, height: 54)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }

    private var detail: String {
        if node.isFolder {
            let n = node.children?.count ?? 0
            return n == 1 ? "1 item" : "\(n) items"
        }
        if node.placeholder { return "In iCloud" }
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let when = LibraryDate.string(date)
        if node.isNote { return when }
        let ext = (node.name as NSString).pathExtension.uppercased()
        return [ext, when].filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
    }
}

/// Quick Look for a vault file that is not a note (an image, a PDF).
@MainActor
enum VaultQuickLook {
    private final class Source: NSObject, QLPreviewControllerDataSource {
        nonisolated(unsafe) static var key = 0
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem { url as NSURL }
    }

    static func show(_ url: URL) {
        guard let host = DebugPresenter.topViewController() else { return }
        let ql = QLPreviewController()
        let source = Source(url: url)
        ql.dataSource = source
        objc_setAssociatedObject(ql, &Source.key, source, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        host.present(ql, animated: true)
    }
}
