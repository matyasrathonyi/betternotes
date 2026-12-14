import Foundation

/// Whether an editor must render and write its document's library preview when it closes (whiteboards and text
/// documents, `KindEditorController.writePreview`).
///
/// Before, every close rendered the whole document and wrote the same picture again, also after only looking
/// at it: on the Mac about 40 to 60 ms of main thread on each tab switch or Home from a 3,000-stroke whiteboard, plus a
/// coordinated write into the package. Now the preview is written when
/// - the document was edited since the editor opened or since its last preview (`edited`), or
/// - there is no preview file, or
/// - the document's content files are more than `slack` newer than the preview: content saved without a preview (a Mac
///   window closed, the app ended in the background, Quit, a conflict merged at open). The old code repaired those at
///   the next close; this keeps doing it.
/// The picture is the one the old code wrote.
///
/// `-NibPreviewAlways` (any build): every close writes the preview again, as before.
public struct PreviewEdits: Sendable, Equatable {
    /// Edits counted so far (own and merged from another device).
    public private(set) var mark: UInt64 = 0
    /// The edit count the preview on disk shows; at open the file is taken as current unless the content is newer.
    public private(set) var written: UInt64 = 0

    public static let alwaysArgument = "-NibPreviewAlways"
    public static let always = ProcessInfo.processInfo.arguments.contains(alwaysArgument)
    /// A close writes the preview, then saves: content a little newer than the preview is that save.
    public static let slack: TimeInterval = 10

    public init() {}

    /// The document changed (an edit, merged changes, conflict copies taken in).
    public mutating func edited() { mark &+= 1 }

    /// The preview showing the edits up to `edits` (a `mark` read before rendering) is on disk.
    public mutating func wrote(_ edits: UInt64) { written = max(written, edits) }

    /// Whether the preview has to be written now. `existing`: the preview file. `content`: the files and folders whose
    /// contents the preview shows (folders are searched).
    public func needsWrite(existing: URL, content: [URL], always: Bool = PreviewEdits.always) -> Bool {
        if always || mark != written { return true }
        guard let shown = Self.modified(existing) else { return true }
        guard let newest = Self.newest(content) else { return false }
        return newest > shown.addingTimeInterval(Self.slack)
    }

    static func modified(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    /// The newest modification date of the files in `urls` (folders searched, hidden files included). Also the stamp a
    /// kept editor compares on its return (`KeptEditorPool`).
    public static func newest(_ urls: [URL]) -> Date? {
        var best: Date?
        func take(_ d: Date?) { if let d, best.map({ d > $0 }) ?? true { best = d } }
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if values.isRegularFile == true { take(values.contentModificationDate); continue }
            guard let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { continue }
            for case let file as URL in walk {
                let v = try? file.resourceValues(forKeys: Set(keys))
                if v?.isRegularFile == true { take(v?.contentModificationDate) }
            }
        }
        return best
    }
}
