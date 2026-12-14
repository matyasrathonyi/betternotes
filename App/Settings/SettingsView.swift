import SwiftUI
import NibEditing

/// Settings: one large sheet.
/// Wide, a sidebar of pages on the left and the chosen page on the right, each page with its own stack for the
/// rows it pushes; narrow (under `SettingsMetrics.splitMinWidth`, a 320 pt Split View), the sidebar is the root
/// of one navigation stack and the page is pushed on it. The library menu opens it on its default page (Editor,
/// or the root list when narrow); the editor's Editor Settings row opens it on Editor through
/// `EditorSettingsLinks.show`, with a This Notebook section for the open notebook's lock.
struct SettingsView: View {
    let store: LibraryStore
    let storage: StorageSession
    /// The open notebook's lock row (only when opened from a notebook editor).
    var notebookLock: NotebookLockControl?
    /// Opens Editor scrolled to its Bookmarks section (DEBUG showcase scene).
    var editorAtBookmarks = false
    @Environment(\.dismiss) private var dismiss
    /// Accessibility text sizes take the one-stack layout: a sidebar broke its titles mid-word.
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The display the window is on (a hairline is one of its pixels).
    @Environment(\.displayScale) private var displayScale
    /// The page on the right in the wide layout.
    @State private var selection: SettingsPage
    /// The narrow layout's stack: empty is the root list.
    @State private var path: [SettingsPage]
    /// Mac: the page list has the keyboard when Settings opens, so Up and Down move in it (the page's scroll view
    /// took the arrows before it).
    @FocusState private var sidebarFocused: Bool
    /// The Mac's Settings window (`SettingsWindow`): no Done button, and Escape leaves it open.
    @Environment(\.settingsInWindow) private var inWindow
    @Environment(\.settingsDismiss) private var windowClose

    /// `page` nil opens on the default page: Editor in the wide layout, the root list in the narrow one.
    init(store: LibraryStore, storage: StorageSession, page: SettingsPage? = nil,
         notebookLock: NotebookLockControl? = nil, editorAtBookmarks: Bool = false) {
        self.store = store
        self.storage = storage
        self.notebookLock = notebookLock
        self.editorAtBookmarks = editorAtBookmarks
        _selection = State(initialValue: page ?? .editor)
        _path = State(initialValue: page.map { [$0] } ?? [])
    }

    var body: some View {
        GeometryReader { geo in
            if geo.size.width >= SettingsMetrics.splitMinWidth && !typeSize.isAccessibilitySize {
                split(width: geo.size.width)
            } else {
                stack
            }
        }
        // In the Mac's window the window's own close (`SettingsWindowRoot`) stays.
        .environment(\.settingsDismiss, inWindow ? windowClose : SettingsDismiss { dismiss() })
        .settingsEscapeCloses(unless: inWindow) { dismiss() }
    }

    // MARK: Wide: sidebar and page

    private func split(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: SettingsMetrics.sidebarWidth(sheetWidth: width))
            Rectangle()
                .fill(Color(uiColor: .separator))
                .frame(width: 1 / max(displayScale, 1))
                .ignoresSafeArea()
                .accessibilityHidden(true)
            NavigationStack {
                page(selection)
            }
            // A fresh stack per page: rows pushed on one page do not stay when another is chosen.
            .id(selection)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
    }

    private var sidebar: some View {
        // Buttons, not list selection: the system's chosen row drew a white title on light grey (S-light has a grey
        // pill with the title in the label colour). A plain stack, not an inset list: every row has the same
        // height and the pill sits `sidebarInset` in from the sheet's edge, so its radius nests in the sheet's.
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Settings")
                    .font(.title.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, SettingsMetrics.sidebarRowPadding - SettingsMetrics.sidebarInset)
                    .padding(.top, 22)
                    .padding(.bottom, 12)
                ForEach(Array(SettingsPage.groups.enumerated()), id: \.offset) { i, group in
                    VStack(spacing: SettingsMetrics.sidebarRowGap) {
                        ForEach(group) { p in
                            Button { selection = p } label: {
                                SettingsSidebarLabel(page: p, selected: p == selection)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(p == selection ? .isSelected : [])
                            .accessibilityIdentifier(p.identifier)
                        }
                    }
                    .padding(.top, i == 0 ? 0 : SettingsMetrics.sidebarGroupGap)
                }
            }
            .padding(.horizontal, SettingsMetrics.sidebarInset)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        // Keyboard: Down and Up choose the next or previous page (key commands, listed when Command is held). A
        // text field or scroll view that takes arrows itself gets them first.
        .background {
            VStack {
                Button("Next Page") { moveSelection(by: 1) }.keyboardShortcut(.downArrow, modifiers: [])
                Button("Previous Page") { moveSelection(by: -1) }.keyboardShortcut(.upArrow, modifiers: [])
            }
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .modifier(SidebarKeys(focused: $sidebarFocused, move: moveSelection))
        .accessibilityIdentifier("settings.sidebar")
    }

    private func moveSelection(by step: Int) {
        let all = SettingsPage.groups.flatMap { $0 }
        guard let i = all.firstIndex(of: selection), all.indices.contains(i + step) else { return }
        selection = all[i + step]
    }

    // MARK: Narrow: one stack

    private var stack: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(Array(SettingsPage.groups.enumerated()), id: \.offset) { _, group in
                    Section {
                        ForEach(group) { p in
                            NavigationLink(value: p) {
                                HStack(spacing: 0) {
                                    SettingsSidebarLabel(page: p, selected: false, inList: true)
                                    Spacer(minLength: 8)
                                    SettingsChevron()
                                }
                            }
                            .navigationLinkIndicatorVisibility(.hidden)
                            .accessibilityIdentifier(p.identifier)
                        }
                    }
                }
            }
            .settingsPage("Settings", root: true)
            .navigationDestination(for: SettingsPage.self) { page($0) }
        }
    }

    // MARK: Pages

    @ViewBuilder private func page(_ page: SettingsPage) -> some View {
        switch page {
        case .editor:
            DocumentEditingSettingsView(store: store, notebookLock: notebookLock, scrolledToBookmarks: editorAtBookmarks)
        case .handwriting: HandwritingSettingsView()
        case .privacy: DocumentPrivacySettingsView(store: store)
        case .storage: BackupSettingsView(store: store, storage: storage)
        case .help: HelpSettingsView(store: store)
        }
    }
}

/// Mac: the page list takes keyboard focus when it appears; Up and Down choose the previous or next page while it
/// has it (Tab moves focus on to the page). The iPad keeps its hidden key commands only.
private struct SidebarKeys: ViewModifier {
    var focused: FocusState<Bool>.Binding
    let move: (Int) -> Void

    func body(content: Content) -> some View {
        if SettingsMac.isOn {
            content
                .focusable()
                .focused(focused)
                .focusEffectDisabled()
                .onKeyPress(.downArrow) { move(1); return .handled }
                .onKeyPress(.upArrow) { move(-1); return .handled }
                .onAppear { focused.wrappedValue = true }
                // The Tab ring (`MacTabRing`): the page list is one stop; landing on it gives it the keys again.
                .macTabStop(region: .sidebar, enter: { focused.wrappedValue = true })
        } else {
            content
        }
    }
}

/// The pages of Settings, in the sidebar's order. Five pages with one-word titles, one even column
/// (the ten tabs were too many and their titles wrapped): Language and Smart Stylus (the Pencil page's
/// one row) joined Handwriting, Tips joined Troubleshooting as Help, the notebook import moved onto Storage, and
/// Writing Aids is gone. Smart Stylus is also behind Editor's Pencil row.
enum SettingsPage: String, CaseIterable, Hashable, Identifiable {
    case editor, handwriting, privacy, storage, help

    var id: String { rawValue }

    /// One group: the gaps between rows are all the same.
    static let groups: [[SettingsPage]] = [
        [.editor, .handwriting, .privacy, .storage, .help],
    ]

    var title: String {
        switch self {
        case .editor: "Editor"
        case .handwriting: "Handwriting"
        case .privacy: "Privacy"
        case .storage: "Storage"
        case .help: "Help"
        }
    }

    /// A Nib icon (`NibIconNames`).
    var icon: String {
        switch self {
        case .editor: "documentEditing"
        case .handwriting: "handwriting"
        case .privacy: "lock"
        case .storage: "backup"
        case .help: "troubleshooting"
        }
    }

    /// The old root rows' ids, kept so UI tests and showcase scenes still find each page's row.
    var identifier: String {
        switch self {
        case .editor: "settings.documentEditing"
        case .handwriting: "settings.handwriting"
        case .privacy: "settings.documentPrivacy"
        case .storage: "settings.backup"
        case .help: "settings.troubleshooting"
        }
    }
}

/// A sidebar row: the page's icon in the accent colour in a fixed column and its title in the label colour, one
/// line; the chosen page sits on a grey pill whose radius nests in the sheet's corner (S-light). Every row has the
/// same height. When the title and icon do not fit side by side (large text in a narrow column), the icon goes
/// above the title, which then shrinks rather than break mid-word (every title is one word).
private struct SettingsSidebarLabel: View {
    let page: SettingsPage
    let selected: Bool
    /// In the narrow layout's list: the list draws the row, so no pill, padding or fixed height.
    var inList = false
    @ScaledMetric(relativeTo: .body) private var iconColumn: CGFloat = 26
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = SettingsMac.isOn ? SettingsMac.sidebarRowHeight
        : SettingsMetrics.sidebarRowHeight
    /// Mac: the row under the pointer gets a pill at half the shared hover tint, lighter than the chosen row's.
    @State private var hovering = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                icon
                title.fixedSize()
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 4) {
                icon
                title.minimumScaleFactor(0.5)
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, inList ? 0 : SettingsMetrics.sidebarRowPadding - SettingsMetrics.sidebarInset)
        .frame(maxWidth: .infinity, minHeight: inList ? nil : rowHeight, alignment: .leading)
        .background {
            if !inList {
                RoundedRectangle(cornerRadius: SettingsMac.isOn ? SettingsMac.sidebarPillRadius : SettingsMetrics.sidebarPillRadius,
                                 style: .continuous)
                    .fill(selected ? Color(uiColor: .tertiarySystemFill)
                          : hovering ? Color(uiColor: PointerChrome.hoverFillRow) : Color.clear)
            }
        }
        .contentShape(Rectangle())
        .onHover { inside in
            guard SettingsMac.isOn else { return }
            withAnimation(.easeOut(duration: inside ? HoverShape.fadeIn : HoverShape.fadeOut)) { hovering = inside }
        }
    }

    private var icon: some View {
        Image(nib: page.icon)
            .foregroundStyle(Color.nibAccentText)
            .frame(width: iconColumn)
            .accessibilityHidden(true)
    }

    private var title: some View {
        Text(page.title)
            .foregroundStyle(.primary)
            .lineLimit(1)
    }
}

/// The Settings sheet when UIKit presents it (the editor's deep link), so a second request does not stack one.
final class SettingsHostingController: UIHostingController<AnyView> {}

extension UIViewController {
    /// The nearest parent of type `T`.
    func ancestor<T: UIViewController>(_ type: T.Type) -> T? {
        var p = parent
        while let c = p { if let t = c as? T { return t }; p = c.parent }
        return nil
    }
}

/// The lock row of Editor's This Notebook section (`OpenNotebookLock.settingsControl`).
struct NotebookLockControl {
    let locked: Bool
    let isEnabled: Bool
    let action: @MainActor () -> Void
}

/// A row that pushes a settings page. The system disclosure chevron (#C5C5C7, 1.72:1 on
/// white) is hidden and the same chevron is drawn in `NibPalette.disclosure` (3.44:1 on white, 4.05:1 dark).
struct SettingsLink<Destination: View, Label: View>: View {
    let destination: () -> Destination
    let label: () -> Label

    init(@ViewBuilder destination: @escaping () -> Destination, @ViewBuilder label: @escaping () -> Label) {
        self.destination = destination
        self.label = label
    }

    var body: some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 0) {
                label()
                Spacer(minLength: 8)
                SettingsChevron()
            }
            .settingsMacRowTrim()
            // The Tab ring (`MacTabRing`): Space or Return opens the row's page, as a click on the row does. Inside
            // the label: on the link itself the list row drops it.
            .macTabStop(cornerRadius: 10, wholeRow: true)
        }
        .navigationLinkIndicatorVisibility(.hidden)
        .settingsRowHover()
    }
}

extension SettingsLink where Label == Text {
    init(_ title: String, @ViewBuilder destination: @escaping () -> Destination) {
        self.init(destination: destination) { Text(title) }
    }
}

/// The disclosure chevron of `SettingsLink` rows, drawn like the system one.
struct SettingsChevron: View {
    var body: some View {
        // Sized and placed to the system chevron's pixels (6 x 10.5 pt, its right edge 2 pt in from the row's).
        Image(systemName: "chevron.right")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.nibDisclosure)
            .padding(.trailing, 2)
            .accessibilityHidden(true)
    }
}

// MARK: Sheet chrome

/// Settings geometry (Text Size Small): a
/// 580 pt sheet, 16 pt card insets, body rows on a 50 pt pitch (`PopoverMetrics.rowHeight`), 35 pt
/// between sections.
enum SettingsMetrics {
    static let rowHeight: CGFloat = PopoverMetrics.touchRowHeight
    static let topInset: CGFloat = 10
    /// The root page has no section header: its first card is 99 pt under the sheet's top edge.
    static let rootTopInset: CGFloat = 35
    /// Room under a page's last card when it scrolls to the end.
    static let bottomInset: CGFloat = 24
    /// The list's bottom edge stays this far above the sheet's rounded bottom edge.
    static let cornerClearance: CGFloat = 16
    /// The Settings window: a large sheet, sidebar and page side by side. 680 pt high,
    /// so on the 11 inch iPad (834 pt) its top edge sits 77 pt down, under the editor's tab bar (which ends at 68 pt):
    /// at 740 the sheet's top (47 pt) covered the open tab's title.
    static let windowSize = CGSize(width: 900, height: 680)
    /// Narrower than this (a 320 pt Split View, a compact window), the sidebar becomes the root of one stack.
    static let splitMinWidth: CGFloat = 600
    /// A sidebar row's height at the default text size (it grows with the text, every row alike): the page's
    /// rows' 50 pt, so the chosen row's pill is the same capsule as the page's cards.
    static let sidebarRowHeight: CGFloat = 50
    /// Room between two rows of a group.
    static let sidebarRowGap: CGFloat = 2
    /// Room between the sidebar's groups (about 24 pt).
    static let sidebarGroupGap: CGFloat = 22
    /// One nested family of radii (the sheet, the chosen sidebar row and the page's rows had
    /// three). The page's inset-grouped cards are the system's: 16 pt in from the sheet's edge, a 25 pt radius on a
    /// 50 pt row. The sheet is set to card radius plus inset, and the sidebar's
    /// pill takes the cards' inset and radius, so all three are concentric.
    static let cardInset: CGFloat = 16
    static let cardRadius: CGFloat = 25
    /// The Settings sheet's corner radius, set on the sheet (`SheetPreferredSize`, `presentationCornerRadius`).
    static let sheetCornerRadius: CGFloat = cardRadius + cardInset
    /// The sidebar pill's distance from the sheet's left edge: the cards' inset.
    static let sidebarInset: CGFloat = cardInset
    /// Nested radii: the pill's radius is the sheet's less the inset (the cards' radius).
    static let sidebarPillRadius: CGFloat = sheetCornerRadius - sidebarInset
    /// The icon column's and the Settings title's distance from the sheet's left edge (the cards' text is 16 pt in
    /// from the card).
    static let sidebarRowPadding: CGFloat = cardInset + 16
    static func sidebarWidth(sheetWidth: CGFloat) -> CGFloat { min(260, (sheetWidth * 0.32).rounded()) }
}

/// Closes the whole Settings sheet from any pushed page (a pushed page's own `dismiss` only pops it).
struct SettingsDismiss {
    let action: () -> Void
    func callAsFunction() { action() }
}

extension EnvironmentValues {
    @Entry var settingsDismiss = SettingsDismiss {}
}

extension View {
    /// Inline title and the blue `Done` check at the top right. On every page, so
    /// every page has a way to close Settings.
    /// `top` moves the first card down from the default (pages whose first card has no caption sit
    /// lower), `sectionSpacing` replaces the system gap between cards and `rowHeight` the 50 pt
    /// row minimum (measured at Text Size Small).
    func settingsPage(_ title: String, root: Bool = false, showsDone: Bool = true, top: CGFloat = 0,
                      sectionSpacing: CGFloat? = nil, rowHeight: CGFloat = SettingsMetrics.rowHeight) -> some View {
        modifier(SettingsPageChrome(title: title, showsDone: showsDone, root: root, top: top,
                                    sectionSpacing: sectionSpacing, rowHeight: rowHeight))
    }

    /// The Settings window's size (`SettingsMetrics.windowSize`), kept inside the window it opens over.
    @ViewBuilder func settingsWindowSizing() -> some View {
        let size = SettingsMetrics.windowSize
        if PhoneLayout.isOn {
            // iPhone: the system's full-width sheet, as Apple's own settings sheets on a phone. The window's size less
            // 40 pt each way (`SheetPreferredSize.fitted`) left 295 pt at 375.
            presentationSizing(.page)
        } else {
            frame(idealWidth: size.width, idealHeight: size.height)
                .presentationSizing(.form.fitted(horizontal: true, vertical: true))
                .presentationCornerRadius(SettingsMetrics.sheetCornerRadius)
                .background(SheetPreferredSize(size: CGSize(width: size.width, height: size.height - 20), fitsWindow: true,
                                               cornerRadius: SettingsMetrics.sheetCornerRadius))
        }
    }

    /// The sheet size shared by Settings and the pages the library opens on their own (Cloud & Backup).
    @ViewBuilder func settingsSheetSizing() -> some View {
        if PhoneLayout.isOn {
            // iPhone: the full-width sheet (a 580 pt form sheet asked for more than the phone has).
            presentationSizing(.page)
        } else {
            settingsSheetSizingPad()
        }
    }

    private func settingsSheetSizingPad() -> some View {
        // At 11 inch: 580 x 655 pt, top edge 89.5 pt down. `.form` gave 675 pt from
        // 79.5 pt down whatever the ideal height or a custom `PresentationSizing` asked (680 pt
        // from 77 pt: 15 px high, 17 px long). Instead, the presented controller's
        // `preferredContentSize`, as the export sheet sizes itself; the form sheet adds 20 pt, so 635 asked
        // gives 655, which the centred sheet puts 89.5 pt down on the 834 pt screen.
        // At column x 600 the sheet runs from y 87 to 747, 660 pt;
        // 635 gave 655 from 89.5. 640 asked gives 660 from 87.
        frame(idealWidth: 580, idealHeight: 660)
            .presentationSizing(.form.fitted(horizontal: true, vertical: true))
            .background(SheetPreferredSize(size: CGSize(width: 580, height: 640)))
    }
}

/// Sets the presented sheet controller's `preferredContentSize` (Settings). SwiftUI's form sizing
/// kept its own height; UIKit's form sheet follows this value. Checked on the 11 inch full screen only.
struct SheetPreferredSize: UIViewControllerRepresentable {
    let size: CGSize
    /// Shrinks the size to the window less a margin (the Settings window on a smaller or portrait iPad).
    var fitsWindow = false
    /// The sheet's corner radius (the Settings window, whose sidebar pill nests in it); nil keeps the system's.
    var cornerRadius: CGFloat? = nil
    func makeUIViewController(context: Context) -> Probe {
        Probe(size: size, fitsWindow: fitsWindow, cornerRadius: cornerRadius)
    }
    func updateUIViewController(_ probe: Probe, context: Context) {}

    final class Probe: UIViewController {
        let size: CGSize
        let fitsWindow: Bool
        let cornerRadius: CGFloat?
        init(size: CGSize, fitsWindow: Bool = false, cornerRadius: CGFloat? = nil) {
            self.size = size
            self.fitsWindow = fitsWindow
            self.cornerRadius = cornerRadius
            super.init(nibName: nil, bundle: nil)
            view.isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        /// `size` inside `window` less 40 pt each way (the sheet keeps a margin of the window around it).
        static func fitted(_ size: CGSize, in window: CGSize?) -> CGSize {
            guard let window else { return size }
            return CGSize(width: min(size.width, window.width - 80), height: min(size.height, window.height - 80))
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            apply()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            apply()
        }

        /// The outermost parent is the controller the sheet presents.
        private func apply() {
            var root: UIViewController = self
            while let parent = root.parent { root = parent }
            // The Mac: SwiftUI's fitted form sizing already sets the sheet's size, and the sheet's size is the
            // window's minimum size there. A second, different size set here on every layout made the two take turns,
            // and AppKit stopped the endless constraint passes with an exception (Settings crashed on Cmd-comma).
            if !InputStyleMode.isPointerFirst {
                let size = fitsWindow ? Self.fitted(size, in: view.window?.bounds.size) : size
                if root.preferredContentSize != size { root.preferredContentSize = size }
            }
            // The UIKit-presented sheet (the editor's link) too: SwiftUI's `presentationCornerRadius` covers only its own.
            if let cornerRadius, let sheet = root.sheetPresentationController, sheet.preferredCornerRadius != cornerRadius {
                sheet.preferredCornerRadius = cornerRadius
            }
        }
    }
}

private struct SettingsPageChrome: ViewModifier {
    let title: String
    let showsDone: Bool
    var root = false
    var top: CGFloat = 0
    var sectionSpacing: CGFloat?
    var rowHeight = SettingsMetrics.rowHeight
    @Environment(\.settingsDismiss) private var close
    @Environment(\.settingsInWindow) private var inWindow

    func body(content: Content) -> some View {
        content
            .listStyle(.insetGrouped)
            // Rows keep the system body style, so they follow the user's Text Size like
            // system lists (15 pt at Small); the pitch stays 50 pt there.
            // Mac: rows at macOS density (`SettingsMac`), and its smaller switches.
            .environment(\.defaultMinListRowHeight, SettingsMac.rowHeight(rowHeight))
            .listSectionSpacing(sectionSpacing.map { .custom($0) }
                                ?? (SettingsMac.isOn ? .custom(SettingsMac.sectionSpacing) : .default))
            .settingsMacSwitches()
            // The first card sits 112 pt under the sheet's top edge (102 by default).
            .contentMargins(.top, (root ? SettingsMetrics.rootTopInset : SettingsMetrics.topInset) + top,
                            for: .scrollContent)
            // Without this, the last card of a page that scrolls ends on the sheet's bottom edge
            // (Reset to Default Accessories Layout, 0 pt).
            .contentMargins(.bottom, SettingsMetrics.bottomInset, for: .scrollContent)
            // The scroll area ends 16 pt above the sheet's bottom edge, so a card that
            // runs on is cut by a straight edge inside the sheet, not sliced by its rounded corners.
            .padding(.bottom, SettingsMetrics.cornerClearance)
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // The Mac's Settings window closes as a window does (Command-W, its close button).
                if showsDone && !inWindow {
                    ToolbarItem(placement: .confirmationAction) {
                        SettingsDoneButton { close() }
                    }
                }
            }
    }
}

/// The blue round check that closes the sheet.
struct SettingsDoneButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            ConfirmCheckLabel()
        }
        .confirmCheckStyle()
        .accessibilityLabel("Done")
        .accessibilityIdentifier("settings.done")
    }
}

/// A row with a value on the right that pushes a page (`Smart Stylus  None >`).
struct SettingsValueLink<Destination: View>: View {
    let title: String
    let value: String
    let identifier: String
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        SettingsLink(destination: destination) {
            LabeledContent(title, value: value)
        }
        .accessibilityIdentifier(identifier)
    }
}

/// A pushed single-choice list with a check on the selected row (`Smart Stylus`, `Sensitivity`).
struct SettingsChoiceList<Value: Hashable & Identifiable>: View {
    let title: String
    let values: [Value]
    @Binding var selection: Value
    let label: (Value) -> String
    var identifier: (Value) -> String = { "choice.\($0.id)" }

    var body: some View {
        List {
            Section {
                ForEach(values) { v in
                    Button {
                        selection = v
                    } label: {
                        HStack {
                            Text(label(v)).foregroundStyle(.primary).settingsMacRowTrim()
                            Spacer()
                            if v == selection {
                                Image(systemName: "checkmark").foregroundStyle(Color.nibAccent)
                                    .fontWeight(.semibold)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .settingsRowHover()
                    .accessibilityAddTraits(v == selection ? .isSelected : [])
                    .accessibilityIdentifier(identifier(v))
                }
            }
        }
        .settingsPage(title)
    }
}
