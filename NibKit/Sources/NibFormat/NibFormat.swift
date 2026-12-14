import Foundation

/// Identifiers and version constants for the Nib notebook format.
/// The full on-disk layout is specified in docs/FORMAT.md.
public enum NibFormat {
    /// Value of the `format` field in every notebook manifest.
    public static let formatName = "nib.notebook"

    /// Highest manifest format version this build writes and fully understands.
    ///
    /// Version history (one line per version, what was added):
    /// - 0: initial format. Pages with `inked`, `origin`, optional `objects` pointer;
    ///      paper templates blank, lined, grid, dotted, cornell, plus pdf and image paper.
    /// - 1: the cover is a page (2026-11-09): paper kind `cover`, and a notebook with a
    ///      `cover` gets a cover page as page 1 when a version 1 reader opens it (`CoverPage.swift`).
    ///      Additive: version 0 readers keep the page and draw its paper blank.
    /// - 2: page `label`, and PDF covers (cover kind `pdf`, a cover paper with a PDF `asset` and `pageIndex`)
    ///      (2026-11-13). Additive: older readers keep the label as an unknown field and an
    ///      unknown cover kind unchanged.
    /// - 3: page ink is Nib's own ink file, `ink/<pageID>.nibink` (2026-11-15), instead of
    ///      PencilKit's `.pkdrawing`. Not additive: a version 2 reader would read a
    ///      `.nibink` page as damaged and write PencilKit bytes under that name on a blank page, so
    ///      `minReaderFormatVersion` is 3 (`minReaderVersion`). No converter: a page whose manifest entry still
    ///      names a `.pkdrawing` file reads as a blank page (`Page.init(from:)`), the old file is left alone.
    public static let currentVersion = 3

    /// The `minReaderFormatVersion` every manifest this build writes carries (version 3, `.nibink` pages).
    public static let minReaderVersion = 3

    /// File extension of a notebook package directory.
    public static let packageExtension = "nibnote"

    /// File extension of a Markdown note: a plain file, not a package (DocumentKind.markdown).
    public static let markdownExtension = "md"

    /// Whether `url` names a Markdown note (`.md`, any case).
    public static func isMarkdown(_ url: URL) -> Bool { url.pathExtension.lowercased() == markdownExtension }

    /// Whether a file name is a Markdown note's.
    public static func isMarkdownName(_ name: String) -> Bool { name.lowercased().hasSuffix("." + markdownExtension) }

    /// Uniform type identifier of a notebook package.
    public static let typeIdentifier = "com.matyasrathonyi.nib.notebook"

    /// Name of the manifest file inside a package.
    public static let manifestFileName = "manifest.json"

    /// Copy of the previous manifest, written before each manifest write.
    public static let previousManifestFileName = "manifest.prev.json"

    /// Folder of page ink files inside a package.
    public static let inkFolder = "ink"

    /// Folder of page object files inside a package.
    public static let objectsFolder = "objects"

    /// Folder of content-addressed assets (PDFs, images) inside a package.
    public static let assetsFolder = "assets"

    /// Folder of regenerable page thumbnails inside a package.
    public static let thumbsFolder = "thumbs"

    /// Folder that receives the ink of pages deleted inside the notebook.
    public static let removedFolder = "removed"

    /// File extension of a notebook page's ink file: Nib's own ink file (`NibInkFile`, FORMAT.md section 1).
    public static let inkExtension = "nibink"

    /// The extension page ink had before version 3 (`PKDrawing.dataRepresentation()`). Such files are never read
    /// as pages, never recovered as pages and never written, moved or deleted by notebook code (no converter).
    public static let legacyInkExtension = "pkdrawing"

    /// Whiteboard tiles, `boards/<id>/ink/<tx>_<ty>.nibink`: Nib's own ink file, as pages.
    /// Tiles in the old `.pkdrawing` form are never read, written or removed (no converter).
    public static let boardInkExtension = inkExtension

    /// Study card handwriting, `cards/ink/<sha256>.nibink`: Nib's own ink file. Sides that name a
    /// `.pkdrawing` file show no handwriting; the file stays in the package.
    public static let cardInkExtension = inkExtension

    /// Highest PencilKit content version a PencilKit drawing may be written with while the OS floor is 26
    /// (pasteboard strokes). A drawing above this cap would not load on an iOS 26 device.
    public static let maxInkContentVersion = 4

    /// The page ink file version this build reads and writes (`NibInkFile`'s `minReaderVersion`). A page's
    /// `inkContentVersion` above it makes the page read-only (`PageState.newerInk`).
    public static let maxPageInkVersion = 1
}
