import SwiftUI
import NibFormat

/// The folder name field: a plain UIKit field so the keyboard has no suggestion or shortcut bar over
/// the colour rows, no autocorrection, no automatic capitals.
/// It takes the keyboard when the sheet opens.
struct FolderNameField: UIViewRepresentable {
    @Binding var text: String
    let onDone: () -> Void

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        // The placeholder reaches 4.5:1 on the name pill (system placeholder was 1.67:1 light,
        // 3.23:1 dark): #636366 light (4.68:1), #ACACB2 dark (5.11:1 on the #39393A pill).
        field.attributedPlaceholder = NSAttributedString(string: "Untitled", attributes: [.foregroundColor: UIColor { t in
            t.userInterfaceStyle == .dark
                ? UIColor(red: 0xAC / 255, green: 0xAC / 255, blue: 0xB2 / 255, alpha: 1)
                : UIColor(red: 0x63 / 255, green: 0x63 / 255, blue: 0x66 / 255, alpha: 1)
        }])
        field.font = .systemFont(ofSize: 26)
        field.tintColor = NibPalette.accent // Violet cursor, not system blue
        field.textAlignment = .center
        field.returnKeyType = .done
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.autocapitalizationType = .none
        field.smartInsertDeleteType = .no
        field.inlinePredictionType = .no
        field.inputAssistantItem.leadingBarButtonGroups = []
        field.inputAssistantItem.trailingBarButtonGroups = []
        field.accessibilityIdentifier = "newFolder.name"
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.text = text
        DispatchQueue.main.async { field.becomeFirstResponder() }
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        if field.text != text { field.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: FolderNameField
        init(_ parent: FolderNameField) { self.parent = parent }

        @objc func changed(_ field: UITextField) { parent.text = field.text ?? "" }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            parent.onDone()
            return false
        }
    }
}

/// The folder editor page: round Cancel and Done, a large folder preview, a centred name pill,
/// `Color` | `Icon`, and the 9 x 2 colour palette. Used for New Folder and for editing a folder.
struct FolderEditor: View {
    let title: String
    @Binding var name: String
    @Binding var color: RGBA
    @Binding var icon: String?
    let onCancel: () -> Void
    let onDone: () -> Void

    /// The library shows through dark and restrained; the bare
    /// ultra thin material let bright covers through as large white and red blocks.
    static var backdrop: some View { FolderBackdrop() }

    enum Tab: String, Hashable { case color, icon }
    @State private var tab: Tab = .color
    /// The keyboard leaves little room (landscape): a smaller preview.
    @State private var compact = false
    private static let paletteID = "folder.palette"

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                HStack {
                    SheetCircleButton(kind: .cancel, identifier: "newFolder.cancel", action: onCancel)
                    Spacer()
                    SheetCircleButton(kind: .confirm, identifier: "newFolder.create", action: onDone)
                        .accessibilityLabel(title == "New Folder" ? "Create" : "Done")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 54)

            ScrollViewReader { scroller in
            ScrollView {
                VStack(spacing: 0) {
                    FolderGlyph(rgba: color, icon: icon)
                        .frame(width: compact ? 112 : 180, height: compact ? 96 : 154)
                        .padding(.top, compact ? 6 : 13)
                        .animation(NibMotion.curve(NibMotion.control), value: color)
                    FolderNameField(text: $name, onDone: onDone)
                        .padding(.horizontal, 16)
                        .frame(maxWidth: 848, minHeight: 31)
                        .background(Capsule().fill(Color(.tertiarySystemFill)))
                        .padding(.horizontal, 24)
                        .padding(.top, compact ? 20 : 43)
                        .accessibilityIdentifier("newFolder.name")
                    Picker("Style", selection: $tab) {
                        Text("Color").tag(Tab.color)
                        Text("Icon").tag(Tab.icon)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 358)
                    .padding(.top, 15)
                    .accessibilityIdentifier("newFolder.tab")
                    Group {
                        if tab == .color {
                            FolderPalette(selection: $color)
                        } else {
                            FolderIconGrid(selection: $icon)
                        }
                    }
                    .padding(.top, 6)
                    .id(Self.paletteID)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            // In landscape the keyboard covered the second swatch row, with the
            // selected colour. When the keyboard leaves less than 560 pt above it, the preview shrinks
            // (180 x 154 to 112 x 96) so the name, the tabs and both swatch rows fit above it; the page
            // also scrolls the palette into view if it is still covered (larger Text Size).
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                let short = end.height > 0 && end.minY < 560
                if short != compact { withAnimation(NibMotion.curve(NibMotion.panel)) { compact = short } }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                if compact { withAnimation(NibMotion.curve(NibMotion.panel)) { compact = false } }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                withAnimation(NibMotion.curve(NibMotion.panel)) { scroller.scrollTo(Self.paletteID, anchor: .bottom) }
            }
            }
        }
    }
}

/// The folder editor's backdrop. Dark: the library under a 60% black veil. Light mode had the
/// same dark veil under dark text ("Custom Color" 1.43:1, the name field 1.21:1); it now takes a light veil of the
/// grouped background, so the sheet's light text colours sit on a light surface.
private struct FolderBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            if scheme == .dark {
                Color.black.opacity(0.6)
            } else {
                Color(uiColor: .systemGroupedBackground).opacity(0.88)
            }
        }
        .ignoresSafeArea()
    }
}

/// Folder colours: a dark row and a light row of nine, a ring and check on the selected one, and the
/// system colour picker for anything else.
struct FolderPalette: View {
    @Binding var selection: RGBA
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            ForEach([LibraryPalette.folderDark, LibraryPalette.folderLight], id: \.first?.id) { row in
                HStack(spacing: 0) {
                    ForEach(row) { s in swatch(s) }
                }
            }
            ColorPicker(selection: Binding(get: { Color(rgba: selection) }, set: { c in
                if let rgba = RGBA(color: c) { selection = rgba }
            }), supportsOpacity: false) {
                Text("Custom Color").font(.system(size: 15)).foregroundStyle(Color.nibSecondaryText)
            }
            .frame(width: 220)
            .padding(.top, 12)
            .accessibilityIdentifier("newFolder.customColor")
        }
    }

    private func swatch(_ s: LibraryPalette.Swatch) -> some View {
        let selected = s.rgba == selection
        return Button { selection = s.rgba } label: {
            ZStack {
                // 22 pt swatches on the same 38 pt pitch (were 30).
                // On the light backdrop the light row vanished (white 1.13:1, most under 2.3:1), so in
                // light mode every light-row swatch gets one neutral #8A8A8E edge (3:1). The selection ring is #636366 in
                // light (5.4:1; was 2.42:1) so it stays distinct from that edge; dark keeps its edges and ring colours.
                let lightRow = LibraryPalette.folderLight.contains { $0.id == s.id }
                let edged = scheme == .light && lightRow
                Circle().fill(Color(rgba: s.rgba)).frame(width: 22, height: 22)
                    .overlay(Circle().strokeBorder(edged ? Color.nibDisclosure : Color.primary.opacity(0.12),
                                                   lineWidth: edged ? 1 : 0.5))
                if selected {
                    Circle().strokeBorder(scheme == .light ? Color(red: 0x63 / 255, green: 0x63 / 255, blue: 0x66 / 255)
                                                           : Color.primary.opacity(0.35), lineWidth: 2.5)
                        .frame(width: 29, height: 29)
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(s.rgba.luminance > 0.6 ? Color.black : Color.white)
                }
            }
            .frame(width: 38, height: 39)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -3)
        .accessibilityLabel(s.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("newFolder.color.\(s.id)")
    }
}

/// The Icon tab: a 7 x 3 grid of 50 pt glyphs, the last cell `None` (the
/// default), and a field for any emoji.
struct FolderIconGrid: View {
    @Binding var selection: String?
    @State private var emoji = ""

    var body: some View {
        VStack(spacing: 14) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(50), spacing: 0), count: 7), spacing: 0) {
                ForEach(FolderIcon.symbols, id: \.self) { name in
                    cell(selected: selection == name, label: name) {
                        Image(systemName: name).font(.system(size: 20)).foregroundStyle(Color.primary)
                    } action: { selection = name }
                }
                cell(selected: selection == nil, label: "None") {
                    Image(systemName: "slash.circle").font(.system(size: 20)).foregroundStyle(Color.red)
                } action: { selection = nil }
            }
            .frame(width: 350)
            HStack(spacing: 10) {
                Text("Emoji").foregroundStyle(.secondary)
                TextField("Any emoji", text: $emoji)
                    .tint(Color.nibAccent)
                    .multilineTextAlignment(.center)
                    .frame(width: 80)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(.tertiarySystemFill)))
                    .accessibilityIdentifier("newFolder.emoji")
                    .onChange(of: emoji) { _, new in
                        // Keep only the last character typed; take it when it is an emoji.
                        if let last = new.last.map(String.init), last != new { emoji = last; return }
                        if FolderIcon.isEmoji(new) { selection = new }
                    }
            }
            .font(.system(size: 15))
        }
        .onAppear { if let s = selection, !FolderIcon.isSymbol(s) { emoji = s } }
        .accessibilityIdentifier("newFolder.icons")
    }

    private func cell<Glyph: View>(selected: Bool, label: String, @ViewBuilder glyph: () -> Glyph,
                                   action: @escaping () -> Void) -> some View {
        Button(action: action) {
            glyph()
                .frame(width: 50, height: 50)
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 10).strokeBorder(Color.nibAccent, lineWidth: 2)
                            .frame(width: 46, height: 46)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Self.spoken(label))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("newFolder.icon.\(label)")
    }

    /// VoiceOver names for the symbols.
    static func spoken(_ symbol: String) -> String {
        switch symbol {
        case "apple.logo": "Apple"
        case "plusminus.circle": "Calculator"
        case "chart.bar": "Bar Chart"
        case "chevron.left.forwardslash.chevron.right": "Code"
        case "gearshape": "Settings"
        case "building.2": "Building"
        case "flask": "Beaker"
        case "graduationcap": "Graduation"
        case "scalemass": "Scales"
        case "music.note": "Music Note"
        case "moon.stars": "Moon and Stars"
        case "doc": "File"
        case "face.smiling": "Smile"
        case "safari": "Compass"
        default: symbol.prefix(1).uppercased() + symbol.dropFirst()
        }
    }
}

/// New folder: name and colour, created in `folder`.
struct NewFolderSheet: View {
    let store: LibraryStore
    let folder: String
    var onCreated: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var color = LibraryPalette.defaultFolder
    @State private var icon: String?

    var body: some View {
        FolderEditor(title: "New Folder", name: $name, color: $color, icon: $icon, onCancel: { dismiss() }, onDone: create)
            .presentationBackground { FolderEditor.backdrop }
            .presentationSizing(.page)
    }

    /// The page goes at once and the folder is made behind it, so its tile fades in on the library as the page leaves
    /// (it used to be listed under the page, which then went away).
    private func create() {
        let name = self.name
        let rgba = color, icon = self.icon
        let store = store, folder = folder, onCreated = onCreated
        dismiss()
        Task {
            await store.createFolder(name: name, color: rgba, icon: icon, in: folder)
            onCreated()
        }
    }
}

/// Edit a folder's name and colour later. The folder menu presents it.
struct EditFolderSheet: View {
    let store: LibraryStore
    let item: LibraryItem

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var color: RGBA
    @State private var icon: String?
    private let originalIcon: String?

    init(store: LibraryStore, item: LibraryItem) {
        self.store = store
        self.item = item
        _name = State(initialValue: item.title)
        _color = State(initialValue: item.folderColor ?? LibraryPalette.defaultFolder)
        originalIcon = FolderIcon.read(item.url)
        _icon = State(initialValue: originalIcon)
    }

    var body: some View {
        FolderEditor(title: "Edit Folder", name: $name, color: $color, icon: $icon, onCancel: { dismiss() }, onDone: save)
            .presentationBackground { FolderEditor.backdrop }
            .presentationSizing(.page)
    }

    private func save() {
        let item = self.item, name = self.name, color = self.color, icon = self.icon
        Task {
            if color != (item.folderColor ?? LibraryPalette.defaultFolder) {
                await store.setFolderColor(item, to: color)
            }
            if icon != originalIcon { await store.setFolderIcon(item, to: icon) }
            if name.trimmingCharacters(in: .whitespacesAndNewlines) != item.title {
                // Rename last: it changes the folder's URL.
                await store.rename(item, to: name)
            }
            dismiss()
        }
    }
}

/// Move items: the `Select a Location` sheet. Round close button,
/// title, a filter and sort menu and a New Folder button; a header with what moves and where it is;
/// search; the folder's contents. A tap on a folder row opens it (every folder row
/// has the chevron), and the full-width button at the bottom
/// moves the items into the folder on screen. The library then offers Undo (`LibraryStore.lastMove`).
/// Documents are listed (dimmed) when the filter shows them; they are not destinations. Folders
/// cannot move into themselves or below themselves.
struct MoveSheet: View {
    let store: LibraryStore
    let items: [LibraryItem]
    /// Runs at the Move tap, as the sheet goes (the library ends select mode here, as Trash and Duplicate do).
    var onConfirmed: () -> Void = {}
    /// Runs once the move went through.
    var onMoved: () -> Void = {}

    enum Show: String, CaseIterable, Identifiable {
        // Nib's words; the sort
        // names match the library's view menu ("Date Edited", "Kind").
        case all = "All Items", folders = "Folders"
        var id: String { rawValue }
    }
    enum Order: String, CaseIterable, Identifiable {
        case date = "Date Edited", name = "Name", type = "Kind"
        var id: String { rawValue }
    }

    /// Show and Sort: the iPad's system menu; on the Mac the app's own menu (`PointerMenu`), choices checked.
    @ViewBuilder private var filterMenu: some View {
        if PointerMenu.isOn {
            PointerMenuButton(id: "move.filter", items: {
                PointerMenuItem.sections([
                    ("Show", Show.allCases.map { s in
                        .action(s.rawValue, icon: s == .all ? "square.grid.2x2" : "folder", checked: s == show,
                                id: "move.show.\(s.id)") { show = s }
                    }),
                    ("Sort", Order.allCases.map { o in
                        .action(o.rawValue, icon: o == .name ? "textformat" : o == .type ? "doc" : "calendar",
                                checked: o == order, id: "move.sort.\(o.id)") { order = o }
                    }),
                ])
            }) {
                // Toolbar items draw nothing for a custom symbol named by `Image(_:)`.
                Image(barIcon: "line.3.horizontal.decrease")
            }
        } else {
            Menu {
                Picker("Show", selection: $show) {
                    ForEach(Show.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Sort", selection: $order) {
                    ForEach(Order.allCases) { Text($0.rawValue).tag($0) }
                }
            } label: {
                Image(barIcon: "line.3.horizontal.decrease")
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var searchFocus = false
    @State private var show: Show = .all
    @State private var order: Order = .name
    @State private var path: [String] = []
    @State private var newFolderIn: String?
    @State private var moving = false
    /// The Mac: the folder row the arrow keys are on, per page (folder path to row path).
    @State private var keyRow: [String: String] = [:]

    var movingFolders: [String] { items.filter(\.isFolder).map(\.entry.relativePath) }

    /// The folder all items already live in, if they share one.
    var currentParent: String? {
        let parents = Set(items.map(\.entry.parentPath))
        return parents.count == 1 ? parents.first : nil
    }

    func allowed(_ folder: String) -> Bool {
        !movingFolders.contains { m in folder == m || folder.hasPrefix(m + "/") }
    }

    /// The rows inside `folder` ("" is Documents), or every match when searching.
    func rows(in folder: String) -> [LibraryItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        var list = store.items.filter { item in
            if !q.isEmpty { return item.title.localizedStandardContains(q) }
            return item.entry.parentPath == folder
        }
        if show == .folders { list = list.filter(\.isFolder) }
        list.removeAll { item in items.contains { $0.id == item.id } }
        switch order {
        case .date: list.sort { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
        case .name: list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .type: list.sort { ($0.isFolder ? 0 : 1, $0.title.lowercased()) < ($1.isFolder ? 0 : 1, $1.title.lowercased()) }
        }
        return list
    }

    var body: some View {
        NavigationStack(path: $path) {
            page(folder: "")
                .navigationDestination(for: String.self) { folder in page(folder: folder) }
        }
        .sheet(item: Binding(get: { newFolderIn.map(FolderTarget.init) }, set: { newFolderIn = $0?.path })) { t in
            NewFolderSheet(store: store, folder: t.path)
        }
        .presentationSizing(.form)
    }

    /// The Mac, from the search field (it keeps the keyboard, so typing filters): Up and Down move along the folders,
    /// Command-Down opens the one marked, Command-Up goes back a folder; Return (the field's submit) moves into the
    /// folder shown.
    private func listKey(_ input: String, command: Bool) {
        let folder = path.last ?? ""
        let folders = rows(in: folder).filter { $0.isFolder && allowed($0.entry.relativePath) }.map(\.entry.relativePath)
        let at = keyRow[folder].flatMap { folders.firstIndex(of: $0) }
        switch (input, command) {
        case (UIKeyCommand.inputDownArrow, false), (UIKeyCommand.inputUpArrow, false):
            guard !folders.isEmpty else { return }
            let step = input == UIKeyCommand.inputDownArrow ? 1 : -1
            let next = at.map { min(max(0, $0 + step), folders.count - 1) } ?? (step > 0 ? 0 : folders.count - 1)
            keyRow[folder] = folders[next]
        case (UIKeyCommand.inputDownArrow, true):
            guard let at else { return }
            query = ""
            path.append(folders[at])
        case (UIKeyCommand.inputUpArrow, true):
            if !path.isEmpty { path.removeLast() }
        case ("\r", _):
            move(to: folder)
        default: break
        }
    }

    private struct FolderTarget: Identifiable {
        let path: String
        var id: String { path }
    }

    private func title(of folder: String) -> String {
        folder.isEmpty ? "Documents" : (folder.split(separator: "/").last.map(String.init) ?? folder)
    }

    /// What moves (cover, title, where it is now), 12 pt under the bar.
    private var header: some View {
        HStack(spacing: 16) {
            Group {
                if let first = items.first, first.isFolder {
                    FolderGlyph(rgba: first.folderColor)
                } else if let first = items.first {
                    NotebookCover(title: first.title, info: first.info, url: first.url, showsTitle: false)
                }
            }
            .frame(width: 44, height: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(items.count == 1 ? items[0].title : "\(items.count) items")
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                Text(title(of: currentParent ?? ""))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 28)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("move.header")
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            LibraryTextField(text: $query, focused: $searchFocus, identifier: "move.search",
                             onSubmit: { if InputStyleMode.isPointerFirst { listKey("\r", command: false) } },
                             onListKey: InputStyleMode.isPointerFirst ? { listKey($0, command: $1) } : nil)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Capsule().fill(Color(.tertiarySystemFill)))
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }

    private func page(folder: String) -> some View {
        let list = rows(in: folder)
        return VStack(spacing: 0) {
            if folder.isEmpty { header }
            searchField
            ScrollViewReader { reader in
            List {
                ForEach(list) { item in
                    Group {
                        if item.isFolder {
                            folderRow(item, marked: keyRow[folder] == item.entry.relativePath)
                        } else {
                            HStack(spacing: 12) {
                                NotebookCover(title: item.title, info: item.info, url: item.url, showsTitle: false)
                                    .frame(width: 26, height: 32)
                                Text(item.title).lineLimit(1)
                            }
                            .foregroundStyle(.secondary)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    // Rows on a 44 pt pitch (the list's own insets made 62). Mac: a 34 pt
                    // pitch (26 Mac points, a Finder list row).
                    .listRowInsets(SettingsMac.isOn ? EdgeInsets(top: 1, leading: 14, bottom: 1, trailing: 14)
                                   : EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                }
                if list.isEmpty {
                    Group {
                        if query.isEmpty {
                            // Line and wash: a small folder with an arrow into it, above the text.
                            VStack(spacing: 10) {
                                InkStill("library-move-here", accessibilityLabel: "")
                                    .frame(width: 120, height: 100)
                                Text("No folders here. Move the items here or create a folder.")
                                    .multilineTextAlignment(.center)
                            }
                            .padding(.vertical, 12)
                        } else {
                            Text("No Results for \u{201C}\(query)\u{201D}")
                        }
                    }
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("move.empty")
                }
            }
            .contentMargins(.top, 8, for: .scrollContent)
            .environment(\.defaultMinListRowHeight, SettingsMac.isOn ? 34 : 44)
            .onChange(of: keyRow[folder]) { _, row in
                if let row, let id = list.first(where: { $0.entry.relativePath == row })?.id { reader.scrollTo(id) }
            }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { moveButton(to: folder) }
        // The Mac: each page's search field takes the keyboard (typing filters, the arrows walk the folders).
        .onAppear { if InputStyleMode.isPointerFirst { searchFocus = true } }
        .navigationTitle(folder.isEmpty ? "Choose a Folder" : title(of: folder))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if folder.isEmpty {
                ToolbarItem(placement: .cancellationAction) {
                    SheetBarCloseButton(identifier: "move.cancel") { dismiss() }
                        .macKeyboardShortcut(.cancelAction)
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                filterMenu
                .accessibilityLabel("Filter and Sort")
                .accessibilityIdentifier("move.filter")
                Button { newFolderIn = folder } label: {
                    Image(barIcon: "folder.badge.plus")
                }
                .accessibilityLabel("New Folder")
                .accessibilityIdentifier("move.newFolder")
            }
        }
    }

    /// A folder row opens the folder; it never moves anything by itself.
    private func folderRow(_ item: LibraryItem, marked: Bool = false) -> some View {
        let path = item.entry.relativePath
        let enabled = allowed(path)
        let here = currentParent == path
        return Button {
            guard enabled else { return }
            query = ""
            self.path.append(path)
        } label: {
            HStack(spacing: 12) {
                FolderGlyph(rgba: item.folderColor).frame(width: 30, height: 26)
                Text(item.title)
                    .foregroundStyle(enabled ? Color.primary : Color.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if here {
                    Image(systemName: "checkmark").fontWeight(.light).foregroundStyle(Color.nibAccent)
                        .accessibilityHidden(true)
                }
                if enabled {
                    Image(systemName: "chevron.right").fontWeight(.light).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: SettingsMac.isOn ? 26 : 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .settingsRowHover()
        // The Mac: the row the arrow keys are on, in the selection tint of the library's list rows.
        .background {
            if marked {
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.nibAccent.opacity(0.25))
                    .padding(.horizontal, -8).padding(.vertical, -2)
            }
        }
        .disabled(!enabled)
        .accessibilityLabel(here ? "\(item.title), current location" : item.title)
        .accessibilityHint(enabled ? "Opens the folder" : "")
        .accessibilityIdentifier("move.destination.\(path)")
    }

    /// Moves the items into `folder`, unless they are there already or a folder would land inside itself.
    private func move(to folder: String) {
        guard currentParent != folder, allowed(folder), !moving else { return }
        moving = true
        // The sheet goes at once and the move runs behind it, so the tiles leave the library in view
        // (they used to leave under the sheet, which then went away).
        let items = self.items, store = store, name = title(of: folder), onMoved = onMoved
        onConfirmed()
        dismiss()
        Task {
            await store.move(items, to: folder, name: name)
            onMoved()
        }
    }

    /// A full-width blue button pinned to the sheet's bottom. Disabled where the items
    /// already are, or while a moving folder would land inside itself.
    private func moveButton(to folder: String) -> some View {
        let here = currentParent == folder
        let enabled = !here && allowed(folder) && !moving
        return Button {
            guard enabled else { return }
            move(to: folder)
        } label: {
            // Mac: a default button of Mac size at the trailing edge, not a full-width bottom-sheet bar (Return).
            Text(here ? "Already in \(title(of: folder))" : "Move into \(title(of: folder))")
                .font(.system(size: 17, weight: SettingsMac.isOn ? .medium : .regular))
                .lineLimit(1)
                .foregroundStyle(.white)
                .padding(.horizontal, SettingsMac.isOn ? 18 : 0)
                .frame(maxWidth: SettingsMac.isOn ? nil : .infinity, minHeight: SettingsMac.isOn ? 34 : 50)
                .background(Capsule().fill(Color.nibAccent))
                .opacity(enabled ? 1 : 0.45)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        // Return on the page shown only: a page under it in the stack would take the key with its own button.
        .keyboardShortcut(SettingsMac.isOn && folder == (path.last ?? "") ? .defaultAction : nil)
        .frame(maxWidth: .infinity, alignment: SettingsMac.isOn ? .trailing : .center)
        .padding(.horizontal, SettingsMac.isOn ? 20 : 26)
        .padding(.top, SettingsMac.isOn ? 10 : 12)
        .padding(.bottom, SettingsMac.isOn ? 14 : 12)
        .background(.bar)
        .accessibilityIdentifier("move.confirm")
    }
}

