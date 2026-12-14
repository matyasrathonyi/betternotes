import SwiftUI
import NibStore

/// The Trash Bin: `Empty`, `Select` and Done at the top, the large title, a filter, and a five-column
/// grid. Each item's menu has `Recover` and `Delete Permanently`; under its title is its date
/// (items still go after `TrashPolicy.retentionDays` days; VoiceOver reads
/// the days left as the date's hint).
///
/// Present it as a modal with `.trashBinSheet(isPresented:store:)`; `TrashView` is the same content
/// embedded in the sidebar section until the library moves Trash Bin into the app menu.
struct TrashBinView: View {
    enum Presentation { case modal, embedded }
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", documents = "Documents", folders = "Folders"
        var id: String { rawValue }
        func includes(_ e: TrashEntry) -> Bool {
            switch self {
            case .all: true
            case .documents: !e.isFolder
            case .folders: e.isFolder
            }
        }
    }
    enum Sort: String, CaseIterable, Identifiable {
        case deleted = "Date Deleted", name = "Name"
        var id: String { rawValue }
    }

    let store: LibraryStore
    var presentation: Presentation = .modal

    @Environment(\.dismiss) private var dismiss
    @State private var filter: Filter = .all
    @State private var sort: Sort = .deleted
    @State private var selecting = false
    @State private var selected: Set<URL> = []
    @State private var confirmDelete: [TrashEntry]?
    @State private var confirmEmpty = false
    /// iPhone and the Mac: the sheet's width, for the library's columns (`LibraryBrowser.gridLayout`).
    @State private var phoneWidth: CGFloat = 375
    /// iPhone and the Mac (the window can be narrower than five columns): columns from the sheet's width.
    private var measuresWidth: Bool { PhoneLayout.isOn || SettingsMac.isOn }

    private var entries: [TrashEntry] {
        let shown = store.trashItems.filter(filter.includes)
        switch sort {
        case .deleted: return shown
        case .name: return shown.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    private var selectedEntries: [TrashEntry] { store.trashItems.filter { selected.contains($0.id) } }

    static let columns = Array(repeating: GridItem(.fixed(180), spacing: 3, alignment: .top), count: 5)

    /// Five 180 pt columns on iPad (the sheet's width); the library's columns for the width on an iPhone and the Mac.
    private var gridColumns: [GridItem] {
        guard measuresWidth else { return Self.columns }
        let layout = LibraryBrowser.gridLayout(width: phoneWidth)
        return Array(repeating: GridItem(.fixed(layout.cell), spacing: layout.spacing, alignment: .top), count: layout.columns)
    }

    private var cellWidth: CGFloat {
        measuresWidth ? LibraryBrowser.gridLayout(width: phoneWidth).cell : LibraryGridCell.width
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topBar
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // Embedded in the sidebar section, the library's navigation bar carries the title.
                    Text(selecting ? (selected.isEmpty ? "Select Items" : "\(selected.count) Selected") : "Trash Bin")
                        .font(.system(size: 34, weight: .bold))
                        .padding(.horizontal, 16)
                        .frame(height: presentation == .modal ? nil : 0)
                        .opacity(presentation == .modal ? 1 : 0)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("trash.title")
                    controlRow
                        .padding(.top, 14)
                    if entries.isEmpty {
                        ContentUnavailableView {
                            // A Line and wash still: an empty wastebasket.
                            VStack(spacing: 18) {
                                InkStill("libsearch-trash-empty", accessibilityLabel: "")
                                    .frame(width: 200, height: 122)
                                Text("No Items in the Trash Bin")
                                    .font(.title2.bold())
                            }
                        } description: {
                            Text("Documents and folders you move to the Trash Bin stay here for \(TrashPolicy.retentionDays) days.")
                        }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                            .accessibilityIdentifier("trash.empty")
                    } else {
                        LazyVGrid(columns: gridColumns, alignment: .center, spacing: 20) {
                            ForEach(entries) { entry in
                                TrashCell(entry: entry, selecting: selecting, selected: selected.contains(entry.id),
                                          toggle: { toggle(entry) },
                                          restore: { Task { await store.restore([entry]) } },
                                          delete: { confirmDelete = [entry] })
                            }
                        }
                        .padding(.top, 14)
                        .padding(.bottom, 40)
                        .frame(maxWidth: .infinity)
                        .environment(\.libraryCellWidth, cellWidth)
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { if measuresWidth { phoneWidth = $0 } }
        }
        .background(Color(.systemBackground))
        .task { await store.reloadTrash() }
        .alert("Delete Permanently?", isPresented: Binding(get: { confirmDelete != nil },
                                                            set: { if !$0 { confirmDelete = nil } })) {
            Button("Cancel", role: .cancel) { confirmDelete = nil }
            Button("Delete", role: .destructive) {
                if let entries = confirmDelete {
                    Task { await store.deletePermanently(entries) }
                    selected.subtract(entries.map(\.id))
                }
                confirmDelete = nil
            }
            .accessibilityIdentifier("trash.delete.confirm")
        } message: {
            Text(confirmDelete?.count ?? 0 > 1 ? "These items will be deleted. This cannot be undone."
                                                 : "This item will be deleted. This cannot be undone.")
        }
        .alert("Empty Trash Bin?", isPresented: $confirmEmpty) {
            Button("Cancel", role: .cancel) {}
            Button("Empty", role: .destructive) { Task { await store.emptyTrash() } }
                .accessibilityIdentifier("trash.emptyAll.confirm")
        } message: {
            Text("Everything in the Trash Bin will be deleted. This cannot be undone.")
        }
    }

    // MARK: Bars

    private var topBar: some View {
        HStack(spacing: 12) {
            if selecting {
                pill(selected.count == entries.count && !entries.isEmpty ? "Deselect All" : "Select All",
                     identifier: "trash.selectAll") {
                    if selected.count == entries.count { selected = [] } else { selected = Set(entries.map(\.id)) }
                }
                Spacer()
                pill("Recover", identifier: "trash.recoverSelected") {
                    let chosen = selectedEntries
                    Task { await store.restore(chosen) }
                    selected = []
                }
                .disabled(selected.isEmpty)
                pill("Delete", tint: .red, identifier: "trash.deleteSelected") { confirmDelete = selectedEntries }
                    .disabled(selected.isEmpty)
                SheetCircleButton(kind: .confirm, identifier: "trash.selectDone") {
                    selecting = false
                    selected = []
                }
            } else {
                Spacer()
                pill("Empty", tint: .red, identifier: "trash.emptyAll") { confirmEmpty = true }
                    .disabled(store.trashItems.isEmpty)
                    .accessibilityLabel("Empty Trash Bin")
                pill("Select", identifier: "trash.select") { selecting = true }
                    .disabled(store.trashItems.isEmpty)
                if presentation == .modal {
                    SheetCircleButton(kind: .confirm, identifier: "trash.done") { dismiss() }
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 56)
        .padding(.top, 8)
    }

    private var filterLabel: some View {
        HStack(spacing: 10) {
            Image(nib: "line.3.horizontal.decrease").font(.system(size: 20))
            Text(filter.rawValue).font(.system(size: 17))
        }
        .foregroundStyle(.primary)
        .frame(height: 44)
    }

    private var optionsLabel: some View {
        Image(nib: "square.grid.2x2")
            .font(.system(size: 20))
            .foregroundStyle(.primary)
            .frame(width: 44, height: 44)
    }

    /// The Mac (`PointerMenu`): Filter and Sort By with the choice checked, Select.
    @ViewBuilder private var filterMenu: some View {
        if PointerMenu.isOn {
            PointerMenuButton(id: "trash.filter", items: {
                Filter.allCases.map { f in
                    .action(f.rawValue, icon: f == .all ? "square.grid.2x2" : f == .documents ? "notebook" : "folder",
                            checked: f == filter, id: "trash.filter.\(f.id)") { filter = f }
                }
            }) { filterLabel }
            .buttonStyle(.plain)
        } else {
            Menu {
                Picker("Filter", selection: $filter) {
                    ForEach(Filter.allCases) { f in Text(f.rawValue).tag(f) }
                }
            } label: {
                filterLabel
            }
            .tint(.primary)
        }
    }

    @ViewBuilder private var optionsMenu: some View {
        if PointerMenu.isOn {
            PointerMenuButton(id: "trash.options", items: {
                PointerMenuItem.sections([
                    ("Sort By", Sort.allCases.map { s in
                        .action(s.rawValue, icon: s == .name ? "textformat" : "calendar",
                                checked: s == sort, id: "trash.sort.\(s.id)") { sort = s }
                    }),
                    (nil, [.action("Select", icon: "checkmark.circle", id: "trash.select") { selecting = true }]),
                ])
            }) { optionsLabel }
            .buttonStyle(.plain)
        } else {
            Menu {
                Picker("Sort By", selection: $sort) {
                    ForEach(Sort.allCases) { s in Text(s.rawValue).tag(s) }
                }
                Divider()
                Button { selecting = true } label: { Label("Select", nib: "checkmark.circle") }
            } label: {
                optionsLabel
            }
            .tint(.primary)
        }
    }

    private var controlRow: some View {
        HStack(spacing: 0) {
            filterMenu
            .accessibilityLabel("Filter, \(filter.rawValue)")
            .accessibilityIdentifier("trash.filter")
            Spacer()
            optionsMenu
            .accessibilityLabel("Grouped Options: Sorting, Select")
            .accessibilityIdentifier("trash.options")
        }
        .padding(.horizontal, 16)
    }

    private func pill(_ title: String, tint: Color = .primary, identifier: String,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17))
                .foregroundStyle(tint)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(Capsule().fill(Color(.tertiarySystemFill)))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    private func toggle(_ entry: TrashEntry) {
        if selected.contains(entry.id) { selected.remove(entry.id) } else { selected.insert(entry.id) }
    }
}

/// The sidebar's Recently Deleted section: the Trash Bin content without the modal's Done button.
struct TrashView: View {
    let store: LibraryStore
    var body: some View {
        TrashBinView(store: store, presentation: .embedded)
    }
}

extension View {
    /// Presents the Trash Bin as a wide modal (936 x 771 pt on iPad).
    func trashBinSheet(isPresented: Binding<Bool>, store: LibraryStore) -> some View {
        sheet(isPresented: isPresented) {
            TrashBinView(store: store)
                .sheetIdealSize(width: 936, height: 771)
                .presentationSizing(.fitted)
        }
    }
}

struct TrashCell: View {
    let entry: TrashEntry
    var selecting = false
    var selected = false
    var toggle: () -> Void = {}
    let restore: () -> Void
    let delete: () -> Void

    var identifier: String { "trash.item.\(entry.title)" }
    @State private var showsMenu = false
    @Environment(\.libraryCellWidth) private var cellWidth

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if selecting {
                    Button(action: toggle) { art }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                } else {
                    menuButton { art }
                }
            }
            .frame(width: cellWidth, height: LibraryGridCell.artHeight, alignment: .bottom)
            // The dark custom popover, not a compact system menu,
            // beside the cover, so a left-column item's menu stays inside the sheet
            // (centred under the cover it hung past the sheet's edge); the system flips it at the right.
            .popover(isPresented: $showsMenu, attachmentAnchor: .rect(.bounds), arrowEdge: .leading) {
                DarkRowMenu(items: menuItems) { showsMenu = false }
            }
            .accessibilityLabel(entry.title)
            .accessibilityValue(entry.isFolder ? "Folder" : "Notebook")
            .accessibilityIdentifier(identifier)

            menuButton {
                HStack(spacing: 5) {
                    // Same title type as the library grid (13 pt medium).
                    Text(entry.title).font(.system(size: 13, weight: .medium)).lineLimit(2).multilineTextAlignment(.center)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
            }
            .disabled(selecting)
            .accessibilityLabel("\(entry.title), options")
            .accessibilityIdentifier("\(identifier).menu")
            .padding(.top, 21)

            // The item's date under the title, as in the library grid (10 pt). The
            // 30-day purge still runs; the days left are read out with the date.
            Text(LibraryDate.string(entry.shownDate))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.top, 2)
                .accessibilityLabel(LibraryDate.string(entry.shownDate))
                .accessibilityHint(Self.removalText(daysLeft: entry.daysLeft()))
                .accessibilityIdentifier("\(identifier).date")
            // When the item goes for good, shown, not only read out.
            Text(Self.removalText(daysLeft: entry.daysLeft()))
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .padding(.top, 1)
                .accessibilityHidden(true)
                .accessibilityIdentifier("\(identifier).daysLeft")
        }
        .frame(width: cellWidth)
        .padding(.bottom, 8)
        .modifier(TrashCellRightClick(isOn: SettingsMac.isOn && !selecting, items: menuItems))
    }

    /// The iPad: a button that opens the dark popover. The Mac (pointer first): a native menu with the same rows, as
    /// the library's item menu.
    @ViewBuilder private func menuButton<L: View>(@ViewBuilder label: @escaping () -> L) -> some View {
        if PointerMenu.isOn {
            let items = menuItems
            PointerMenuButton(id: "trash.item", items: { TrashMenuItems.pointerItems(items) }, label: label)
                .buttonStyle(.plain)
                .help("Options for \(entry.title)")
        } else if SettingsMac.isOn {
            Menu { TrashMenuItems(items: menuItems) } label: { label() }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .help("Options for \(entry.title)")
        } else {
            Button { showsMenu = true } label: { label() }
                .buttonStyle(.plain)
        }
    }

    private var art: some View {
        Group {
            if entry.isFolder {
                FolderGlyph(rgba: entry.folderColor)
                    .frame(width: LibraryGridCell.folderSize.width)
            } else {
                NotebookCover(title: entry.title, info: entry.info, url: entry.item.url)
                    .frame(maxWidth: LibraryGridCell.coverMax.width, maxHeight: LibraryGridCell.coverMax.height)
            }
        }
        .opacity(0.85)
        .overlay(alignment: .bottomTrailing) {
            if selecting {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 24))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(selected ? Color.white : Color.secondary,
                                     selected ? Color.nibAccent : Color.clear)
                    .background(Circle().fill(Color(.systemBackground).opacity(selected ? 0 : 0.6)))
                    .padding(6)
            }
        }
    }

    /// When Nib deletes the item for good: "Removed in 12 days", "Removed tomorrow", "Removed today".
    static func removalText(daysLeft: Int?) -> String {
        guard let days = daysLeft else { return "" }
        switch days {
        case ...0: return "Removed today"
        case 1: return "Removed tomorrow"
        default: return "Removed in \(days) days"
        }
    }

    private var menuItems: [DarkRowMenuItem] {
        // Recover first and the destructive row last, as iOS menus order them.
        // Nib asks before deleting.
        [DarkRowMenuItem(id: "trash.restore", title: "Recover", symbol: "restore", action: restore),
         DarkRowMenuItem(id: "trash.delete", title: "Delete Permanently", symbol: "trash", destructive: true, action: delete)]
    }
}

/// The trash item's rows as native menu items (the Mac's click and right-click menus).
private struct TrashMenuItems: View {
    let items: [DarkRowMenuItem]

    /// The same rows for the Mac's own menu (`PointerMenu`).
    @MainActor
    static func pointerItems(_ items: [DarkRowMenuItem]) -> [PointerMenuItem] {
        var out: [PointerMenuItem] = []
        for item in items {
            if item.destructive, !out.isEmpty { out.append(.separator) }
            out.append(.action(item.title, icon: item.symbol, destructive: item.destructive, enabled: item.enabled,
                               id: item.id, item.action))
        }
        return out
    }

    var body: some View {
        ForEach(items) { item in
            if item.destructive { Divider() }
            Button(role: item.destructive ? .destructive : nil) { item.action() } label: {
                Label(item.title, nib: item.symbol)
            }
        }
    }
}

/// Mac: right-click on a trashed item shows its menu (the iPad has the tap's popover only).
private struct TrashCellRightClick: ViewModifier {
    let isOn: Bool
    let items: [DarkRowMenuItem]

    func body(content: Content) -> some View {
        if isOn && PointerMenu.isOn {
            content.pointerContextMenu(id: "trash.item") { TrashMenuItems.pointerItems(items) }
        } else if isOn {
            content.contextMenu { TrashMenuItems(items: items) }
        } else {
            content
        }
    }
}

extension TrashEntry {
    /// The date under a trashed item: the notebook's last change (as the library showed it), else when
    /// it was moved to the Trash Bin.
    var shownDate: Date? { info?.modifiedAt ?? info?.createdAt ?? item.record?.trashedAt }
}
