import Foundation
import Testing
@testable import NibStore

/// In a device-only library the library folder is the app's Documents, so a folder the person names "Inbox" there is
/// theirs: a file opened in place from it is never treated as the system's copy (which Nib deletes after import).
/// The system's copies live in `tmp/<bundle id>-Inbox` (`SharedFileInbox`).
@Suite struct SharedFileInboxTests {
    /// The container, its `Documents` (the device-only library folder) and the folder to remove afterwards.
    private func makeContainer() throws -> (SharedFileInbox.Container, URL, URL) {
        let base = FileManager.default.temporaryDirectory.appending(path: "nib-inbox-\(UUID().uuidString)",
                                                                    directoryHint: .isDirectory)
        let documents = base.appending(path: "Documents", directoryHint: .isDirectory)
        let tmp = base.appending(path: "tmp", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return (SharedFileInbox.Container(temporary: tmp, bundleIdentifier: "com.example.nib"), documents, base)
    }

    private func touch(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    @Test func aFileInTheLibrarysInboxFolderIsThePersons() throws {
        let (container, documents, base) = try makeContainer(); defer { try? FileManager.default.removeItem(at: base) }
        let own = documents.appending(path: "Inbox/Report.pdf")
        try touch(own)
        #expect(!SharedFileInbox.isSystemCopy(own, in: container))
        let nested = documents.appending(path: "Inbox/Sub/Scan.png")
        try touch(nested)
        #expect(!SharedFileInbox.isSystemCopy(nested, in: container))
        #expect(!SharedFileInbox.folders(in: container).contains { $0.path.hasPrefix(documents.path) })
    }

    @Test func aFileInTheSystemsInboxIsACopy() throws {
        let (container, _, base) = try makeContainer(); defer { try? FileManager.default.removeItem(at: base) }
        let copy = container.temporary.appending(path: "com.example.nib-Inbox/Report.pdf")
        try touch(copy)
        #expect(SharedFileInbox.isSystemCopy(copy, in: container))
    }

    @Test func lookalikeFoldersAreNotTheInbox() throws {
        let (container, _, base) = try makeContainer(); defer { try? FileManager.default.removeItem(at: base) }
        for path in ["com.example.nib-Inbox2/a.pdf", "com.example.nib-Inbox.pdf", "other-Inbox/a.pdf", "a.pdf"] {
            let url = container.temporary.appending(path: path)
            try touch(url)
            #expect(!SharedFileInbox.isSystemCopy(url, in: container), "\(path)")
        }
        // The folder itself is not a copy inside it.
        let folder = container.temporary.appending(path: "com.example.nib-Inbox", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(!SharedFileInbox.isSystemCopy(folder, in: container))
    }

    /// macOS hands out `/var/folders/...` paths that resolve to `/private/var/...`; either spelling of the same copy
    /// matches, whichever side has which.
    @Test func varAndPrivateVarSpellingsMatch() throws {
        let (container, _, base) = try makeContainer(); defer { try? FileManager.default.removeItem(at: base) }
        let copy = container.temporary.appending(path: "com.example.nib-Inbox/Report.pdf")
        try touch(copy)
        let path = copy.path
        guard path.hasPrefix("/var/") || path.hasPrefix("/private/var/") else { return }
        let other = path.hasPrefix("/var/") ? "/private" + path : String(path.dropFirst("/private".count))
        #expect(SharedFileInbox.isSystemCopy(URL(filePath: other), in: container))
        let tmp = container.temporary.path
        let otherTmp = tmp.hasPrefix("/var/") ? "/private" + tmp : String(tmp.dropFirst("/private".count))
        let flipped = SharedFileInbox.Container(temporary: URL(filePath: otherTmp, directoryHint: .isDirectory),
                                                bundleIdentifier: container.bundleIdentifier)
        #expect(SharedFileInbox.isSystemCopy(copy, in: flipped))
    }

    @Test func aSymlinkIntoTheLibraryIsNotACopy() throws {
        let (container, documents, base) = try makeContainer(); defer { try? FileManager.default.removeItem(at: base) }
        let target = documents.appending(path: "Notes/Plan.pdf")
        try touch(target)
        let inbox = container.temporary.appending(path: "com.example.nib-Inbox", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let link = inbox.appending(path: "Plan.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(!SharedFileInbox.isSystemCopy(link, in: container))
    }
}
