import NibMarkdown
import NibVault
import UIKit
import UniformTypeIdentifiers

/// Pictures and files put into a Markdown note, compatible with Obsidian vaults: the file is saved into the vault where
/// Obsidian's settings say (`VaultAttachmentSettings`: the vault's root by default, or `.obsidian/app.json`'s folder),
/// under its own name or `Pasted image <time>.png` for picture data, and the note gets the embed Obsidian writes
/// (`![[name.png]]` by default) at the caret. A file that is already in the vault is linked, not copied. The note's
/// text is the only thing that changes in the note; taking the embed out again (Undo, Delete) leaves the file in the
/// vault.
///
/// Ways in: paste (Command-V, Edit > Paste), drop (a picture or file dragged from Finder, Photos or another app), and
/// Edit > Insert Picture (a file picker). `insertPictureAction` is the one entry other surfaces call (the touch
/// formatting row).
///
/// Reading and storing take a moment (a large file into iCloud): a paste over a selection takes the selection out at
/// once, and the place the embeds go is an anchor that follows the edits made meanwhile (`mapAttachAnchors`).
extension MarkdownNoteViewController {
    // MARK: Where files go

    /// The vault root and the note's path in it; a note outside every vault keeps its files beside itself.
    private var attachmentPlace: (root: URL, note: String, inVault: Bool) {
        let noteURL = file?.url ?? url
        if let vault, let path = vault.relativePath(of: noteURL) { return (vault.rootURL, path, true) }
        return (noteURL.deletingLastPathComponent(), noteURL.lastPathComponent, false)
    }

    // MARK: Anchors

    /// A place in the text that follows edits until the embeds arrive.
    func newAttachAnchor(at location: Int) -> UUID {
        let id = UUID()
        attachAnchors[id] = min(max(0, location), textView.textStorage.length)
        return id
    }

    /// An edit replaced `old` with `newLength` units: anchors after it move with the text; one inside it goes to its
    /// start; one at its start stays (what is typed at the anchor goes after the embed).
    func mapAttachAnchors(old: NSRange, newLength: Int) {
        guard !attachAnchors.isEmpty else { return }
        let delta = newLength - old.length
        for (id, a) in attachAnchors where a > old.location {
            attachAnchors[id] = a >= old.location + old.length ? a + delta : old.location
        }
    }

    // MARK: Paste and drop

    /// Command-V with pictures or files on the clipboard: true when the note took them.
    func pasteAttachments() -> Bool {
        let providers = UIPasteboard.general.itemProviders
        guard canType, AttachSources.takesAttachments(providers) else { return false }
        attach(providers, at: takeSelection())
        return true
    }

    /// Paste is offered for pictures and files too (the text view offers it for text only).
    var canPasteAttachments: Bool {
        guard canType else { return false }
        let pb = UIPasteboard.general
        return pb.hasImages || pb.contains(pasteboardTypes: [UTType.fileURL.identifier])
    }

    /// A selection is taken out now (its own undo step), so nothing typed meanwhile can be replaced later; the anchor
    /// for the embeds is where it was.
    private func takeSelection() -> UUID {
        let sel = textView.selectedRange
        if sel.length > 0 {
            apply(MDEdit(changes: [.init(sel, "")], selection: NSRange(location: sel.location, length: 0)))
        }
        return newAttachAnchor(at: textView.selectedRange.location)
    }

    /// Reads the providers off the main thread, stores each file, then puts their embeds at the anchor.
    func attach(_ providers: [NSItemProvider], at anchor: UUID) {
        Task {
            var incoming: [IncomingAttachment] = []
            for p in providers {
                if let a = await AttachSources.read(p) { incoming.append(a) }
            }
            insert(incoming, at: anchor, expected: providers.count)
        }
    }

    // MARK: Storing and inserting

    /// Stores each attachment in the vault (off the main thread, the vault's settings read there too) and puts the
    /// embeds at the anchor, a blank line between two, as one undo step. `expected`: how many items there
    /// were, so a part that could not be read or stored is said.
    func insert(_ incoming: [IncomingAttachment], at anchor: UUID, expected: Int? = nil) {
        let place = attachmentPlace
        let now = Date()
        Task {
            let (stored, settings) = await Task.detached(priority: .userInitiated) { () -> ([String], VaultAttachmentSettings) in
                let settings = place.inVault ? VaultAttachmentSettings.read(vaultRoot: place.root)
                                             : VaultAttachmentSettings(location: .besideNote)
                let rootPath = place.root.standardizedFileURL.resolvingSymlinksInPath().path
                var out: [String] = []
                for a in incoming {
                    do {
                        switch a {
                        case .file(let src, let name, let source):
                            defer { try? FileManager.default.removeItem(at: src.deletingLastPathComponent()) }
                            // Already in the vault: linked where it is, never copied.
                            if place.inVault, let source {
                                let p = source.standardizedFileURL.resolvingSymlinksInPath().path
                                if p.hasPrefix(rootPath + "/") {
                                    out.append(String(p.dropFirst(rootPath.count + 1)))
                                    continue
                                }
                            }
                            out.append(try VaultAttachments.store(fileName: name, forNote: place.note, settings: settings,
                                                                  root: place.root) { try FileManager.default.copyItem(at: src, to: $0) })
                        case .data(let data, let ext, let base):
                            let name = (base ?? VaultAttachments.pastedImageBase(now)) + "." + ext
                            out.append(try VaultAttachments.store(fileName: name, forNote: place.note, settings: settings,
                                                                  root: place.root) { try data.write(to: $0) })
                        }
                    } catch {
                        NSLog("[NibAttach] could not store an attachment: \(error)")
                    }
                }
                return (out, settings)
            }.value
            let at = attachAnchors.removeValue(forKey: anchor)
            if !stored.isEmpty {
                guard let at, canType else {
                    return showAttachMessage("Not Added to the Note",
                                             "The note closed or cannot be changed now. The file is in the vault.")
                }
                insertEmbeds(stored, place: place, settings: settings, at: at)
            }
            let wanted = expected ?? incoming.count
            if stored.isEmpty, wanted > 0 {
                showAttachMessage("Could Not Add", "The picture or file could not be read or saved in the vault.")
            } else if stored.count < wanted {
                showAttachMessage("Some Items Were Not Added", "\(wanted - stored.count) of \(wanted) could not be read or saved.")
            }
        }
    }

    private func insertEmbeds(_ paths: [String], place: (root: URL, note: String, inVault: Bool),
                              settings: VaultAttachmentSettings, at location: Int) {
        var index = VaultIndex()
        if place.inVault, let vault {
            for p in paths { vault.attachmentAdded(p) }
            index = vault.index
        }
        for p in paths { index.addAttachment(p) }
        let texts = paths.map { VaultAttachments.linkText(to: $0, from: place.note, index: index, settings: settings) }
        // Drawn at once even before the vault's next scan lists the new files (`imageURL`).
        for (p, t) in zip(paths, texts) {
            if case .file(let written)? = MDImageRef.parse(t)?.source {
                insertedAttachments[written] = place.root.appending(path: p, directoryHint: .notDirectory)
            }
        }
        let text = texts.joined(separator: lineEndingString + lineEndingString)
        let at = NSRange(location: min(location, textView.textStorage.length), length: 0)
        apply(MDEdit(changes: [.init(at, text)], selection: NSRange(location: at.location + text.utf16.count, length: 0)))
    }

    private func showAttachMessage(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        presentOnTop(alert)
    }

    // MARK: Insert Picture

    /// Edit > Insert Picture, and the touch formatting row's Insert Picture: on the Mac the open panel (pictures), on
    /// the iPad and the iPhone the Photo Library. Embedded at the caret.
    func insertPictureAction() {
        guard canType else { return }
        if InputStyleMode.isPointerFirst { attachSources.pickFiles(types: [.image]) } else { attachSources.pickPhotos() }
    }

    /// The touch typing row's Attach: the Insert button's choices as a sheet on the row's button (the row runs a
    /// plain action, not a menu).
    func presentAttachChoices(from anchor: UIView) {
        guard canType else { return }
        let s = attachSources
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "Photo Library", style: .default) { _ in s.pickPhotos() })
        if AddPageSources.canTakePhoto { sheet.addAction(UIAlertAction(title: "Take Photo", style: .default) { _ in s.takePhoto() }) }
        if AddPageSources.canScan { sheet.addAction(UIAlertAction(title: "Scan Document", style: .default) { _ in s.scan() }) }
        sheet.addAction(UIAlertAction(title: "Choose File", style: .default) { _ in s.pickFiles(types: [.item]) })
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        sheet.popoverPresentationController?.sourceView = anchor
        sheet.popoverPresentationController?.sourceRect = anchor.bounds
        present(sheet, animated: true)
    }

    /// The note's sources, made once: their pickers report back here, at the caret as it is when they do.
    var attachSources: AttachSources {
        if let s = attachSourcesStore { return s }
        let s = AttachSources(host: self) { [weak self] items in
            guard let self, canType else { return AttachSources.discard(items) }
            insert(items, at: takeSelection())
        }
        attachSourcesStore = s
        return s
    }
}

// MARK: Drop

extension MarkdownNoteViewController: UITextDropDelegate {
    func textDroppableView(_ textDroppableView: UIView & UITextDroppable,
                           proposalForDrop drop: UITextDropRequest) -> UITextDropProposal {
        let providers = drop.dropSession.items.map(\.itemProvider)
        guard canType, !drop.isSameView, AttachSources.takesAttachments(providers) else { return drop.suggestedProposal }
        let p = UITextDropProposal(operation: .copy)
        p.dropAction = .insert
        p.dropPerformer = .delegate
        return p
    }

    func textDroppableView(_ textDroppableView: UIView & UITextDroppable, willPerformDrop drop: UITextDropRequest) {
        let providers = drop.dropSession.items.map(\.itemProvider)
        guard canType, !drop.isSameView, AttachSources.takesAttachments(providers) else { return }
        let at = textView.offset(from: textView.beginningOfDocument, to: drop.dropPosition)
        attach(providers, at: newAttachAnchor(at: at))
    }
}

// A plain-text view's own drop handling takes text only: a file dragged from Finder or another app was refused
// (real drag on the Mac). The note's view takes such drops instead; the embeds go where the drop lands
// in the text.
extension MarkdownNoteViewController: UIDropInteractionDelegate {
    func installAttachmentDrop() {
        view.addInteraction(UIDropInteraction(delegate: self))
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession) -> Bool {
        let providers = session.items.map(\.itemProvider)
        return canType && session.localDragSession == nil && AttachSources.takesAttachments(providers)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: canType ? .copy : .forbidden)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
        let providers = session.items.map(\.itemProvider)
        guard canType, AttachSources.takesAttachments(providers) else { return }
        let point = session.location(in: textView)
        let at = textView.closestPosition(to: point).map { textView.offset(from: textView.beginningOfDocument, to: $0) }
            ?? textView.selectedRange.location
        attach(providers, at: newAttachAnchor(at: at))
    }
}
