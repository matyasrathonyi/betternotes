import Foundation
import NibFormat

/// The seam for handwriting search. A provider turns a page's ink into text that the index stores
/// under `SearchSource.handwriting`. The library does not use one yet. In-notebook search reads
/// handwriting with the app's `HandwritingRecognizer` (Vision plus iOS 27 `PKStrokeRecognizer`,
/// cached in `HandwritingStore`); a library provider would read the same store.
public protocol HandwritingTextProvider: Sendable {
    /// Names the recogniser and everything that changes its output (engine, model version,
    /// languages). Part of every cache fingerprint, so a change rebuilds the indexes.
    var identifier: String { get }

    /// False when the provider never reads ink. Then ink files stay out of the fingerprint and
    /// drawing on a page does not invalidate the cache.
    var readsInk: Bool { get }

    /// Text recognised on one page, or nil when there is none or recognition is unavailable.
    /// `inkURL` is the page's `ink/<pageID>.nibink` and may not exist (blank page).
    func recognizedText(page: PageID, inkURL: URL) async -> String?

    /// Text recognised on one whiteboard board, whose ink is the tile files `tiles` (tile order, row then column)
    /// read as one drawing. Nil when there is none. The default reads nothing.
    func recognizedBoardText(board: PageID, tiles: [URL]) async -> String?
}

extension HandwritingTextProvider {
    public var readsInk: Bool { true }
    public func recognizedBoardText(board: PageID, tiles: [URL]) async -> String? { nil }
}

/// The provider used today: no handwriting text.
public struct NoHandwritingText: HandwritingTextProvider {
    public init() {}
    public var identifier: String { "none" }
    public var readsInk: Bool { false }
    public func recognizedText(page: PageID, inkURL: URL) async -> String? { nil }
}
