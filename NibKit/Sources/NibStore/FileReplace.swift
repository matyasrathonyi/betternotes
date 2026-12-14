import Foundation

/// Replaces a file's bytes while keeping what the file carries besides them. The new bytes go to a file on the same
/// volume and replace the original with `FileManager.replaceItemAt`, which keeps its extended attributes (Finder tags,
/// the quarantine flag) and creation date; a plain atomic write would make a new file without them.
/// Used inside a coordinated write: by a Markdown note's save and by a link update.
///
/// A file `replaceItemAt` may not replace (read-only, mode 444) is written as before, atomically: it saves and keeps
/// its mode, and loses only its tags and creation date. If a replace fails halfway and leaves the original in the
/// staging folder, the original is put back before that folder goes.
public enum FileReplace {
    public static func replace(_ url: URL, with data: Data) throws {
        let fm = FileManager.default
        let folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? fm.removeItem(at: folder) }
        let staged = folder.appending(path: url.lastPathComponent, directoryHint: .notDirectory)
        try data.write(to: staged)
        do {
            _ = try fm.replaceItemAt(url, withItemAt: staged)
        } catch let error as NSError {
            if let moved = error.userInfo["NSFileOriginalItemLocationKey"] as? URL, !fm.fileExists(atPath: url.path) {
                try? fm.moveItem(at: moved, to: url)
            }
            guard fm.fileExists(atPath: url.path), error.domain == NSCocoaErrorDomain,
                  error.code == CocoaError.fileWriteNoPermission.rawValue else { throw error }
            try data.write(to: url, options: .atomic)
        }
    }
}
