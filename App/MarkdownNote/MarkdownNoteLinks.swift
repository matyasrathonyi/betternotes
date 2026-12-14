import UIKit
import NibFormat
import NibMarkdown
import NibStore
import NibVault
import QuickLook

/// Links between notes in a Markdown note.
///
/// Following: on the Mac, Command-click (a plain click places the caret); on touch, a
/// tap on a link the caret is not in (a tap on a revealed link edits it). A link to a note opens it in this tab,
/// at its heading or block; an unresolved link creates the note beside this one and opens it; a tag lists the notes
/// that carry it; a web link opens in the browser. Back and Forward (Command-Option-Left and Right) walk the notes
/// visited this way in this tab.
extension MarkdownNoteViewController {
    /// The vault of this note: the opened folder that holds it (`OpenVaults`), else the library.
    var vault: VaultLibrary? {
        if let (v, _) = OpenVaults.shared.locate(file?.url ?? url) { return OpenVaults.shared.library(v) }
        return root.map(VaultLibrary.library)
    }
    private var noteURL: URL { file?.url ?? url }
    private var tabs: EditorTabsController? { host as? EditorTabsController }

    func installLinkTap() {
        registerOpenEditor()
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapLink(_:)))
        let gate = LinkTapGate(owner: self)
        tap.delegate = gate
        objc_setAssociatedObject(tap, &LinkTapGate.key, gate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        textView.addGestureRecognizer(tap)
        // Outside changes (Finder, Obsidian, another device) reach the index when a note opens.
        if let vault, vault.isReady { vault.refresh() }
        for g in textView.gestureRecognizers ?? [] where g !== tap && g is UITapGestureRecognizer
            && !(g.delegate is MarkdownNoteViewController) { g.require(toFail: tap) }
        // The Mac: a Command-click follows a link, so with Command held over one the cursor is the pointing hand;
        // without it a click edits, and the text keeps its I-beam.
        if InputStyleMode.isPointerFirst {
            let hover = UIHoverGestureRecognizer(target: self, action: #selector(linkHover(_:)))
            textView.addGestureRecognizer(hover)
        }
    }

    @objc func linkHover(_ g: UIHoverGestureRecognizer) {
        let over = (g.state == .began || g.state == .changed) && g.modifierFlags.contains(.command)
            && linkToken(at: g.location(in: textView), command: true) != nil
        let shown = (objc_getAssociatedObject(self, &LinkHoverState.key) as? Bool) ?? false
        guard over || shown else { return }
        if over { PointerChrome.setMacCursor("pointingHandCursor") }
        if over != shown {
            objc_setAssociatedObject(self, &LinkHoverState.key, over, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            if !over { PointerChrome.setMacCursor("IBeamCursor") }
        }
    }

    /// The link token under `point` that this tap should follow, with its whole range in the text.
    func linkToken(at point: CGPoint, command: Bool) -> (kind: MDTokenKind, range: NSRange)? {
        guard !loading, let position = textView.closestPosition(to: point) else { return nil }
        let offset = textView.offset(from: textView.beginningOfDocument, to: position)
        guard let bi = document.blockIndex(at: offset) else { return nil }
        let block = document.blocks[bi]
        for t in block.tokens {
            switch t.kind {
            case .wikilink, .embed, .link, .url, .autolink, .tag, .image: break
            default: continue
            }
            let r = NSRange(location: block.range.location + t.range.location, length: t.range.length)
            guard offset >= r.location, offset <= r.location + r.length else { continue }
            // A note embed's open icon sits at the column's right edge, outside the token's text (its frame is the
            // first unit's kern, which selection rects leave out): checked before the text below.
            let embedded = t.kind == .embed && !t.syntax.isEmpty
                && !MarkdownStyler.isRevealed(t, blockStart: block.range.location, selection: textView.isFirstResponder ? textView.selectedRange : nil)
            if embedded, embedIconHit(point, range: r) { return (t.kind, r) }
            // The tap must land on the link's text, not on empty space beside the line.
            guard let start = textView.position(from: textView.beginningOfDocument, offset: r.location),
                  let end = textView.position(from: start, offset: r.length),
                  let range = textView.textRange(from: start, to: end),
                  textView.selectionRects(for: range).contains(where: { $0.rect.insetBy(dx: -4, dy: -4).contains(point) })
            else { continue }
            // A web image's placeholder: a plain tap or click loads it (MarkdownImages.swift).
            if imageWaitingForLoad(t.kind, r) != nil { return (t.kind, r) }
            // A note embed elsewhere than its icon: a tap or click puts the caret on it, showing its source.
            if command { return (t.kind, r) }
            // A file embed (a PDF's page, a file's box): a tap or click opens it in Quick Look.
            if embedded, Self.fileEmbedTarget((textView.textStorage.string as NSString).substring(with: r)) != nil { return (t.kind, r) }
            if embedded, MDEmbedRef.parse((textView.textStorage.string as NSString).substring(with: r)) != nil { return nil }
            // Touch, Live Preview only: a link the caret touches is shown as source and edited, not followed.
            guard !InputStyleMode.isPointerFirst, mode == .livePreview else { return nil }
            let sel = textView.selectedRange
            let touches = textView.isFirstResponder && sel.location <= r.location + r.length && sel.location + sel.length >= r.location
            return touches ? nil : (t.kind, r)
        }
        return nil
    }

    /// The link the caret is in or touches (Option-Return).
    func followLinkAtCaret() {
        let offset = textView.selectedRange.location
        guard !loading, let bi = document.blockIndex(at: offset) else { return }
        let block = document.blocks[bi]
        for t in block.tokens {
            switch t.kind {
            case .wikilink, .embed, .link, .url, .autolink, .tag: break
            default: continue
            }
            let r = NSRange(location: block.range.location + t.range.location, length: t.range.length)
            if offset >= r.location, offset <= r.location + r.length { return follow(kind: t.kind, range: r) }
        }
    }

    @objc func tapLink(_ g: UITapGestureRecognizer) {
        // What the tap was on when it began: on the Mac the click has moved the caret by now, which shows an embed's
        // source in place of its frame and its open icon.
        let gate = objc_getAssociatedObject(g, &LinkTapGate.key) as? LinkTapGate
        let began = gate?.hit
        gate?.hit = nil
        guard let hit = began ?? linkToken(at: g.location(in: textView), command: g.modifierFlags.contains(.command)) else { return }
        follow(kind: hit.kind, range: hit.range)
    }

    func follow(kind: MDTokenKind, range: NSRange) {
        if let image = imageWaitingForLoad(kind, range) {
            images.load(image)
            return
        }
        let text = (textView.textStorage.string as NSString).substring(with: range)
        switch kind {
        case .url:
            openExternal(text)
        case .autolink:
            openExternal(String(text.dropFirst().dropLast()))
        case .tag:
            if let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
               let end = textView.position(from: start, offset: range.length),
               let r = textView.textRange(from: start, to: end) {
                showTagged(String(text.dropFirst()), anchor: textView, rect: textView.firstRect(for: r))
            }
        default:
            guard let vault, let source = vault.relativePath(of: noteURL) else { return }
            let note = VaultNote(path: source, document: document)
            guard let link = note.links.first(where: { NSLocationInRange(range.location, $0.range.ns) }) else {
                // A Markdown link the index does not take (a web address).
                if kind == .link, let dest = Self.destination(of: text) { openExternal(dest) }
                return
            }
            followLink(link, from: source, in: vault)
        }
    }

    private func followLink(_ link: VaultLink, from source: String, in vault: VaultLibrary) {
        let index = vault.index
        if let target = index.resolve(link, from: source) {
            if !VaultPath.isNote(target.path) {
                preview(vault.url(of: target.path))
                return
            }
            let place = target.heading?.location ?? target.block?.location
            if target.path == source {
                if let place { select(NSRange(location: place, length: 0), remember: true) }
                return
            }
            navigate(to: target.path, select: place.map { NSRange(location: $0, length: 0) }, in: vault)
            return
        }
        guard link.kind != .embed || VaultPath.isNote(link.target) || (link.target as NSString).pathExtension.isEmpty else { return }
        createAndOpen(link.target, from: source, in: vault)
    }

    /// An unresolved link: the note is made (at the written path when it has a folder, else beside this note) and
    /// opened.
    private func createAndOpen(_ target: String, from source: String, in vault: VaultLibrary) {
        var t = target.trimmingCharacters(in: .whitespaces)
        if VaultPath.isNote(t) { t = String(t.dropLast(3)) }
        guard !t.isEmpty else { return }
        let folderPath: String
        if t.contains("/") {
            guard let norm = VaultPath.normalize(t), !norm.isEmpty else { return }
            folderPath = VaultPath.folder(of: norm)
            t = VaultPath.name(of: norm)
        } else {
            folderPath = VaultPath.folder(of: source)
        }
        // Never in a hidden folder (`.obsidian`, `.trash`): those are not the vault's notes.
        guard !t.hasPrefix("."), !folderPath.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { return }
        let folder = folderPath.isEmpty ? vault.rootURL : vault.rootURL.appending(path: folderPath, directoryHint: .isDirectory)
        Task {
            try? await saveNow()
            do {
                let made = try await MarkdownNotes.create(in: folder, title: t, io: PackageIO(label: "nib.vault-create"))
                guard let path = vault.relativePath(of: made) else { return }
                vault.refresh()
                if let store = tabs?.store { Task { await store.reload() } }
                navigate(to: path, select: nil, in: vault)
            } catch {
                showError("The note \u{201C}\(t)\u{201D} could not be created: \(error.localizedDescription)")
            }
        }
    }

    /// Opens the note at `path` in this tab (or the tab or window that already has it), remembering where this one
    /// was for Back.
    func navigate(to path: String, select: NSRange?, in vault: VaultLibrary, recording: Bool = true) {
        guard let source = vault.relativePath(of: noteURL) else { return }
        if recording {
            var h = MarkdownNavigation.history(tabID)
            h.back.append(.init(path: source, selection: textView.selectedRange))
            h.forward.removeAll()
            MarkdownNavigation.histories[tabID] = h
        }
        if let select { MarkdownNavigation.pending[path] = select }
        open(vault.url(of: path))
    }

    private func open(_ target: URL) {
        guard let tabs else { return }
        let store = tabs.store, seam = tabs.seam
        let path = store.relativePath(of: target)
        let id = NotebookSummary.markdownID(target)
        // Already open in a tab here or in another window: go there (one window per document).
        if seam.tabs.tab(notebookID: id, path: path) != nil || store.owner(notebookID: id, path: path, except: seam) != nil {
            Task {
                try? await saveNow()
                store.open(url: target, in: seam)
            }
            return
        }
        requestExit(.replace(path: path, title: LibraryEntry.displayName(of: target.lastPathComponent), notebookID: id))
    }

    /// Back and Forward in the tool row, shown once this tab has followed a link (touch has no keys for them).
    func installNavigationButtons() {
        let back = ChromeButton.make(symbol: "chevron.backward", id: "mdnote.back", label: "Back", pointSize: 17)
        let forward = ChromeButton.make(symbol: "chevron.forward", id: "mdnote.forward", label: "Forward", pointSize: 17)
        back.addAction(UIAction { [weak self] _ in self?.goBack() }, for: .primaryActionTriggered)
        forward.addAction(UIAction { [weak self] _ in self?.goForward() }, for: .primaryActionTriggered)
        ChromeButton.size(back, 36, 36)
        ChromeButton.size(forward, 36, 36)
        let stack = UIStackView(arrangedSubviews: [back, forward])
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        toolRow.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: toolRow.safeAreaLayoutGuide.leadingAnchor, constant: 10),
            stack.centerYAnchor.constraint(equalTo: toolRow.centerYAnchor),
        ])
        let h = MarkdownNavigation.history(tabID)
        stack.isHidden = h.back.isEmpty && h.forward.isEmpty
        back.isEnabled = !h.back.isEmpty
        forward.isEnabled = !h.forward.isEmpty
    }

    /// The open editors, to make link updates in the one that shows a note.
    private static let editors = NSHashTable<MarkdownNoteViewController>.weakObjects()

    func registerOpenEditor() { Self.editors.add(self) }

    /// The open editors of the note at `url`, or of the notes inside it when it is a folder.
    static func openEditors(under url: URL) -> [MarkdownNoteViewController] {
        let base = url.standardizedFileURL.resolvingSymlinksInPath().path
        return editors.allObjects.filter {
            let p = ($0.file?.url ?? $0.url).standardizedFileURL.resolvingSymlinksInPath().path
            return !$0.isClosing && (p == base || p.hasPrefix(base + "/"))
        }
    }

    static func openEditor(for url: URL) -> MarkdownNoteViewController? {
        let target = url.standardizedFileURL.resolvingSymlinksInPath().path
        return editors.allObjects.first {
            !$0.loading && !$0.isClosing && $0.isWritable && ($0.file?.url ?? $0.url).standardizedFileURL.resolvingSymlinksInPath().path == target
        }
    }

    /// The text the link update plans from: what the editor shows, unsaved typing included.
    var linkUpdateText: String { textView.textStorage.string }

    /// Applies a link update's edits (last first, as `VaultRename.edits` gives them) as one undo step. Each replaces
    /// only its link target, so no other character changes (a CRLF note keeps every line ending: no edit holds a line
    /// break), and the caret or selection keeps its place in the text around them. False when the editor cannot take
    /// them now (text being composed with an input method): the note is then reported as not updated.
    func applyLinkEdits(_ edits: [VaultRename.Edit]) -> Bool {
        guard textView.markedTextRange == nil else { return false }
        guard !edits.isEmpty else { return true }
        let selection = VaultRename.selection(textView.selectedRange, after: edits)
        let length = (textView.textStorage.string as NSString).length
        guard edits.allSatisfy({ $0.range.upperBound <= length }) else { return false }
        let undo = textView.undoManager
        undo?.beginUndoGrouping()
        for e in edits {
            guard let start = textView.position(from: textView.beginningOfDocument, offset: e.range.location),
                  let end = textView.position(from: start, offset: e.range.length),
                  let range = textView.textRange(from: start, to: end) else { continue }
            textView.replace(range, withText: e.text)
        }
        undo?.endUndoGrouping()
        textView.selectedRange = selection
        return true
    }

    var canGoBack: Bool { !loading && !MarkdownNavigation.history(tabID).back.isEmpty }
    var canGoForward: Bool { !loading && !MarkdownNavigation.history(tabID).forward.isEmpty }

    func goBack() { step(-1) }
    func goForward() { step(1) }

    private func step(_ direction: Int) {
        guard !loading, let vault, let source = vault.relativePath(of: noteURL) else { return }
        var h = MarkdownNavigation.history(tabID)
        let here = MarkdownNavigation.Entry(path: source, selection: textView.selectedRange)
        // Notes deleted since are skipped.
        while let next = direction < 0 ? h.back.popLast() : h.forward.popLast() {
            guard FileManager.default.fileExists(atPath: vault.url(of: next.path).path) else { continue }
            if direction < 0 { h.forward.append(here) } else { h.back.append(here) }
            MarkdownNavigation.histories[tabID] = h
            navigate(to: next.path, select: next.selection, in: vault, recording: false)
            return
        }
        MarkdownNavigation.histories[tabID] = h
    }

    /// The note opened: a link's heading or block, or Back's caret, is selected and shown.
    func applyPendingNavigation() {
        guard let vault, let path = vault.relativePath(of: noteURL),
              let r = MarkdownNavigation.pending.removeValue(forKey: path) else { return }
        select(r, remember: false)
    }

    /// Selects `r` and scrolls it to the top (a heading from the outline).
    func jump(to r: NSRange) { select(r, remember: false) }

    private func select(_ r: NSRange, remember: Bool) {
        let length = textView.textStorage.length
        let safe = NSRange(location: min(r.location, length), length: min(r.length, max(0, length - min(r.location, length))))
        if remember, let vault, let source = vault.relativePath(of: noteURL) {
            var h = MarkdownNavigation.history(tabID)
            h.back.append(.init(path: source, selection: textView.selectedRange))
            h.forward.removeAll()
            MarkdownNavigation.histories[tabID] = h
        }
        textView.selectedRange = safe
        textView.layoutIfNeeded()
        // The heading at the top of the view.
        if let start = textView.position(from: textView.beginningOfDocument, offset: safe.location) {
            let caret = textView.caretRect(for: start)
            let top = max(-textView.adjustedContentInset.top,
                          min(caret.minY - 24, textView.contentSize.height - textView.bounds.height + textView.adjustedContentInset.bottom))
            textView.setContentOffset(CGPoint(x: textView.contentOffset.x, y: top), animated: false)
        }
    }

    // MARK: Tags, attachments, web links

    func showTagged(_ tag: String, from view: UIView) { showTagged(tag, anchor: view, rect: view.bounds) }

    private func showTagged(_ tag: String, anchor: UIView, rect: CGRect) {
        guard let vault else { return }
        let paths = vault.index.notes(tagged: tag)
        let list = TaggedNotesController(tag: tag, paths: paths) { [weak self] path in
            guard let self, let vault = self.vault else { return }
            self.dismiss(animated: true)
            if path == vault.relativePath(of: self.noteURL) { return }
            self.navigate(to: path, select: nil, in: vault)
        }
        let nav = UINavigationController(rootViewController: list)
        if PhoneLayout.isOn {
            nav.modalPresentationStyle = .pageSheet
            nav.sheetPresentationController?.detents = [.medium(), .large()]
        } else {
            nav.modalPresentationStyle = .popover
            nav.preferredContentSize = list.preferredContentSize
            nav.popoverPresentationController?.sourceView = anchor
            nav.popoverPresentationController?.sourceRect = rect
        }
        presentOnTop(nav)
    }

    private func preview(_ url: URL) {
        let ql = QLPreviewController()
        let source = LinkPreviewSource(url: url)
        ql.dataSource = source
        objc_setAssociatedObject(ql, &LinkPreviewSource.key, source, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        presentOnTop(ql)
    }

    private func openExternal(_ s: String) {
        guard let u = URL(string: s), let scheme = u.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return }
        UIApplication.shared.open(u)
    }

    /// `[text](destination)`: the destination.
    static func destination(of link: String) -> String? {
        guard let open = link.range(of: "](", options: .backwards), link.hasSuffix(")") else { return nil }
        var d = String(link[open.upperBound..<link.index(before: link.endIndex)]).trimmingCharacters(in: .whitespaces)
        if let space = d.firstIndex(of: " ") { d = String(d[..<space]) }
        if d.hasPrefix("<"), d.hasSuffix(">") { d = String(d.dropFirst().dropLast()) }
        return d
    }
}

/// The link tap's delegate: it begins only on a link to follow, and the text view's own taps wait for it to fail.
private final class LinkTapGate: NSObject, UIGestureRecognizerDelegate {
    nonisolated(unsafe) static var key = 0
    weak var owner: MarkdownNoteViewController?
    init(owner: MarkdownNoteViewController) { self.owner = owner }

    /// The link the tap began on (`tapLink` follows it).
    var hit: (kind: MDTokenKind, range: NSRange)?

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let owner, let tap = g as? UITapGestureRecognizer else { return false }
        hit = owner.linkToken(at: tap.location(in: owner.textView), command: tap.modifierFlags.contains(.command))
        return hit != nil
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        // Not the task box tap: on a box the other recognizers wait for it, and both waiting would stall them.
        other !== g && other is UITapGestureRecognizer && other.view === g.view && !(other.delegate is MarkdownNoteViewController)
    }
}

/// Whether a note shows the pointing hand over a link (`linkHover`).
private enum LinkHoverState {
    nonisolated(unsafe) static var key = 0
}

private final class LinkPreviewSource: NSObject, QLPreviewControllerDataSource {
    nonisolated(unsafe) static var key = 0
    let url: URL
    init(url: URL) { self.url = url }
    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem { url as NSURL }
}

/// The notes that carry a tag (a tag tapped in a note). Picking one opens it.
final class TaggedNotesController: UITableViewController {
    private let paths: [String]
    private let onPick: (String) -> Void

    init(tag: String, paths: [String], onPick: @escaping (String) -> Void) {
        self.paths = paths
        self.onPick = onPick
        super.init(style: .insetGrouped)
        title = "#" + tag
        preferredContentSize = CGSize(width: 340, height: min(480, 60 + CGFloat(max(paths.count, 1)) * 52))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.accessibilityIdentifier = "vault.tagged"
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { max(paths.count, 1) }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        var c = cell.defaultContentConfiguration()
        if paths.isEmpty {
            c.text = "No notes"
            c.textProperties.color = .secondaryLabel
            cell.selectionStyle = .none
        } else {
            let p = paths[indexPath.row]
            c.text = VaultPath.title(of: p)
            let folder = VaultPath.folder(of: p)
            c.secondaryText = folder.isEmpty ? nil : folder
            c.image = UIImage(systemName: "doc.plaintext")
            cell.accessibilityIdentifier = "vault.tagged.\(VaultPath.title(of: p))"
        }
        cell.contentConfiguration = c
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !paths.isEmpty else { return }
        onPick(paths[indexPath.row])
    }
}
