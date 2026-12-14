import CryptoKit
import Foundation
import NibFormat

/// The search index of a Markdown note (a plain `.md` file): its title from the file name and one text entry per
/// non-empty line, numbered from 1 in `itemId`. Built from the file each time it changes; no cache file (the note is
/// small and its truth is the file).
enum MarkdownIndexer {
    /// The one "page" every hit points at: a note has no pages.
    static let pageID = PageID("md")
    /// Lines past this are not searched (a generated file of millions of lines stays cheap).
    static let maxEntries = 20_000

    /// The file's bytes, read coordinated without asking an open editor to save first.
    static func read(_ url: URL) throws -> Data {
        var result: Result<Data, any Error> = .failure(CocoaError(.fileReadUnknown))
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: .withoutChanges,
                                                         error: &coordinationError) { u in
            result = Result { try Data(contentsOf: u) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    static func build(_ url: URL, data: Data) -> NotebookIndex {
        let title = url.deletingPathExtension().lastPathComponent
        var entries = [IndexEntry(source: .title, pageId: nil, text: title)]
        let text = String(decoding: data, as: UTF8.self)
        var line = 0
        text.enumerateLines { s, stop in
            line += 1
            guard !s.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            entries.append(IndexEntry(source: .text, pageId: pageID, itemId: String(line), text: s))
            if entries.count > maxEntries { stop = true }
        }
        let fingerprint = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return NotebookIndex(notebookId: "md:" + url.standardizedFileURL.resolvingSymlinksInPath().path, title: title,
                             fingerprint: "md " + fingerprint,
                             pages: [IndexedPage(id: pageID, size: .a4, paper: .blank)], entries: entries)
    }
}
