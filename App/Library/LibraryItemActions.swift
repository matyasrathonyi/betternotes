import SwiftUI
import NibStore
import NibFormat

/// What an item's menus can do. Built by `ItemActionsScope`, which owns the sheets and alerts.
struct ItemActions {
    /// Rename in place (the document menu's name field).
    var renameTo: (LibraryItem, String) -> Void
    var duplicate: ([LibraryItem]) -> Void
    var move: ([LibraryItem]) -> Void
    /// Folders: name and colour (`EditFolderSheet`).
    var editFolder: (LibraryItem) -> Void
    var open: (LibraryItem) -> Void
    /// Asks before moving items to the Trash Bin.
    var trash: ([LibraryItem]) -> Void
    /// The Export sheet for the notebooks among the items (`LibraryExport`).
    var export: ([LibraryItem]) -> Void
    /// Opens the notebook in a new window of its own; nil where the system has one window only
    /// (iPhone).
    var openInNewWindow: ((LibraryItem) -> Void)?
    /// Add Lock: the "Lock your documents" flow.
    var lock: (LibraryItem) -> Void
    /// Remove Lock: asks for Face ID or the password, then decrypts the notebook.
    var removeLock: (LibraryItem) -> Void
    /// Dragged item paths dropped on a folder (relative path). Returns whether anything moves.
    var drop: ([String], String) -> Bool
    /// Mac: files from Finder dropped on a folder tile import into that folder (relative path), without opening.
    var importFiles: (([URL], String) -> Void)? = nil
    /// Convert to Whiteboard (a menu row, then an alert).
    var convertToWhiteboard: ((LibraryItem) -> Void)? = nil
    /// Tags...: the item's tags (`TagSheet`); nil where the menus do not offer it yet.
    var editTags: ((LibraryItem) -> Void)? = nil
    /// Save as Template: a copy of a Markdown Note or a Document in the library's `Templates` folder.
    var saveAsTemplate: ((LibraryItem) -> Void)? = nil
}

/// Owns the item sheets and alerts (Move, Move to Trash, Export) for a library page and
/// hands its content the `ItemActions` that present them. The Documents grid and the search page
/// both use it, so the same menus work in both.
struct ItemActionsScope<Content: View>: View {
    let store: LibraryStore
    var open: (LibraryItem) -> Void
    /// Runs after a move or a trash went through (select mode ends).
    var finished: () -> Void = {}
    @ViewBuilder var content: (ItemActions) -> Content

    @State private var trashRequest: [LibraryItem]?
    @State private var moveRequest: MoveRequest?
    @State private var editFolder: LibraryItem?
    @State private var lockRequest: LibraryItem?
    @State private var tagsItem: LibraryItem?
    @Environment(EditorSeam.self) private var seam

    var actions: ItemActions {
        ItemActions(
            renameTo: { item, name in
                store.withUnlocked(item.url, title: item.title, in: seam, message: "Enter your password to rename it.") {
                    Task { await store.rename(item, to: name) }
                }
            },
            duplicate: { items in
                let notebooks = items.filter(\.isNotebook)
                finished()
                store.withUnlocked(notebooks, in: seam, message: "Enter your password to duplicate it.") {
                    Task { for item in notebooks { await store.duplicate(item) } }
                }
            },
            move: { items in moveRequest = MoveRequest(items: items) },
            editFolder: { item in editFolder = item },
            open: open,
            trash: { items in trashRequest = items },
            export: { items in
                let documents = items.filter(\.isNotebook)
                guard !documents.isEmpty else { return }
                finished()
                store.withUnlocked(documents, in: seam, message: "Enter your password to export it.") {
                    // Whiteboards and text documents export as PDF (DocumentKindExport); read
                    // after unlocking, so a locked document's kind is known.
                    let kinds = documents.map { ($0, DocumentKind.of(package: $0.url)) }
                    let notebooks = kinds.filter { $0.1 == .notebook }.map { (url: $0.0.url, title: $0.0.title) }
                    let others = kinds.filter { $0.1 == .whiteboard || $0.1 == .textDocument || $0.1 == .markdown }
                    // A study set exports as CSV or in Nib format (StudySetExport).
                    for (item, kind) in kinds where kind == .studySet {
                        StudySetExport.ask(url: item.url, title: item.title) { store.errorMessage = $0 }
                    }
                    if !notebooks.isEmpty {
                        LibraryExport.present(notebooks, root: store.root) { store.errorMessage = $0 }
                        if !others.isEmpty { store.errorMessage = "Whiteboards and text documents are exported one at a time." }
                    } else {
                        for (item, kind) in others {
                            DocumentKindExport.present(url: item.url, title: item.title, kind: kind) { store.errorMessage = $0 }
                        }
                    }
                }
            },
            openInNewWindow: LibraryWindows.supportsNewWindows ? { item in
                LibraryWindows.openInNewWindow(item, store: store, from: seam)
            } : nil,
            lock: { item in lockRequest = item },
            removeLock: { item in
                seam.unlockRequest = UnlockRequest(
                    target: .notebook(item.url), title: "Remove Lock",
                    message: "Enter your password to remove the lock from \u{201C}\(item.title)\u{201D}. It will be stored unencrypted on this device again.",
                    actionTitle: "Remove Lock") { _ in
                        Task {
                            if let message = await store.removeLock(item) { store.errorMessage = message }
                        }
                    }
            },
            drop: { paths, folder in drop(paths, into: folder) },
            importFiles: LibraryFinder.isOn ? { urls, folder in
                // Finder files dropped on a folder (`LibraryStore.importDropped`).
                Task { await store.importDropped(urls, in: folder) }
            } : nil,
            convertToWhiteboard: { item in
                WhiteboardConvert.ask(url: item.url, title: item.title, store: store, seam: seam)
            },
            // Every platform.
            editTags: { item in tagsItem = item },
            saveAsTemplate: { item in
                Task { await store.saveAsTemplate(item) }
            })
    }

    var body: some View {
        content(actions)
            .sheet(item: $moveRequest) { request in
                MoveSheet(store: store, items: request.items, onConfirmed: { finished() })
            }
            .sheet(item: $tagsItem) { item in TagSheet(store: store, item: item) }
            .fullScreenCover(item: $editFolder) { item in
                EditFolderSheet(store: store, item: item)
            }
            .sheet(item: $lockRequest) { item in
                DocumentLockSheet(store: store, item: item)
            }
            .alert("Move to Trash", isPresented: Binding(get: { trashRequest != nil },
                                                         set: { if !$0 { trashRequest = nil } })) {
                Button("Cancel", role: .cancel) { trashRequest = nil }
                    .accessibilityIdentifier("trash.confirm.cancel")
                Button("Trash", role: .destructive) {
                    if let items = trashRequest {
                        finished()
                        Task { await store.trash(items) }
                    }
                    trashRequest = nil
                }
                .accessibilityIdentifier("trash.confirm")
            } message: {
                Text(TrashWording.message(for: trashRequest ?? []))
            }
    }

    /// Items dropped on a folder cell move into it. Paths come from `draggable`, so anything not in
    /// the library (text dragged in from another app) is ignored.
    private func drop(_ paths: [String], into folder: String) -> Bool {
        let moving = paths.compactMap { store.item(at: $0) }.filter {
            LibraryMoveRules.canMove(itemPath: $0.entry.relativePath, isFolder: $0.isFolder, into: folder)
        }
        guard !moving.isEmpty else { return false }
        Task { await store.move(moving, to: folder) }
        return true
    }
}

struct MoveRequest: Identifiable {
    let id = UUID()
    let items: [LibraryItem]
}

/// The Move to Trash alert, plus when the Trash Bin empties itself: Nib keeps
/// trashed items for `TrashPolicy.retentionDays` days.
enum TrashWording {
    static func message(for items: [LibraryItem]) -> String {
        let what: String
        if items.count == 1 {
            what = items[0].isFolder ? "This folder and everything in it" : "This document"
        } else {
            what = "These \(items.count) items"
        }
        return "\(what) will be moved into the Trash Bin. Items in the Trash Bin are deleted after \(TrashPolicy.retentionDays) days."
    }
}

/// The document options popover: 320 wide, the name in a
/// 288 x 40 editable field 19 pt above the rows (rename in place), then rows 288 x 54: the icon
/// centred 28 pt in, 15 pt labels from 53.5 pt, hairlines from 52 pt, 20 pt under the rows;
/// `Move to Trash` in red. Opened from the title chevron. Rows: Duplicate, Move, (Convert to
/// Whiteboard: comes with whiteboards), Open in New Window, Export, (Share Link to Collaborate:
/// cloud-only), Add Lock, Move to Trash.
struct DocumentMenuButton<Label: View>: View {
    let item: LibraryItem
    let actions: ItemActions
    let arrowEdge: Edge
    /// Where the popover's arrow points, in the label's coordinates (the grid passes the
    /// cover's rect); nil: the label itself.
    var anchor: CGRect?
    @ViewBuilder var label: () -> Label
    @State private var shows = false
    /// The Mac's library page: Rename edits the name in place instead of opening the popover.
    @Environment(LibraryPointerState.self) private var pointer: LibraryPointerState?

    init(item: LibraryItem, actions: ItemActions, arrowEdge: Edge, anchor: CGRect? = nil,
         @ViewBuilder label: @escaping () -> Label) {
        self.item = item
        self.actions = actions
        self.arrowEdge = arrowEdge
        self.anchor = anchor
        self.label = label
    }

    /// The label's left and right edges in the window, to pick the side the menu opens on (only the
    /// x span: vertical scrolling does not update it).
    @State private var spanInWindow: ClosedRange<CGFloat> = 0...0

    /// A tile too close to the window's right edge opens its menu to the left of the
    /// cover; with no room on its side the system put the menu over the tile and the top toolbar.
    private var edge: Edge {
        guard arrowEdge == .leading, spanInWindow.upperBound > 0 else { return arrowEdge }
        let windowWidth = DisplayPixel.frontWindowWidth
        let coverRight = anchor.map { spanInWindow.lowerBound + $0.maxX } ?? spanInWindow.upperBound
        return windowWidth - coverRight < DocumentMenu.width + 24 ? .trailing : .leading
    }

    var body: some View {
        trigger
            .onGeometryChange(for: ClosedRange<CGFloat>.self) { proxy in
                let f = proxy.frame(in: .global)
                return f.minX...max(f.minX, f.maxX)
            } action: { spanInWindow = $0 }
            .modifier(DebugMenuOpener(title: item.title, shows: $shows))
            .popover(isPresented: $shows, attachmentAnchor: anchor.map { .rect(.rect($0)) } ?? .rect(.bounds),
                     arrowEdge: edge) {
                DocumentMenu(item: item, actions: actions) { shows = false }
                    .presentationCompactAdaptation(.popover)
            }
    }

    /// The iPad: a button that opens the popover. The Mac (pointer first): a native menu with the same actions, and
    /// Rename, which opens the popover with its name field.
    @ViewBuilder private var trigger: some View {
        if PointerMenu.isOn {
            // The Mac: the app's own menu, the popover's rows and icons at pointer size.
            PointerMenuButton(id: "library.item", items: {
                DocumentMenuItems.pointerItems(item: item, actions: actions, rename: {
                    if let pointer { pointer.startRename(item) } else { shows = true }
                })
            }) {
                label()
            }
            .buttonStyle(.plain)
            .help("Options for \(item.title)")
        } else if InputStyleMode.isPointerFirst {
            Menu {
                DocumentMenuItems(item: item, actions: actions, rename: {
                    if let pointer { pointer.startRename(item) } else { shows = true }
                })
            } label: {
                label()
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .help("Options for \(item.title)")
        } else {
            Button(action: { shows = true }, label: label)
                .buttonStyle(.plain)
        }
    }
}

/// The document menu's actions as menu items (the Mac's title menu and right-click menu): the same rows, icons and
/// order as the iPad's popover, at native menu size. `rename` adds Rename first.
struct DocumentMenuItems: View {
    let item: LibraryItem
    let actions: ItemActions
    var rename: (() -> Void)?

    /// The same rows for the app's own Mac menu (`PointerMenu`): Rename first when given, the destructive row last
    /// after a separator, the popover's icons.
    @MainActor
    static func pointerItems(item: LibraryItem, actions: ItemActions, rename: (() -> Void)?) -> [PointerMenuItem] {
        var out: [PointerMenuItem] = []
        if let rename {
            out.append(.action("Rename", icon: "pencil", id: "item.rename", rename))
            out.append(.separator)
        }
        for row in DocumentMenu.rows(item: item, actions: actions) {
            if row.destructive, !out.isEmpty, !out.last!.isSeparator { out.append(.separator) }
            out.append(.action(row.title, icon: row.symbol, destructive: row.destructive, enabled: row.enabled,
                               id: "item.\(row.id)", row.action))
        }
        return out
    }

    /// The Mac's menu for several selected items: the actions that take them all, as the select mode's bar has.
    @MainActor
    static func pointerItems(items: [LibraryItem], actions: ItemActions) -> [PointerMenuItem] {
        var out: [PointerMenuItem] = [.header("\(items.count) Items")]
        if items.contains(where: \.isNotebook) {
            out.append(.action("Duplicate", icon: "duplicate", id: "items.duplicate") { actions.duplicate(items) })
        }
        out.append(.action("Move to Folder", icon: "move", id: "items.move") { actions.move(items) })
        if items.contains(where: \.isNotebook) {
            out.append(.action("Send a Copy", icon: "square.and.arrow.up", id: "items.export") { actions.export(items) })
        }
        out.append(.separator)
        out.append(.action("Move to Trash", icon: "trash", destructive: true, id: "items.trash") { actions.trash(items) })
        return out
    }

    var body: some View {
        if let rename {
            Button { rename() } label: { Label { Text("Rename") } icon: { Image(systemName: "pencil") } }
            Divider()
        }
        let rows = DocumentMenu.rows(item: item, actions: actions)
        ForEach(rows) { row in
            if row.destructive { Divider() }
            Button(role: row.destructive ? .destructive : nil) { row.action() } label: {
                Label { Text(row.title) } icon: { Image(nib: row.symbol) }
            }
            .disabled(!row.enabled)
        }
    }
}

extension View {
    /// The Mac (pointer first): a right-click menu with the item's actions, where the iPad has the title's popover;
    /// on a library page it starts with Rename (in place). The iPad and iPhone are unchanged.
    @ViewBuilder func pointerItemMenu(item: LibraryItem, actions: ItemActions, enabled: Bool) -> some View {
        if InputStyleMode.isPointerFirst && enabled {
            modifier(PointerItemMenu(item: item, actions: actions))
        } else {
            self
        }
    }
}

private struct PointerItemMenu: ViewModifier {
    let item: LibraryItem
    let actions: ItemActions
    @Environment(LibraryPointerState.self) private var pointer: LibraryPointerState?

    func body(content: Content) -> some View {
        if PointerMenu.isOn {
            content.pointerContextMenu(id: "library.item") {
                // Finder: a right-click on one of several selected items acts on all of them.
                if MacLibraryTree.isOn, let pointer, pointer.selected.count > 1, pointer.selected.contains(item.id) {
                    let picked = pointer.selectedItems(in: pointer.order)
                    if picked.count > 1 { return DocumentMenuItems.pointerItems(items: picked, actions: actions) }
                }
                return DocumentMenuItems.pointerItems(item: item, actions: actions, rename: pointer.map { pointer in { pointer.startRename(item) } })
            }
        } else {
            content.contextMenu {
                DocumentMenuItems(item: item, actions: actions, rename: pointer.map { pointer in { pointer.startRename(item) } })
            }
        }
    }
}

struct DocumentMenu: View {
    let item: LibraryItem
    let actions: ItemActions
    let close: () -> Void
    @State private var name: String
    @State private var editing = false
    @State private var focusName = false
    /// The action to run once the popover is gone (a sheet or alert cannot come up while it closes).
    @State private var pending: (() -> Void)?
    /// The name last sent to `renameTo` (the item value is stale until the library reloads).
    @State private var committed: String?

    init(item: LibraryItem, actions: ItemActions, close: @escaping () -> Void) {
        self.item = item
        self.actions = actions
        self.close = close
        _name = State(initialValue: item.title)
    }

    static let width: CGFloat = 320
    static let rowWidth: CGFloat = 288

    /// Dark: popover #1A1D1E, name field #2F3233, rows card
    /// #2C2C2E, 1 pt hairlines #403F43 on a 54 pt pitch (53 pt rows). Light keeps the system greys.
    static let panelColor = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 26 / 255, green: 29 / 255, blue: 30 / 255, alpha: 1) : .secondarySystemBackground })
    static let fieldColor = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 47 / 255, green: 50 / 255, blue: 51 / 255, alpha: 1) : .tertiarySystemBackground })
    static let cardColor = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 44 / 255, green: 44 / 255, blue: 46 / 255, alpha: 1) : .tertiarySystemBackground })
    static let hairline = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 64 / 255, green: 63 / 255, blue: 67 / 255, alpha: 1) : .separator })

    /// The iPadOS 26 popover draws its bubble 3.5 pt inside the
    /// hosted content at the top and at the bottom, so the field sat 16 pt under the bubble's top and
    /// the rows 17 pt above its bottom (meant: 19.5 and 20). The content carries that overhang.
    static let bubbleOverhang: CGFloat = 3.5

    /// The menu's full height: field block, rows on a 54 pt pitch, bottom gap.
    private var contentHeight: CGFloat {
        let n = CGFloat(rows.count)
        return 19.5 + 39.5 + 19.5 + n * 53 + max(0, n - 1) + 20.5 + 2 * Self.bubbleOverhang
    }

    var body: some View {
        // When the keyboard comes up for the name, iPadOS shortens the
        // popover. A fixed-height menu was then centred by the presentation and its name field
        // slid under the popover's top edge; in a scroll view with the full height as its ideal
        // height, the shortened popover keeps the field at its top and the keyboard covers the
        // lower rows.
        ScrollView(.vertical) {
            menuContent
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .frame(width: Self.width)
        .frame(idealHeight: contentHeight)
        .presentationBackground(Self.panelColor)
        .onDisappear {
            commitName()
            if let pending {
                self.pending = nil
                pending()
            }
        }
    }

    private var menuContent: some View {
        VStack(spacing: 0) {
            // Tapping the name focuses it with a clear button at the right.
            HStack(spacing: 8) {
                // No suggestion bar, the plain return key.
                LibraryTextField(text: $name, focused: $focusName, placeholder: "Name", identifier: "docmenu.name",
                                 font: .systemFont(ofSize: 17, weight: .semibold),
                                 onEditing: { editing = $0 }, onSubmit: commitName)
                    .frame(height: 22)
                    .accessibilityLabel("Name")
                if editing && !name.isEmpty {
                    Button { name = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 17, weight: .light))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear text")
                    .accessibilityIdentifier("docmenu.name.clear")
                }
            }
                .padding(.horizontal, 16)
                .frame(width: Self.rowWidth, height: 39.5)
                .background(RoundedRectangle(cornerRadius: 20).fill(Self.fieldColor))
                .padding(.top, 19.5 + Self.bubbleOverhang)
                .padding(.bottom, 19.5)

            VStack(spacing: 0) {
                let rows = rows
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Self.hairline.frame(height: 1).padding(.leading, 52) }
                    Button {
                        run(row.action, presents: row.presents, place: "docmenu.\(row.id)")
                    } label: {
                        // 22 x 22 pt glyphs 17 pt in, labels 53 pt in (19 pt drew
                        // 18.5 pt glyphs; the label sat at 54.5).
                        HStack(spacing: 12.5) {
                            Image(nib: row.symbol)
                                .font(.system(size: 22.5))
                                .frame(width: 24, height: 24)
                            Text(row.title).font(.system(size: 15))
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(row.destructive ? Color.red : (row.enabled ? Color.primary : Color.secondary))
                        .padding(.horizontal, 16)
                        .frame(width: Self.rowWidth, height: 53)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!row.enabled)
                    .accessibilityIdentifier("docmenu.\(row.id)")
                }
            }
            .frame(width: Self.rowWidth)
            // The rows card's corner measures 28 pt with this radius (24 measured 26).
            .background(RoundedRectangle(cornerRadius: 26).fill(Self.cardColor))
            .padding(.bottom, 20.5 + Self.bubbleOverhang)
        }
        .frame(width: Self.width)
    }

    struct Row: Identifiable {
        let id: String
        let title: String
        let symbol: String
        var destructive = false
        var enabled = true
        /// The action brings up a sheet, an alert or a picker: it waits until the popover is gone.
        var presents = true
        let action: () -> Void
    }

    private var rows: [Row] { Self.rows(item: item, actions: actions) }

    /// The item's actions, for the popover and for the Mac's menus (`DocumentMenuItems`).
    static func rows(item: LibraryItem, actions: ItemActions) -> [Row] {
        var rows: [Row] = []
        if item.isNotebook {
            // Duplicate presents nothing unless the notebook must be unlocked first: it starts with the tap.
            rows.append(Row(id: "duplicate", title: "Duplicate", symbol: "duplicate",
                            presents: PackageFiles.needsUnlock(item.url)) {
                actions.duplicate([item])
            })
        }
        if item.isFolder {
            rows.append(Row(id: "edit", title: "Edit", symbol: "paintpalette") { actions.editFolder(item) })
        }
        rows.append(Row(id: "move", title: "Move to Folder", symbol: "move") { actions.move([item]) })
        // Documents and Markdown notes (a package whose manifest was not read has no id to keep tags under).
        if let editTags = actions.editTags, item.isNotebook, item.entry.isMarkdown || item.notebookID != nil {
            rows.append(Row(id: "tags", title: "Tags\u{2026}", symbol: "number") { editTags(item) })
        }
        let kind = item.isNotebook ? DocumentKind.of(package: item.url) : .notebook
        if item.isNotebook, let convert = actions.convertToWhiteboard, kind == .notebook {
            rows.append(Row(id: "convertToWhiteboard", title: "Convert to Whiteboard",
                            symbol: "rectangle.on.rectangle.angled") { convert(item) })
        }
        if item.isNotebook {
            if let openInNewWindow = actions.openInNewWindow {
                rows.append(Row(id: "newWindow", title: "Open in New Window", symbol: "macwindow.badge.plus") {
                    openInNewWindow(item)
                })
            }
            rows.append(Row(id: "export", title: "Send a Copy", symbol: "square.and.arrow.up") { actions.export([item]) })
            // A Markdown Note or an unlocked Document can become a template.
            if let save = actions.saveAsTemplate,
               item.entry.isMarkdown || (kind == .textDocument && !PackageFiles.isLocked(item.url)) {
                rows.append(Row(id: "saveAsTemplate", title: "Save as Template", symbol: "doc.badge.plus",
                                presents: false) { save(item) })
            }
            if item.entry.isMarkdown {
                // A plain file has no lock: it stays readable by any app.
            } else if item.info?.locked == true {
                rows.append(Row(id: "lock", title: "Remove Lock", symbol: "lock.open") { actions.removeLock(item) })
            } else {
                rows.append(Row(id: "lock", title: "Lock", symbol: "lock") { actions.lock(item) })
            }
        }
        rows.append(Row(id: "trash", title: "Move to Trash", symbol: "trash", destructive: true) {
            actions.trash([item])
        })
        return rows
    }

    /// Closes the popover, then runs the action (its sheet or alert needs the popover gone). An action that presents
    /// nothing runs in the same turn as the tap while the popover closes (act before dismiss); DEBUG
    /// `-NibActAfterDismiss` makes it wait for the close again, for paired numbers.
    private func run(_ action: @escaping () -> Void, presents: Bool, place: String) {
        guard pending == nil else { return }
        commitName()
        ActTiming.tap(place)
        if !presents, !ActTiming.oldLogic {
            ActTiming.acted(place)
            action()
            pending = {}
        } else {
            pending = {
                ActTiming.acted(place)
                action()
            }
        }
        close()
    }

    private func commitName() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != (committed ?? item.title) else { return }
        committed = trimmed
        actions.renameTo(item, trimmed)
        name = trimmed
    }
}

/// DEBUG scenes (`-NibDocumentMenu <title>`): opens that item's menu after the grid settled. Adds
/// nothing to a cell unless the launch asked for it.
private struct DebugMenuOpener: ViewModifier {
    let title: String
    @Binding var shows: Bool

    func body(content: Content) -> some View {
        if DebugScene.wantsDocumentMenu {
            content.task {
                guard DebugScene.takeDocumentMenu(title) else { return }
                try? await Task.sleep(for: .milliseconds(600))
                shows = true
            }
        } else {
            content
        }
    }
}
