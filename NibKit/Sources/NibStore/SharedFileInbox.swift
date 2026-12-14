import Foundation

/// The folder where the system puts its own copy of a file handed to Nib by another app (share sheet "Copy to",
/// "Open in" for a file Nib is not given in place): `tmp/<bundle id>-Inbox` in the app container. That is where the
/// copies were seen in testing, and where others report them on iOS 26. Nib deletes such a copy once it
/// has imported it.
///
/// Not `Documents/Inbox`, where older systems put these copies: in a device-only library `Documents` is the library
/// folder, so a folder named Inbox there is the person's, and a file opened in place from it must stay. Should a
/// system still drop a copy there, it stays as a visible duplicate, never a lost file.
public enum SharedFileInbox {
    /// The app container's folders that matter here. Not `Documents`: it never holds the system's copies.
    public struct Container: Sendable {
        /// The container's `tmp`.
        public let temporary: URL
        public let bundleIdentifier: String

        public init(temporary: URL, bundleIdentifier: String) {
            self.temporary = temporary
            self.bundleIdentifier = bundleIdentifier
        }
    }

    /// The folders that hold the system's copies.
    public static func folders(in container: Container) -> [URL] {
        [container.temporary.appending(path: "\(container.bundleIdentifier)-Inbox", directoryHint: .isDirectory)]
    }

    /// True for a file inside one of `folders`: the system's copy, Nib's to delete once imported.
    public static func isSystemCopy(_ url: URL, in container: Container) -> Bool {
        let path = resolved(url)
        return folders(in: container).contains { path.hasPrefix(resolved($0) + "/") }
    }

    private static func resolved(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }
}
