import CryptoKit
import ImageIO
import NibFormat
import NibMarkdown
import NibStore
import NibTextExchange
import NibTextLayout
import NibVault
import UIKit

/// Share > Export as PDF and Export as Word, and on the Mac File > Export As > PDF and Word: the note as it reads,
/// written by the rich text document's writers (`MarkdownNoteExport` in NibTextExchange says what each construct
/// becomes). Nothing in the note or the library changes: the file is written into a temporary folder, then the share
/// sheet (iPad, iPhone) or the save panel (the Mac's menu) copies it where the person picks.
///
/// The work runs off the main thread; the vault's index (embeds, images found by name) and the math typesetter are
/// asked on it in short steps. An export that takes longer than a moment shows an alert with Cancel.
extension MarkdownNoteViewController {
    nonisolated enum NoteExportFormat: Sendable {
        case pdf, word
        var fileExtension: String { self == .pdf ? "pdf" : "docx" }
        var name: String { self == .pdf ? "PDF" : "Word" }
    }

    var exportMenuActions: [UIAction] {
        [
            UIAction(title: "Export as PDF", image: NibIcon.image("doc.richtext")) { [weak self] _ in self?.exportNote(.pdf, savePanel: false) },
            UIAction(title: "Export as Word", image: NibIcon.image("doc.text")) { [weak self] _ in self?.exportNote(.word, savePanel: false) },
        ]
    }

    /// One export at a time; `savePanel`: the Mac's File > Export As (a save panel, not the share sheet).
    func exportNote(_ format: NoteExportFormat, savePanel: Bool) {
        let source = textView.textStorage.string
        let name = NameRules.sanitize(noteTitle).isEmpty ? "Note" : NameRules.sanitize(noteTitle)
        let embeds = embedFiles(in: source)
        runNoteJob(title: "Exporting as \(format.name)\u{2026}", failure: "The note could not be exported as \(format.name).") { [weak self] in
            guard let self else { throw CancellationError() }
            let file = try await self.runExport(format, source: source, name: name, embeds: embeds)
            if Task.isCancelled {
                if EditorTestHooks.exportDirectory == nil { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
                throw CancellationError()
            }
            return file
        } done: { [weak self] file in
            self?.deliverExport(file, savePanel: savePanel)
        }
    }

    /// Share > Print and the Mac's File > Print: the note as it reads (the PDF Export as PDF writes, not the Markdown
    /// source) in the system print UI.
    func printNote() {
        let source = textView.textStorage.string
        let name = NameRules.sanitize(noteTitle).isEmpty ? "Note" : NameRules.sanitize(noteTitle)
        let embeds = embedFiles(in: source)
        runNoteJob(title: "Preparing to Print\u{2026}", failure: "The note could not be printed.") { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.runExport(.pdf, source: source, name: name, embeds: embeds, into: try PrintSheet.scratchFolder())
        } done: { [weak self] file in
            PrintSheet.present(file, jobName: name, from: self?.shareButton)
        }
    }

    /// File > Print on the Mac: as Share > Print.
    @objc override func printFromMenu() { printNote() }

    /// An export or a convert, one at a time, off the main thread: an alert with Cancel shows when it takes longer
    /// than a moment; `done` gets the result on the main thread when the work finished.
    func runNoteJob(title: String, failure: String, work: @escaping @MainActor () async throws -> URL,
                    done: @escaping @MainActor (URL) -> Void) {
        guard noteExport == nil, !loading else { return }
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.view.accessibilityIdentifier = "mdnote.export.progress"
        let task = Task { [weak self] in
            let result: Result<URL, Error>
            do { result = .success(try await work()) } catch { result = .failure(error) }
            self?.noteExport = nil
            // `done` runs even when the note's tab closed meanwhile: a convert's new document still opens.
            let finish = { [weak self] in
                switch result {
                // A finished result is always delivered: a convert that made its file opens it even when Cancel
                // came too late to stop it (work that can stop checks for Cancel itself and throws).
                case .success(let url): done(url)
                case .failure(let error): if !(error is CancellationError) { self?.showError(failure) }
                }
            }
            if alert.presentingViewController != nil { alert.dismiss(animated: true, completion: finish) } else { finish() }
        }
        noteExport = task
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in task.cancel() })
        // Only work that takes a moment shows the alert.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, self.noteExport == task, !task.isCancelled else { return }
            self.presentOnTop(alert)
        }
    }

    private func deliverExport(_ file: URL, savePanel: Bool) {
        if EditorTestHooks.exportDirectory != nil { return }
        let scratch = file.deletingLastPathComponent()
        if savePanel {
            SavePanel.present(file, removing: scratch, from: self)
        } else {
            let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            share.popoverPresentationController?.sourceView = shareButton
            share.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: scratch) }
            presentOnTop(share)
        }
    }

    // MARK: The work

    /// `-NibExportDelay <seconds>` (DEBUG, UI tests): the export waits that long first, so its alert shows.
    nonisolated private static var testDelay: Double? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibExportDelay"), i + 1 < args.count, let v = Double(args[i + 1]) else { return nil }
        return v
        #else
        nil
        #endif
    }

    nonisolated private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// An embed's target and part, as a key.
    nonisolated private static func key(_ ref: MDEmbedRef) -> String { ref.target + "#" + (ref.subpath ?? "") }

    /// The files the note's embeds name, found through the vault's index (as Live Preview finds them).
    private func embedFiles(in source: String) -> [String: URL] {
        guard let vault, let from = vault.relativePath(of: file?.url ?? url) else { return [:] }
        let doc = MarkdownDocument(source)
        let ns = source as NSString
        var out: [String: URL] = [:]
        for b in doc.blocks {
            for t in b.tokens where t.kind == .embed {
                let r = NSRange(location: b.range.location + t.range.location, length: t.range.length)
                guard let ref = MDEmbedRef.parse(ns.substring(with: r)) else { continue }
                let path = ref.target.isEmpty ? from : vault.index.resolvePath(ref.target, kind: .embed, from: from)
                if let path { out[Self.key(ref)] = vault.url(of: path) }
            }
        }
        return out
    }

    /// Where an image of the export is: the note's own images as Live Preview finds them, an embedded note's from that
    /// note's place in the vault.
    private func exportImageURL(_ image: MarkdownNoteExport.Image, embeds: [String: URL]) -> URL? {
        guard case .file(let path) = image.ref.source else { return nil }
        guard let embed = image.embed, let base = embeds[Self.key(embed)] else { return imageURL(image.ref) }
        if let vault, let from = vault.relativePath(of: base),
           let hit = vault.index.resolvePath(path, kind: image.ref.embed ? .embed : .markdown, from: from) {
            return vault.url(of: hit)
        }
        guard !path.hasPrefix("/") else { return nil }
        return base.deletingLastPathComponent().appending(path: path, directoryHint: .notDirectory)
    }

    private struct Picture: Sendable {
        var data: Data
        var fileExtension: String
        /// The size the document lays it out at (points in the PDF).
        var pixelSize: Size?
        /// Word's size (Word reads pixels at 96 per inch), when it differs.
        var wordPixelSize: Size?
    }

    /// The note as a text document (`MarkdownNoteExport`), with its pictures keyed by their asset path
    /// (`assets/<sha256>.<ext>`, as a text document package stores them). `typesetMath`: math blocks become pictures
    /// (Word and PDF); otherwise they stay equation blocks, which a text document edits as their TeX.
    /// The note as a rich text document, its pictures by asset key, how many pictures were found but could not be
    /// read (an iCloud file not on this device yet, or a link to nothing), and how many of those are iCloud
    /// placeholders (`.name.icloud`, their downloads started).
    private func preparedDocument(_ source: String, embeds: [String: URL],
                                  typesetMath: Bool) async throws -> (TextDocument, [String: Picture], missed: Int, pending: Int) {
        // 1. The embedded notes read and cut to their part, the note rewritten as it reads (off the main thread).
        let delay = Self.testDelay
        let presentation = try await Task.detached(priority: .userInitiated) { () async throws -> MarkdownNoteExport.Presentation in
            if let delay { try await Task.sleep(for: .seconds(delay)) }
            var parts: [String: String] = [:]
            for (key, url) in embeds {
                guard let data = try? Data(contentsOf: url), var text = String(data: data, encoding: .utf8) else { continue }
                if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
                let sub = key.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).dropFirst().first.map(String.init)
                let doc = MarkdownDocument(text)
                guard let r = VaultEmbed.section(doc, subpath: sub?.isEmpty == true ? nil : sub) else { continue }
                parts[key] = (text as NSString).substring(with: r)
            }
            try Task.checkCancellation()
            return MarkdownNoteExport.presentation(source) { ref in parts[Self.key(ref)] }
        }.value
        try Task.checkCancellation()
        // 2. Its images found (the vault's index, here), then read off the main thread.
        let urls = presentation.images.map { exportImageURL($0, embeds: embeds) }
        var (doc, pictures, missed, pending) = try await Task.detached(priority: .userInitiated) { () throws -> (TextDocument, [String: Picture], Int, Int) in
            var pictures: [String: Picture] = [:]
            var missed = 0, pending = 0
            let doc = MarkdownNoteExport.document(presentation) { i in
                guard let url = urls[i], url.isFileURL else { return nil }
                guard let data = try? Data(contentsOf: url), !data.isEmpty else {
                    missed += 1
                    let placeholder = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).icloud")
                    if FileManager.default.fileExists(atPath: placeholder.path) {
                        pending += 1
                        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                    }
                    return nil
                }
                let size = DocxImport.pixelSize(of: data)
                let clean = url.pathExtension.lowercased().filter { $0.isLetter || $0.isNumber }
                let ext = clean.isEmpty ? "png" : clean
                let key = "\(NibFormat.assetsFolder)/\(Self.sha256(data)).\(ext)"
                pictures[key] = Picture(data: data, fileExtension: ext, pixelSize: size)
                return .init(asset: key, pixelSize: size)
            }
            try Task.checkCancellation()
            return (doc, pictures, missed, pending)
        }.value
        guard typesetMath else { return (doc, pictures, missed, pending) }
        // 3. Math blocks typeset (SwiftMath draws on the main thread), one formula per step.
        var drawn: [String: MarkdownMath.Picture] = [:]
        for block in doc.blocks where block.type == .equation {
            try Task.checkCancellation()
            let tex = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if drawn[tex] == nil, let p = MarkdownMath.picture(tex, size: 18) { drawn[tex] = p }
            await Task.yield()
        }
        MarkdownNoteExport.typesetEquations(&doc) { tex in
            guard let p = drawn[tex] else { return nil }
            let key = "\(NibFormat.assetsFolder)/\(Self.sha256(p.png)).png"
            let points = Size(w: p.points.width, h: p.points.height)
            pictures[key] = Picture(data: p.png, fileExtension: "png", pixelSize: points,
                                    wordPixelSize: Size(w: points.w / 0.75, h: points.h / 0.75))
            return .init(asset: key, pixelSize: points)
        }
        try Task.checkCancellation()
        return (doc, pictures, missed, pending)
    }

    /// `into`: the folder for the file (Print's); else the export's own.
    private func runExport(_ format: NoteExportFormat, source: String, name: String, embeds: [String: URL],
                           into: URL? = nil) async throws -> URL {
        let (doc, pictures, _, _) = try await preparedDocument(source, embeds: embeds, typesetMath: true)
        // The file written whole (off the main thread).
        let folder = into ?? EditorTestHooks.exportDirectory
            ?? FileManager.default.temporaryDirectory.appending(path: "mdexport-\(UUID().uuidString)", directoryHint: .isDirectory)
        let title = doc.title.isEmpty ? noteTitle : doc.title
        return try await Task.detached(priority: .userInitiated) { () throws -> URL in
            let data: Data
            switch format {
            case .word:
                data = DocxExport.docx(from: doc) { block in
                    block.asset.flatMap { pictures[$0] }.map {
                        DocxExport.Image(data: $0.data, fileExtension: $0.fileExtension, pixelSize: $0.wordPixelSize ?? block.pixelSize ?? $0.pixelSize)
                    }
                }
            case .pdf:
                func source(_ asset: String) -> CGImageSource? {
                    pictures[asset].flatMap { CGImageSourceCreateWithData($0.data as CFData, nil) }
                }
                let assets = TextAssets(size: { asset in
                    pictures[asset]?.pixelSize.map { CGSize(width: $0.w, height: $0.h) }
                }, image: { asset in
                    source(asset).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
                })
                data = TextExportPages.pdf(doc, assets: assets, title: title)
            }
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: "\(name).\(format.fileExtension)")
            try data.write(to: file, options: .atomic)
            return file
        }.value
    }

    // MARK: Convert to Betternotes Document

    /// The tab menu's Convert to Betternotes Document: a new text document beside the note (in the library's top
    /// folder for a note in a vault), the note as it reads, opened in a tab. The note itself is not changed.
    var convertMenuItems: [UIMenuElement] {
        let convert = UIAction(title: "Convert to Betternotes Document", image: NibIcon.image("doc.text"),
                               attributes: loading || isClosing ? .disabled : []) { [weak self] _ in self?.convertToDocument() }
        convert.accessibilityIdentifier = "tabMenu.convertToDocument"
        return [convert]
    }

    func convertToDocument() {
        guard let tabs = host as? EditorTabsController else { return }
        let store = tabs.store, seam = tabs.seam
        let source = textView.textStorage.string
        let embeds = embedFiles(in: source)
        let title = noteTitle
        let folder = store.libraryFolder(of: file?.url ?? url)
        let missed = MissedPictures()
        runNoteJob(title: "Converting\u{2026}", failure: "The note could not be converted.") { [weak self] in
            guard let self else { throw CancellationError() }
            let prepared = try await self.preparedDocument(source, embeds: embeds, typesetMath: false)
            missed.count = prepared.missed
            var doc = prepared.0
            // A text document opens with its title: the note's first heading, else the note's name.
            if doc.blocks.first?.type != .title { doc.blocks.insert(TextBlock(type: .title, text: title), at: 0) }
            let used = Set(doc.blocks.compactMap(\.asset))
            let assets = prepared.1.filter { used.contains($0.key) }.mapValues(\.data)
            try Task.checkCancellation()
            return try await store.createConvertedTextDocument(doc, assets: assets, title: doc.title.isEmpty ? title : doc.title,
                                                               in: folder)
        } done: { made in
            store.open(url: made, in: seam)
            missed.tell(on: tabs)
        }
    }
}

// MARK: Switch kind in place

extension MarkdownNoteViewController {
    /// The tab menu's Kind: Document and Hybrid switch the note to a text document in place (LibraryStore+KindSwitch);
    /// Markdown is this note. A note outside the library (a vault folder) cannot switch: the items say so, disabled.
    var kindMenuItems: [UIMenuElement] {
        let store = (host as? EditorTabsController)?.store
        let inLibrary = store?.canSwitchKind(file?.url ?? url) ?? false
        let enabled = inLibrary && !loading && !isClosing
        let why = "Only for notes in the library"
        func item(_ title: String, _ subtitle: String, hybrid: Bool, _ id: String) -> UIAction {
            let action = UIAction(title: title, subtitle: inLibrary ? subtitle : why, attributes: enabled ? [] : .disabled,
                                  state: .off) { [weak self] _ in self?.switchToDocument(hybrid: hybrid) }
            action.accessibilityIdentifier = id
            return action
        }
        let markdown = UIAction(title: "Markdown", subtitle: "A .md note, formatting as Markdown", state: .on) { _ in }
        markdown.accessibilityIdentifier = "tabMenu.kind.markdown"
        return [UIMenu(title: "Kind", options: [.displayInline, .singleSelection], children: [
            item("Document", "Word-style formatting", hybrid: false, "tabMenu.kind.document"),
            item("Hybrid", "Markdown formats as you type", hybrid: true, "tabMenu.kind.hybrid"),
            markdown,
        ])]
    }

    /// Saves and closes, then the note becomes a text document in this tab: the document it was switched from when
    /// the note is unedited, else the note as it reads with that document's formatting where the text is unchanged.
    func switchToDocument(hybrid: Bool) {
        guard let tabs = host as? EditorTabsController, !loading, !isClosing else { return }
        let note = file?.url ?? url
        tabs.editorSwitchKind(self) { [self] store in
            try await store.switchToDocument(note: note, hybrid: hybrid) { [self] in
                // The note as saved on the way out.
                let data = try PackageFiles.read(note)
                var source = String(decoding: data, as: UTF8.self)
                if source.hasPrefix("\u{FEFF}") { source.removeFirst() }
                let prepared = try await preparedDocument(source, embeds: embedFiles(in: source), typesetMath: false)
                // A picture not downloaded yet would be missing from the document: nothing is switched until it is here.
                // (A link to nothing converts as before.)
                if prepared.pending > 0 { throw StoreError.notDownloaded("pictures") }
                var doc = prepared.0
                if doc.blocks.first?.type != .title {
                    doc.blocks.insert(TextBlock(type: .title, text: LibraryEntry.displayName(of: note.lastPathComponent)), at: 0)
                }
                let used = Set(doc.blocks.compactMap(\.asset))
                return (doc, prepared.1.filter { used.contains($0.key) }.mapValues(\.data))
            }
        }
    }
}

/// Pictures a convert found but could not read (an iCloud file not on this device yet): the copy says so, so it is
/// not taken for complete.
@MainActor
final class MissedPictures {
    var count = 0

    func tell(on host: UIViewController) {
        guard count > 0 else { return }
        let message = count == 1
            ? "1 picture could not be included: it is not on this device yet or could not be read."
            : "\(count) pictures could not be included: they are not on this device yet or could not be read."
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        var top = host
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(alert, animated: true)
    }
}
