import Foundation
import NibFormat
import NibSearch

/// Places waiting for a tab's editor (`LibraryStore.open(url:in:at:)`). The open puts the place here under the tab's id;
/// the window's editor container hands it to the editor that shows the tab: a new editor when it is made, a kept one
/// when it comes back, and the editor already showing the tab at once (this notice). Each editor waits until its
/// document is open and then shows the place (`TabDocumentEditor.showPlace(_:)`).
@MainActor
enum OpenPlaces {
    /// Posted when a place is set; `userInfo["tab"]` is the tab id.
    static let didSet = Notification.Name("NibOpenPlaceSet")
    /// A place not taken within this time belongs to an open that was abandoned (a switch cancelled by Keep Editing).
    static let lifetime: TimeInterval = 30
    private static var pending: [String: (place: OpenPlace, at: Date)] = [:]

    static func set(_ place: OpenPlace, tab: String) {
        pending[tab] = (place, Date())
        NotificationCenter.default.post(name: didSet, object: nil, userInfo: ["tab": tab])
    }

    /// The place for `tab`, once.
    static func take(tab: String) -> OpenPlace? {
        guard let entry = pending.removeValue(forKey: tab), Date().timeIntervalSince(entry.at) < lifetime else { return nil }
        return entry.place
    }
}

/// The match a library search hit names, for a notebook's or whiteboard's own search: on its page, from its source,
/// in its text box when the hit knows one.
struct SearchTarget {
    var page: PageID
    var source: SearchSource?
    var itemId: String?
    /// After this the hit is not looked for any more: a late search (handwriting read later) must not pull the view
    /// away from where the person went since.
    var until: Date

    func isMatch(_ m: DocumentSearch.Match) -> Bool {
        m.pageId == page && (source == nil || m.source == source) && (itemId == nil || m.itemId == itemId)
    }
}
