import UIKit
import NibFormat
import NibStore

/// The Mac's File > Print (Command-P) on the library page with one item selected: the PDF the library's Export
/// writes (`LibraryExport`, `DocumentKindExport`) in the system print panel, without opening an editor. Notebooks,
/// whiteboards, Documents and Hybrid Documents; a Markdown note prints from its own editor (its pictures and embeds are
/// found through the open note's vault), so the library does not offer it.
@MainActor
enum LibraryPrint {
    /// Whether the library offers Print for `item` (the kind of a package is read only when it prints).
    static func offers(_ item: LibraryItem) -> Bool {
        item.isNotebook && !NibFormat.isMarkdown(item.url)
    }

    /// Prints `item`; the library has already unlocked it.
    static func print(_ item: LibraryItem, root: StorageRoot?, report: @escaping (String) -> Void) {
        let kind = DocumentKind.of(package: item.url)
        Task {
            do {
                let folder = try PrintSheet.scratchFolder()
                let file: URL
                switch kind {
                case .notebook:
                    var options = NotebookExport.Options()
                    options.format = .pdf
                    // Paper needs no hidden text layer; reading the handwriting would only make Print slow.
                    options.recognizeHandwriting = false
                    guard let pdf = try await LibraryExport.exportFiles(item.url, root: root, options: options,
                                                                        directory: folder).first else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    file = pdf
                case .whiteboard, .textDocument:
                    let data = kind == .whiteboard ? try await DocumentKindExport.whiteboardPDF(item.url)
                        : try await DocumentKindExport.textPDF(item.url)
                    file = folder.appending(path: "\(NameRules.sanitize(item.title)).pdf")
                    try data.write(to: file, options: .atomic)
                default:
                    return report("Open \u{201C}\(item.title)\u{201D} to print it.")
                }
                PrintSheet.present(file, jobName: item.title, from: nil)
            } catch {
                report("Betternotes could not print \u{201C}\(item.title)\u{201D}: \(error.localizedDescription)")
            }
        }
    }
}
