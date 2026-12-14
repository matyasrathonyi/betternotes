import Foundation

/// An image a Markdown note shows in Live Preview: `![alt](path)`, `![alt](https://...)` or `![[name.png]]`, with
/// Obsidian's size suffix (`|300` or `|300x200`, in the alt text or after the embed's name). Embeds of notes and of
/// other files are not images and stay links.
public struct MDImageRef: Hashable, Sendable {
    public enum Source: Hashable, Sendable {
        /// A file: a path as written (percent-decoded for `![](...)`), or an embed's name, resolved by the editor.
        case file(String)
        /// An `http` or `https` address: never fetched until the user asks.
        case web(String)
    }

    public var source: Source
    /// `![[...]]`: resolved by name in a vault, as Obsidian does.
    public var embed: Bool
    public var alt: String
    public var width: Int?
    public var height: Int?

    public init(source: Source, embed: Bool, alt: String = "", width: Int? = nil, height: Int? = nil) {
        self.source = source
        self.embed = embed
        self.alt = alt
        self.width = width
        self.height = height
    }

    /// The file types Obsidian embeds as images that the system can draw (not SVG).
    public static let extensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "bmp", "tif", "tiff", "heic", "heif", "avif"]

    public static func isImagePath(_ path: String) -> Bool {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        return extensions.contains(name[name.index(after: dot)...].lowercased())
    }

    /// `300` or `300x200`.
    static func size(_ s: String) -> (Int, Int?)? {
        let parts = s.trimmingCharacters(in: .whitespaces).split(separator: "x", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let w = Int(parts[0]), w > 0 else { return nil }
        if parts.count == 2 {
            guard let h = Int(parts[1]), h > 0 else { return nil }
            return (w, h)
        }
        return (w, nil)
    }

    /// The image a token's text names, or nil when it is not one this editor draws.
    public static func parse(_ text: String) -> MDImageRef? {
        if text.hasPrefix("![["), text.hasSuffix("]]"), text.count >= 5 {
            let inner = String(text.dropFirst(3).dropLast(2))
            var target = inner
            var alt = ""
            var size: (Int, Int?)?
            if let bar = inner.firstIndex(of: "|") {
                target = String(inner[..<bar])
                alt = String(inner[inner.index(after: bar)...])
                size = Self.size(alt)
            }
            if let hash = target.firstIndex(of: "#") { target = String(target[..<hash]) }
            target = target.trimmingCharacters(in: .whitespaces)
            guard !target.isEmpty, isImagePath(target) else { return nil }
            return MDImageRef(source: .file(target), embed: true, alt: size == nil ? alt : "", width: size?.0,
                              height: size?.1)
        }
        guard text.hasPrefix("!["), text.hasSuffix(")"), let open = text.range(of: "](", options: .backwards) else { return nil }
        var alt = String(text[text.index(text.startIndex, offsetBy: 2)..<open.lowerBound])
        var dest = String(text[open.upperBound..<text.index(before: text.endIndex)]).trimmingCharacters(in: .whitespaces)
        if dest.hasPrefix("<"), let close = dest.firstIndex(of: ">") {
            dest = String(dest[dest.index(after: dest.startIndex)..<close])
        } else if let space = dest.firstIndex(where: { $0 == " " || $0 == "\t" }) {
            dest = String(dest[..<space])  // a title follows
        }
        guard !dest.isEmpty else { return nil }
        var size: (Int, Int?)?
        if let bar = alt.lastIndex(of: "|"), let s = Self.size(String(alt[alt.index(after: bar)...])) {
            size = s
            alt = String(alt[..<bar])
        }
        let lower = dest.lowercased()
        if lower.hasPrefix("https://") || lower.hasPrefix("http://") {
            return MDImageRef(source: .web(dest), embed: false, alt: alt, width: size?.0, height: size?.1)
        }
        // Another scheme (data:, file:, app links) is not drawn.
        if let colon = dest.firstIndex(of: ":"), dest[..<colon].allSatisfy({ $0.isLetter }), dest.distance(from: dest.startIndex, to: colon) > 1 {
            return nil
        }
        let path = dest.removingPercentEncoding ?? dest
        guard isImagePath(path) else { return nil }
        return MDImageRef(source: .file(path), embed: false, alt: alt, width: size?.0, height: size?.1)
    }

    /// The display size in points: the image's own size (its pixel size), or the size the
    /// note gives, never wider than `column` (the height follows the width).
    public func displaySize(natural: (width: Double, height: Double), column: Double) -> (width: Double, height: Double) {
        var w = natural.width, h = natural.height
        if let width {
            let fw = Double(width)
            if let height { h = Double(height) } else if w > 0 { h = h * fw / w }
            w = fw
        }
        if w > column, w > 0 {
            h = h * column / w
            w = column
        }
        return (max(1, w.rounded()), max(1, h.rounded()))
    }
}

/// A note embedded in another (`![[Note]]`, `![[Note#Heading]]`, `![[Note#^block]]`): Live Preview draws the target's
/// text in place of the syntax while the caret is elsewhere, as it draws images. Other files (PDF, audio, video) are
/// not notes: the editor draws a PDF's first page or a box with the file's name (MarkdownImages.swift).
public struct MDEmbedRef: Hashable, Sendable {
    /// As written, without subpath or alias (resolved by the vault, as a link is).
    public var target: String
    /// After the first `#`: a heading path or `^blockid`. Nil for the whole note.
    public var subpath: String?

    public static func parse(_ text: String) -> MDEmbedRef? {
        guard text.hasPrefix("![["), text.hasSuffix("]]"), text.count >= 5, MDImageRef.parse(text) == nil else { return nil }
        var inner = String(text.dropFirst(3).dropLast(2))
        if let bar = inner.firstIndex(of: "|") { inner = String(inner[..<bar]) }
        var subpath: String?
        if let hash = inner.firstIndex(of: "#") {
            let s = String(inner[inner.index(after: hash)...]).trimmingCharacters(in: .whitespaces)
            subpath = s.isEmpty ? nil : s
            inner = String(inner[..<hash])
        }
        let target = inner.trimmingCharacters(in: .whitespaces)
        // `![[#Heading]]` embeds a part of the note itself; an empty target with no subpath is nothing.
        guard !target.isEmpty || subpath != nil else { return nil }
        let name = target.split(separator: "/").last.map(String.init) ?? target
        if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            let ext = name[name.index(after: dot)...].lowercased()
            // A dot in a note's name (`v1.2 notes`) is not an extension unless it names a known file type.
            if ext == "md" { return MDEmbedRef(target: target, subpath: subpath) }
            if Self.fileExtensions.contains(ext) { return nil }
        }
        return MDEmbedRef(target: target, subpath: subpath)
    }

    /// Embeds of files that are not notes (a PDF's first page or a box with the file's name, drawn by the editor).
    static let fileExtensions: Set<String> = ["pdf", "svg", "mp3", "wav", "m4a", "ogg", "flac", "webm", "3gp", "mp4", "mov",
                                              "mkv", "ogv", "canvas", "base", "excalidraw", "json", "txt", "csv", "zip",
                                              "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "rtf",
                                              "epub", "html", "htm", "xml", "gz", "tar", "7z", "rar", "dmg", "m4v", "avi"]

    /// `![[Report.pdf]]`: an embed of a file that is neither a picture nor a note.
    public static func isFileEmbed(_ text: String) -> Bool {
        guard text.hasPrefix("![["), text.hasSuffix("]]"), text.count >= 5, MDImageRef.parse(text) == nil,
              MDEmbedRef.parse(text) == nil else { return false }
        var inner = String(text.dropFirst(3).dropLast(2))
        if let bar = inner.firstIndex(of: "|") { inner = String(inner[..<bar]) }
        if let hash = inner.firstIndex(of: "#") { inner = String(inner[..<hash]) }
        return !inner.trimmingCharacters(in: .whitespaces).isEmpty
    }
}
