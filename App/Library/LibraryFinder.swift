import SwiftUI
import UIKit
import UniformTypeIdentifiers
import NibFormat
import NibStore

/// Mac: the library and Finder (the iPad and iPhone are unchanged).
/// - Files dragged from Finder onto a library page import into the folder it shows, through the same paths as
///   File > Import (PDF, images, Betternotes notebooks, notebooks for the import, Word and Markdown files).
/// - An item dragged from the library to Finder is written there as a PDF (the Export sheet's default, without
///   handwriting recognition); inside the library the drag still carries the item's path (moves into folders).
/// - File > Open (Command-O with nothing selected) shows the Mac open panel and imports what is picked.
@MainActor
enum LibraryFinder {
    static var isOn: Bool { MacWindows.isOn }

    /// The type that marks a drag from the library itself, so a drop on the library never imports its own items.
    static let libraryItemType = "com.matyasrathonyi.nib.library-item"

    /// What a file dragged from Finder carries on the Mac, next to its own type (`net.daringfireball.markdown`,
    /// `public.folder`, `com.adobe.pdf`): no file URL and no suggested name (seen with real Finder drags on macOS 27).
    /// The file itself comes from an in-place file representation (`fileURLs`).
    static let finderNodeType = "com.apple.finder.node"
    /// The types a library drop site takes: its own items, file URLs (other apps) and Finder's files.
    static let dropTypes: [UTType] = [UTType(importedAs: libraryItemType, conformingTo: .data), .fileURL,
                                      UTType(importedAs: finderNodeType)]
    /// The same without the library's own items (a library page; `FinderFileDrop`).
    static let fileDropTypes: [UTType] = [.fileURL, UTType(importedAs: finderNodeType)]

    /// A dragged file: a file URL, or a Finder file.
    static func isFile(_ provider: NSItemProvider) -> Bool {
        provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            || provider.registeredTypeIdentifiers.contains(finderNodeType)
    }

    // MARK: Dropping files from Finder

    /// While a drag is over the library: true for the library's own items (they move) and for Finder files of which
    /// at least one can be imported; false shows the no-drop cursor (`FinderDrop.accepts`).
    static func accepts(_ providers: [NSItemProvider]) -> Bool {
        if providers.contains(where: { $0.hasItemConformingToTypeIdentifier(libraryItemType) }) { return true }
        let files = providers.filter(isFile)
        return FinderDrop.accepts(named: files.map { ($0.registeredTypeIdentifiers, $0.suggestedName) })
    }

    /// The files of a drop from Finder (file URLs), in the order dropped. A drag from the library is not one.
    static func fileURLs(from providers: [NSItemProvider]) async -> [URL] {
        guard !providers.contains(where: { $0.hasItemConformingToTypeIdentifier(libraryItemType) }) else { return [] }
        var urls: [URL] = []
        for provider in providers where isFile(provider) {
            if let url = await fileURL(of: provider) { urls.append(url) }
        }
        return urls
    }

    /// The dragged file itself: its file URL, or for a Finder file the file in place (its own type's in-place
    /// representation; a folder's too). When the provider gives only a copy, it is copied again into a folder of its
    /// own in the temporary directory, since the provider deletes its copy after the callback (the system clears
    /// the temporary directory).
    private static func fileURL(of provider: NSItemProvider) async -> URL? {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let url: URL? = await withCheckedContinuation { done in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) }
            }
            return url?.isFileURL == true ? url : nil
        }
        guard let type = provider.registeredTypeIdentifiers.first(where: { $0 != finderNodeType }) else { return nil }
        return await withCheckedContinuation { done in
            _ = provider.loadInPlaceFileRepresentation(forTypeIdentifier: type) { url, inPlace, _ in
                guard let url else { return done.resume(returning: nil) }
                if inPlace { return done.resume(returning: url) }
                let folder = FileManager.default.temporaryDirectory
                    .appendingPathComponent("FinderDrops/\(UUID().uuidString)", isDirectory: true)
                let copy = folder.appendingPathComponent(url.lastPathComponent)
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: url, to: copy)
                    done.resume(returning: copy)
                } catch {
                    done.resume(returning: nil)
                }
            }
        }
    }

    /// A drop on a folder tile: library items move into the folder (their paths, as before); files from Finder
    /// import into it, without opening one (the folder stays where it is in the page).
    static func dropOnFolder(_ providers: [NSItemProvider], folder: String, actions: ItemActions) -> Bool {
        dropOnFolder(providers, move: { _ = actions.drop($0, folder) },
                     importFiles: actions.importFiles.map { f in { f($0, folder) } })
    }

    /// The same with the move and the import as closures (the Mac probe's `dropfolder:` step).
    static func dropOnFolder(_ providers: [NSItemProvider], move: @escaping ([String]) -> Void,
                             importFiles: (([URL]) -> Void)?) -> Bool {
        let own = providers.filter { $0.hasItemConformingToTypeIdentifier(libraryItemType) }
        if !own.isEmpty {
            Task { @MainActor in
                var paths: [String] = []
                for provider in own {
                    let data: Data? = await withCheckedContinuation { done in
                        _ = provider.loadDataRepresentation(forTypeIdentifier: libraryItemType) { data, _ in
                            done.resume(returning: data)
                        }
                    }
                    if let data, let path = String(data: data, encoding: .utf8) { paths.append(path) }
                }
                if !paths.isEmpty { move(paths) }
            }
            return true
        }
        guard providers.contains(where: isFile),
              let importFiles else { return false }
        Task { @MainActor in
            let urls = await fileURLs(from: providers)
            if !urls.isEmpty { importFiles(urls) }
        }
        return true
    }

    // MARK: Dragging items to Finder

    /// The drag of a library item: its path (moves inside the library, as before), and on the Mac the file Finder
    /// writes where it is dropped: a Markdown note as its `.md` file, a text document as a Word file, a notebook or a
    /// whiteboard as a PDF. Folders, locked documents and study sets carry the path only.
    /// On the Mac the path goes only as Nib's own type, never as plain text: Finder saves plain text as a text
    /// clipping of the path instead of taking the file, and `.ownProcess` does not hide it from Finder on Mac Catalyst
    /// (both seen with real drags).
    static func dragProvider(for item: LibraryItem) -> NSItemProvider {
        guard isOn else { return NSItemProvider(object: item.entry.relativePath as NSString) }
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: libraryItemType, visibility: .ownProcess) { done in
            done(Data(item.entry.relativePath.utf8), nil)
            return nil
        }
        guard item.isNotebook, item.info?.locked != true, !PackageFiles.needsUnlock(item.url) else { return provider }
        let url = item.url
        let title = item.title
        provider.suggestedName = NameRules.sanitize(title)
        if item.entry.isMarkdown {
            // As plain data with the name's extension: Mac Catalyst hands Finder a Markdown file (a plain text type)
            // as text, which Finder drops without a file; as data it asks for the file and keeps the name (seen with
            // real drags).
            provider.suggestedName = NameRules.sanitize(title) + ".md"
            provider.registerFileRepresentation(forTypeIdentifier: UTType.data.identifier, fileOptions: [],
                                                visibility: .all) { done in
                do { done(try markdownCopy(of: url, title: title), false, nil) } catch { done(nil, false, error) }
                return nil
            }
            return provider
        }
        if DocumentKind.of(package: url) == .textDocument {
            provider.registerFileRepresentation(forTypeIdentifier: UTType.wordDocument.identifier, fileOptions: [],
                                                visibility: .all) { done in
                let progress = Progress(totalUnitCount: 1)
                Task { @MainActor in
                    do {
                        done(try await docx(of: url, title: title), false, nil)
                    } catch {
                        done(nil, false, error)
                    }
                    progress.completedUnitCount = 1
                }
                return progress
            }
            return provider
        }
        // As data, as a note is: Finder got nothing from a PDF file representation either.
        provider.suggestedName = NameRules.sanitize(title) + ".pdf"
        provider.registerFileRepresentation(forTypeIdentifier: UTType.data.identifier, fileOptions: [],
                                            visibility: .all) { done in
            let progress = Progress(totalUnitCount: 1)
            Task { @MainActor in
                do {
                    let file = try await pdf(of: url, title: title)
                    done(file, false, nil)
                } catch {
                    done(nil, false, error)
                }
                progress.completedUnitCount = 1
            }
            return progress
        }
        return provider
    }

    /// A new temporary folder for a file dragged to Finder.
    nonisolated private static func dragFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "Drag-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A copy of a Markdown note in a new temporary folder, named after it.
    nonisolated static func markdownCopy(of url: URL, title: String) throws -> URL {
        let file = try dragFolder().appending(path: "\(NameRules.sanitize(title)).md")
        // Coordinated, so an open note's saved text is what goes and a cloud file is downloaded first.
        var coordinationError: NSError?
        var copyError: (any Error)?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { source in
            do { try FileManager.default.copyItem(at: source, to: file) } catch { copyError = error }
        }
        if let error = coordinationError ?? copyError { throw error }
        return file
    }

    /// A Word file of the text document at `url` in a new temporary folder, named after it.
    static func docx(of url: URL, title: String) async throws -> URL {
        let file = try dragFolder().appending(path: "\(NameRules.sanitize(title)).docx")
        try await DocumentKindExport.textDocx(url).write(to: file, options: .atomic)
        return file
    }

    /// A PDF of the document at `url` in a new temporary folder, named after it: notebooks through the Export
    /// sheet's default options, whiteboards and text documents through their own PDF export.
    static func pdf(of url: URL, title: String) async throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "Drag-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "\(NameRules.sanitize(title)).pdf")
        switch DocumentKind.of(package: url) {
        case .whiteboard:
            try await DocumentKindExport.whiteboardPDF(url).write(to: file, options: .atomic)
        case .textDocument:
            try await DocumentKindExport.textPDF(url).write(to: file, options: .atomic)
        case .studySet, .markdown:
            throw CocoaError(.featureUnsupported)
        default:
            var options = NotebookExport.Options()
            options.filename = title
            // A dragged PDF skips handwriting recognition: Finder waits for the file, and
            // once took about a minute for a 3-page notebook. The Export sheet keeps recognition on.
            options.recognizeHandwriting = false
            let made = try await LibraryExport.exportFiles(url, root: StorageSession.current?.store?.root,
                                                           options: options, directory: folder)
            guard let pdf = made.first(where: { $0.pathExtension.lowercased() == "pdf" }) else {
                throw CocoaError(.fileWriteUnknown)
            }
            return pdf
        }
        return file
    }

    // MARK: File > Open

    /// File > Open through the responder chain: the focused library page, else the app delegate.
    static func sendOpen() {
        UIApplication.shared.sendAction(NSSelectorFromString("nibOpenFiles:"), to: nil, from: nil, for: nil)
    }

    /// File > Open with nothing selected in a library page, or from an editor: the Mac open panel, then the picked
    /// files import into the library's top level (one file opens, as after Import).
    static func presentOpenPanel() {
        guard let scene = MacMenu.keyWindowScene(), let store = StorageSession.current?.store,
              let seam = store.liveSeams.first(where: { $0.windowScene === scene }),
              let top = topController(in: scene) else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: LibraryStore.importTypes, asCopy: true)
        picker.allowsMultipleSelection = true
        let delegate = OpenPanelDelegate { [weak store, weak seam] urls in
            guard let store, let seam, !urls.isEmpty else { return }
            Task {
                let made = await store.importFiles(urls, in: "", animated: urls.count > 1)
                if made.count == 1 { store.open(url: made[0], in: seam, isNew: true) }
            }
        }
        picker.delegate = delegate
        objc_setAssociatedObject(picker, &OpenPanelDelegate.key, delegate, .OBJC_ASSOCIATION_RETAIN)
        top.present(picker, animated: true)
    }

    private static func topController(in scene: UIWindowScene) -> UIViewController? {
        var top = (scene.keyWindow ?? scene.windows.first)?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }

    private final class OpenPanelDelegate: NSObject, UIDocumentPickerDelegate {
        nonisolated(unsafe) static var key = 0
        let picked: ([URL]) -> Void
        init(picked: @escaping ([URL]) -> Void) { self.picked = picked }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { picked(urls) }
    }
}

/// Mac: a library page takes files dropped from Finder (`LibraryFinder`), with an accent edge while they are over it;
/// a drag of files none of which imports shows the no-drop cursor and no edge.
struct FinderFileDrop: ViewModifier {
    let isOn: Bool
    let receive: ([URL]) -> Void
    @State private var targeted = false

    func body(content: Content) -> some View {
        if isOn {
            content
                .onDrop(of: LibraryFinder.fileDropTypes,
                        delegate: LibraryDropDelegate(targeted: $targeted, types: LibraryFinder.fileDropTypes) { providers in
                    Task { @MainActor in
                        let urls = await LibraryFinder.fileURLs(from: providers)
                        if !urls.isEmpty { receive(urls) }
                    }
                    return true
                })
                .overlay {
                    if targeted {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(Color.nibAccent, lineWidth: 3)
                            .padding(4)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        } else {
            content
        }
    }
}

/// A library drop target on the Mac (a page, a folder tile, a breadcrumb): copy or move while the drag can land,
/// the no-drop cursor when nothing in it imports (`LibraryFinder.accepts`). `perform` gets the drop's providers.
struct LibraryDropDelegate: DropDelegate {
    let targeted: Binding<Bool>
    var types: [UTType] = LibraryFinder.dropTypes
    var enabled = true
    let perform: ([NSItemProvider]) -> Bool

    private func takes(_ info: DropInfo) -> Bool { enabled && LibraryFinder.accepts(info.itemProviders(for: types)) }

    func validateDrop(info: DropInfo) -> Bool { enabled && info.hasItemsConforming(to: types) }
    func dropEntered(info: DropInfo) { targeted.wrappedValue = takes(info) }
    func dropExited(info: DropInfo) { targeted.wrappedValue = false }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let providers = info.itemProviders(for: types)
        guard takes(info) else { return DropProposal(operation: .forbidden) }
        let own = providers.contains { $0.hasItemConformingToTypeIdentifier(LibraryFinder.libraryItemType) }
        return DropProposal(operation: own ? .move : .copy)
    }

    func performDrop(info: DropInfo) -> Bool {
        targeted.wrappedValue = false
        guard takes(info) else { return false }
        return perform(info.itemProviders(for: types))
    }
}
