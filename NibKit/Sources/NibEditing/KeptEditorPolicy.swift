import Foundation

/// Which document editors a window keeps alive after their tab is left (`-NibKeepEditors YES`, off by default).
///
/// Before, every tab switch and every Home closed the editor and built a new one on return: on the Mac 190 to 330 ms of
/// main thread per switch, also back to a tab seen a second ago. A kept editor has saved
/// exactly as a close saves, and stays open and idle with its view hidden in the window; a switch back shows it again.
///
/// Rules (the app's `KeptEditorPool` applies them, this decides):
/// - Up to `limit` kept editors per window, not counting the one on screen: 3, on iPhone 2. A whiteboard counts 2
///   (about 115 MB against about 30 for a notebook).
/// - The least recently left goes first when a new one does not fit.
/// - An editor goes when its tab closed, or its tab now names another path, notebook or kind of document (rename,
///   move, delete, a switch between rich text and Markdown).
/// - All go on a memory warning, and a new one is not kept while the app has less than `minAvailable` left (iOS). All
///   windows together keep at most `globalLimit`; in the background each window keeps `keptInBackground`.
public enum KeptEditorPolicy {
    public static let argument = "-NibKeepEditors"

    /// One kept editor, as the pool knows it.
    public struct Entry: Equatable, Sendable {
        public var tabID: String
        public var path: String
        public var notebookID: String?
        /// The document kind's raw value when the editor was made (`DocumentKind`).
        public var kind: String
        public var weight: Int

        public init(tabID: String, path: String, notebookID: String?, kind: String, weight: Int) {
            self.tabID = tabID
            self.path = path
            self.notebookID = notebookID
            self.kind = kind
            self.weight = weight
        }
    }

    /// A tab as the window has it now.
    public struct Tab: Equatable, Sendable {
        public var id: String
        public var path: String
        public var notebookID: String?
        /// Read at a switch back (one small file); nil on tab-list changes, where only the path and id are known.
        public var kind: String?

        public init(id: String, path: String, notebookID: String?, kind: String? = nil) {
            self.id = id
            self.path = path
            self.notebookID = notebookID
            self.kind = kind
        }
    }

    public static func limit(isPhone: Bool) -> Int { isPhone ? 2 : 3 }

    /// All windows together (iPad and Mac windows each keep up to `limit`): the least recently left go first, across
    /// windows.
    public static func globalLimit(isPhone: Bool) -> Int { isPhone ? 2 : 5 }

    /// Whether the document at `path` is the item at `item` or inside it (a folder). Both are full file paths or both
    /// library-relative, compared as given (the caller standardizes them).
    public static func isInside(_ path: String, item: String) -> Bool {
        guard !item.isEmpty else { return false }
        let base = item.hasSuffix("/") ? String(item.dropLast()) : item
        return path == base || path.hasPrefix(base + "/")
    }

    public static func weight(kind: String) -> Int { kind == "whiteboard" ? 2 : 1 }

    /// Below this much memory left for the app (`os_proc_available_memory`, iOS only; 0 means unknown) nothing new is
    /// kept and the kept ones go.
    public static let minAvailable: UInt64 = 400 << 20

    public static func isLow(available: UInt64) -> Bool { available != 0 && available < minAvailable }

    /// The app went to the background: each window keeps only the editor it left last (less to lose to a memory kill;
    /// everything kept is saved).
    public static let keptInBackground = 1

    /// `entries`, most recently left first: the tab ids that must go so the rest fit in `limit`.
    public static func overLimit(_ entries: [Entry], limit: Int) -> [String] {
        var used = 0
        var out: [String] = []
        for e in entries {
            if used + e.weight <= limit {
                used += e.weight
            } else {
                out.append(e.tabID)
            }
        }
        return out
    }

    /// The kept editors whose tab is gone or now names another document.
    public static func stale(_ entries: [Entry], tabs: [Tab]) -> [String] {
        let byID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return entries.compactMap { e in
            guard let t = byID[e.tabID] else { return e.tabID }
            return matches(e, t) ? nil : e.tabID
        }
    }

    /// Whether a kept editor may show `tab` again.
    public static func matches(_ e: Entry, _ tab: Tab) -> Bool {
        e.tabID == tab.id && e.path == tab.path && (tab.kind == nil || e.kind == tab.kind)
            && (e.notebookID == nil || tab.notebookID == nil || e.notebookID == tab.notebookID)
    }
}
