import UIKit
import UniformTypeIdentifiers
import NibFormat
import NibStore
import NibEditing
import NibInk
import NibInkFile

/// Copy and paste. Nib keeps its own rich clipboard (strokes and objects with
/// their image bytes, for pastes inside Nib and across notebooks) and puts standard types on the
/// system pasteboard next to it: a PNG of the selection, the text of its text boxes, and Nib's own
/// type (strokes as a `.nibink` file plus the objects as page objects JSON) for other Nib windows.
/// From other apps Nib pastes images and text; images also come in by drag and drop.
extension ObjectsController {
    /// Nib's pasteboard type: `{"format": "nib.selection", "ink": <base64 .nibink file>,
    /// "items": [{"aboveInk": bool, "item": <page item>}], "bounds": {x, y, w, h}}`.
    ///
    /// The strokes are Nib's own ink file (FORMAT.md section 15, `NibDrawing.fileData`), no
    /// longer `PKDrawing.dataRepresentation()` under `drawing`. A copy made by an older build has no `ink` and pastes
    /// its objects only (no converter: there are no users).
    static let selectionType = "com.matyasrathonyi.nib.selection"

    struct PasteboardSelection: Codable {
        struct Entry: Codable {
            var aboveInk: Bool
            var item: PageItem
        }
        var format = "nib.selection"
        var ink: Data?
        var items: [Entry]
        var bounds: Rect
    }

    // MARK: Copy

    func copySelection() {
        guard !isBlocked, let held = selection, let session, let i = session.index(of: held.pageID) else { return }
        // A locked filled shape copies whole (its outline too).
        let sel = withLockedOutlines(held)
        let page = session.pages[i]
        let strokes = selectedInk(sel)
        let ids = Set(sel.objectIDs)
        let items = page.objects.map { PageObjectEditing.drawable($0).filter { ids.contains($0.item.id) } } ?? []
        let assets = PageObjectEditing.assets(of: items)
        let packageURL = stack.assetRoot
        var load: Task<[String: Data], Never>?
        if !assets.isEmpty, let packageURL {
            load = Task.detached {
                var out: [String: Data] = [:]
                for path in assets {
                    if let data = try? await NotebookPackage.readAsset(path, inPackageAt: packageURL) { out[path] = data }
                }
                return out
            }
        }
        var clip = Clipboard(ink: strokes, items: items, bounds: sel.bounds, sourcePage: page.id,
                             sourceNotebook: session.notebookID, sourcePackage: packageURL, assetBytes: load)
        writeSystemPasteboard(sel, page: page, ink: strokes, items: items)
        clip.pasteboardChange = UIPasteboard.general.changeCount
        Self.clipboard = clip
        pasteCount = 0
    }

    /// Standard types are made only when another app asks for them (lazy item providers), so a copy
    /// costs nothing on the main thread beyond the Nib data.
    func writeSystemPasteboard(_ sel: Selection, page: EditorPage, ink: NibDrawing,
                               items: [(item: PageItem, aboveInk: Bool)]) {
        let provider = NSItemProvider()
        let payload = PasteboardSelection(ink: ink.isEmpty ? nil : ink.fileData(),
                                          items: items.map { .init(aboveInk: $0.aboveInk, item: $0.item) },
                                          bounds: Rect(sel.bounds))
        if let data = try? NibJSON.encode(payload) {
            provider.registerDataRepresentation(forTypeIdentifier: Self.selectionType, visibility: .ownProcess) { done in
                done(data, nil)
                return nil
            }
        }
        let texts = items.compactMap { entry -> String? in if case .text(let t) = entry.item { t.text } else { nil } }
        if !texts.isEmpty {
            let string = texts.joined(separator: "\n")
            provider.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .all) { done in
                done(Data(string.utf8), nil)
                return nil
            }
        }
        // The ink and objects copied, not the page when the image is asked for (it may have changed since), drawn off
        // the main thread: the pasteboard may ask for it while the main thread waits on the pasteboard (seen on the
        // simulator right after Copy: the main thread stuck for 30 s).
        let bounds = sel.bounds, strokes = ink.strokes, root = stack.assetRoot
        provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done(Self.selectionImage(rect: bounds, strokes: strokes, items: items, assetRoot: root)?.pngData(), nil)
            }
            return nil
        }
        UIPasteboard.general.setItemProviders([provider], localOnly: false, expirationDate: nil)
    }

    // MARK: Paste

    /// The in-app clipboard is the newest thing on the pasteboard.
    var clipboardIsCurrent: Bool {
        guard let clip = Self.clipboard else { return false }
        return clip.pasteboardChange == UIPasteboard.general.changeCount
    }

    /// Something to paste (checks types only: no paste permission prompt).
    var canPasteAnything: Bool {
        guard !isBlocked else { return false }
        if clipboardIsCurrent { return true }
        let pb = UIPasteboard.general
        return pb.contains(pasteboardTypes: [Self.selectionType]) || pb.hasImages || pb.hasStrings
    }

    var canPaste: Bool { (mode == .lasso || mode == .off) && canPasteAnything }

    /// Pastes onto the selection's page, or the current page (or at `point` on `pageID`, a long
    /// press). On the source page, each paste moves 20 pt further; elsewhere it lands in the middle
    /// of the visible part of the page. With `matchStyle`, ink, text and shapes take the pen colour
    /// and pasted text the Text tool's style.
    func paste(matchStyle: Bool = false, at point: CGPoint? = nil, on pageID: PageID? = nil) {
        guard !isBlocked, let session, !session.pages.isEmpty else { return }
        let index = pageID.flatMap { session.index(of: $0) } ?? selection.flatMap { session.index(of: $0.pageID) }
            ?? min(stack.currentIndex, session.pages.count - 1)
        let page = session.pages[index]
        if clipboardIsCurrent, let clip = Self.clipboard {
            return pasteClipboard(clip, page: page, index: index, matchStyle: matchStyle, at: point)
        }
        let pb = UIPasteboard.general
        if let data = pb.data(forPasteboardType: Self.selectionType),
           let s = try? NibJSON.decode(PasteboardSelection.self, from: data) {
            let ink = s.ink.flatMap { try? NibDrawing(fileData: $0) } ?? NibDrawing()
            let clip = Clipboard(ink: ink, items: s.items.map { ($0.item, $0.aboveInk) },
                                 bounds: CGRect(s.bounds), sourcePage: PageID("pasteboard"), sourceNotebook: session.notebookID,
                                 sourcePackage: nil, assetBytes: nil)
            return pasteClipboard(clip, page: page, index: index, matchStyle: matchStyle, at: point)
        }
        if pb.hasImages {
            let datas = pb.itemProviders.filter { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
            loadImages(datas, at: point, pageID: page.id)
            return
        }
        if let string = pb.string, !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pasteText(string, page: page, index: index, at: point)
        }
    }

    private func pasteClipboard(_ clip: Clipboard, page: EditorPage, index: Int, matchStyle: Bool, at point: CGPoint?) {
        guard let session else { return }
        var offset: CGVector
        if let point {
            offset = CGVector(dx: point.x - clip.bounds.midX, dy: point.y - clip.bounds.midY)
        } else if page.id == clip.sourcePage {
            pasteCount += 1
            offset = CGVector(dx: 20 * CGFloat(pasteCount), dy: 20 * CGFloat(pasteCount))
        } else {
            let visible = stack.visiblePageRect(index) ?? CGRect(x: 0, y: 0, width: page.size.w, height: page.size.h)
            offset = CGVector(dx: visible.midX - clip.bounds.midX, dy: visible.midY - clip.bounds.midY)
        }
        clearSelection()
        var strokes = clip.ink
        var items = clip.items
        if matchStyle {
            let color = host.tools().pen.color
            strokes = Self.recolored(strokes, to: color)
            items = items.map { entry in
                switch entry.item {
                case .text(var t):
                    t.style.rgba = color
                    t.style.font = textDefaults.style.font
                    t.runs = t.runs.map { var r = $0; r.rgba = nil; r.font = nil; return r }
                    return (.text(t), entry.aboveInk)
                case .shape(let s):
                    return (.shape(ShapeStyling.recolored(s, to: color)), entry.aboveInk)
                default:
                    return entry
                }
            }
        }
        let assets = PageObjectEditing.assets(of: items)
        guard clip.sourceNotebook != session.notebookID, !assets.isEmpty else {
            return place(ink: strokes, items: items, on: page.id, offset: offset, actionName: "Paste", outline: nil)
        }
        // Another notebook: its images need their files copied here first, or they would point at a
        // file this notebook does not have.
        Task {
            let map = await copyAssets(assets, from: clip, into: session)
            guard self.session === session else { return }
            let r = PageObjectEditing.rehomingAssets(items, map)
            if !strokes.isEmpty || !r.items.isEmpty {
                place(ink: strokes, items: r.items, on: page.id, offset: offset, actionName: "Paste", outline: nil)
            }
            if r.dropped > 0 {
                host.showError(r.dropped == 1
                    ? "1 image was not pasted: Betternotes could not copy its file from the notebook it came from."
                    : "\(r.dropped) images were not pasted: Betternotes could not copy their files from the notebook they came from.")
            }
        }
    }

    /// Text from another app becomes a text box in the Text tool's style.
    private func pasteText(_ string: String, page: EditorPage, index: Int, at point: CGPoint?) {
        guard page.objectsWritable, var objects = page.objects else { return host.showError("Text cannot be added to this page.") }
        let visible = stack.visiblePageRect(index) ?? CGRect(x: 0, y: 0, width: page.size.w, height: page.size.h)
        var t = TextObject(header: ObjectHeader(z: "a0", frame: Rect(x: 0, y: 0, w: 1, h: 1)), text: string, style: textDefaults.style)
        let width = min(CGFloat(page.size.w) * 0.6, max(60, TextAttributes.size(of: TextAttributes.attributed(t, scale: 1),
                                                                                 maxWidth: CGFloat(page.size.w) * 0.6).width + 2 * t.style.padding + 2))
        let height = fittedHeight(t, width: width)
        let c = point ?? CGPoint(x: visible.midX, y: visible.midY)
        t.header.frame = Rect(x: max(0, c.x - width / 2), y: max(0, c.y - height / 2), w: width, h: height)
        do { try PageObjectEditing.insert(.text(t), into: &objects, placement: .aboveInk) } catch { return }
        guard commit(page.id, ink: nil, objects: objects, actionName: "Paste"), let session,
              let j = session.index(of: page.id) else { return }
        setSelection(singleSelection(t.header.id, kind: .text, page: session.pages[j], session: session))
    }

    /// Copies each asset of the clipboard into `session`'s notebook. Returns source path to new path
    /// for the ones that worked.
    func copyAssets(_ assets: [String], from clip: Clipboard, into session: any ObjectsDocument) async -> [String: String] {
        var bytes = await clip.assetBytes?.value ?? [:]
        var map: [String: String] = [:]
        for path in assets {
            if bytes[path] == nil, let src = clip.sourcePackage {
                bytes[path] = try? await NotebookPackage.readAsset(path, inPackageAt: src)
            }
            guard let data = bytes[path] else { continue }
            let ext = (path as NSString).pathExtension
            if let copied = try? await session.importAsset(data, ext: ext.isEmpty ? "png" : ext) {
                map[path] = copied
            }
        }
        return map
    }

    // MARK: Long press (paste at the tap)

    func overlay(_ overlay: SelectionOverlayView, longPressAt p: CGPoint) {
        // The Text tool's hint says "long press and tap Start Typing", so Text takes it too.
        guard !isBlocked, mode == .lasso || mode == .text, let pageID = overlay.pageID else { return }
        longPressTarget = (pageID, p)
        let config = UIEditMenuConfiguration(identifier: nil, sourcePoint: overlay.convert(overlay.view(p), to: hostView))
        editMenu?.presentEditMenu(with: config)
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        if (configuration.identifier as? String) == "shape.editMenu" {
            // Zoom | Add Link | Add Comment under the bar of a new or tapped shape.
            return UIMenu(children: [
                UIAction(title: "Zoom") { [weak self] _ in self?.zoomToSelection() },
                UIAction(title: "Add Link") { [weak self] _ in self?.askForLink(applyToShape: true) },
                UIAction(title: hasComment ? "Edit Comment" : "Add Comment") { [weak self] _ in self?.askForComment() },
            ])
        }
        var target = longPressTarget
        // Pointer first (the Mac): a right click on the page opens this menu through the interaction itself (with a
        // configuration of its own, not one of Nib's named ones), at the clicked point, where the iPad holds a finger
        // (`overlay(_:longPressAt:)`). Lasso and Text, as there.
        if InputStyleMode.isPointerFirst, !(configuration.identifier is String), !isBlocked, mode == .lasso || mode == .text,
           let hit = page(at: configuration.sourcePoint, in: hostView) {
            target = hit
            longPressTarget = hit
        }
        guard let (pageID, p) = target else { return nil }
        // The page menu: Zoom | Add Link | Start Typing | Add Comment, with
        // Paste first when there is something to paste. Zoom opens the Zoom Window there (or zooms
        // the page when the accessories are not installed); Add Link places a linked text box at the
        // point; Add Comment needs an object to hang on in Nib's format, so it is shown dimmed.
        var items: [UIMenuElement] = []
        if canPasteAnything { items.append(UIAction(title: "Paste") { [weak self] _ in self?.paste(at: p, on: pageID) }) }
        items.append(zoomMenuItem(on: pageID, at: p) ?? UIAction(title: "Zoom") { [weak self] _ in
            self?.stack.zoomIn(on: CGRect(x: p.x - 120, y: p.y - 90, width: 240, height: 180), pageID: pageID)
        })
        items.append(UIAction(title: "Add Link") { [weak self] _ in self?.addLinkBox(at: p, on: pageID) })
        items.append(UIAction(title: "Start Typing") { [weak self] _ in self?.startTyping(on: pageID, at: p) })
        items.append(UIAction(title: "Add Comment", attributes: .disabled) { _ in })
        let menu = UIMenu(children: items)
        // The Mac: the app's own menu (`PointerMenu`) at the click, as the app's other right-click menus; the system's
        // is not shown.
        if PointerMenu.isOn, !(configuration.identifier is String) {
            let at = configuration.sourcePoint, host = hostView
            DispatchQueue.main.async {
                PointerMenu.present(PointerMenuItem.items(from: menu), at: at, in: host, identifier: "canvas.context")
            }
            return nil
        }
        return menu
    }

    // MARK: Drop (images from other apps)

    func installDrop() {
        stack.addInteraction(UIDropInteraction(delegate: self))
        let menu = UIEditMenuInteraction(delegate: self)
        hostView.addInteraction(menu)
        editMenu = menu
    }

    /// The page under a point of `view`, and the point in page points.
    func page(at point: CGPoint, in view: UIView) -> (PageID, CGPoint)? {
        guard let session else { return nil }
        for page in session.pages {
            guard let slot = stack.objectsSlot(for: page.id) else { continue }
            let q = view.convert(point, to: slot.overlay)
            if slot.overlay.bounds.contains(q) { return (page.id, slot.overlay.page(q)) }
        }
        return nil
    }

    /// Loads images from item providers (paste or drop) and inserts them, the first at `point`.
    func loadImages(_ providers: [NSItemProvider], at point: CGPoint?, pageID: PageID?) {
        for (k, provider) in providers.prefix(10).enumerated() {
            let type = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true } ?? UTType.image.identifier
            _ = provider.loadDataRepresentation(forTypeIdentifier: type) { [weak self] data, _ in
                let ext = UTType(type)?.preferredFilenameExtension ?? "png"
                Task { @MainActor in
                    guard let self, let data else { return }
                    let offset = CGFloat(k) * 20
                    self.insertImage(data: data, ext: ext, at: point.map { CGPoint(x: $0.x + offset, y: $0.y + offset) }, pageID: pageID)
                }
            }
        }
    }
}

extension ObjectsController: UIEditMenuInteractionDelegate {}

extension ObjectsController: UIDropInteractionDelegate {
    /// A PDF from Finder (the Mac): its pages go in after the current page, wherever it is dropped on the pages.
    private func isPDFDrop(_ session: UIDropSession) -> Bool {
        session.localDragSession == nil && dropPDFs != nil
            && session.hasItemsConforming(toTypeIdentifiers: [UTType.pdf.identifier])
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        if isPDFDrop(session) { return true }
        return !isBlocked && !isSuspended && session.hasItemsConforming(toTypeIdentifiers: [UTType.image.identifier])
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        if isPDFDrop(session) { return UIDropProposal(operation: acceptsPDFDrop?() == true ? .copy : .forbidden) }
        guard !isBlocked, let view = interaction.view, page(at: session.location(in: view), in: view) != nil else {
            return UIDropProposal(operation: .forbidden)
        }
        return UIDropProposal(operation: .copy)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        if isPDFDrop(session) {
            guard acceptsPDFDrop?() == true else { return }
            let providers = session.items.map(\.itemProvider)
            let pdfs = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) }
            // Every PDF's pages, in the order dropped; images dropped with them still go on the page under the
            // pointer, as an image drop does.
            dropPDFs?(pdfs)
            let images = providers.filter {
                !$0.hasItemConformingToTypeIdentifier(UTType.pdf.identifier)
                    && $0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
            }
            if !images.isEmpty, !isBlocked, !isSuspended, let view = interaction.view,
               let (pageID, p) = page(at: session.location(in: view), in: view) {
                loadImages(images, at: p, pageID: pageID)
            }
            return
        }
        guard let view = interaction.view, let (pageID, p) = page(at: session.location(in: view), in: view) else { return }
        loadImages(session.items.map(\.itemProvider), at: p, pageID: pageID)
    }
}
