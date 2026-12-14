import ImageIO
import NibMarkdown
import UIKit
import UniformTypeIdentifiers

/// Images in a Markdown note's Live Preview: `![[pic.png]]` and `![alt](path)` are drawn in place of their
/// syntax while the caret is elsewhere, at the image's own size and never wider than the column. The
/// characters stay in the storage: the token's first unit carries the picture's width (`.kern`) and the picture
/// (`.mdImage`, drawn by `MarkdownLayoutFragment`); its line is as tall as the picture. Attributes only.
///
/// Local files load off the main thread. Web images load when the note opens, unless Settings > Editor >
/// Load Web Images is off; then a web image is fetched only when the user taps or clicks its placeholder.
extension MarkdownNoteViewController {
    var imageColumn: CGFloat {
        let insets = textView.textContainerInset
        let padding = textView.textContainer.lineFragmentPadding
        let w = textView.bounds.width - insets.left - insets.right - 2 * padding
        return w > 40 ? w.rounded(.down) : 300
    }

    private var imageNoteURL: URL { file?.url ?? url }

    /// Where an image's file is: through the vault's index as Obsidian resolves links (by name for embeds, from the
    /// note's folder first for paths), else beside the note.
    func imageURL(_ ref: MDImageRef) -> URL? {
        switch ref.source {
        case .web(let s):
            return URL(string: s)
        case .file(let path):
            if let vault, let source = vault.relativePath(of: imageNoteURL),
               let hit = vault.index.resolvePath(path, kind: ref.embed ? .embed : .markdown, from: source) {
                return vault.url(of: hit)
            }
            // A file this editor just stored, before the vault's scan lists it.
            if let inserted = insertedAttachments[path] { return inserted }
            guard !path.hasPrefix("/") else { return nil }
            return imageNoteURL.deletingLastPathComponent().appending(path: path, directoryHint: .notDirectory)
        }
    }

    /// The image tokens of these blocks drawn as pictures for `selection`: width on the first unit, the picture, and a
    /// line tall enough for it.
    func layOutImages(_ s: NSMutableAttributedString, blocks: some Sequence<Int>, selection: NSRange?) {
        guard mode == .livePreview else { return }
        let column = imageColumn
        let text = s.string as NSString
        for i in blocks where i < document.blocks.count {
            let block = document.blocks[i]
            for t in block.tokens where (t.kind == .image || t.kind == .embed) && !t.syntax.isEmpty {
                guard !MarkdownStyler.isRevealed(t, blockStart: block.range.location, selection: selection) else { continue }
                let r = NSRange(location: block.range.location + t.range.location, length: t.range.length)
                guard r.length > 0, r.location + r.length <= s.length else { continue }
                // In a wide table's wrapped row the cell shows its source text (the row's characters are hidden).
                if s.attribute(.mdTableWrap, at: r.location, effectiveRange: nil) != nil { continue }
                let written = text.substring(with: r)
                let mark: MarkdownImageMark
                if let ref = MDImageRef.parse(written) {
                    mark = images.mark(for: ref, at: imageURL(ref), column: column)
                } else if t.kind == .embed, let ref = MDEmbedRef.parse(written) {
                    // A note embed: the target's text, drawn as images are (MarkdownEmbeds.swift).
                    mark = embedMark(ref, column: column)
                } else if t.kind == .embed, let target = Self.fileEmbedTarget(written) {
                    // A file: a PDF's first page drawn as a picture, any other file as a box with its name.
                    mark = fileEmbedMark(target, written: written, column: column)
                } else {
                    continue
                }
                let head = NSRange(location: r.location, length: 1)
                // A picture as wide as the column, plus the hidden characters after its first one, would wrap the
                // line in two, each as tall as the picture (a gap below every full-width picture on the Mac):
                // the room it takes stays under the column's width, as a note embed's does.
                s.addAttribute(.kern, value: min(mark.size.width, column - 2), range: head)
                s.addAttribute(.mdImage, value: mark, range: head)
                let line = text.paragraphRange(for: head)
                let height = mark.size.height + 2 * MarkdownImageMark.pad
                s.enumerateAttribute(.paragraphStyle, in: line) { value, pr, _ in
                    let p = ((value as? NSParagraphStyle) ?? .default).mutableCopy() as! NSMutableParagraphStyle
                    guard p.minimumLineHeight < height else { return }
                    p.minimumLineHeight = height
                    // The Mac's metrics fix each line's height (minimum and maximum): the picture's line
                    // takes the picture's height, or it was squeezed into one text line.
                    if p.maximumLineHeight > 0, p.maximumLineHeight < height { p.maximumLineHeight = height }
                    s.addAttribute(.paragraphStyle, value: p, range: pr)
                }
            }
        }
    }

    /// The file an embed of a file that is neither a picture nor a note names (`![[Report.pdf]]`, `![[data.zip]]`), as
    /// written, without size or subpath.
    static func fileEmbedTarget(_ text: String) -> String? {
        guard MDEmbedRef.isFileEmbed(text) else { return nil }
        var inner = String(text.dropFirst(3).dropLast(2))
        if let bar = inner.firstIndex(of: "|") { inner = String(inner[..<bar]) }  // `|300`: a PDF's width
        if let hash = inner.firstIndex(of: "#") { inner = String(inner[..<hash]) }
        let target = inner.trimmingCharacters(in: .whitespaces)
        return (target as NSString).pathExtension.isEmpty ? nil : target
    }

    /// What a file embed shows: a PDF's first page (loaded as pictures are, never wider than the column), else a box
    /// with the file's name and kind; a file that is not there says so.
    func fileEmbedMark(_ target: String, written: String, column: CGFloat) -> MarkdownImageMark {
        let ref = MDImageRef(source: .file(target), embed: true, width: Self.embedWidth(written))
        let url = imageURL(ref)
        let name = (target as NSString).lastPathComponent
        if (target as NSString).pathExtension.lowercased() == "pdf" { return images.mark(for: ref, at: url, column: column) }
        guard let url, FileManager.default.fileExists(atPath: url.path) || Self.isPlaceholder(url) else {
            return MarkdownImageMark(kind: .missing, size: CGSize(width: max(80, column), height: 40), image: nil,
                                     title: "\u{201C}\(name)\u{201D} could not be found.", detail: "")
        }
        let kind = UTType(filenameExtension: url.pathExtension)?.localizedDescription ?? "File"
        return MarkdownImageMark(kind: .file, size: CGSize(width: min(column, 420), height: 52), image: nil, title: name, detail: kind)
    }

    /// `![[Report.pdf|300]]`: 300.
    static func embedWidth(_ text: String) -> Int? {
        guard let bar = text.lastIndex(of: "|") else { return nil }
        let rest = text[text.index(after: bar)...].dropLast(2).trimmingCharacters(in: .whitespaces)
        return Int(rest.split(separator: "x").first ?? "").flatMap { $0 > 0 ? $0 : nil }
    }

    /// An iCloud file not downloaded yet (`.name.icloud` beside it).
    static func isPlaceholder(_ url: URL) -> Bool {
        let p = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).icloud")
        return FileManager.default.fileExists(atPath: p.path)
    }

    /// The blocks that hold an image drawn as a picture.
    var imageBlocks: [Int] {
        document.blocks.indices.filter { i in
            document.blocks[i].tokens.contains { ($0.kind == .image || $0.kind == .embed) && !$0.syntax.isEmpty }
        }
    }

    /// Load Web Images turned on: the web images still waiting load now.
    @objc func webImagesSettingChanged() {
        if MarkdownImageLoader.webImagesOn { images.loadWaiting() }
    }

    /// A web image the user has not loaded yet, under a tap or click: the tap loads it.
    func imageWaitingForLoad(_ kind: MDTokenKind, _ r: NSRange) -> URL? {
        guard kind == .image || kind == .embed, mode == .livePreview, r.location + r.length <= document.length else { return nil }
        let text = (textView.textStorage.string as NSString).substring(with: r)
        guard let ref = MDImageRef.parse(text), case .web = ref.source, let u = imageURL(ref), images.isWaiting(u) else { return nil }
        return u
    }
}

/// Loads the pictures of one note's images and remembers them for the note's life.
@MainActor
final class MarkdownImageLoader {
    private struct Loaded {
        var image: UIImage
        /// The file's own size in pixels, upright: the size it is shown at, in points.
        var natural: CGSize
    }

    private enum State {
        case loading
        case loaded(Loaded)
        case missing
        /// A web image nobody asked for yet.
        case waiting
        case failed
    }

    private var states: [URL: State] = [:]
    /// After a picture loads or fails: the editor lays its line out again.
    var changed: (() -> Void)?

    /// Settings > Editor > Load Web Images; on unless turned off. `-NibMarkdownWebImages NO` (or YES) at launch wins.
    static var webImagesOn: Bool {
        if let raw = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[webImagesArgument] {
            if let s = raw as? String { return ["yes", "true", "1"].contains(s.lowercased()) }
            if let n = raw as? NSNumber { return n.boolValue }
        }
        let defaults = UserDefaults.standard
        return defaults.object(forKey: webImagesKey) == nil ? true : defaults.bool(forKey: webImagesKey)
    }
    static let webImagesArgument = "NibMarkdownWebImages"
    /// Saved per test library under `-NibStorageRoot` (`DebugIsolation`), as Markdown Typing is.
    static var webImagesKey: String { webImagesArgument + DebugIsolation.suffix }
    /// Posted when Settings > Editor > Load Web Images changes.
    static let webImagesChanged = Notification.Name("NibMarkdownWebImagesChanged")

    static func setWebImages(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: webImagesKey)
        NotificationCenter.default.post(name: webImagesChanged, object: nil)
    }

    /// The web images still waiting, after the setting was turned on.
    func loadWaiting() {
        for (url, state) in states { if case .waiting = state { load(url) } }
    }

    func isWaiting(_ url: URL) -> Bool {
        if case .waiting = states[url] ?? (url.isFileURL ? .loading : .waiting) { return true }
        return false
    }

    func mark(for ref: MDImageRef, at url: URL?, column: CGFloat) -> MarkdownImageMark {
        let name: String = switch ref.source {
        case .file(let p): (p as NSString).lastPathComponent
        case .web(let s): URL(string: s)?.host() ?? s
        }
        func placeholder(_ kind: MarkdownImageMark.Kind, _ title: String, _ detail: String, height: CGFloat) -> MarkdownImageMark {
            let w = min(column, CGFloat(ref.width ?? 320))
            let h = ref.height.map { CGFloat($0) } ?? height
            return MarkdownImageMark(kind: kind, size: CGSize(width: max(80, w), height: h), image: nil, title: title, detail: detail)
        }
        // A missing file: a line across the column, `“name” could not be found.` The note is never changed.
        func missing() -> MarkdownImageMark {
            MarkdownImageMark(kind: .missing, size: CGSize(width: max(80, column), height: 40), image: nil,
                              title: "\u{201C}\(name)\u{201D} could not be found.", detail: "")
        }
        guard let url else { return missing() }
        let state = states[url] ?? start(url)
        switch state {
        case .loaded(let l):
            let s = ref.displaySize(natural: (Double(l.natural.width), Double(l.natural.height)), column: Double(column))
            return MarkdownImageMark(kind: .image, size: CGSize(width: s.width, height: s.height), image: l.image, title: "", detail: "")
        case .loading:
            return placeholder(.loading, "", "", height: 120)
        case .missing:
            return missing()
        case .waiting:
            return placeholder(.remote, "Load Image", name, height: 96)
        case .failed:
            return placeholder(.missing, name, "Could not be loaded", height: 56)
        }
    }

    private func start(_ url: URL) -> State {
        guard url.isFileURL else {
            states[url] = .waiting
            if Self.webImagesOn {
                load(url, announce: false)
                return .loading
            }
            return .waiting
        }
        states[url] = .loading
        Task {
            let loaded = await Task.detached(priority: .userInitiated) {
                url.pathExtension.lowercased() == "pdf" ? Self.decodePDF(url) : Self.decode(CGImageSourceCreateWithURL(url as CFURL, nil))
            }.value
            self.finish(url, loaded, else: .missing)
        }
        return .loading
    }

    /// A web image: when the note shows it (Load Web Images on), or on the user's tap. `announce`: lay its line out
    /// again now for the loading placeholder (not while a layout is asking for it).
    func load(_ url: URL, announce: Bool = true) {
        guard !url.isFileURL, isWaiting(url) else { return }
        states[url] = .loading
        if announce { changed?() }
        Task {
            let data = try? await URLSession.shared.data(from: url).0
            let loaded = await Task.detached(priority: .userInitiated) {
                Self.decode(data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) })
            }.value
            self.finish(url, loaded, else: .failed)
        }
    }

    private func finish(_ url: URL, _ loaded: (UIImage, CGSize)?, else failure: State) {
        states[url] = loaded.map { .loaded(Loaded(image: $0.0, natural: $0.1)) } ?? failure
        changed?()
    }

    /// A PDF's first page as a picture, 1600 pixels wide, on white; its size asks for the whole column.
    nonisolated static func decodePDF(_ url: URL) -> (UIImage, CGSize)? {
        guard let doc = CGPDFDocument(url as CFURL), let page = doc.page(at: 1) else { return nil }
        var box = page.getBoxRect(.cropBox)
        if page.rotationAngle % 180 != 0 { box.size = CGSize(width: box.height, height: box.width) }
        guard box.width > 0, box.height > 0 else { return nil }
        let size = CGSize(width: 1600, height: (1600 * box.height / box.width).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let c = ctx.cgContext
            c.translateBy(x: 0, y: size.height)
            c.scaleBy(x: 1, y: -1)
            c.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0,
                                                   preserveAspectRatio: true))
            c.drawPDFPage(page)
        }
        return (image, size)
    }

    /// The picture, at most 2400 pixels on its long side, upright, with the file's own upright size.
    nonisolated static func decode(_ source: CGImageSource?) -> (UIImage, CGSize)? {
        guard let source, CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pw = props[kCGImagePropertyPixelWidth] as? Int, let ph = props[kCGImagePropertyPixelHeight] as? Int,
              pw > 0, ph > 0 else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let natural = orientation >= 5 ? CGSize(width: ph, height: pw) : CGSize(width: pw, height: ph)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(2400, max(pw, ph)),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return (UIImage(cgImage: cg), natural)
    }
}

/// What `MarkdownLayoutFragment` draws for one image: the picture, or a placeholder (loading, not found, a web image
/// to load). Immutable; a new one replaces it when the picture arrives.
nonisolated class MarkdownImageMark: NSObject, @unchecked Sendable {
    /// Space above and below a picture inside its line.
    static let pad: CGFloat = 4

    enum Kind { case image, loading, remote, missing, note, file }
    let kind: Kind
    let size: CGSize
    let image: UIImage?
    let title: String
    let detail: String
    /// Drawn in the text colour (a typeset formula rendered in black).
    var tinted = false
    /// An inline formula: its part below the baseline, so it sits on the line's baseline; nil sits on the line's bottom.
    var descent: CGFloat?

    init(kind: Kind, size: CGSize, image: UIImage?, title: String, detail: String) {
        self.kind = kind
        self.size = size
        self.image = image
        self.title = title
        self.detail = detail
    }

    /// In UIKit drawing coordinates (the context pushed).
    func draw(in rect: CGRect) {
        if let image {
            (tinted ? image.withTintColor(.label) : image).draw(in: rect)
            return
        }
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 6)
        UIColor.secondarySystemFill.setFill()
        path.fill()
        guard kind != .loading else { return }
        UIColor.separator.setStroke()
        path.lineWidth = 1
        path.stroke()
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        center.lineBreakMode = .byTruncatingMiddle
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 15, weight: kind == .remote ? .semibold : .regular),
            .foregroundColor: kind == .remote ? UIColor.tintColor : kind == .file ? UIColor.label : UIColor.secondaryLabel,
            .paragraphStyle: center,
        ]
        let detailAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 13), .foregroundColor: UIColor.tertiaryLabel, .paragraphStyle: center,
        ]
        let inner = rect.insetBy(dx: 10, dy: 0)
        let lines: [(String, [NSAttributedString.Key: Any])] = [(title, titleAttrs), (detail, detailAttrs)].filter { !$0.0.isEmpty }
        let heights = lines.map { ($0.0 as NSString).size(withAttributes: $0.1).height }
        var y = rect.midY - (heights.reduce(0, +) + CGFloat(max(0, lines.count - 1)) * 2) / 2
        for (k, l) in lines.enumerated() {
            (l.0 as NSString).draw(in: CGRect(x: inner.minX, y: y, width: inner.width, height: heights[k]), withAttributes: l.1)
            y += heights[k] + 2
        }
    }
}

extension NSAttributedString.Key {
    /// A `MarkdownImageMark`: the picture drawn over an image token's first unit.
    nonisolated static let mdImage = NSAttributedString.Key("nib.md.image")
}
