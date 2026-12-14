import Foundation
import NibInk
import NibStore
import NibFormat
import NibInkFile

/// What the package's validator hands the session for a page read from its file: the decoded page (Nib's own model,
/// no PencilKit step), and how long the decode took, for the session's `inkLoad` field event (it knows the page's kind; the validator does not).
struct LoadedPageInk: Sendable {
    let page: PageInk.Decoded
    let decodeMs: Double
    let bytes: Int
}

extension InkValidator {
    /// Decodes a page's `.nibink` file (`PageInk.decode`) inside `NotebookPackage.loadPage`, so a file whose body
    /// does not decode is refused there (read-only, a copy in Quarantine) and never becomes a writable blank page.
    /// The payload is a `LoadedPageInk` (the editor's page model), handed back by
    /// `loadPageDecoded` and `loadPageContent` with the bytes it was decoded from, so `NotebookSession.load` does
    /// not decode again.
    static let nibInk = InkValidator.decoding({ data in
        let start = CFAbsoluteTimeGetCurrent()
        let page = try PageInk.decode(data)
        // Extension blocks the editor's model does not keep: read-only, never rewritten (FORMAT.md section 15).
        if page.extensionStrokes > 0 { throw PageInkFile.NeedsNewerReader(formatVersion: Int(NibInkFile.formatVersion)) }
        let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
        return (page.model.count, LoadedPageInk(page: page, decodeMs: ms, bytes: data.count))
    })
}

/// Saving and reading notebook page ink in the app: `PageInk` plus the always-on field events (NIB_INK builds:
/// Debug and the field install). Never titles, file names or handwriting: the
/// page's paper kind, counts, sizes and durations only. Any thread.
enum PageInkStorage {
    /// The page's file, encoded now (the package's deferred stage runs this off the main thread at its flush), straight
    /// from the editor's model (no PencilKit step). Logs `inkSave`.
    nonisolated static func encode(_ drawing: NibDrawing, kind: String) -> Data {
        let start = CFAbsoluteTimeGetCurrent()
        let e = PageInk.encode(drawing)
        let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
        FieldPerf.emit("inkSave", ["encodeMs": round(ms * 100) / 100, "bytes": e.data.count, "strokes": e.strokes,
                                   "points": e.points, "kind": kind])
        return e.data
    }

    /// Strokes that cannot be stored (not engine strokes) were left out of a page (`at: page`, when they entered
    /// it) or of its file (`at: save`). DEBUG also logs a `[NibInkFile]` line (no assertion: a test must keep running).
    nonisolated static func dropped(_ count: Int, kept: Int, kind: String, at: String) {
        FieldPerf.emit("inkDropped", ["dropped": count, "kept": kept, "kind": kind, "at": at])
        #if DEBUG
        NSLog("[NibInkFile] %d non-engine strokes left out of a page (%@, %d kept)", count, at, kept)
        #endif
    }

    /// A page's ink was read and decoded (`inkLoad`). `source`: `file` (the package's validator), `staged` (unsaved
    /// bytes decoded by the session).
    nonisolated static func loaded(_ page: PageInk.Decoded, bytes: Int, decodeMs: Double, kind: String, source: String) {
        FieldPerf.emit("inkLoad", ["decodeMs": round(decodeMs * 100) / 100, "bytes": bytes, "strokes": page.model.count,
                                   "points": page.points, "kind": kind, "source": source])
    }

    /// The page's kind for the events: its paper kind (`template`, `pdf`, `image`, `cover`, ...).
    nonisolated static func kind(_ paper: Paper) -> String {
        paper.kind.rawValue
    }
}
