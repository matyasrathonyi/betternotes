import Foundation

/// The library's Recents section (iPad and Mac sidebar row, the iPhone's Recents tab): documents in the order they
/// were last used, one list for every device. Two sources are merged:
/// - opened on this device (`RecentDocuments`, kept per device, never synced);
/// - the document's own modified date, which edits on any device change (it syncs with the document), so a note
///   written on the iPhone comes up on the iPad without syncing the opened list.
/// An item ranks by the later of the two. Documents only (no folders); locked documents and documents whose
/// manifest has not been read stay out (the caller leaves out items in the Trash and vault notes, which are not
/// library items). An item only edited, never opened here, counts for `modifiedWindow`; one opened here stays until
/// it falls past `cap` or out of `RecentDocuments`.
public enum LibraryRecents {
    /// The most items the section shows: about a month of daily use, a page and a half of covers on an iPad.
    public static let cap = 30
    /// How long an edit alone keeps a document in Recents (Finder's Recents has no limit, but it lists opened files
    /// only; an edit from another device is a weaker sign than opening it here).
    public static let modifiedWindow: TimeInterval = 30 * 24 * 60 * 60
    /// How far ahead of this device's clock an edit date may be and still count (as now).
    public static let clockSlack: TimeInterval = 60 * 60

    public struct Candidate<ID: Hashable>: Equatable {
        /// What the caller gets back (the item's URL).
        public var id: ID
        /// The key in `RecentDocuments` (manifest id; a Markdown note's library path), nil when not read yet.
        public var documentID: String?
        public var modified: Date?
        public var isDocument: Bool
        public var isLocked: Bool

        public init(id: ID, documentID: String?, modified: Date?, isDocument: Bool = true, isLocked: Bool = false) {
            self.id = id
            self.documentID = documentID
            self.modified = modified
            self.isDocument = isDocument
            self.isLocked = isLocked
        }
    }

    private struct Ranked { var index: Int; var date: Date; var openedHere: Bool }

    /// The candidates in Recents, most recent first, each document once, at most `limit`.
    public static func order<ID: Hashable>(_ candidates: [Candidate<ID>], opened: RecentDocuments, now: Date = Date(),
                                           limit: Int = cap) -> [ID] {
        guard limit > 0 else { return [] }
        var openedAt: [String: Date] = [:]
        for entry in opened.entries where openedAt[entry.notebookID] == nil { openedAt[entry.notebookID] = entry.openedAt }
        let since = now.addingTimeInterval(-modifiedWindow)

        var ranked: [Ranked] = []
        for (i, c) in candidates.enumerated() {
            guard c.isDocument, !c.isLocked, let key = c.documentID, !key.isEmpty else { continue }
            let opened = openedAt[key]
            // Another device's clock a little ahead counts as now; a date further ahead is not believed.
            let edited = c.modified.flatMap { $0 > now.addingTimeInterval(Self.clockSlack) ? nil : min($0, now) }
            let date: Date
            switch (opened, edited) {
            case let (o?, e?): date = max(o, e)
            case let (o?, nil): date = o
            case let (nil, e?) where e >= since: date = e
            default: continue
            }
            ranked.append(Ranked(index: i, date: date, openedHere: opened != nil))
        }
        // Newest first; on a tie the one opened here, then the library's own order.
        ranked.sort { a, b in
            if a.date != b.date { return a.date > b.date }
            if a.openedHere != b.openedHere { return a.openedHere }
            return a.index < b.index
        }
        var seenKeys = Set<String>(), seenIDs = Set<ID>(), out: [ID] = []
        for r in ranked {
            let c = candidates[r.index]
            guard let key = c.documentID, seenKeys.insert(key).inserted, seenIDs.insert(c.id).inserted else { continue }
            out.append(c.id)
            if out.count == limit { break }
        }
        return out
    }
}
