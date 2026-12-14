import UIKit
import NibStroke
import PhotosUI
import UniformTypeIdentifiers
import PDFKit
import NibFormat
import NibStore
import NibEditing
import NibInk
import NibInkFile

/// Objects on a board: the notebook's object tools (`ObjectsController`, its bars,
/// popovers, lasso, Shapes, Element, Sticky Note, Text, rotate handle) run against the board.
///
/// The board shows itself to the controller as one page in the canvas's content coordinates (board
/// point + extent, so the page's top-left is the canvas's top-left and the ink needs no transform).
/// `BoardObjectsDocument` turns that page into board items and back; `BoardCanvasView` is both the
/// surface and the page's slot. Tiles are untouched: the board still saves objects by tile, and an
/// item that did not change goes back as the same value, so tile saves stay incremental.
@MainActor
final class BoardObjectsDocument: ObjectsDocument {
    weak var board: WhiteboardViewController?
    var notebookID: String = ""
    var undoManager: UndoManager
    /// The board's ink as committed, Nib's own model in content points (the board may
    /// show a preview while a selection is dragged). The board's ink layer holds the same value after a commit.
    private(set) var committedInk = NibDrawing()
    private var cached: EditorPage?
    private var revisionCount: UInt64 = 0
    /// Board items by id with the shifted copy the controller saw. An item that comes back equal to
    /// its copy is written back as the original value (no rounding from shifting twice).
    private var shiftCache: [String: (shifted: PageItem, original: PageItem)] = [:]

    init(undoManager: UndoManager) { self.undoManager = undoManager }

    var pageID: PageID? { board?.current.map { PageID($0.id) } }
    var extent: CGFloat { board?.boardView.extent ?? CGFloat(BoardMeta.defaultExtent) }

    var pages: [EditorPage] {
        if cached == nil { cached = buildPage() }
        return cached.map { [$0] } ?? []
    }

    func index(of id: PageID) -> Int? { id == pageID ? 0 : nil }
    func revision(of id: PageID) -> UInt64 { revisionCount }

    /// A new board is on screen: forget the previous one.
    func reset(ink: NibDrawing) {
        committedInk = ink
        shiftCache = [:]
        objectsChanged()
    }


    /// The board's items or its writability changed outside the controller.
    func objectsChanged() {
        cached = nil
        revisionCount &+= 1
    }

    private func buildPage() -> EditorPage? {
        guard let board, let id = pageID else { return nil }
        let e = Double(extent)
        var o = PageObjects.empty(pageId: id)
        o.formatVersion = max(o.formatVersion, 2)
        var cache: [String: (shifted: PageItem, original: PageItem)] = [:]
        cache.reserveCapacity(board.boardView.items.count)
        for item in board.boardView.items {
            let s = BoardItems.offset(item, dx: e, dy: e)
            cache[item.id] = (s, item)
            o.layers[0].items.append(s)
        }
        shiftCache = cache
        // The model itself: the lasso and objects controller reads and writes `EditorPage.ink` (stage 5c).
        var page = EditorPage(id: id, size: Size(w: 2 * e, h: 2 * e), paper: .blank, ink: committedInk, state: .loaded)
        page.objects = o
        page.objectsState = .loaded
        page.notebookReadOnly = !board.isWritable
        page.viewOnly = board.isViewOnly
        return page
    }

    /// The controller's objects back as board items, in board coordinates.
    func boardItems(_ objects: PageObjects) -> [PageItem] {
        let e = Double(extent)
        return objects.layers.flatMap(\.items).compactMap { item -> PageItem? in
            if case .ink = item { return nil }
            if let c = shiftCache[item.id], c.shifted == item { return c.original }
            return BoardItems.offset(item, dx: -e, dy: -e)
        }
    }

    /// The lasso and objects controller's commit: the board's model as the controller changed it (stage 5c), nothing
    /// converted.
    func commitPage(_ id: PageID, ink: NibDrawing?, objects: PageObjects?, actionName: String) -> Bool {
        guard let board, id == pageID, board.isWritable, !board.isViewOnly else { return false }
        apply(ink: ink, items: objects.map(boardItems), actionName: actionName)
        return true
    }

    /// An ink change made outside the board view (the Zoom Window pane, a ruler line) as one undo step, the board
    /// shows it; false when the board cannot take it (read only, another board on screen).
    func commitInk(_ ink: NibDrawing, id: PageID, actionName: String) -> Bool {
        guard let board, id == pageID, board.isWritable, !board.isViewOnly else { return false }
        apply(ink: ink, items: nil, actionName: actionName)
        return true
    }

    /// Replaces the ink and/or items as one undo step (redo registered the same way). Every ink change on a board comes
    /// here (a pen lift, an eraser gesture, a ruler line, the lasso, undo), so ink undo is the board's, one step per
    /// stroke or gesture. The undo step holds the board's model as it was (copy on write: two reference counts).
    /// `shown`: the board already shows `ink` (a stroke or erase made on screen), so it is not shown again; the undo
    /// step shows the old ink as usual.
    func apply(ink: NibDrawing?, items: [PageItem]?, actionName: String, shown: Bool = false) {
        guard let board else { return }
        let oldInk = ink == nil ? nil : committedInk
        let oldItems = items == nil ? nil : board.boardView.items
        undoManager.registerUndo(withTarget: self) { doc in
            doc.apply(ink: oldInk, items: oldItems, actionName: actionName)
        }
        undoManager.setActionName(actionName)
        if let ink {
            committedInk = ink
            if !shown { board.boardView.setDrawingQuietly(ink) }
        }
        if let items { board.boardView.setItems(items.sorted(by: BoardObjectsOrder.lessThan)) }
        objectsChanged()
        board.boardContentChanged()
    }

    func loadedInk(_ index: Int) async -> NibDrawing? { index == 0 ? committedInk : nil }

    func importAsset(_ data: Data, ext: String) async throws -> String {
        guard let package = board?.package else { throw StoreError.coordinationFailed("No whiteboard") }
        return try await package.addAsset(data, ext: ext)
    }
}

// MARK: The board canvas as the controller's surface and slot

extension BoardCanvasView: ObjectsSurface, ObjectsSlot {
    func objectsSlot(for id: PageID) -> (any ObjectsSlot)? { id == pageID ? self : nil }
    var bakedScale: CGFloat { zoom }
    func reloadPage(_ index: Int) { onReloadPage?() }
    var currentIndex: Int { 0 }
    func visiblePageRect(_ index: Int) -> CGRect? {
        guard index == 0 else { return nil }
        return visibleBoardRect.offsetBy(dx: extent, dy: extent)
    }
    /// The lasso's preview: the rest of the board while a selection is lifted (`reloadPage` puts the model back).
    func previewInk(_ rest: NibDrawing, without lifted: IndexSet, for id: PageID) {
        guard id == pageID else { return }
        setDrawingQuietly(rest)
    }
    /// On a board, the lasso's drag shows the highlighter strokes in the board's own highlighter layer.
    func previewHighlights(_ strokes: [EngineStroke], for id: PageID) {
        guard id == pageID else { return }
        surface.previewHighlights(strokes)
    }
    var overlayDelegate: SelectionOverlayDelegate? {
        get { selectionOverlay.delegate }
        set { selectionOverlay.delegate = newValue }
    }
    var objectsScroll: UIScrollView { canvas }
    var bottomInset: CGFloat { 0 }
    func zoomIn(on rect: CGRect, pageID: PageID) {
        let r = rect.offsetBy(dx: -extent, dy: -extent)
        let target = 0.45 * bounds.width / max(r.width, 1)
        let z = min(Self.maxZoom, max(zoom, target))
        guard z > zoom * 1.02 else { return }
        center(on: CGPoint(x: r.midX, y: r.midY), zoom: z, animated: true)
    }

    var overlay: SelectionOverlayView { selectionOverlay }
    var objectsBelow: ObjectsLayerView { objectsLayer }
    var objectsAbove: ObjectsLayerView { objectsLayer }
    var objectsScale: CGFloat { renderScale }
    var engineLiftLedgerPage: UInt64? { 0 }
}

// MARK: Wiring the controller into the board editor

extension WhiteboardViewController {
    /// Hooks the object tools into the board's tool row, the same buttons as a notebook's.
    func installObjectTools() {
        boardView.onReloadPage = { [weak self] in self?.reloadBoardFromModel() }
        objects.toolAnchor = { [weak self] item in self?.topBar.button(for: item) }
        objects.oneShotFinished = { [weak self] in self?.select(.lasso) }
        objects.changeColor = { [weak self] current, anchor, title, onPick in
            self?.presentColor(current: current, from: anchor, title: title, onPick: onPick)
        }
        objects.changeShapeColor = { [weak self] current, anchor, fill, opacity, onPick, onFill in
            self?.presentShapeColor(current: current, from: anchor, fill: fill, opacity: opacity, onPick: onPick, onFill: onFill)
        }
        // A template's pieces move together; Align to Grid and Align Objects are the
        // board's own settings (More panel).
        objects.selectsGroups = true
        objects.alignObjectsOverride = { UserDefaults.standard.object(forKey: BoardSettings.alignObjects) as? Bool ?? BoardSettings.alignObjectsDefault }
        objects.gridSnap = { [weak self] r, t in self?.gridSnapped(r, t) ?? t }

        topBar.setAction({ [weak self] in self?.objects.toggleTextMode() }, for: .text)
        topBar.setAction({ [weak self] in self?.objects.toggleShapeMode() }, for: .shapes)
        objects.shapeModeChanged = { [weak self] on in self?.objectToolShown(.shapes, on) }
        topBar.setAction({ [weak self] in self?.objects.toggleStickyMode() }, for: .stickyNote)
        objects.stickyModeChanged = { [weak self] on in self?.objectToolShown(.stickyNote, on) }
        topBar.setMenu(nil, for: .image)
        topBar.setAction({ [weak self] in
            guard let self, let image = topBar.button(for: .image) else { return }
            objects.showImages(from: image)
        }, for: .image)
        topBar.setAction({ [weak self] in
            guard let self, let button = topBar.button(for: .element) else { return }
            objects.showElements(from: button)
        }, for: .element)
        objects.elementsShown = { [weak self] on in self?.objectToolShown(.element, on) }

        for bar in [objects.textSubBar, objects.shapeSubBar, objects.stickySubBar] {
            // Registered as in the notebook editor, so the Time Keeper pill and toolbar
            // popovers clear the Text, Shapes and Sticky Note sub-bars too (portrait board).
            SubBarClearance.register(bar)
            subBarDock.add(bar) // docked with the tool sub-bar
        }
    }

    private func objectToolShown(_ item: EditorToolbar.Item, _ on: Bool) {
        if on { topBar.activeItem = item } else if topBar.activeItem == item { topBar.activeItem = nil }
        topBar.button(for: item)?.accessibilityValue = on ? "1" : "0"
        updateOptionsVisibility()
    }

    /// Tape on Nib Ink: the engine stroke never reaches the ink; its points become a strip.
    func engineTape(_ points: [CGPoint]) {
        addTape([points])
    }

    /// Tape strokes (content points) become strips, one "Tape" step.
    private func addTape(_ lines: [[CGPoint]]) {
        guard isWritable, !isViewOnly, let page = doc.pages.first, var objects = page.objects else { return }
        var count = 0
        for points in lines {
            guard let line = TapeEditing.centerLine(points, straight: tools.straightTape, width: tools.tape.width) else { continue }
            let strip = TapeStrip(points: line, width: tools.tape.width, rgba: tools.tape.color)
            do { try TapeEditing.add(strip, to: &objects); count += 1 } catch { continue }
        }
        if count > 0 { _ = doc.commitPage(page.id, ink: nil, objects: objects, actionName: "Tape") }
        #if DEBUG
        // UI tests read the board's tape count here (the canvas keeps its subviews out of the tree).
        boardView.canvas.accessibilityValue = "tape \(TapeEditing.strips(in: objects).count)"
        #endif
    }

    /// The board model changed under the controller (undo, a commit): screen follows the model.
    func reloadBoardFromModel() {
        boardView.setDrawingQuietly(doc.committedInk)
        boardView.refreshObjects(force: true)
    }

    /// Called after every committed object or ink change made through the document.
    func boardContentChanged() {
        markEdited()
        updateUndoButtons()
        objects.pagesDidChange()
    }

    /// Align to Grid: a moved selection's top-left lands on the dot grid.
    func gridSnapped(_ bounds: CGRect, _ t: CGAffineTransform) -> CGAffineTransform {
        guard UserDefaults.standard.object(forKey: BoardSettings.alignToGrid) as? Bool ?? true else { return t }
        let step = CGFloat(BoardBackground.spacing)
        let moved = bounds.applying(t)
        // Content coordinates are board + extent; the grid is on board coordinates.
        let e = boardView.extent
        let x = ((moved.minX - e) / step).rounded() * step + e, y = ((moved.minY - e) / step).rounded() * step + e
        return t.concatenating(CGAffineTransform(translationX: x - moved.minX, y: y - moved.minY))
    }

    /// The tool row's colour popover for object colours (the `Change Color` page).
    func presentColor(current: RGBA, from anchor: UIView, title: String, onPick: @escaping (RGBA, Bool) -> Void) {
        let page = ColorPickerPage(title: title, model: .init(current: current, presets: tools.presets, recents: tools.recentColors),
                                   showsDropper: false)
        page.onPick = { [weak self, weak page] color, final in
            onPick(color, final)
            guard let self, let page else { return }
            if final {
                var t = tools
                t.recordRecent(color)
                apply(t)
            }
            page.update(.init(current: color, presets: tools.presets, recents: tools.recentColors))
        }
        presentOnTop(PopoverPage.popover(page, from: anchor, style: chromeStyle, arrows: objects.shapeColorArrows))
    }

    func presentShapeColor(current: RGBA, from anchor: UIView, fill: Bool, opacity: Double,
                           onPick: @escaping (RGBA, Bool) -> Void, onFill: @escaping (Bool, Double, Bool) -> Void) {
        let page = ShapeColorPage(title: "Change Color", model: .init(current: current, presets: tools.presets,
                                                                      recents: tools.recentColors), showsDropper: false)
        page.fill = fill
        page.opacity = opacity
        page.onFill = onFill
        page.onPick = { [weak self, weak page] color, final in
            onPick(color, final)
            guard let self, let page else { return }
            if final {
                var t = tools
                t.recordRecent(color)
                apply(t)
            }
            page.update(.init(current: color, presets: tools.presets, recents: tools.recentColors))
        }
        presentOnTop(PopoverPage.popover(page, from: anchor, style: chromeStyle, arrows: objects.shapeColorArrows))
    }

    /// Replaces the board's objects as one undo step (templates, imports, Clear Board).
    func setItems(_ items: [PageItem], actionName: String) {
        doc.apply(ink: nil, items: items, actionName: actionName)
    }

    /// Selects board items (board ids) as one lasso Transform selection.
    func selectItems(_ ids: [String]) {
        guard let id = doc.pageID else { return }
        objects.selectObjects(ids, pageID: id)
    }

    var topZ: String? { boardView.items.compactMap { PageObjectEditing.header(of: $0)?.z }.max() }

    /// Board point at the middle of the screen.
    var screenCenter: CGPoint { boardView.board(CGPoint(x: boardView.bounds.midX, y: boardView.bounds.midY)) }

    // MARK: Edit menu and keys (the notebook's, through the same controller)

    override func copy(_ sender: Any?) { objects.copySelection() }
    override func cut(_ sender: Any?) { objects.cut() }
    override func paste(_ sender: Any?) { objects.paste() }
    override func delete(_ sender: Any?) { objects.deleteSelection() }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(copy(_:)), #selector(cut(_:)), #selector(delete(_:)): objects.hasSelection
        case #selector(paste(_:)): objects.canPaste
        default: canUndoFromMenu(action) ?? super.canPerformAction(action, withSender: sender)
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let key = presses.first?.key, key.modifierFlags.intersection([.command, .control, .alternate]).isEmpty {
            if objects.handleKey(key.keyCode) { return }
            if objects.handleArrow(key.keyCode, shift: key.modifierFlags.contains(.shift)) { return }
        }
        super.pressesBegan(presses, with: event)
    }

    // MARK: Images and documents (Add > Import a Document)

    func imageMenu() -> UIMenu {
        UIMenu(children: [
            UIAction(title: "Photos", image: NibIcon.image("image")) { [weak self] _ in self?.pickPhotos() },
            UIAction(title: "Files", image: NibIcon.image("folder")) { [weak self] _ in self?.importDocument() },
        ])
    }

    func pickPhotos() {
        guard isWritable else { return }
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 10
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        presentOnTop(picker)
    }

    func importDocument() {
        guard isWritable else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image, .pdf], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        presentOnTop(picker)
    }

    /// Lays images (and every page of PDFs) side by side to the right of the screen centre.
    func place(images: [(data: Data, ext: String, size: CGSize)]) {
        guard let package, !images.isEmpty else { return }
        Task {
            var x = screenCenter.x - 200
            let y = screenCenter.y - 150
            var added: [PageItem] = []
            var z = topZ
            for img in images {
                guard let path = try? await package.addAsset(img.data, ext: img.ext) else { continue }
                let scale = min(1, 600 / max(img.size.width, img.size.height, 1))
                let w = img.size.width * scale, h = img.size.height * scale
                let key = (try? FractionalIndex.keyBetween(z, nil)) ?? "a1"
                z = key
                added.append(.image(ImageObject(header: ObjectHeader(z: key, frame: Rect(x: x, y: y, w: w, h: h)), asset: path,
                                                pixelSize: Size(w: img.size.width, h: img.size.height))))
                x += w + 48
            }
            setItems(boardView.items + added, actionName: "Import")
            selectItems(added.map(\.id))
        }
    }

    static func pdfPages(_ data: Data) -> [(data: Data, ext: String, size: CGSize)] {
        guard let doc = PDFDocument(data: data) else { return [] }
        return (0..<min(doc.pageCount, 50)).compactMap { i in
            guard let page = doc.page(at: i) else { return nil }
            let box = page.bounds(for: .cropBox)
            let image = page.thumbnail(of: CGSize(width: box.width * 2, height: box.height * 2), for: .cropBox)
            return image.pngData().map { ($0, "png", box.size) }
        }
    }
}

extension WhiteboardViewController: PHPickerViewControllerDelegate, UIDocumentPickerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        Task {
            var images: [(data: Data, ext: String, size: CGSize)] = []
            for r in results {
                let data: Data? = await withCheckedContinuation { cont in
                    r.itemProvider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { d, _ in cont.resume(returning: d) }
                }
                if let data, let image = UIImage(data: data) { images.append((data, "jpg", image.size)) }
            }
            place(images: images)
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        var images: [(data: Data, ext: String, size: CGSize)] = []
        for u in urls {
            guard let data = try? Data(contentsOf: u) else { continue }
            if u.pathExtension.lowercased() == "pdf" {
                images += Self.pdfPages(data)
            } else if let image = UIImage(data: data) {
                images.append((data, u.pathExtension.isEmpty ? "png" : u.pathExtension, image.size))
            }
        }
        place(images: images)
    }
}

enum BoardSettings {
    static let alignObjects = "whiteboardAlignObjects"
    /// Align Objects is off until the user turns it on, as in notebooks.
    static let alignObjectsDefault = false
    static let alignToGrid = "whiteboardAlignToGrid"
}
