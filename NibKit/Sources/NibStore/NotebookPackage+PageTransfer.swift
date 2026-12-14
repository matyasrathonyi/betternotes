import Foundation
import NibFormat

/// One page written into another notebook by Move to... The caller picks the new page id and retargets
/// the objects to it; `assets` are the content-addressed files the page needs (PDF paper, images), read
/// from `sourcePackage`.
public struct PageTransfer: Sendable {
    public var id: PageID
    public var paper: Paper
    public var size: Size
    public var rotation: Int
    /// The page's `.nibink` file and its `minReaderVersion` (`NibFormat.maxPageInkVersion`); nil for a page without ink.
    public var ink: (data: Data, contentVersion: Int)?
    public var objects: PageObjects?
    public var assets: [String]
    public var sourcePackage: URL

    public init(id: PageID, paper: Paper, size: Size, rotation: Int, ink: (data: Data, contentVersion: Int)?,
                objects: PageObjects?, assets: [String], sourcePackage: URL) {
        self.id = id
        self.paper = paper
        self.size = size
        self.rotation = rotation
        self.ink = ink
        self.objects = objects
        self.assets = assets
        self.sourcePackage = sourcePackage
    }
}

public enum PageTransferError: Error, Equatable, Sendable {
    /// The target notebook cannot be written (read only, newer format, recovered manifest).
    case targetReadOnly
    /// An asset of a page could not be copied; nothing was moved.
    case assetMissing(String)
    /// The written pages did not read back from the target.
    case verificationFailed
}

extension NotebookPackage {
    /// Appends `pages` at the end of the closed notebook at `url` and closes it again. Every file goes
    /// through the package's coordinated, lock-aware writes (FORMAT.md sections 6 and 8), so a locked
    /// notebook whose key is not in memory is refused (`PackageLockError.locked`) and nothing is
    /// written. Returns only after the pages were saved and read back: callers remove the source pages
    /// only then, so a failure at any point leaves the pages where they were.
    /// `exclusive`: refuses (`PackageBusy`) while another package of the target is open in this app (`OpenPackages`:
    /// an orphan's autosave would write its manifest over the appended pages).
    public static func appendPages(_ pages: [PageTransfer], toPackageAt url: URL,
                                   root: StorageRoot? = nil, io: PackageIO = PackageIO(),
                                   exclusive: Bool = false) async throws {
        // Exclusive: the target is held from here until it is verified (`OpenPackages.holdForOperation`), so nothing
        // opens it between the write and the read back; both opens are the move's own.
        var hold: OpenPackages.Reservation?
        if exclusive { hold = try OpenPackages.shared.holdForOperation(url) }
        defer { if let hold { OpenPackages.shared.endReservation(hold) } }
        let own: Set<ObjectIdentifier> = hold.map { [$0.id] } ?? []
        let package = try await NotebookPackage.open(url, root: root, io: io, exclusive: exclusive, allowing: own)
        try await package.receive(pages, replacingFirstBlankPage: false)
        try await verify(pages.map(\.id), at: url, root: root, io: io, exclusive: exclusive, allowing: own)
    }

    /// Create New Document in the location sheet: a new notebook named `title` in `folder` holding
    /// `pages` only (the blank first page `create` makes is removed). Returns its URL.
    public static func createNotebook(with pages: [PageTransfer], title: String, in folder: URL,
                                      root: StorageRoot? = nil, gather: GatherState = .gathered,
                                      knownNames: Set<String> = [], defaults: NotebookDefaults = NotebookDefaults(),
                                      cover: Cover? = nil, createdBy: CreatedBy? = nil,
                                      io: PackageIO = PackageIO()) async throws -> URL {
        precondition(!pages.isEmpty)
        let package = try await NotebookPackage.create(in: folder, title: title, root: root, gather: gather,
                                                       knownNames: knownNames, defaults: defaults, cover: cover,
                                                       createdBy: createdBy, io: io)
        let url = await package.url
        try await package.receive(pages, replacingFirstBlankPage: true)
        try await verify(pages.map(\.id), at: url, root: root, io: io)
        return url
    }

    /// Writes the pages, then closes. On any failure the package is closed without keeping a half
    /// move: pages already inserted are removed again before closing.
    private func receive(_ pages: [PageTransfer], replacingFirstBlankPage: Bool) async throws {
        do {
            guard !isReadOnly else { throw PageTransferError.targetReadOnly }
            let blank = replacingFirstBlankPage ? manifest.pages.first(where: { !$0.paper.isCover })?.id : nil
            // Assets first: content addressed, so a copy that is already there is a no-op.
            var copied = Set<String>()
            for page in pages {
                for path in page.assets where !copied.contains(path) {
                    guard let data = try? await NotebookPackage.readAsset(path, inPackageAt: page.sourcePackage, io: io),
                          (try? await importAsset(data, ext: (path as NSString).pathExtension)) == path else {
                        throw PageTransferError.assetMissing(path)
                    }
                    copied.insert(path)
                }
            }
            for page in pages {
                try insertPage(id: page.id, at: nil, paper: page.paper, size: page.size, rotation: page.rotation)
                if page.ink != nil || page.objects != nil {
                    try stagePage(page.id, ink: page.ink, objects: page.objects, editGeneration: 1)
                }
            }
            if let blank { try removePage(blank) }
            try await close()
        } catch {
            if !closed {
                // Nothing of a failed move stays: undo the inserts, then close (or drop what is left).
                for page in pages where manifest.index(of: page.id) != nil { try? removePage(page.id) }
                if (try? await close()) == nil { _ = discardAndClose() }
            }
            throw error
        }
    }

    /// Opens the target again and loads every moved page: the manifest lists it and its ink reads.
    private static func verify(_ ids: [PageID], at url: URL, root: StorageRoot?, io: PackageIO,
                               exclusive: Bool = false, allowing: Set<ObjectIdentifier> = []) async throws {
        let check = try await NotebookPackage.open(url, root: root, io: io, attachPresenter: false, exclusive: exclusive,
                                                   allowing: allowing)
        defer { Task { _ = try? await check.close() } }
        let listed = Set(await check.manifest.pages.map(\.id))
        for id in ids {
            guard listed.contains(id) else { throw PageTransferError.verificationFailed }
            guard (try? await check.loadPage(id)) != nil else { throw PageTransferError.verificationFailed }
        }
    }
}
