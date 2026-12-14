import Foundation
import NibFormat
import NibInk
import NibInkFile
import NibSearch

/// The library's Search finds handwriting too, now that the
/// toolbar's Page Text button is gone. Each page's ink is read once on the device with the same
/// recogniser and content-addressed cache as in-notebook search (`Application Support/Nib/
/// Handwriting`), so a page searched in its notebook is never read again here, and the other way
/// round. Recognition only runs inside the library's lazy index builds (the first search after the
/// ink changed), off the main thread. Sealed (locked) notebooks' ink does not decode and is skipped,
/// so nothing of theirs is cached.
struct LibraryHandwritingText: HandwritingTextProvider {
    let store: HandwritingStore
    let recognizer = HandwritingRecognizer()

    init(supportDirectory: URL) {
        store = HandwritingStore(directory: supportDirectory.appending(path: "Handwriting", directoryHint: .isDirectory))
    }

    var identifier: String { "nib.handwriting/" + recognizer.configuration }

    func recognizedText(page: PageID, inkURL: URL) async -> String? {
        guard let data = try? Data(contentsOf: inkURL), !data.isEmpty else { return nil }
        // Speed U4: keyed on the file's bytes, so a cache hit decodes and encodes nothing. Sealed ink
        // (ciphertext) never hits and does not decode, so it is still skipped and nothing is cached.
        let recognizer = recognizer
        let outcome = await HandwritingCacheLookup.resolve(
            bytes: data, recognizer: recognizer.configuration, store: store, caches: true,
            decode: { (try? NibDrawing(fileData: $0)).flatMap { $0.isEmpty ? nil : $0 } },
            encode: { PageInk.encode($0).data },
            recognize: { await recognizer.recognize($0) })
        guard let text = outcome.ink?.text, !text.isEmpty else { return nil }
        return text
    }

    /// A whiteboard's board (system search): its tiles as one drawing, keyed as the board's own search
    /// keys it (`BoardSearchController`, `PageInk.encode` of the board's strokes), so a board read in one is not read
    /// again in the other. Sealed tiles do not decode: nothing is read or cached.
    func recognizedBoardText(board: PageID, tiles: [URL]) async -> String? {
        let files = tiles.compactMap { try? Data(contentsOf: $0) }.filter { !$0.isEmpty }
        guard !files.isEmpty else { return nil }
        let drawing = BoardInkTiles.join(files).drawing
        guard !drawing.strokes.isEmpty else { return nil }
        let key = HandwritingCacheKey.make(ink: PageInk.encode(drawing).data, recognizer: recognizer.configuration)
        let ink: RecognizedInk
        if let cached = await store.value(for: key) {
            ink = cached
        } else {
            ink = await recognizer.recognize(drawing)
            await store.store(ink, for: key)
        }
        return ink.text.isEmpty ? nil : ink.text
    }
}
