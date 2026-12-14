import Foundation
import NibFormat

// Document lock hooks into the package I/O (FORMAT.md "Locked packages"). Every file
// read in `NotebookPackage` goes through `readFile`, every write through `PackageIO.writeFile`,
// so a locked package is read and written as envelopes with the key of its unlocked session.
extension NotebookPackage {
    /// The file's content: opened when the package is locked (and unlocked in memory), else as is.
    static func readFile(_ url: URL) throws -> Data {
        try PackageFiles.read(url)
    }

    /// Throws `PackageLockError.locked` when the package is locked and not unlocked, before anything
    /// is read: a locked package must never fall back to the manifest rebuild from `ink/`.
    static func checkUnlocked(_ url: URL) throws {
        try PackageFiles.checkReadable(url)
    }

    /// Recovered copies (outside the package) of a locked notebook are sealed with its key.
    static func sealedForRecovery(_ items: [(PageID, Data)], package: URL) -> [(PageID, Data)] {
        items.compactMap { id, data in (try? PackageFiles.sealedForCopy(data, of: package)).map { (id, $0) } }
    }

    /// True when this package is locked (whether or not it is unlocked now).
    public nonisolated static func isLocked(_ url: URL) -> Bool {
        PackageFiles.isLocked(url.appending(path: NibFormat.manifestFileName))
    }
}
