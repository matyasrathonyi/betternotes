import SwiftUI
import NibEditing
import NibTextLayout

/// Settings > Editor: every setting of the notebook editor, the More
/// menu's old Editor Settings included. All app wide except This Notebook,
/// which shows only when Settings was opened from an open notebook (its lock). The editor reads every value from
/// `EditorPreferences`, `AlignObjectsSetting` and `CommentMarks`.
struct DocumentEditingSettingsView: View {
    /// The library, for `Convert Bookmarks to Outline Items` (nil hides that section).
    var store: LibraryStore? = nil
    /// The open notebook's lock (nil hides This Notebook).
    var notebookLock: NotebookLockControl? = nil
    /// Opens scrolled to the Bookmarks section (showcase scene).
    var scrolledToBookmarks = false
    @State private var model = PreferencesModel.shared
    @State private var alignObjects = AlignObjectsSetting.load()
    @State private var showResolved = CommentMarks.showResolved
    @State private var markdownTyping = TextDocumentViewController.markdownTypingOn
    @State private var webImages = MarkdownImageLoader.webImagesOn
    @State private var markdownTextSize = MarkdownZoom.level
    @State private var documentTextSize = TextDocTextSize.level(.document)
    @State private var hybridTextSize = TextDocTextSize.level(.hybrid)
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var markdownFont = MarkdownZoom.font
    @State private var documentFont = TextDocFont.family

    var body: some View {
        ScrollViewReader { proxy in
            list.onAppear {
                // Toolbar Customization at the top and the
                // Bookmarks footnote at the bottom (scrolling Bookmarks to `.bottom` cut the footnote off).
                if scrolledToBookmarks { proxy.scrollTo("toolbar", anchor: .top) }
            }
        }
        // The More menu, the board or another window changed one of these.
        .onReceive(NotificationCenter.default.publisher(for: CommentMarks.changed)) { _ in
            showResolved = CommentMarks.showResolved
        }
        // A note's Text Size button or the Mac's View menu changed the level.
        .onReceive(NotificationCenter.default.publisher(for: MarkdownZoom.changed)) { _ in
            markdownTextSize = MarkdownZoom.level
        }
        .onReceive(NotificationCenter.default.publisher(for: TextDocTextSize.changed)) { _ in
            documentTextSize = TextDocTextSize.level(.document)
            hybridTextSize = TextDocTextSize.level(.hybrid)
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            let now = AlignObjectsSetting.load()
            if now != alignObjects { alignObjects = now }
        }
        .settingsPage("Editor", sectionSpacing: 10)
    }

    /// Text size per typed kind (`TypedTextSize`): the level over the base size, the same level as a note's Text Size
    /// button (the iPad and the iPhone) and View > Zoom In and Zoom Out (the Mac).
    private var textSize: some View {
        Section {
            textSizeRow("Markdown Notes", value: markdownTextSize, id: "markdown") { level in
                MarkdownZoom.set(level: level)
                markdownTextSize = MarkdownZoom.level
            }
            textSizeRow("Documents", value: documentTextSize, id: "document") { level in
                TextDocTextSize.set(.document, level: level)
                documentTextSize = TextDocTextSize.level(.document)
            }
            textSizeRow("Hybrid Documents", value: hybridTextSize, id: "hybrid") { level in
                TextDocTextSize.set(.hybrid, level: level)
                hybridTextSize = TextDocTextSize.level(.hybrid)
            }
            Picker(selection: Binding(get: { markdownFont }, set: { font in
                MarkdownZoom.set(font: font)
                markdownFont = MarkdownZoom.font
            })) {
                ForEach(TypedTextFont.all(families: TextFonts.families), id: \.stored) { font in
                    Text(font.title).tag(font)
                }
            } label: {
                Label("Markdown Notes Font", nib: "textformat").labelStyle(SettingsRowLabelStyle())
            }
            .pickerStyle(.menu)
            // The value in the app's accent, as the rest of Settings (a menu picker draws system blue otherwise).
            .tint(Color.nibAccentText)
            .accessibilityIdentifier("settings.markdownFont")
            Picker(selection: Binding(get: { documentFont ?? "" }, set: { family in
                TextDocFont.set(family: family.isEmpty ? nil : family)
                documentFont = TextDocFont.family
            })) {
                Text("System").tag("")
                ForEach(TextFonts.families, id: \.self) { family in
                    Text(family).tag(family)
                }
            } label: {
                Label("New Document Font", nib: "textformat").labelStyle(SettingsRowLabelStyle())
            }
            .pickerStyle(.menu)
            // The value in the app's accent, as the rest of Settings (a menu picker draws system blue otherwise).
            .tint(Color.nibAccentText)
            .accessibilityIdentifier("settings.documentFont")
        } header: {
            Text("Text Size")
        } footer: {
            Text(InputStyleMode.isPointerFirst
                 ? "Markdown Notes: the same size as View > Zoom In and Zoom Out in a note. Documents: text without pages. New Document Font: for documents you make from now on."
                 : "On top of the text size you set for this device in Settings. The Text Size button in a note or document changes it too. Documents shown on pages keep the size of the page. New Document Font: for documents you make from now on.")
        }
    }

    /// A kind's text size: its name with the size under it, and a stepper. At the accessibility text sizes the stepper
    /// goes under the name, which may wrap between words there, as the system's own settings rows do.
    @ViewBuilder
    private func textSizeRow(_ title: String, value: Double, id: String, set: @escaping (Double) -> Void) -> some View {
        let label = Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                Text("\(TypedTextSize.percent(value))%")
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(nib: "textformat.size")
        }
        .labelStyle(SettingsRowLabelStyle())
        let stepper = Stepper(value: Binding(get: { value }, set: set), in: TypedTextSize.range, step: TypedTextSize.stepSize) {
            label
        }
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                label.accessibilityHidden(true)
                stepper.labelsHidden()
                    .accessibilityLabel(title)
                    .accessibilityValue("\(TypedTextSize.percent(value)) percent")
                    .accessibilityIdentifier("settings.textSize.\(id)")
            }
        } else {
            stepper
                .accessibilityValue("\(TypedTextSize.percent(value)) percent")
                .accessibilityIdentifier("settings.textSize.\(id)")
        }
    }

    private var list: some View {
        List {
            if let notebookLock {
                Section {
                    HStack(spacing: 12) {
                        Label("Lock Notebook", nib: notebookLock.locked ? "lock.open" : "lock")
                            .labelStyle(SettingsRowLabelStyle())
                        Spacer(minLength: 8)
                        Button(notebookLock.locked ? "Remove Lock" : "Lock") { notebookLock.action() }
                            .buttonStyle(.borderless)
                            .foregroundStyle(Color.nibAccentText)
                            .disabled(!notebookLock.isEnabled)
                            .accessibilityLabel(notebookLock.locked ? "Remove Lock from This Notebook" : "Lock This Notebook")
                            .macTabStop(cornerRadius: 6, activate: {
                                if notebookLock.isEnabled { notebookLock.action() }
                            })
                            .accessibilityIdentifier("settings.lockNotebook")
                    }
                } header: {
                    Text("This Notebook")
                } footer: {
                    Text("Asks for your password or Face ID every time it opens. Only this notebook.")
                }
            }
            Section("Pages and Scrolling") {
                segmented("Scrolling Direction", icon: "arrow.up.and.down.text.horizontal", \.scrollDirection,
                          order: [.vertical, .horizontal], id: "scrollingDirection")
                toggle("Pull to Add Page", icon: "addPage", \.pullToAddPage, id: "pullToAddPage")
                toggle("Show Page Number", icon: "pageText", \.showsPageNumber, id: "showPageNumber")
            }
            // Without ink input (`InkInputMode`: iPhone, Mac) the whole section goes: every row serves drawing.
            if ink.shows(.pencilOnly) || ink.shows(.hoverShadow) || ink.shows(.stylus) {
                pencilAndFingers
            }
            Section {
                // The editor reads `AlignObjectsSetting` at each drag (off until turned on); the More panel's switch.
                Toggle(isOn: Binding(get: { alignObjects }, set: { on in
                    alignObjects = on
                    AlignObjectsSetting.save(on)
                })) {
                    Label(Self.alignmentGuides, nib: "square.on.square.dashed").labelStyle(SettingsRowLabelStyle())
                }
                .accessibilityIdentifier("settings.alignObjects")
                toggle("Select Objects with Any Tool", icon: "page.objects", \.objectSelection, id: "objectSelection")
                // One setting for notebooks and boards; the marks redraw on `CommentMarks.changed`.
                Toggle(isOn: Binding(get: { showResolved }, set: { on in
                    showResolved = on
                    CommentMarks.showResolved = on
                })) {
                    Label("Show Resolved Comments", nib: "text.bubble").labelStyle(SettingsRowLabelStyle())
                }
                .accessibilityIdentifier("settings.resolvedComments")
            } header: {
                Text("Objects and Comments")
            } footer: {
                Text("Select Objects with Any Tool: images and text boxes can be selected without switching tools.")
            }
            textSize
            Section {
                Toggle(isOn: Binding(get: { markdownTyping }, set: { on in
                    markdownTyping = on
                    TextDocumentViewController.setMarkdownTyping(on)
                })) {
                    Label("Markdown Typing", nib: "textformat").labelStyle(SettingsRowLabelStyle())
                }
                .accessibilityIdentifier("settings.markdownTyping")
                Toggle(isOn: Binding(get: { webImages }, set: { on in
                    webImages = on
                    MarkdownImageLoader.setWebImages(on)
                })) {
                    Label("Load Web Images", nib: "image").labelStyle(SettingsRowLabelStyle())
                }
                .accessibilityIdentifier("settings.webImages")
            } header: {
                Text("Text Documents")
            } footer: {
                // Verbatim: the asterisks are shown, not read as Markdown.
                Text(verbatim: "Markdown you type, such as # for a heading, - for a list or **bold**, formats the text as you type. A document made as a Document or a Hybrid Document keeps its own kind; change it from the document's tab menu. Images from the web in Markdown notes load when the note opens; when this is off, they load when you tap them.")
            }
            Section("Toolbar and Sidebar") {
                SettingsLink {
                    ToolbarCustomizationView()
                } label: {
                    Label("Customize Toolbar", nib: "accessories").labelStyle(SettingsRowLabelStyle())
                }
                .accessibilityIdentifier("settings.toolbarCustomization")
                // iPhone (`PhoneChrome`): the tool row is always at the bottom and the sidebar always covers from the
                // leading edge, so neither choice does anything there.
                if !PhoneLayout.isOn {
                    segmented("Tool Position", icon: "rectangle.split.3x1", \.toolPosition, order: [.top, .bottom],
                              id: "toolPosition")
                }
                segmented("Undo and Redo", icon: "arrow.uturn.backward", \.undoRedoPosition, order: [.left, .right],
                          id: "undoRedoPosition")
                if !PhoneLayout.isOn {
                    segmented("Sidebar", icon: "sidebar", \.sidebarPosition, order: [.left, .right], id: "sidebarPosition")
                }
            }
            .id("toolbar")
            Section("Screen") {
                toggle("Automatic Screen Lock", icon: "lock", \.automaticScreenLock, id: "automaticScreenLock")
                toggle("Status Bar", icon: "info.circle", \.showsStatusBar, id: "statusBar")
            }
            // The Zoom Window is a pane to write in: gone without ink input, with its setting.
            if ink.shows(.zoomAutoAdvance) {
                Section("Zoom Window") {
                    toggle("Auto Advance", icon: "viewfinder", \.zoomWindowAutoAdvance, id: "zoomAutoAdvance")
                }
            }
            Section {
                toggle("Open New Imports Automatically", icon: "square.and.arrow.down", \.openImportedDocuments,
                       id: "openImported")
                toggle("Open Documents as New Tabs", icon: "rectangle.on.rectangle", \.openDocumentsAsNewTabs,
                       id: "openAsTabs")
            } header: {
                Text("Opening Documents")
            } footer: {
                Text("When activated, documents always open as new tabs.")
            }
            // Bookmarks follows the opening settings.
            if let store {
                BookmarksSection(store: store).id("bookmarks")
            }
        }
        // The page's scroll view, for UI tests that scroll it by name (its rows load and unload as it scrolls).
        .accessibilityIdentifier("settings.editor.list")
    }

    /// Whether this device takes ink (`InkInputMode`): the settings that only serve drawing show only with it.
    private var ink: InkInputPolicy { InkInputMode.policy }

    /// `Pencil and Fingers`: Pencil Only, Show Hover Shadow and the Pencil page, each only with ink input.
    private var pencilAndFingers: some View {
        Section {
            #if !targetEnvironment(macCatalyst)
            if ink.shows(.pencilOnly) {
                Toggle(isOn: Binding(get: { model.value.fingerPans }, set: { Self.setPencilOnly($0, model: model) })) {
                    Label(Self.pencilOnly, nib: "pencil").labelStyle(SettingsRowLabelStyle())
                }
                .accessibilityIdentifier("settings.singleFingerPanning")
            }
            #endif
            // The hover shadow stays, with a switch. `HoverShadow` reads it live.
            if ink.shows(.hoverShadow) {
                toggle("Show Hover Shadow", icon: "documentEditing", \.showsHoverPreview, id: "hoverShadow")
            }
            if ink.shows(.stylus) {
                SettingsLink {
                    StylusSettingsView()
                } label: {
                    Label("Pencil", nib: "pencil").labelStyle(SettingsRowLabelStyle())
                }
                .accessibilityIdentifier("settings.editor.pencilAndTouch")
            }
        } header: {
            Text("Pencil and Fingers")
        } footer: {
            VStack(alignment: .leading, spacing: 7) {
                #if !targetEnvironment(macCatalyst)
                if ink.shows(.pencilOnly) {
                    Text("\(Self.pencilOnly): fingers scroll and zoom, only Apple Pencil draws. The same switch as in the More panel.")
                }
                #endif
                if ink.shows(.hoverShadow) { Text(Self.hoverFootnote) }
            }
        }
    }

    /// One name each for the two settings the More menu and Settings used to name differently:
    /// the More panel uses these too.
    static let pencilOnly = "Pencil Only"
    static let alignmentGuides = "Alignment Guides"

    /// What Show Hover Shadow covers.
    static let hoverFootnote = "Show Hover Shadow: while Apple Pencil hovers over the page, a shadow the size and colour of the pen shows where it will write. It also needs Show Hover Tool Preview in Settings > Apple Pencil."

    /// Pencil Only on: Apple Pencil is the stylus and one finger scrolls (`fingerPans`). Open editors follow through
    /// `preferencesChanged`; the stored tool state is written too, so an editor opened later starts the same way.
    static func setPencilOnly(_ on: Bool, model: PreferencesModel) {
        if on { model.value.smartStylus = .applePencil }
        model.value.singleFingerPanning = on
        var tools = ToolStateStore().load()
        if tools.fingerDraws == on {
            tools.fingerDraws = !on
            ToolStateStore().save(tools)
        }
    }

    private func toggle(_ title: String, icon: String, _ path: WritableKeyPath<EditorPreferences, Bool>,
                        id: String) -> some View {
        Toggle(isOn: model.binding(path)) {
            Label(title, nib: icon).labelStyle(SettingsRowLabelStyle())
        }
        .accessibilityIdentifier("settings.\(id)")
    }

    /// A two-choice setting as a segmented control at the row's end; when the row is too narrow (320 pt, large
    /// text) the control goes under the title at full width.
    private func segmented<V>(_ title: String, icon: String, _ path: WritableKeyPath<EditorPreferences, V>,
                              order: [V], id: String) -> some View
    where V: Hashable & Identifiable & SettingsTitled {
        SettingsSegmentedRow(title: title, icon: icon, values: order, selection: model.binding(path),
                             label: \.title, identifier: "settings.\(id)")
    }
}

/// A settings row's icon and title: the icon in the label colour, in a fixed column so titles line up (S-light).
struct SettingsRowLabelStyle: LabelStyle {
    @ScaledMetric(relativeTo: .body) private var column: CGFloat = 26

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.icon
                .foregroundStyle(.primary)
                .frame(width: column)
                .accessibilityHidden(true)
            configuration.title
                .foregroundStyle(.primary)
        }
        .settingsMacRowTrim()
    }
}

/// `Scrolling Direction  [Vertical | Horizontal]`: title and segmented control on one line, or the control under
/// the title when they do not fit. The control never moves while it is used (its place depends on width only).
struct SettingsSegmentedRow<V: Hashable>: View {
    let title: String
    let icon: String
    let values: [V]
    @Binding var selection: V
    let label: (V) -> String
    let identifier: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                titleLabel.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 12)
                control.fixedSize()
            }
            VStack(alignment: .leading, spacing: 8) {
                titleLabel
                control
            }
            .padding(.vertical, 4)
        }
        .settingsMacRowTrim()
        // The Tab ring (`MacTabRing`): Left and Right pick the neighbouring choice, Space or Return the next one.
        .macTabStop(cornerRadius: 10, wholeRow: true, activate: { step(1, wrap: true) }, arrows: { key in
            if key == .left { step(-1, wrap: false) } else if key == .right { step(1, wrap: false) }
        })
    }

    private func step(_ by: Int, wrap: Bool) {
        guard let at = values.firstIndex(of: selection), !values.isEmpty else { return }
        let next = wrap ? (at + by + values.count) % values.count : min(max(0, at + by), values.count - 1)
        selection = values[next]
    }

    private var titleLabel: some View {
        Label(title, nib: icon).labelStyle(SettingsRowLabelStyle())
            .accessibilityHidden(true)
    }

    private var control: some View {
        Picker(title, selection: $selection) {
            ForEach(values, id: \.self) { v in Text(label(v)).tag(v) }
        }
        .pickerStyle(.segmented)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }
}

/// `Bookmarks`: `Convert Bookmarks to Outline Items`. The footer speaks of bookmarked
/// pages in general.
private struct BookmarksSection: View {
    let store: LibraryStore
    @State private var working = false
    @State private var message: String?

    private func convert() {
        working = true
        Task {
            let r = await store.convertBookmarksToOutline()
            working = false
            message = Self.message(r)
        }
    }

    var body: some View {
        Section {
            Button(action: convert) {
                HStack {
                    Text("Convert Bookmarks to Outline Items")
                    if working { Spacer(); ProgressView() }
                }
            }
            .disabled(working)
            .accessibilityIdentifier("settings.convertBookmarks")
            .macTabStop(cornerRadius: 10, wholeRow: true, activate: { if !working { convert() } })
        } header: {
            Text("Bookmarks")
        } footer: {
            Text("Convert all bookmarked pages to \u{201C}Outline Items\u{201D}. They can be found in the \u{201C}Outlines\u{201D} tab in the thumbnail view. You can choose to keep or delete them in the \u{201C}Favorites\u{201D} tab after conversion.")
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }

    static func message(_ r: LibraryStore.BookmarkConversionResult?) -> String {
        guard let r else { return "Close the open notebook first, then try again." }
        if r.items == 0 { return "No bookmarks to convert." }
        let items = r.items == 1 ? "1 outline item" : "\(r.items) outline items"
        let books = r.notebooks == 1 ? "1 notebook" : "\(r.notebooks) notebooks"
        return "Added \(items) in \(books)."
    }
}

/// Values with a row title, for the menu pickers.
protocol SettingsTitled { var title: String { get } }
extension EditorPreferences.ScrollDirection: SettingsTitled {}
extension EditorPreferences.ToolPosition: SettingsTitled {}
extension EditorPreferences.UndoRedoPosition: SettingsTitled {}
extension EditorPreferences.SidebarPosition: SettingsTitled {}

// MARK: Toolbar Customization

/// `Toolbar Customization`: Tools / Accessories, always in edit mode (red remove, green add, reorder).
struct ToolbarCustomizationView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case tools = "Tools", accessories = "Accessories"
        var id: String { rawValue }
    }

    @State private var model = PreferencesModel.shared
    @State private var tab: Tab = .tools
    @State private var showsWritingTools = false

    private var layout: Binding<ToolbarLayout> { model.binding(\.toolbar) }
    /// Without ink input (`InkInputMode`) Writing Tools, the Eraser, the Zoom Window and the Ruler are not listed: the
    /// toolbar never shows them there. The stored order keeps them where they were (`InkInputPolicy.move`).
    private var ink: InkInputPolicy { InkInputMode.policy }
    private var shownTools: [ToolbarTool] { layout.wrappedValue.tools.filter { ink.lists($0) } }
    private var shownAccessories: [ToolbarAccessory] { layout.wrappedValue.accessories.filter { ink.lists($0) } }

    var body: some View {
        List {
            Section {
                Picker("Toolbar", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                // iPhone: at most 348 pt, within the row (the fixed 348 ran past a 375 pt window's card).
                .frame(width: PhoneLayout.isOn ? nil : 348)
                .frame(maxWidth: PhoneLayout.isOn ? 348 : nil)
                .padding(.horizontal, PhoneLayout.isOn ? SettingsMetrics.cardInset : 0)
                .frame(maxWidth: .infinity)
                // The page moves up 3.5 pt (top -17) so the header and first group sit
                // 3.5 pt higher; the segment alone is drawn 3.5 pt lower to stay at y 159. A negative bottom
                // padding only re-centred it in the 54 pt row.
                .offset(y: 3.5)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                .accessibilityIdentifier("toolbarCustomization.tab")
                // The Tab ring (`MacTabRing`): Left and Right pick a side, Space or Return the other one.
                .macTabStop(cornerRadius: 8, activate: { tab = tab == .tools ? .accessories : .tools }, arrows: { key in
                    if key == .left { tab = .tools } else if key == .right { tab = .accessories }
                })
            }
            if tab == .tools { tools } else { accessories }
        }
        .settingsListEditing()
        .navigationDestination(isPresented: $showsWritingTools) { WritingToolsCustomizationView() }
        // With the sheet at y 87 and the segment's +3.5 offset above: the segment at y 159
        // and the first group at 236.
        .settingsPage("Toolbar Customization", top: -17, sectionSpacing: 0, rowHeight: 54)
    }

    private func moveTools(_ from: IndexSet, _ to: Int) {
        layout.wrappedValue.tools = InkInputPolicy.move(in: layout.wrappedValue.tools, shown: { ink.lists($0) },
                                                        fromOffsets: from, toOffset: to)
    }

    private func moveAccessories(_ from: IndexSet, _ to: Int) {
        layout.wrappedValue.accessories = InkInputPolicy.move(in: layout.wrappedValue.accessories,
                                                              shown: { ink.lists($0) }, fromOffsets: from, toOffset: to)
    }

    @ViewBuilder private var tools: some View {
        let shown = shownTools
        Section {
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, tool in
                HStack(spacing: ToolbarRowMetrics.iconToTitle) {
                    HStack(spacing: ToolbarRowMetrics.iconToTitle) {
                        ToolbarIconImage(tool: tool).frame(width: ToolbarRowMetrics.iconColumn)
                        Text(tool.customizationTitle)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("toolbarCustomization.tool.\(tool.id)")
                    if tool == .writing {
                        Spacer()
                        // A button, not a NavigationLink: links in rows do not fire while the list edits.
                        Button { showsWritingTools = true } label: {
                            HStack(spacing: 4) {
                                Text("Customize")
                                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundStyle(Color.nibAccentText)
                        }
                        .buttonStyle(.borderless)
                        .fixedSize()
                        .accessibilityIdentifier("toolbarCustomization.writingTools")
                    }
                }
                .settingsEditableRow(index: i, count: shown.count,
                                     canRemove: shown.count > 1 && ink.canHide(tool, in: layout.wrappedValue.tools),
                                     removeTitle: "Remove from Toolbar", identifier: "toolbarCustomization.tool.\(tool.id)",
                                     move: moveTools) { layout.wrappedValue.hide(tool) }
            }
            .onMove(perform: moveTools)
            .onDelete { offsets in
                let shown = shownTools
                for i in offsets.sorted(by: >) where ink.canHide(shown[i], in: layout.wrappedValue.tools) {
                    layout.wrappedValue.hide(shown[i])
                }
            }
            .deleteDisabled(shownTools.count <= 1)
        } header: {
            Text("Visible in Toolbar")
        } footer: {
            // Two paragraphs with a gap.
            VStack(alignment: .leading, spacing: 7) {
                Text("At least one tool must be visible in the toolbar.")
                Text("When there isn\u{2019}t enough space, some of the tools you set to visible will move to the overflow menu.")
            }
        }
        if !layout.wrappedValue.hiddenTools.filter({ ink.lists($0) }).isEmpty {
            Section {
                ForEach(layout.wrappedValue.hiddenTools.filter { ink.lists($0) }) { tool in
                    addRow(tool.customizationTitle, symbol: tool.symbol, id: "toolbarCustomization.add.\(tool.id)") {
                        layout.wrappedValue.show(tool)
                    }
                }
            } header: {
                Text("More Tools")
            } footer: {
                // The laser shows only while mirroring unless added here.
                if layout.wrappedValue.hiddenTools.contains(.laser) {
                    Text("Laser Pointer shows in the toolbar by itself while your \(PhoneLayout.isOn ? "iPhone" : "iPad") is mirroring or presenting.")
                        .accessibilityIdentifier("toolbarCustomization.laserFootnote")
                }
            }
        }
    }

    @ViewBuilder private var accessories: some View {
        Section("Visible in Toolbar") {
            // The audio tool heads the list with its own remove control and stays
            // first (audio tools are always prioritised); removed, it heads More Accessories.
            if layout.wrappedValue.showsRecord {
                ForEach(["record"], id: \.self) { _ in
                    HStack(spacing: ToolbarRowMetrics.iconToTitle) {
                        ToolbarIconImage(tool: .record).frame(width: ToolbarRowMetrics.iconColumn)
                        Text("Record")
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("toolbarCustomization.accessory.record")
                    .settingsEditableRow(index: 0, count: 1, canMove: false, canRemove: true,
                                         removeTitle: "Remove from Toolbar", identifier: "toolbarCustomization.accessory.record",
                                         move: { _, _ in }) { layout.wrappedValue.showsRecord = false }
                }
                .onDelete { _ in layout.wrappedValue.showsRecord = false }
                .moveDisabled(true)
            }
            let accessories = shownAccessories
            ForEach(Array(accessories.enumerated()), id: \.element.id) { i, a in
                HStack(spacing: ToolbarRowMetrics.iconToTitle) {
                    ToolbarIconImage(symbol: a.symbol).frame(width: ToolbarRowMetrics.iconColumn)
                    Text(a.title)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("toolbarCustomization.accessory.\(a.id)")
                .settingsEditableRow(index: i, count: accessories.count, canRemove: true, removeTitle: "Remove from Toolbar",
                                     identifier: "toolbarCustomization.accessory.\(a.id)",
                                     move: moveAccessories) { layout.wrappedValue.hide(a) }
            }
            .onMove(perform: moveAccessories)
            .onDelete { offsets in
                let shown = shownAccessories
                for i in offsets.sorted(by: >) { layout.wrappedValue.hide(shown[i]) }
            }
            // With Record and every accessory removed the header kept an empty card.
            if !layout.wrappedValue.showsRecord && shownAccessories.isEmpty {
                // Identity drawing: an empty toolbar over the line, its size reserved.
                VStack(spacing: 10) {
                    InkStill("panels-accessories-empty", accessibilityLabel: "")
                        .frame(width: 170, height: 44)
                    Text("No Accessories in Toolbar")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("toolbarCustomization.accessories.empty")
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
        }
        Section {
            if !layout.wrappedValue.showsRecord {
                addRow("Record", symbol: ToolbarTool.record.symbol, id: "toolbarCustomization.add.record") {
                    layout.wrappedValue.showsRecord = true
                }
            }
            ForEach(layout.wrappedValue.hiddenAccessories.filter { ink.lists($0) }) { a in
                addRow(a.title, symbol: a.symbol, id: "toolbarCustomization.add.\(a.id)") {
                    layout.wrappedValue.show(a)
                }
            }
        } header: {
            Text("More Accessories")
        } footer: {
            Text("Audio tools are always prioritized in the toolbar. Other visible accessories will be prioritized over tools in the main toolbar if not enough space.")
        }
        Section {
            Button("Reset to Default Accessories Layout", role: .destructive) {
                layout.wrappedValue.resetAccessories()
            }
            .accessibilityIdentifier("toolbarCustomization.resetAccessories")
            .macTabStop(cornerRadius: 10, wholeRow: true, activate: { layout.wrappedValue.resetAccessories() })
        }
        // About 45 pt between the footnote above and this button;
        // the page's zero section spacing left 10. A section's spacing applies on both of its sides, so
        // it goes on this last section, not on the footnote's (that opened a gap over More Accessories).
        .listSectionSpacing(36)
    }
}

/// `Writing Tools Customization`: which of Pen, Pencil, Highlighter, Tape and Draw Shape the writing
/// group shows, in order.
struct WritingToolsCustomizationView: View {
    @State private var model = PreferencesModel.shared
    private var layout: Binding<ToolbarLayout> { model.binding(\.toolbar) }

    var body: some View {
        List {
            Section {
                let tools = layout.wrappedValue.writingTools
                ForEach(Array(tools.enumerated()), id: \.element.id) { i, t in
                    HStack(spacing: ToolbarRowMetrics.iconToTitle) {
                        ToolbarIconImage(writing: t).frame(width: ToolbarRowMetrics.iconColumn)
                        Text(t.title)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("writingTools.\(t.id)")
                    .settingsEditableRow(index: i, count: tools.count, canRemove: layout.wrappedValue.canHideWritingTool,
                                         removeTitle: "Remove from Writing Tools", identifier: "writingTools.\(t.id)",
                                         move: { from, to in layout.wrappedValue.writingTools.move(fromOffsets: from, toOffset: to) }) {
                        layout.wrappedValue.hide(t)
                    }
                }
                .onMove { from, to in layout.wrappedValue.writingTools.move(fromOffsets: from, toOffset: to) }
                .onDelete { offsets in
                    for i in offsets.sorted(by: >) { layout.wrappedValue.hide(layout.wrappedValue.writingTools[i]) }
                }
                .deleteDisabled(!layout.wrappedValue.canHideWritingTool)
            } header: {
                Text("Visible in Writing Tools")
            } footer: {
                Text("At least one tool must be visible in writing tools.")
            }
            if !layout.wrappedValue.hiddenWritingTools.isEmpty {
                Section("More Writing Tools") {
                    ForEach(layout.wrappedValue.hiddenWritingTools) { t in
                        addRow(t.title, symbol: "writing.\(t.rawValue)", id: "writingTools.add.\(t.id)") {
                            layout.wrappedValue.show(t)
                        }
                    }
                }
            }
            Section {
                Button("Reset to Default Writing Tools Layout", role: .destructive) {
                    layout.wrappedValue.resetWritingTools()
                }
                .accessibilityIdentifier("writingTools.reset")
                .macTabStop(cornerRadius: 10, wholeRow: true, activate: { layout.wrappedValue.resetWritingTools() })
            }
        }
        .settingsListEditing()
        .settingsPage("Writing Tools Customization", rowHeight: 54)
    }
}

/// Toolbar Customization rows: the glyph 19.5 pt after the remove or add
/// control, the title 31 pt after the glyph's left edge.
enum ToolbarRowMetrics {
    static let iconColumn: CGFloat = 22
    static let iconToTitle: CGFloat = 8
    static let addRowGap: CGFloat = 8
}

/// A hidden entry with the green add button in front. The button is the circle only: whole-row
/// buttons do not get taps while the list is editing.
@MainActor
private func addRow(_ title: String, symbol: String, id: String, add: @escaping () -> Void) -> some View {
    HStack(spacing: ToolbarRowMetrics.iconToTitle) {
        Button(action: add) {
            Image(systemName: "plus.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .green)
                .font(.system(size: 22))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Add \(title)")
        .accessibilityIdentifier(id)
        // The icons and titles of the
        // add rows line up with the visible rows' (icon centre 41.5 pt after the plus's centre); Nib's
        // sat 11.5 pt to the left (8 more lines them up with the visible rows, measured after).
        .padding(.trailing, ToolbarRowMetrics.addRowGap)
        ToolbarIconImage(symbol: symbol).frame(width: ToolbarRowMetrics.iconColumn).foregroundStyle(.primary)
        Text(title).foregroundStyle(.primary)
    }
    .settingsMacRowTrim()
    // The Tab ring (`MacTabRing`): the row is a stop; Space or Return adds.
    .macTabStop(cornerRadius: 10, wholeRow: true, activate: add)
    .moveDisabled(true)
    .deleteDisabled(true)
}

/// `Tool Position   Top ⌃⌄`: the value with its chevrons is the menu button, so the menu opens at the
/// right of the row, with a check on the current choice.
/// On the Mac (`PointerMenu`) the menu is the app's own, from `items` (the same choices, the current one checked).
struct SettingsMenuRow<Choices: View>: View {
    let title: String
    let value: String
    let identifier: String
    var items: (() -> [PointerMenuItem])? = nil
    @ViewBuilder let choices: () -> Choices

    private var label: some View {
        HStack(spacing: 6) {
            Text(value)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(.secondary)
        .contentShape(Rectangle())
        // One element carrying the id: the menu's tappable child (for UI tests).
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(identifier)
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(title).foregroundStyle(.primary).settingsMacRowTrim()
            Spacer(minLength: 12)
            if PointerMenu.isOn, let items {
                PointerMenuButton(id: "\(identifier).menu", items: items) { label }
                    .buttonStyle(.plain)
            } else {
                Menu {
                    choices().pickerStyle(.inline)
                } label: {
                    label
                }
                .tint(.secondary)
                // The menu wrapper would inherit the label's id and make it ambiguous.
                .accessibilityIdentifier("\(identifier).menu")
            }
        }
        .settingsRowHover()
    }
}

