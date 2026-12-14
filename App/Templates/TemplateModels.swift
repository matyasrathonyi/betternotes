import Foundation
import NibFormat
import NibRender
import NibStore

/// A template picked from Files with a gallery's Import tile: an image, or the first page of a PDF.
/// Used for the notebook or page being made, or kept as a reusable template by `TemplateLibrary.add`.
struct ImportedTemplate: Identifiable, Hashable, Sendable {
    enum Kind: Sendable { case image, pdf }

    let id: UUID
    let name: String
    let data: Data
    let ext: String
    let kind: Kind
    /// The first PDF page's size, for PDFs; images take the chosen page size.
    let pdfPageSize: Size?

    static func == (a: ImportedTemplate, b: ImportedTemplate) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// Package-relative path the asset will have (content addressed).
    var assetPath: String { NotebookPackage.assetPath(for: data, ext: ext) }

    /// The page background for this template, once its asset is in the package.
    func paper(background: RGBA = .white) -> Paper {
        switch kind {
        case .image: Paper(kind: .image, rgba: background, asset: assetPath)
        case .pdf: Paper(kind: .pdf, rgba: background, asset: assetPath, pageIndex: 0, box: "crop")
        }
    }

    enum LoadError: LocalizedError {
        case unsupported(String)
        var errorDescription: String? {
            switch self {
            case .unsupported(let name): "\u{201C}\(name)\u{201D} is not an image or a PDF."
            }
        }
    }

    /// Reads a file picked in the Files importer (coordinated, off the main thread).
    static func load(from url: URL) async throws -> ImportedTemplate {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try await PackageIO(label: "nib.template-import").read(url, timeout: .seconds(120)) { u in
            try Data(contentsOf: u, options: .mappedIfSafe)
        }
        let name = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.lowercased()
        return try await Task.detached(priority: .userInitiated) {
            if ext == "pdf" || data.starts(with: Data("%PDF".utf8)) {
                let pages = try PDFInspector.pages(of: data, name: name)
                return ImportedTemplate(id: UUID(), name: name, data: data, ext: "pdf", kind: .pdf,
                                        pdfPageSize: pages.first?.size)
            }
            guard ImageAssetCache.image(data: data, maxPixel: 64) != nil else { throw LoadError.unsupported(name) }
            let imageExt = ["png", "jpg", "jpeg", "heic", "heif", "gif", "tiff", "tif", "webp"].contains(ext) ? ext : "png"
            return ImportedTemplate(id: UUID(), name: name, data: data, ext: imageExt, kind: .image, pdfPageSize: nil)
        }.value
    }
}

/// The paper half of a template choice.
enum PaperChoice: Hashable {
    case builtIn(PaperCatalog.Style)
    case imported(ImportedTemplate)
    /// The page's own paper when it is not a catalogue template (a PDF page, an image, an unknown template).
    case existing(Paper)

    var name: String {
        switch self {
        case .builtIn(let s): s.name
        case .imported: "Imported Image"
        case .existing(let p): p.kind == .pdf ? "PDF Page" : "Current Template"
        }
    }

    var style: PaperCatalog.Style? {
        if case .builtIn(let s) = self { return s }
        return nil
    }

    /// The choice that describes a stored paper.
    init(paper: Paper) {
        if let style = PaperCatalog.style(of: paper) {
            self = .builtIn(style)
        } else {
            self = .existing(paper)
        }
    }
}

/// What a template sheet hands back: paper, paper colour, page size and (when the cover tab was used) the cover.
struct TemplateSelection: Hashable {
    var paper: PaperChoice
    var color: PaperCatalog.PaperColor
    var size: Size
    /// The chosen cover, or nil for none. Only meaningful when `coverChanged` is true.
    var cover: Cover?
    var coverChanged = false

    /// The paper to store, without touching any package. Nil for an imported template, whose asset must
    /// be copied in first (`makePaper(in:)`).
    var builtInPaper: Paper? {
        switch paper {
        case .builtIn(let style): PaperCatalog.paper(style, color: style.color(preferring: color))
        case .existing(let p): p
        case .imported: nil
        }
    }

    /// The paper to store in `package`, copying an imported template's asset in first.
    func makePaper(in package: NotebookPackage) async throws -> Paper {
        if case .imported(let t) = paper {
            _ = try await package.importAsset(t.data, ext: t.ext)
            return t.paper()
        }
        return builtInPaper ?? .blank
    }

    /// Paper for previews: an imported template previews from its own data, so this returns its paper colour.
    var previewPaper: Paper { builtInPaper ?? Paper(kind: .blank, rgba: .white) }

    /// The page size new pages get: an imported PDF keeps its own page size.
    var pageSize: Size {
        if case .imported(let t) = paper, let s = t.pdfPageSize { return s }
        return size
    }
}
