import SwiftUI
import UIKit
import NibFormat
import NibRender

/// What the `+ New` panel can make, in the panel's reading order: Write, Bring In, Record and Organize.
enum NewPanelItem: String, CaseIterable, Identifiable {
    case notebook, whiteboard, textDoc, hybridDoc, markdownNote, quickNote
    case importFiles, image, scan, takePhoto, convertFile, openVault
    case quickRecord, studySet, folder, fromTemplate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .notebook: "Notebook"
        case .whiteboard: "Whiteboard"
        case .textDoc: "Document"
        case .hybridDoc: "Hybrid Document"
        case .markdownNote: "Markdown Note"
        case .quickNote: "Quick Note"
        case .importFiles: "Import from Files"
        case .image: "Photo Library"
        case .scan: "Scan Document"
        case .takePhoto: "Camera"
        case .convertFile: "Convert a File\u{2026}"
        case .openVault: "Open Vault Folder\u{2026}"
        case .quickRecord: "Record Audio"
        case .studySet: "Study Set"
        case .folder: "Folder"
        case .fromTemplate: "From Template\u{2026}"
        }
    }

    var symbol: String {
        switch self {
        case .notebook: "notebook"
        case .whiteboard: "whiteboard"
        case .textDoc: "textdoc"
        case .hybridDoc: "doc.richtext"
        case .markdownNote: "number"
        case .quickNote: "quicknote"
        case .importFiles: "square.and.arrow.down"
        case .image: "image"
        case .scan: "doc.viewfinder"
        case .takePhoto: "camera"
        case .convertFile: "arrow.left.arrow.right"
        case .openVault: "books.vertical"
        case .quickRecord: "record"
        case .studySet: "studyset"
        case .folder: "folder"
        case .fromTemplate: "doc.on.doc"
        }
    }

    /// Accessibility identifiers kept from the earlier New menu (`library.new.notebook`, ...).
    var identifier: String {
        switch self {
        case .importFiles: "library.new.import"
        default: "library.new.\(rawValue)"
        }
    }

    /// Scan Document and Camera need a camera (none on the Mac or the simulator): shown, but disabled.
    var isAvailable: Bool {
        switch self {
        case .scan: AddPageSources.canScan
        case .takePhoto: AddPageSources.canTakePhoto
        default: true
        }
    }
}

/// The New panel:
/// plain rows straight on the system popover material, on one two-column grid. Write (Notebook, Whiteboard,
/// Document, Hybrid Document, Markdown Note, Quick Note) | Bring In (Import from Files, Photo Library, Scan Document,
/// Camera, Convert a File, Open Vault Folder); a hairline;
/// Record and Organize (Record Audio | Study Set, then Folder on the left). 500 pt wide: 12 pt side insets,
/// two 232 pt columns 12 pt apart. Headers 30 pt, rows 44 pt, 8 pt above the first header, 20 pt under the
/// last row. Icons 22 pt in the accent text colour, labels 16 pt.
struct NewPanel: View {
    /// iPhone: one column of full-width rows in a sheet (`NewPanelPresenter`), the same rows and groups.
    var compact = false
    let choose: (NewPanelItem) -> Void

    /// The iPhone sheet's height for every row: 16 pt top, three groups (a 30 pt header and 44 pt rows) with a 26 pt
    /// hairline band between them, 20 pt bottom.
    static let compactHeight: CGFloat = 16 + (30 + 6 * 44) + (30 + 6 * 44) + (30 + 4 * 44) + 26 * 2 + 20

    static let width: CGFloat = 500
    static let inset: CGFloat = 12
    static let columnWidth: CGFloat = 232
    static let columnGap: CGFloat = 12
    static let headerHeight: CGFloat = 30
    static let rowHeight: CGFloat = 44
    /// The popover's corner (tokens: popovers and menus 26). A pressed row's highlight sits `inset` in from
    /// the popover's side, so its corner is `corner - inset` (nested radii).
    static let corner: CGFloat = 26
    static var rowCorner: CGFloat { corner - inset }

    /// The same on iPhone: a board without ink still holds text boxes, sticky notes, shapes, templates and images,
    /// and its viewer is laid out for a phone (`PhoneChrome`).
    /// The three document kinds (Document, Hybrid Document, Markdown Note) each have a row; the kind can be switched
    /// later from the document's own tab menu (TextDocKind.swift).
    static let write: [NewPanelItem] = [.notebook, .whiteboard, .textDoc, .hybridDoc, .markdownNote, .quickNote]
    /// Convert a File: Markdown to Word or Word to Markdown, by the picked file (`TextConverter`); nothing is added.
    /// Open Vault Folder: an Obsidian vault (or any folder of Markdown files) under Vaults in the sidebar, not copied
    /// (`OpenVaults`).
    static let bringIn: [NewPanelItem] = [.importFiles, .image, .scan, .takePhoto, .convertFile, .openVault]
    /// Record and Organize; From Template takes the grid's empty cell beside Folder.
    static let organize: [NewPanelItem] = [.quickRecord, .studySet, .folder, .fromTemplate]

    /// Group headers: #58585D in light (the tokens' #6C6C70 drops to 4.04:1 on the glass over a dark cover;
    /// this keeps 5.47:1), the secondary label in dark.
    static let headerColor = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 235 / 255, green: 235 / 255, blue: 245 / 255, alpha: 0.68)
        : UIColor(red: 0x58 / 255, green: 0x58 / 255, blue: 0x5D / 255, alpha: 1) })
    /// Tint over the popover's glass (tokens menuMaterial).
    static let materialTint = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 37 / 255, green: 37 / 255, blue: 40 / 255, alpha: 0.92)
        : UIColor(red: 246 / 255, green: 246 / 255, blue: 248 / 255, alpha: 0.92) }
    static let hairline = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 84 / 255, green: 84 / 255, blue: 88 / 255, alpha: 0.65)
        : UIColor(red: 60 / 255, green: 60 / 255, blue: 67 / 255, alpha: 0.18) })

    var body: some View {
        if compact { compactBody } else { wideBody }
    }

    private var compactBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                column("Write", Self.write)
                compactHairline
                column("Bring In", Self.bringIn)
                compactHairline
                column("Record and Organize", NewPanel.organize)
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 20)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var compactHairline: some View {
        Self.hairline
            .frame(height: 1)
            .padding(.horizontal, 12)
            .padding(.top, 13)
            .padding(.bottom, 12)
            .accessibilityHidden(true)
    }

    /// Full rows on iPhone, the 232 pt column on iPad.
    private func cellFrame<V: View>(_ view: V, height: CGFloat, alignment: Alignment) -> some View {
        Group {
            if compact {
                view.frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: alignment)
            } else {
                view.frame(width: Self.columnWidth, height: height, alignment: alignment)
            }
        }
    }

    private var wideBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: Self.columnGap) {
                column("Write", Self.write)
                column("Bring In", Self.bringIn)
            }
            Self.hairline
                .frame(height: 1)
                .padding(.horizontal, 12)
                .padding(.top, 13)
                .padding(.bottom, 12)
                .accessibilityHidden(true)
            header("Record and Organize")
            HStack(spacing: Self.columnGap) {
                row(.quickRecord)
                row(.studySet)
            }
            HStack(spacing: Self.columnGap) {
                row(.folder)
                row(.fromTemplate)
            }
        }
        .padding(.horizontal, Self.inset)
        .padding(.top, 8)
        .padding(.bottom, 20)
        .frame(width: Self.width)
        // No background and no accessibility container of its own: the popover is the surface and the
        // container (a SwiftUI `.contain` container is framed as the union of its children, not the card).
    }

    private func column(_ title: String, _ items: [NewPanelItem]) -> some View {
        let stack = VStack(alignment: .leading, spacing: 0) {
            header(title)
            ForEach(items) { row($0) }
        }
        return Group {
            if compact { stack.frame(maxWidth: .infinity, alignment: .leading) } else { stack.frame(width: Self.columnWidth) }
        }
    }

    /// 13 pt semibold, 12 pt in from the column, its baseline 6 pt above the first row.
    private func header(_ title: String) -> some View {
        cellFrame(Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Self.headerColor)
            .padding(.leading, 12)
            .padding(.bottom, 6), height: Self.headerHeight, alignment: .bottomLeading)
            .accessibilityAddTraits(.isHeader)
    }

    /// Icon 11 pt in from the column, label 46 pt in; the whole 232 x 44 cell is the target.
    private func row(_ item: NewPanelItem) -> some View {
        Button { choose(item) } label: {
            HStack(spacing: 0) {
                Image(nib: item.symbol)
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(item.isAvailable ? Color.nibAccentText : Color(uiColor: .tertiaryLabel))
                    .frame(width: 22, height: 22)
                    .padding(.leading, 11)
                Text(item.title)
                    .font(.system(size: 16))
                    .foregroundStyle(item.isAvailable ? Color.primary : Color(uiColor: .tertiaryLabel))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .padding(.leading, 13)
                Spacer(minLength: 0)
            }
            .modifier(RowFrame(compact: compact))
            .contentShape(RoundedRectangle(cornerRadius: Self.rowCorner, style: .continuous))
        }
        .buttonStyle(NewPanelRowStyle(corner: Self.rowCorner))
        .disabled(!item.isAvailable)
        .accessibilityLabel(item.title)
        .accessibilityIdentifier(item.identifier)
    }
}

/// The Mac (pointer first): the New panel's rows as a native menu from `+ New`, in the panel's groups and order, so
/// the arrow keys, Return, Escape and type-to-select work as in any Mac menu. Rows this Mac cannot use (Scan Document
/// and Camera need a camera) are left out rather than shown dimmed. Notebook and Folder show the library's
/// Command-N and Shift-Command-N.
struct NewPanelMenuItems: View {
    let choose: (NewPanelItem) -> Void

    var body: some View {
        Section("Write") { rows(NewPanel.write) }
        Section("Bring In") { rows(NewPanel.bringIn) }
        Section("Record and Organize") { rows(NewPanel.organize) }
    }

    /// The same rows for the app's own Mac menu (`PointerMenu`, the default on the Mac): the iPad panel's icons, its
    /// three groups with their headers, Command-N and Shift-Command-N shown at the trailing edge.
    @MainActor
    static func pointerItems(choose: @escaping (NewPanelItem) -> Void) -> [PointerMenuItem] {
        func rows(_ items: [NewPanelItem]) -> [PointerMenuItem] {
            items.filter(\.isAvailable).map { item in
                .action(item.title, icon: item.symbol,
                        shortcut: item == .notebook ? "⌘N" : item == .folder ? "⇧⌘N" : nil,
                        id: item.identifier) { choose(item) }
            }
        }
        return PointerMenuItem.sections([
            ("Write", rows(NewPanel.write)),
            ("Bring In", rows(NewPanel.bringIn)),
            ("Record and Organize", rows(NewPanel.organize)),
        ])
    }

    private func rows(_ items: [NewPanelItem]) -> some View {
        ForEach(items.filter(\.isAvailable)) { item in
            Button { choose(item) } label: {
                Label { Text(item.title) } icon: { Image(nib: item.symbol) }
            }
            .modifier(NewItemShortcut(item: item))
            .accessibilityIdentifier(item.identifier)
        }
    }
}

/// The shortcut a New menu row shows (the library's own Command-N and Shift-Command-N, `LibraryBrowser`).
private struct NewItemShortcut: ViewModifier {
    let item: NewPanelItem

    func body(content: Content) -> some View {
        switch item {
        case .notebook: content.keyboardShortcut("n", modifiers: .command)
        case .folder: content.keyboardShortcut("n", modifiers: [.command, .shift])
        default: content
        }
    }
}

/// A row's cell: 232 x 44 on iPad, the sheet's width on iPhone.
private struct RowFrame: ViewModifier {
    let compact: Bool
    func body(content: Content) -> some View {
        if compact {
            content.frame(maxWidth: .infinity, minHeight: NewPanel.rowHeight, maxHeight: NewPanel.rowHeight)
        } else {
            content.frame(width: NewPanel.columnWidth, height: NewPanel.rowHeight)
        }
    }
}

/// A pressed row darkens a little under a rounded rect whose corner nests in the popover's.
private struct NewPanelRowStyle: ButtonStyle {
    let corner: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: corner, style: .continuous).fill(Color.primary.opacity(0.08))
                }
            }
    }
}

/// Scan Document and Camera from the New panel: `AddPageSources` (VisionKit document
/// camera, the camera picker) makes a PDF with a page per scanned sheet or photo, and the library
/// turns it into a notebook. Kept alive while the camera is up (it is the camera's delegate).
@MainActor
final class LibraryCapture {
    private var sources: AddPageSources?
    private var job: UUID?

    func start(_ item: NewPanelItem, title: String, onStart: (() -> Void)? = nil, onPDF: @escaping (Data, String) -> Void,
               onError: @escaping (String) -> Void) {
        guard let host = Self.presenter() else { return }
        // Each job lets go of its sources only while they are still the latest (a capture started while this one's
        // sheets were read keeps its own).
        let job = UUID()
        self.job = job
        let sources = AddPageSources(onPDF: { [weak self] pdf, _ in
            if self?.job == job { self?.sources = nil }
            onPDF(pdf, title)
        }, onError: { [weak self] message in
            if self?.job == job { self?.sources = nil }
            onError(message)
        })
        sources.onStart = onStart
        self.sources = sources
        switch item {
        case .scan: sources.scan(from: host)
        case .takePhoto: sources.takePhoto(from: host)
        default: self.sources = nil
        }
    }

    /// The front-most controller of the key window, to present the camera from.
    static func presenter() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
        var top = window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}

extension LibraryStore {
    /// The folder Quick Notes go into, at the top of the library.
    static let quickNotesFolder = "Quick Notes"

    /// `+ New > Quick Note`: an `Untitled (Draft)` with one page of
    /// cream squared paper at Nib Standard size, in the `Quick Notes` folder (made on first use).
    /// Returns its URL.
    /// Quick Note from the New panel: the notebook is made from the row's tap, while the panel closes (the closing
    /// popover keeps its presenter busy about 250 ms, and the editor can only come up after it), instead of after it.
    /// `takeQuickNote` hands the same note to the panel's choice. The note used to be made only then.
    func startQuickNote() {
        guard quickNoteAhead == nil else { return }
        quickNoteAhead = Task { await createQuickNote() }
    }

    /// The Quick Note started at the tap (or a new one).
    func takeQuickNote() -> Task<URL?, Never> {
        let made = quickNoteAhead ?? Task { await createQuickNote() }
        quickNoteAhead = nil
        return made
    }

    func createQuickNote() async -> URL? {
        let folder = Self.quickNotesFolder
        if !children(of: "").contains(where: { $0.isFolder && $0.title == folder }) {
            await createFolder(name: folder, color: RGBA(hex: "#F2A93BFF")!, in: "", animated: false)
        }
        guard children(of: "").contains(where: { $0.isFolder && $0.title == folder }) else { return nil }
        let defaults = NotebookDefaults(pageSize: PaperCatalog.standard.portrait,
                                        paper: PaperCatalog.paper(PaperCatalog.grid, color: PaperCatalog.yellow))
        return await createNotebook(title: "Untitled (Draft)", cover: nil, defaults: defaults, in: folder)
    }

    /// Quick Note on the Mac and the iPhone, which cannot write ink (`NewDefault`): a new Document in the
    /// same `Quick Notes` folder, opened at once.
    func createQuickDocument(seam: EditorSeam) async {
        let folder = Self.quickNotesFolder
        if !children(of: "").contains(where: { $0.isFolder && $0.title == folder }) {
            await createFolder(name: folder, color: RGBA(hex: "#F2A93BFF")!, in: "", animated: false)
        }
        guard children(of: "").contains(where: { $0.isFolder && $0.title == folder }) else { return }
        await createTextDocument(in: folder, seam: seam, markdownTyping: false)
    }
}
