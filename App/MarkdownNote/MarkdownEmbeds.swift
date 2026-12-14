import NibMarkdown
import NibStore
import NibVault
import UIKit

/// Note embeds in Live Preview (`![[Note]]`, `![[Note#Heading]]`, `![[Note#^block]]`): the target's part (`VaultEmbed`)
/// drawn in place of the syntax while the caret is elsewhere, read only, framed by a bar, with an open icon at its top
/// right. Laid out as images are (`MarkdownImages.swift`): the token's first unit carries the
/// frame's width and the drawing; nothing in the text changes. Embeds inside an embed show as written, so no embed can
/// loop. The caret on the embed shows its source; the drawing comes back when it leaves.
extension MarkdownNoteViewController {
    /// The most of an embedded note drawn before it is cut off (the rest opens with the icon).
    static let embedMaxHeight: CGFloat = 640

    func installEmbeds() {
        embeds.changed = { [weak self] in self?.restyleImages() }
        NotificationCenter.default.addObserver(self, selector: #selector(vaultChangedForEmbeds(_:)), name: VaultLibrary.changed, object: nil)
    }

    /// A note changed in the vault (saved here, or by another app): embeds of it read it again.
    @objc func vaultChangedForEmbeds(_ note: Notification) {
        guard !loading, hasNoteEmbeds else { return }
        embeds.refresh()
        restyleImages()
    }

    var hasNoteEmbeds: Bool {
        let ns = textView.textStorage.string as NSString
        for i in imageBlocks {
            let b = document.blocks[i]
            for t in b.tokens where t.kind == .embed && !t.syntax.isEmpty {
                let r = NSRange(location: b.range.location + t.range.location, length: t.range.length)
                if r.location + r.length <= ns.length, MDEmbedRef.parse(ns.substring(with: r)) != nil { return true }
            }
        }
        return false
    }

    /// What to draw for one embed: the target's part, or why there is none.
    func embedMark(_ ref: MDEmbedRef, column: CGFloat) -> MarkdownImageMark {
        let width = max(80, column - 1)
        guard let vault, let source = vault.relativePath(of: file?.url ?? url) else {
            return MarkdownEmbedMark.message("Embeds need the note to be in a vault", ref, width: width)
        }
        let path = ref.target.isEmpty ? source : vault.index.resolvePath(ref.target, kind: .embed, from: source)
        guard let path else { return MarkdownEmbedMark.message("“\(ref.target)” is not created yet", ref, width: width) }
        if path == source, ref.subpath == nil { return MarkdownEmbedMark.message("A note cannot embed itself", ref, width: width) }
        let text: String
        if path == source {
            text = textView.textStorage.string
        } else {
            switch embeds.text(at: vault.url(of: path)) {
            case .loading: return MarkdownEmbedMark.loading(ref, width: width)
            case .missing: return MarkdownEmbedMark.message("“\(ref.target)” could not be read", ref, width: width)
            case .text(let t): text = t
            }
        }
        let doc = MarkdownDocument(text)
        guard let part = VaultEmbed.section(doc, subpath: ref.subpath) else {
            let title = VaultPath.title(of: path)
            return MarkdownEmbedMark.message("No “\(ref.subpath ?? "")” in “\(title)”", ref, width: width)
        }
        let content = embedContent(doc, part)
        let inner = width - MarkdownEmbedMark.inset.left - MarkdownEmbedMark.inset.right
        let measured = content.boundingRect(with: CGSize(width: inner, height: .greatestFiniteMagnitude),
                                            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height
        let h = min(Self.embedMaxHeight, max(24, ceil(measured))) + MarkdownEmbedMark.inset.top + MarkdownEmbedMark.inset.bottom
        return MarkdownEmbedMark(content: content, cut: measured > Self.embedMaxHeight, size: CGSize(width: width, height: h), ref: ref)
    }

    /// The part styled as Live Preview shows it with the caret elsewhere, hidden syntax left out, bullets and boxes as
    /// characters, and images and embeds inside it as written (no picture, no nested embed).
    func embedContent(_ doc: MarkdownDocument, _ part: NSRange) -> NSAttributedString {
        let ns = doc.string as NSString
        var asWritten: [NSRange] = []
        if let a = doc.blockIndex(at: part.location) {
            var i = a
            while i < doc.blocks.count, doc.blocks[i].range.location < part.location + part.length {
                let b = doc.blocks[i]
                for t in b.tokens where (t.kind == .embed || t.kind == .image) && !t.syntax.isEmpty {
                    asWritten.append(NSRange(location: b.range.location + t.range.location, length: t.range.length))
                }
                i += 1
            }
        }
        let out = NSMutableAttributedString()
        for run in MarkdownStyler.runs(in: doc, range: part, selection: nil, mode: .livePreview) {
            let r = NSIntersectionRange(run.range, part)
            guard r.length > 0 else { continue }
            var st = run.style
            if asWritten.contains(where: { NSIntersectionRange($0, r).length > 0 }) {
                st.syntax = .none
                st.image = false
                st.link = true
            }
            var a = styles.attributes(st)
            a[.mdDecoration] = nil
            a[.mdBlock] = nil
            let shown: String
            switch st.syntax {
            case .hidden, .hiddenLine: continue
            case .bullet:
                shown = "•"
                a[.foregroundColor] = UIColor.secondaryLabel
            case .task(let checked):
                shown = checked ? "☑" : "☐"
                a[.foregroundColor] = UIColor.secondaryLabel
            case .rule:
                shown = String(repeating: "─", count: 12)
                a[.foregroundColor] = UIColor.separator
            case .tableBar:
                shown = " | "
                a[.foregroundColor] = UIColor.separator
            case .none, .shown, .calloutIcon:
                shown = ns.substring(with: r)
            }
            out.append(NSAttributedString(string: shown, attributes: a))
        }
        return out
    }

    /// A tap on an embed's open icon: true when `point` is on it (it opens the note at the part).
    func embedIconHit(_ point: CGPoint, range r: NSRange) -> Bool {
        guard mode == .livePreview, r.length > 0,
              MDEmbedRef.parse((textView.textStorage.string as NSString).substring(with: r)) != nil,
              let start = textView.position(from: textView.beginningOfDocument, offset: r.location),
              let end = textView.position(from: start, offset: 1),
              let head = textView.textRange(from: start, to: end),
              let line = textView.selectionRects(for: head).map(\.rect).first else { return false }
        // The frame spans the column (its width is the first unit's kern, which selection rects leave out): the icon
        // is at the column's right edge, level with the frame's top.
        let right = textView.bounds.width - textView.textContainerInset.right - textView.textContainer.lineFragmentPadding
        let icon = CGRect(x: right - 60, y: line.minY, width: 60, height: 60)
        return icon.contains(point)
    }
}

/// Reads embedded notes off the main thread and keeps their text for the note's life. Each embedded file is watched
/// (`FileChangeWatcher`, as the open note is: another app's write, an atomic replace), and `refresh` reads again the
/// ones whose modification date changed (a save in this app, through the vault's notice).
@MainActor
final class MarkdownEmbedLoader {
    private var watchers: [URL: FileChangeWatcher] = [:]
    private var pending: Set<URL> = []
    enum Result { case loading, missing, text(String) }

    private enum State {
        case loading
        case missing
        case loaded(String, Date?)
    }

    private var states: [URL: State] = [:]
    var changed: (() -> Void)?

    func text(at url: URL) -> Result {
        switch states[url] {
        case .loaded(let t, _): return .text(t)
        case .missing: return .missing
        case .loading: return .loading
        case nil:
            states[url] = .loading
            read(url)
            watch(url)
            return .loading
        }
    }

    private func watch(_ url: URL) {
        let w = FileChangeWatcher(url: url) { [weak self] in
            Task { @MainActor in self?.fileChanged(url) }
        }
        w.start()
        watchers[url] = w
    }

    /// A burst of change events reads the file once, half a second after the first.
    private func fileChanged(_ url: URL) {
        guard !pending.contains(url) else { return }
        pending.insert(url)
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            self.pending.remove(url)
            self.read(url)
        }
    }

    func stop() {
        for w in watchers.values { w.stop() }
        watchers.removeAll()
    }

    private func read(_ url: URL) {
        Task {
            let read = await Task.detached(priority: .userInitiated) { () -> (String, Date?)? in
                guard let data = try? Data(contentsOf: url), let s = String(data: data, encoding: .utf8) else { return nil }
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                // A byte order mark is not part of the text.
                return (s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s, date)
            }.value
            self.states[url] = read.map { .loaded($0.0, $0.1) } ?? .missing
            self.changed?()
        }
    }

    /// Reads again every embedded note whose modification date changed (or that was missing).
    func refresh() {
        let known = states
        Task {
            let stale = await Task.detached(priority: .utility) { () -> [URL] in
                known.compactMap { url, state in
                    let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    switch state {
                    case .loaded(_, let was): return date != was ? url : nil
                    case .missing: return date != nil ? url : nil
                    case .loading: return nil
                    }
                }
            }.value
            for url in stale { self.read(url) }
        }
    }
}

/// The drawing of one embed: the part's text in a frame with a bar on its left and an open icon at its top right, or a
/// line saying why there is nothing to show.
nonisolated final class MarkdownEmbedMark: MarkdownImageMark {
    static let inset = UIEdgeInsets(top: 6, left: 18, bottom: 8, right: 40)
    let content: NSAttributedString?
    let cut: Bool

    init(content: NSAttributedString?, cut: Bool, size: CGSize, ref: MDEmbedRef, message: String = "") {
        self.content = content
        self.cut = cut
        super.init(kind: .note, size: size, image: nil, title: message, detail: ref.target)
    }

    static func message(_ text: String, _ ref: MDEmbedRef, width: CGFloat) -> MarkdownEmbedMark {
        MarkdownEmbedMark(content: nil, cut: false, size: CGSize(width: width, height: 44), ref: ref, message: text)
    }

    static func loading(_ ref: MDEmbedRef, width: CGFloat) -> MarkdownEmbedMark {
        MarkdownEmbedMark(content: nil, cut: false, size: CGSize(width: width, height: 44), ref: ref)
    }

    override func draw(in rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        UIColor.systemIndigo.withAlphaComponent(0.7).setFill()
        UIRectFill(CGRect(x: rect.minX, y: rect.minY, width: 2.5, height: rect.height))
        let inner = rect.inset(by: Self.inset)
        if let content {
            ctx.saveGState()
            ctx.clip(to: CGRect(x: inner.minX, y: rect.minY, width: inner.width, height: rect.height))
            content.draw(with: inner, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            ctx.restoreGState()
            if cut {
                // The bottom fades out: there is more in the note.
                let fade = CGRect(x: rect.minX + 3, y: rect.maxY - 28, width: rect.width - 3, height: 28)
                let page = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 1) : .white }
                let colors = [page.withAlphaComponent(0).cgColor, page.cgColor]
                if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1]) {
                    ctx.saveGState()
                    ctx.clip(to: fade)
                    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: fade.minY), end: CGPoint(x: 0, y: fade.maxY), options: [])
                    ctx.restoreGState()
                }
            }
        } else if !title.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 15), .foregroundColor: UIColor.secondaryLabel]
            let h = (title as NSString).size(withAttributes: attrs).height
            (title as NSString).draw(in: CGRect(x: inner.minX, y: rect.midY - h / 2, width: inner.width, height: h), withAttributes: attrs)
        }
        let config = UIImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        if let icon = UIImage(systemName: "arrow.up.left.and.arrow.down.right", withConfiguration: config)?
            .withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal) {
            icon.draw(at: CGPoint(x: rect.maxX - 30, y: rect.minY + 8))
        }
    }
}
