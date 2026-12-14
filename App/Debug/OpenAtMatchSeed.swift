#if DEBUG
import UIKit
import NibFormat
import NibStore
import NibEditing

/// DEBUG only: `-NibSeedLibrary open-at-match` (with `-NibStorageRoot`) wipes that library and writes one item of each
/// kind holding the made-up word "quokkafind" away from its start, for `OpenAtMatchUITests` (a library search hit opens
/// its item at the match). Nothing else in the library contains the word. Deterministic.
@MainActor
enum OpenAtMatchSeed {
    static let word = "quokkafind"

    static func write(_ root: StorageRoot) async {
        let fm = FileManager.default
        for url in [root.documents, root.support, root.trash] { try? fm.removeItem(at: url) }
        try? root.prepareLocalFolders()
        do {
            try await notebook(root)
            try await whiteboard(root)
            try await document(root)
            try markdownNote(root)
            try await studySet(root)
            NSLog("[NibSeed] seeded open-at-match library")
        } catch {
            NSLog("[NibSeed] seeding failed: \(error)")
        }
    }

    /// "Find Notebook": four blank pages, each with one text box; page 3's holds the word.
    private static func notebook(_ root: StorageRoot) async throws {
        let package = try await NotebookPackage.create(in: root.documents, title: "Find Notebook", root: root,
                                                       defaults: NotebookDefaults(pageSize: .letter, paper: .blank),
                                                       cover: nil, createdBy: LibraryStore.createdBy,
                                                       attachPresenter: false)
        var ids = await package.manifest.pages.filter { !$0.paper.isCover }.map(\.id)
        while ids.count < 4 { ids.append(try await package.addPage(after: ids.last)) }
        for (i, id) in ids.prefix(4).enumerated() {
            var objects = PageObjects.empty(pageId: id)
            let text = i == 2 ? "The \(word) lives on page three" : "Plain filler text on page \(i + 1)"
            let box = TextObject(header: ObjectHeader(id: "seed-text-\(i + 1)", z: "a0",
                                                      frame: Rect(x: 120, y: 420, w: 360, h: 60)),
                                 text: text, style: TextStyle(size: 20))
            try PageObjectEditing.insert(.text(box), into: &objects, placement: .aboveInk)
            try await package.stagePage(id, ink: nil, objects: objects, editGeneration: 1)
        }
        _ = try await package.close()
    }

    /// "Find Board": one board whose view starts at the origin and whose only text box is far from it.
    private static func whiteboard(_ root: StorageRoot) async throws {
        var meta = BoardMeta(title: "Board 1")
        meta.viewport = BoardViewport(x: -200, y: -200, zoom: 1)
        let frame = Rect(x: 3000, y: 2000, w: 320, h: 60)
        let box = TextObject(header: ObjectHeader(id: "seed-board-text", z: "a0", frame: frame),
                             text: "Board \(word) note", style: TextStyle(size: 20))
        let tile = BoardTile(containing: frame.x + frame.w / 2, frame.y + frame.h / 2, tileSize: meta.tileSize)
        let seed = BoardSeed(meta: meta, objects: [tile: [.text(box)]])
        _ = try await WhiteboardPackage.create(in: root.documents, title: "Find Board", seeds: [seed], root: root,
                                               createdBy: LibraryStore.createdBy)
    }

    /// "Find Document": a title and 80 paragraphs; blocks 20 and 60 hold the word (the tests open the later hit).
    private static func document(_ root: StorageRoot) async throws {
        var blocks = [TextBlock(type: .title, text: "Find Document")]
        for n in 1...80 {
            let text = n == 60 ? "Here the \(word) sits deep in the document."
                : n == 20 ? "An early \(word) comes first." : "Paragraph \(n) of filler text."
            blocks.append(TextBlock(type: .paragraph, text: text))
        }
        _ = try await TextDocumentPackage.create(in: root.documents, title: "Find Document",
                                                 document: TextDocument(blocks: blocks), root: root,
                                                 createdBy: LibraryStore.createdBy)
    }

    /// "Find Note.md": 120 lines; lines 30 and 90 hold the word (the tests open the later hit).
    private static func markdownNote(_ root: StorageRoot) throws {
        let lines = (1...120).map { n in
            n == 90 ? "The \(word) is on line ninety." : n == 30 ? "An early \(word) on line thirty." : "Line \(n) filler"
        }
        try Data((lines.joined(separator: "\n") + "\n").utf8)
            .write(to: root.documents.appending(path: "Find Note.md"), options: .atomic)
    }

    /// "Find Cards": 30 typed cards; card 25's back holds the word.
    private static func studySet(_ root: StorageRoot) async throws {
        let cards = (1...30).map { n in
            StudyCard(id: "seed-card-\(n)", front: CardSide(text: "Term \(n)"),
                      back: CardSide(text: n == 25 ? "Marsupial \(word)" : "Meaning \(n)"))
        }
        _ = try await StudySetPackage.create(in: root.documents, title: "Find Cards", set: StudySet(cards: cards),
                                             root: root, createdBy: LibraryStore.createdBy)
    }
}
#endif
