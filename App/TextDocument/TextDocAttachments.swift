import ImageIO
import NibFormat
import UIKit
import UniformTypeIdentifiers

/// Pictures into a Document or Hybrid Document from every way in: paste, drop, the Image menu (Photo Library, Take
/// Photo, Scan Document, Choose Picture) and Edit > Insert Picture. Each picture is stored as the format already
/// stores images: its bytes in the package's `assets/` (content-addressed, `TextDocumentPackage.addAsset`), an `image`
/// block pointing at it with its pixel size. The stored bytes are the picture's own; only the display is scaled.
///
/// Before this, a pasted or dropped picture went in as a plain text attachment that the save turned into an empty
/// character (`TextStyles.block` keeps only `BlockAttachment`s), so it was lost on save. Files that are not pictures
/// have no place in the format: they are refused with a message.
extension TextDocumentViewController {
    /// The document's sources, made once: their pickers report back here, at the caret as it is when they do.
    var attachSources: AttachSources {
        if let s = attachSourcesStore { return s }
        let s = AttachSources(host: self) { [weak self] items in
            guard let self else { return AttachSources.discard(items) }
            insertPictures(items, at: takeSelectionForPictures(), expected: items.count)
        }
        attachSourcesStore = s
        return s
    }

    /// The Image button's menu (also the iPhone row's Image).
    var pictureMenu: UIMenu {
        UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
            guard let self, canEditDirectly else { return done([]) }
            done(attachSources.menu(files: false).children)
        }])
    }

    /// Edit > Insert Picture: the Mac's open panel; Photo Library on the iPad and iPhone.
    func insertPictureAction() {
        guard canEditDirectly, formatCell == nil else { return }
        if InputStyleMode.isPointerFirst { attachSources.pickFiles(types: [.image]) } else { attachSources.pickPhotos() }
    }

    // MARK: Anchors

    /// A place in the text that follows edits until the pictures arrive (reading a large picture takes a moment).
    func newPictureAnchor(at location: Int) -> UUID {
        if pictureAnchorObserver == nil {
            pictureAnchorObserver = NotificationCenter.default.addObserver(
                forName: NSTextStorage.didProcessEditingNotification, object: textView.textStorage, queue: nil
            ) { [weak self] note in
                guard let storage = note.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters) else { return }
                let edited = storage.editedRange, delta = storage.changeInLength
                guard edited.location != NSNotFound else { return }
                MainActor.assumeIsolated {
                    self?.mapPictureAnchors(old: NSRange(location: edited.location, length: edited.length - delta),
                                            newLength: edited.length)
                }
            }
        }
        let id = UUID()
        pictureAnchors[id] = min(max(0, location), textView.textStorage.length)
        return id
    }

    /// An edit replaced `old` with `newLength` units: anchors after it move with the text; one inside it goes to its
    /// start; one at its start stays.
    func mapPictureAnchors(old: NSRange, newLength: Int) {
        guard !pictureAnchors.isEmpty, old.length >= 0 else { return }
        let delta = newLength - old.length
        for (id, a) in pictureAnchors where a > old.location {
            pictureAnchors[id] = a >= old.location + old.length ? a + delta : old.location
        }
    }

    /// A selection is taken out now (its own undo step, as typing over it would), so nothing typed meanwhile is
    /// replaced later; the anchor is where it was.
    func takeSelectionForPictures() -> UUID {
        if textView.selectedRange.length > 0, textView.isFirstResponder { textView.deleteBackward() }
        return newPictureAnchor(at: textView.selectedRange.location)
    }

    // MARK: Paste and drop

    /// Command-V with pictures or files on the clipboard (no text): true when the document took them. `providers`:
    /// what UIKit's own paste passed (`paste(itemProviders:)`), else the clipboard's.
    func pastePictures(_ given: [NSItemProvider]? = nil) -> Bool {
        let providers = given ?? UIPasteboard.general.itemProviders
        guard canEditDirectly, formatCell == nil, AttachSources.takesAttachments(providers) else { return false }
        attach(providers, at: takeSelectionForPictures())
        return true
    }

    var canPastePictures: Bool {
        guard canEditDirectly, formatCell == nil else { return false }
        let pb = UIPasteboard.general
        return pb.hasImages || pb.contains(pasteboardTypes: [UTType.fileURL.identifier])
    }

    /// Whether a provider can be a picture: it lists a picture type, or it is a file URL (Finder's copy; known once
    /// read). A named file of another type (a video dropped from Files) is refused before anything is copied.
    nonisolated static func mayBePicture(_ p: NSItemProvider) -> Bool {
        p.registeredContentTypes.contains { $0.conforms(to: .image) || $0.conforms(to: .fileURL) }
    }

    /// Reads the providers that can be pictures, then inserts them at the anchor; the rest are counted as left out.
    func attach(_ providers: [NSItemProvider], at anchor: UUID) {
        let candidates = providers.filter(Self.mayBePicture)
        let refused = providers.count - candidates.count
        Task {
            var items: [IncomingAttachment] = []
            for p in candidates {
                if let a = await AttachSources.read(p) { items.append(a) }
            }
            insertPictures(items, at: anchor, expected: providers.count, refused: refused)
        }
    }

    // MARK: Storing

    /// One picture read for the document: its bytes, extension and upright pixel size.
    nonisolated struct ReadPicture: Sendable {
        var data: Data
        var ext: String
        var pixelSize: CGSize
    }

    /// Reads a picture's bytes off the main thread; nil when it is not a picture the system can read. A file is
    /// probed first, so a large file that is not a picture is never read into memory.
    nonisolated static func readPicture(_ item: IncomingAttachment) -> ReadPicture? {
        let data: Data?
        var ext: String
        switch item {
        case .file(let u, let name, _):
            defer { try? FileManager.default.removeItem(at: u.deletingLastPathComponent()) }
            guard let probe = CGImageSourceCreateWithURL(u as CFURL, nil), CGImageSourceGetCount(probe) > 0,
                  let t = CGImageSourceGetType(probe), UTType(t as String)?.conforms(to: .image) == true else { return nil }
            data = try? Data(contentsOf: u)
            ext = (name as NSString).pathExtension.lowercased()
        case .data(let d, let e, _):
            data = d
            ext = e.lowercased()
        }
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let t = CGImageSourceGetType(source), let type = UTType(t as String), type.conforms(to: .image)
        else { return nil }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0
        else { return nil }
        // The extension follows what the bytes are (a picker that says jpg for a HEIC would mislabel it).
        if let e = type.preferredFilenameExtension { ext = e == "jpeg" ? "jpg" : e }
        if ext.isEmpty { ext = "png" }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let size = orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
        return ReadPicture(data: data, ext: ext, pixelSize: size)
    }

    /// Stores each picture in the package (one at a time, so only one is in memory), then puts one image block for
    /// each at the anchor, in order, as one undo step. `expected`: how many items there were; `refused`: how many
    /// were not pictures before reading. What was left out is said.
    func insertPictures(_ items: [IncomingAttachment], at anchor: UUID, expected: Int, refused: Int = 0) {
        guard let package else {
            pictureAnchors[anchor] = nil
            return AttachSources.discard(items)
        }
        Task {
            var stored: [(String, CGSize)] = []
            var notPictures = refused
            for item in items {
                guard let p = await Task.detached(priority: .userInitiated, operation: { Self.readPicture(item) }).value else {
                    notPictures += 1
                    continue
                }
                guard let path = try? await package.addAsset(p.data, ext: p.ext) else { continue }
                stored.append((path, p.pixelSize))
            }
            let at = pictureAnchors.removeValue(forKey: anchor)
            if !stored.isEmpty {
                guard let at, canEditDirectly, formatCell == nil, view.window != nil else {
                    return showError("The pictures were not added. The document cannot be changed right now.")
                }
                insertBlocks(stored, at: at)
            }
            let failed = expected - stored.count - notPictures
            if notPictures > 0 {
                showError(stored.isEmpty && failed <= 0 ? "A document holds pictures only. Files can go into a Markdown note."
                                                         : "Some items were not pictures and were left out.")
            } else if failed > 0 {
                showError(stored.isEmpty ? "The picture could not be added." : "\(failed) of \(expected) pictures could not be added.")
            }
        }
    }

    /// The image blocks at `location`, after its paragraph, as one undo step (as a page break is).
    private func insertBlocks(_ stored: [(String, CGSize)], at location: Int) {
        let storage = textView.textStorage
        let before = NSAttributedString(attributedString: storage)
        let beforeSelection = textView.selectedRange
        textView.selectedRange = NSRange(location: min(location, storage.length), length: 0)
        // Its step (the whole text before it) goes on top; the steps before it stay (`keepingUndo`).
        keepingUndo {
            for (path, size) in stored {
                insertBlock(TextBlock(type: .image, asset: path, pixelSize: Size(w: size.width, h: size.height)))
            }
        }
        activeUndo.registerUndo(withTarget: self) { $0.restoreText(before, selection: beforeSelection) }
        activeUndo.setActionName(stored.count == 1 ? "Insert Picture" : "Insert Pictures")
        updateUndo()
    }
}

// MARK: Drop

extension TextDocumentViewController: UITextDropDelegate {
    func textDroppableView(_ textDroppableView: UIView & UITextDroppable,
                           proposalForDrop drop: UITextDropRequest) -> UITextDropProposal {
        let providers = drop.dropSession.items.map(\.itemProvider)
        guard canEditDirectly, formatCell == nil, !drop.isSameView, AttachSources.takesAttachments(providers) else {
            return drop.suggestedProposal
        }
        let p = UITextDropProposal(operation: .copy)
        p.dropAction = .insert
        p.dropPerformer = .delegate
        return p
    }

    func textDroppableView(_ textDroppableView: UIView & UITextDroppable, willPerformDrop drop: UITextDropRequest) {
        let providers = drop.dropSession.items.map(\.itemProvider)
        guard canEditDirectly, formatCell == nil, !drop.isSameView, AttachSources.takesAttachments(providers) else { return }
        // The pictures go after the paragraph the drop lands in.
        attach(providers, at: newPictureAnchor(at: textView.offset(from: textView.beginningOfDocument, to: drop.dropPosition)))
    }
}

// A plain text view's own drop handling refused a file dragged from Finder on the Mac (real drag, in a
// Markdown note); the document's view takes such drops too. The pictures go after the paragraph where the drop lands.
extension TextDocumentViewController: UIDropInteractionDelegate {
    func installPictureDrop() {
        view.addInteraction(UIDropInteraction(delegate: self))
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession) -> Bool {
        canEditDirectly && formatCell == nil && session.localDragSession == nil
            && AttachSources.takesAttachments(session.items.map(\.itemProvider))
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: canEditDirectly ? .copy : .forbidden)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
        let providers = session.items.map(\.itemProvider)
        guard canEditDirectly, formatCell == nil, AttachSources.takesAttachments(providers) else { return }
        let at = textView.closestPosition(to: session.location(in: textView))
            .map { textView.offset(from: textView.beginningOfDocument, to: $0) } ?? textView.selectedRange.location
        attach(providers, at: newPictureAnchor(at: at))
    }
}
