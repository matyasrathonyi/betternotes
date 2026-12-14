import Foundation
import CoreGraphics
import NibFormat

/// One page of a PDF as Nib sees it: its zero-based index and its displayed size in points.
public struct PDFPageInfo: Sendable, Equatable {
    public var index: Int
    public var size: Size

    public init(index: Int, size: Size) {
        self.index = index
        self.size = size
    }
}

/// Reads what an import needs from PDF bytes, without PDFKit (Core Graphics only, any platform).
public enum PDFInspector {
    /// Pages of the PDF with the size of their crop box (Core Graphics clips it to the media box),
    /// width and height swapped when the page is rotated by 90 or 270 degrees.
    /// Throws `invalidPDF` for data that is not a PDF or has no pages, `pdfLocked` when it needs a password.
    public static func pages(of data: Data, name: String = "PDF") throws -> [PDFPageInfo] {
        let document = try open(data, name: name)
        var out: [PDFPageInfo] = []
        out.reserveCapacity(document.numberOfPages)
        for i in 0..<document.numberOfPages {
            // CGPDFDocument pages are one-based.
            guard let page = document.page(at: i + 1) else { throw StoreError.invalidPDF(name) }
            out.append(PDFPageInfo(index: i, size: displayedSize(of: page)))
        }
        return out
    }

    /// Longest page side kept from a PDF, in points: 70 times the 14,400 pt a PDF page usually stops at.
    public static let maximumSide: CGFloat = 1_000_000

    /// The page's crop box size after its rotation, in points. Degenerate boxes (a side under 1 pt, or past
    /// `maximumSide`) fall back to Letter.
    public static func displayedSize(of page: CGPDFPage, box: CGPDFBox = .cropBox) -> Size {
        let rect = page.getBoxRect(box).standardized
        guard rect.width >= 1, rect.height >= 1, rect.width <= maximumSide, rect.height <= maximumSide else { return .letter }
        let quarterTurns = ((Int(page.rotationAngle) % 360 + 360) % 360) / 90
        let (w, h) = quarterTurns % 2 == 1 ? (rect.height, rect.width) : (rect.width, rect.height)
        return Size(w: Double(w), h: Double(h))
    }

    /// Whether the PDF needs a password before it can be read (an empty password is tried first).
    public static func needsPassword(_ data: Data) -> Bool {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider) else {
            return false
        }
        return document.isEncrypted && !document.isUnlocked && !document.unlockWithPassword("")
    }

    /// A copy of a password-protected PDF without the password: each page is drawn into a
    /// new PDF as vector content at its crop box, so the notebook never stores or asks for the
    /// password again. Links and form fields are not carried over. Throws `pdfLocked` for a wrong password.
    public static func unlockedCopy(of data: Data, password: String, name: String = "PDF") throws -> Data {
        guard !data.isEmpty, let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider) else { throw StoreError.invalidPDF(name) }
        if document.isEncrypted && !document.isUnlocked {
            guard document.unlockWithPassword(password), document.isUnlocked else { throw StoreError.pdfLocked(name) }
        }
        guard document.numberOfPages > 0 else { throw StoreError.invalidPDF(name) }
        let out = NSMutableData()
        guard let consumer = CGDataConsumer(data: out as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: nil, nil) else { throw StoreError.invalidPDF(name) }
        for i in 1...document.numberOfPages {
            guard let page = document.page(at: i) else { throw StoreError.invalidPDF(name) }
            let size = displayedSize(of: page)
            var box = CGRect(x: 0, y: 0, width: size.w, height: size.h)
            ctx.beginPage(mediaBox: &box)
            // The page's own transform turns a rotated page upright and fits its crop box.
            ctx.concatenate(page.getDrawingTransform(.cropBox, rect: box, rotate: 0, preserveAspectRatio: true))
            ctx.clip(to: page.getBoxRect(.cropBox))
            ctx.drawPDFPage(page)
            ctx.endPage()
        }
        ctx.closePDF()
        return out as Data
    }

    static func open(_ data: Data, name: String) throws -> CGPDFDocument {
        guard !data.isEmpty, let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider) else { throw StoreError.invalidPDF(name) }
        if document.isEncrypted && !document.isUnlocked {
            // Many PDFs are encrypted with an empty user password (print or copy restrictions only).
            guard document.unlockWithPassword(""), document.isUnlocked else { throw StoreError.pdfLocked(name) }
        }
        guard document.numberOfPages > 0 else { throw StoreError.invalidPDF(name) }
        return document
    }
}

extension NotebookPackage {
    /// Package-relative path of an asset with these bytes: `assets/<sha256>.<ext>`.
    public static func assetPath(for data: Data, ext: String) -> String {
        "\(NibFormat.assetsFolder)/\(sha256Hex(data)).\(ext.lowercased())"
    }

    /// Copies `data` into `assets/<sha256>.<ext>` under a coordinated write of the package and returns
    /// that package-relative path. Content-addressed: when the file already exists with the same size it
    /// is left alone (assets are never modified), so importing the same file twice stores it once.
    public func importAsset(_ data: Data, ext: String) async throws -> String {
        try checkWritable()
        guard !data.isEmpty else { throw StoreError.emptyWrite("\(NibFormat.assetsFolder)/<empty>.\(ext)") }
        let path = Self.assetPath(for: data, ext: ext)
        try FreeSpace.check(Int64(data.count), at: url)
        let io = self.io
        do {
            try await io.write(url, options: .forMerging, presenter: presenter) { pkg in
                let fm = FileManager.default
                // Never recreate a package that moved or was deleted: the
                // `createDirectory` below would bring back a ghost folder at the old path.
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: pkg.path, isDirectory: &isDir), isDir.boolValue,
                      fm.fileExists(atPath: pkg.appending(path: NibFormat.manifestFileName).path)
                        || fm.fileExists(atPath: pkg.appending(path: Placeholder.name(for: NibFormat.manifestFileName)).path)
                else { throw StoreError.packageMissing(pkg.lastPathComponent) }
                let target = pkg.appending(path: path)
                if let size = try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize, size == data.count { return }
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try io.writeFile(data, to: target)
            }
        } catch StoreError.packageMissing(let name) {
            markPackageMissing()
            throw StoreError.packageMissing(name)
        }
        return path
    }

    /// Whether `path` names a file directly inside `assets/` (no other folder, no `..`).
    public static func isAssetPath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts[0] == Substring(NibFormat.assetsFolder) && !parts[1].isEmpty
            && parts[1] != "." && parts[1] != ".." && !parts[1].hasPrefix(".")
    }

    /// The bytes of `assets/...` in the package at `packageURL` (open or not), under a coordinated read.
    /// Throws `notDownloaded` when the file is missing or still a placeholder, `notAPackage` when the
    /// path is not an asset path. Used to carry pasted images into another notebook.
    public static func readAsset(_ path: String, inPackageAt packageURL: URL,
                                 io: PackageIO = PackageIO()) async throws -> Data {
        guard isAssetPath(path) else { throw StoreError.notAPackage(path) }
        let fileURL = packageURL.appending(path: path)
        return try await io.read(fileURL, timeout: .seconds(60)) { u in
            guard FileManager.default.fileExists(atPath: u.path), let data = try? PackageFiles.read(u),
                  !data.isEmpty else { throw StoreError.notDownloaded(path) }
            return data
        }
    }

    /// Imports the PDF as an asset and inserts one page per PDF page after `after` (at the end when nil),
    /// in PDF order. Each page is sized from the PDF crop box and uses `pdf` paper.
    /// The asset is written now; the manifest is written by the next flush (asset first, manifest last).
    @discardableResult
    public func insertPDF(_ data: Data, after: PageID? = nil, name: String = "PDF") async throws -> [PageID] {
        let index = after.flatMap { manifest.index(of: $0) }.map { $0 + 1 }
        return try await insertPDF(data, at: index, name: name)
    }

    /// Imports the PDF as an asset and inserts its pages, in PDF order, starting at page list index
    /// `index` (at the end when nil). Add Page > Before / After / Last Page > Import.
    @discardableResult
    public func insertPDF(_ data: Data, at index: Int?, name: String = "PDF") async throws -> [PageID] {
        try checkWritable()
        let infos = try PDFInspector.pages(of: data, name: name)
        let asset = try await importAsset(data, ext: "pdf")
        var next = index.map { min(max($0, 0), manifest.pages.count) }
        var ids: [PageID] = []
        ids.reserveCapacity(infos.count)
        for info in infos {
            let id = try insertPage(at: next, paper: .pdf(asset: asset, pageIndex: info.index), size: info.size)
            next = next.map { $0 + 1 }
            ids.append(id)
        }
        return ids
    }

    /// Creates a notebook from a PDF: one page per PDF page, PDF paper, sizes from the crop boxes.
    /// New pages added later default to blank paper of the first PDF page's size. The PDF is checked
    /// before anything is created, and a half-made package is deleted if the import fails.
    public static func create(fromPDF data: Data, in folder: URL, title: String, root: StorageRoot? = nil,
                              gather: GatherState = .gathered, knownNames: Set<String> = [],
                              cover: Cover? = nil, createdBy: CreatedBy? = nil, io: PackageIO = PackageIO(),
                              autosave: AutosavePolicy? = nil) async throws -> NotebookPackage {
        let infos = try PDFInspector.pages(of: data, name: title)
        try FreeSpace.check(Int64(data.count), at: folder)
        let defaults = NotebookDefaults(pageSize: infos[0].size, paper: .blank)
        let package = try await create(in: folder, title: title, root: root, gather: gather, knownNames: knownNames,
                                       defaults: defaults, cover: cover, createdBy: createdBy, io: io,
                                       autosave: autosave)
        do {
            let placeholders = await package.manifest.pages.map(\.id)
            try await package.insertPDF(data, name: title)
            for id in placeholders { try await package.removePage(id) }
            try await package.flush()
            return package
        } catch {
            let url = await package.url
            await package.abandon()
            try? await io.write(url, options: .forDeleting) { u in try FileManager.default.removeItem(at: u) }
            throw error
        }
    }
}
