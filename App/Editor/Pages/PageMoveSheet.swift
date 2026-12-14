import SwiftUI
import UIKit
import NibFormat
import NibStore

/// Move to... for pages: the `Select a Location` sheet. A round
/// close button, the title and a capsule with the filter menu (Documents and Folders / Folders Only;
/// Date / Name / Type) and New Folder; a header row with the pages' thumbnail, `N page(s) from
/// 'Title'` and the folder; a search field; the library as a card of rows (Documents with a check
/// and a disclosure chevron, then its notebooks and folders, folders open with a chevron); and the
/// blue `Create New Document` capsule at the bottom.
///
/// Tapping a notebook moves the pages to its end. Notebooks that cannot take pages are dimmed: this
/// one, whiteboards and text documents, notebooks open in a window (two live sessions on one package
/// would make conflict pages) and locked notebooks that were not unlocked in this session.
struct PageMoveSheet: View {
    let store: LibraryStore
    let pageCount: Int
    let sourceTitle: String
    let sourceURL: URL
    let thumbnail: UIImage?
    /// What can receive the items: notebooks for pages, whiteboards for boards.
    var targetKind: DocumentKind = .notebook
    /// The moved thing, singular and plural (`page`, `pages`; `board`, `boards`).
    var noun: (String, String) = ("page", "pages")
    /// A notebook in some window's tab bar: it is live or will open with its own session.
    let isOpenSomewhere: (LibraryItem) -> Bool
    /// The user picked a notebook (`.notebook`) or Create New Document (`.newNotebook`).
    let onPick: (PageMoveDestination) -> Void

    enum Show: String, CaseIterable, Identifiable {
        // The same words as the library's Move sheet.
        case all = "All Items", folders = "Folders"
        var id: String { rawValue }
    }
    enum Order: String, CaseIterable, Identifiable {
        case date = "Date Edited", name = "Name", type = "Kind"
        var id: String { rawValue }
    }

    /// The sheet's title and its new-document action, in Nib's words (were "Select a Location" and
    /// "Create New Document").
    private var titleText: String { targetKind == .whiteboard ? "Choose a Whiteboard" : "Choose a Notebook" }
    private var newDocumentText: String { targetKind == .whiteboard ? "Start a New Whiteboard" : "Start a New Notebook" }

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var show: Show = .all
    @State private var order: Order = .name
    @State private var folder = ""
    @State private var expanded = true
    @State private var kinds: [URL: DocumentKind] = [:]
    @State private var newFolder = false
    @State private var naming = false
    @State private var newTitle = ""

    private var sourceFolder: String {
        let path = store.relativePath(of: sourceURL)
        return (path as NSString).deletingLastPathComponent
    }

    private func folderTitle(_ path: String) -> String {
        path.isEmpty ? "Documents" : (path.split(separator: "/").last.map(String.init) ?? path)
    }

    func rows(in folder: String) -> [LibraryItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        var list = store.items.filter { item in
            if !q.isEmpty { return item.title.localizedStandardContains(q) }
            return item.entry.parentPath == folder
        }
        if show == .folders { list = list.filter(\.isFolder) }
        switch order {
        case .date: list.sort { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
        case .name: list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .type: list.sort { ($0.isFolder ? 0 : 1, $0.title.lowercased()) < ($1.isFolder ? 0 : 1, $1.title.lowercased()) }
        }
        return list
    }

    /// Why a notebook cannot take the pages (nil: it can).
    func refusal(_ item: LibraryItem) -> String? {
        if item.url.standardizedFileURL == sourceURL.standardizedFileURL {
            return targetKind == .whiteboard ? "This whiteboard" : "This notebook"
        }
        let kind = kinds[item.url] ?? .notebook
        if kind != targetKind {
            switch kind {
            case .whiteboard: return "Whiteboard"
            case .textDocument: return "Text document"
            case .studySet: return "Study set"
            case .markdown: return "Markdown note"
            default: return "Notebook"
            }
        }
        if isOpenSomewhere(item) { return "Open in a tab" }
        if PackageFiles.needsUnlock(item.url) { return "Locked" }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            source
            searchField
            ScrollView {
                VStack(spacing: 0) { card }
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(white: 1, opacity: 0.07)))
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
            .scrollIndicators(.hidden)
            // The list ends above the button's band; it ran
            // under the button when the button was an overlay.
            createButton
                .padding(.top, 10)
        }
        .background(Color(uiColor: .secondarySystemBackground).ignoresSafeArea())
        .task { await loadKinds() }
        .sheet(isPresented: $newFolder) { NewFolderSheet(store: store, folder: folder) }
        .alert(newDocumentText, isPresented: $naming) {
            TextField("Untitled", text: $newTitle)
                .accessibilityIdentifier("moveTo.newTitle")
            Button("Cancel", role: .cancel) {}
            Button("Create") { create() }
        } message: {
            Text("The \(pageCount == 1 ? noun.0 : noun.1) move\(pageCount == 1 ? "s" : "") into a new \(targetKind == .whiteboard ? "whiteboard" : "notebook") in \u{201C}\(folderTitle(folder))\u{201D}.")
        }
    }

    private func loadKinds() async {
        let urls = store.items.filter(\.isNotebook).map(\.url)
        let found = await Task.detached { Dictionary(uniqueKeysWithValues: urls.map { ($0, DocumentKind.of(package: $0)) }) }.value
        kinds = found
    }

    // MARK: Parts

    /// Show and Sort: the app's own menu on the Mac (`PointerMenu`), else the system's.
    @ViewBuilder private var filterMenu: some View {
        let label = Image(nib: "line.3.horizontal.decrease")
            .font(.system(size: 18))
            .frame(width: 49, height: 44)
        if PointerMenu.isOn {
            PointerMenuButton(id: "moveTo.filter.menu", items: {
                PointerMenuItem.sections([
                    ("Show", Show.allCases.map { s in
                        .action(s.rawValue, checked: show == s, id: "moveTo.show.\(s.id)") { show = s }
                    }),
                    ("Sort", Order.allCases.map { o in
                        .action(o.rawValue, checked: order == o, id: "moveTo.sort.\(o.id)") { order = o }
                    }),
                ])
            }) { label }
                .buttonStyle(.plain)
        } else {
            Menu {
                Picker("Show", selection: $show) {
                    ForEach(Show.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
                Picker("Sort", selection: $order) {
                    ForEach(Order.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                label
            }
        }
    }

    /// Close 44 at (14, 9), title 17 semibold centred at y 30, capsule 98 by 44 at the right.
    private var header: some View {
        ZStack {
            Text(titleText)
                .font(.system(size: 17, weight: .semibold))
            HStack {
                SheetCircleButton(kind: .cancel, identifier: "moveTo.cancel") { dismiss() }
                    .accessibilityLabel("Close")
                Spacer()
                HStack(spacing: 0) {
                    filterMenu
                        .accessibilityLabel("Filter and Sort")
                        .accessibilityIdentifier("moveTo.filter")
                    Button { newFolder = true } label: {
                        Image(nib: "folder.badge.plus")
                            .font(.system(size: 18))
                            .frame(width: 49, height: 44)
                    }
                    .accessibilityLabel("New Folder")
                    .accessibilityIdentifier("moveTo.newFolder")
                }
                .foregroundStyle(.primary)
                .background(Capsule().fill(Color(white: 1, opacity: 0.12)))
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 62)
    }

    /// Thumbnail 50 by 64 at x 33, title 15 semibold and the folder 13 grey.
    private var source: some View {
        HStack(spacing: 22) {
            Group {
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().aspectRatio(contentMode: .fit)
                } else {
                    RoundedRectangle(cornerRadius: 2).fill(Color.white)
                }
            }
            .frame(width: 50, height: 64)
            .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
            VStack(alignment: .leading, spacing: 4) {
                // Nib's words (was "1 page from 'Title'").
                Text("\(pageCount) \(pageCount == 1 ? noun.0 : noun.1) of \(sourceTitle)")
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Text(folderTitle(sourceFolder))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.leading, 33)
        .padding(.trailing, 16)
        .frame(height: 88)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("moveTo.source")
    }

    /// 542 by 40 at x 16, 10 pt corners.
    private var searchField: some View {
        HStack(spacing: 8) {
            Image(nib: "search").foregroundStyle(.secondary)
            TextField("Search", text: $query)
                .textFieldStyle(.plain)
                .accessibilityIdentifier("moveTo.search")
            if !query.isEmpty {
                Button { query = "" } label: { Image(nib: "xmark.circle.fill").fontWeight(.light).foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
            }
        }
        .font(.system(size: 16))
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(white: 1, opacity: 0.1)))
        .padding(.horizontal, 16)
        .padding(.bottom, 18)
    }

    @ViewBuilder private var card: some View {
        if query.isEmpty {
            folderHeader
            if expanded {
                let list = rows(in: folder)
                ForEach(list) { item in
                    Divider().padding(.leading, 56)
                    row(item)
                }
                if list.isEmpty {
                    Divider().padding(.leading, 56)
                    Text(show == .folders ? "No folders" : "Empty folder")
                        .font(.system(size: 15)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 56).frame(height: 44)
                }
            }
        } else {
            let list = rows(in: folder)
            ForEach(Array(list.enumerated()), id: \.element.id) { n, item in
                if n > 0 { Divider().padding(.leading, 56) }
                row(item)
            }
            if list.isEmpty {
                // Identity drawings (panels lot): a folder and an empty magnifier over the line, its size reserved.
                VStack(spacing: 8) {
                    InkStill("panels-move-no-results", accessibilityLabel: "").frame(width: 130, height: 54)
                    Text("No Results").font(.system(size: 15)).foregroundStyle(.secondary)
                }
                // The card's full width, as its rows: hugging the picture it read as a stray box.
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
            }
        }
    }

    /// The folder being shown (Documents at the top): a blue folder, its name, a check (Create New
    /// Document goes here) and the chevron that folds the list. Inside a folder, a back chevron.
    private var folderHeader: some View {
        HStack(spacing: 12) {
            if !folder.isEmpty {
                Button {
                    folder = (folder as NSString).deletingLastPathComponent
                } label: {
                    Image(nib: "chevron.left").font(.system(size: 15, weight: .light)).frame(width: 28, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back")
                .accessibilityIdentifier("moveTo.back")
            }
            Image(nib: "folder.fill")
                .font(.system(size: 20))
                .foregroundStyle(Color(red: 0.25, green: 0.66, blue: 0.96))
                .frame(width: 26)
            Text(folderTitle(folder)).font(.system(size: 16, weight: .medium))
            Spacer()
            Image(nib: "checkmark").fontWeight(.light).foregroundStyle(Color.accentColor)
            Button { withAnimation(NibMotion.curve(NibMotion.panel)) { expanded.toggle() } } label: {
                Image(nib: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 15, weight: .light)).foregroundStyle(.secondary).frame(width: 30, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded ? "Collapse" : "Expand")
            .accessibilityIdentifier("moveTo.expand")
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(height: 44)
        .accessibilityIdentifier("moveTo.folder")
    }

    @ViewBuilder private func row(_ item: LibraryItem) -> some View {
        if item.isFolder {
            Button { folder = item.entry.relativePath; expanded = true } label: {
                HStack(spacing: 12) {
                    FolderGlyph(rgba: item.folderColor).frame(width: 26, height: 22)
                    Text(item.title).font(.system(size: 16)).lineLimit(1)
                    Spacer()
                    Image(nib: "chevron.right").font(.system(size: 15, weight: .light)).foregroundStyle(.secondary)
                }
                .padding(.leading, 14).padding(.trailing, 16)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("moveTo.folder.\(item.title)")
        } else {
            let why = refusal(item)
            Button {
                guard why == nil else { return }
                onPick(.notebook(item.url))
                dismiss()
            } label: {
                HStack(spacing: 12) {
                    NotebookCover(title: item.title, info: item.info, url: item.url, showsTitle: false)
                        .frame(width: 22, height: 28)
                        .frame(width: 26)
                    Text(item.title).font(.system(size: 16)).lineLimit(1)
                    Spacer()
                    if let why {
                        Text(why).font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(why == nil ? Color.primary : Color.secondary)
                .padding(.leading, 14).padding(.trailing, 16)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(why != nil)
            .accessibilityIdentifier("moveTo.notebook.\(item.title)")
        }
    }

    /// 512 by 44 at x 31, 26 pt from the bottom, blue capsule, 15 pt medium white text.
    private var createButton: some View {
        Button {
            newTitle = "\(sourceTitle) \((pageCount == 1 ? noun.0 : noun.1).capitalized)"
            naming = true
        } label: {
            Text(newDocumentText)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(Capsule().fill(Color(red: 0.07, green: 0.47, blue: 0.82)))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 31)
        .padding(.bottom, 16)
        .accessibilityIdentifier("moveTo.createNew")
    }

    private func create() {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let folderPath = folder
        Task {
            let gather = await store.gathered()
            onPick(.newNotebook(title: title.isEmpty ? "Untitled" : title, folder: store.folderURL(folderPath),
                                gather: gather, knownNames: store.knownNames(in: folderPath)))
            dismiss()
        }
    }
}

/// Presents the sheet from UIKit at 574 by 652 points.
@MainActor
enum PageMoveSheetPresenter {
    static let size = CGSize(width: 574, height: 652)

    static func make(_ sheet: PageMoveSheet) -> UIViewController {
        let host = UIHostingController(rootView: sheet)
        host.modalPresentationStyle = .formSheet
        host.preferredContentSize = size
        host.view.accessibilityIdentifier = "moveTo.sheet"
        return host
    }
}
