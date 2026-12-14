import UIKit
import UIKit.UIGestureRecognizerSubclass
import PhotosUI
import ImageIO
import UniformTypeIdentifiers
import NibFormat
import NibStore
import NibEditing
import NibInk
import NibStroke
import NibShapes
import NibInkFile

/// Lasso selection over ink and objects, the selection actions, text boxes, images and shapes.
/// The editor owns one; it reaches the editor only
/// through `Host` and the hooks set in `EditorViewController+Selection.swift`.
///
/// Stroke identity: a selection holds indices into the page's ink (`EditorPage.ink`, Nib's own model),
/// valid only while the page's ink does not change. While one is live the canvases take no ink (lasso mode), and any change to the page that
/// this controller did not make (undo, redo, reload) clears it.
final class ObjectsController: NSObject, SelectionOverlayDelegate, UITextViewDelegate,
                               UIDocumentPickerDelegate, PHPickerViewControllerDelegate,
                               UIColorPickerViewControllerDelegate {
    struct Host {
        var session: () -> (any ObjectsDocument)?
        var tools: () -> ToolState
        var selectTool: (ToolState.Tool) -> Void
        var present: (UIViewController) -> Void
        var showError: (String) -> Void
        /// Text mode turned on or off (the top bar shows the Text button selected).
        var textModeChanged: (Bool) -> Void
        var refresh: () -> Void
    }

    enum Mode { case off, lasso, text, shape, sticky }

    /// How a selection is shown and which bar it gets.
    enum Presentation: Equatable {
        /// A lasso loop: dashed outline, the lasso bar.
        case lasso
        /// The lasso's Transform: box, square corners, rotate handle, the transform bar.
        case transform
        /// One text box tapped: outline with side pills, the text bar.
        case text
        /// One shape tapped: round corners, edge dots, rotate handle, the shape bar.
        case shape
        /// One image tapped: round corners, rotate handle, the transform bar.
        case image
        /// One sticky note tapped: corner circles, edge pills, rotate handle, the note bar.
        case sticky
    }

    struct Selection {
        var pageID: PageID
        var strokes: IndexSet
        var objectIDs: [String]
        /// Smoothed lasso in page points; nil for a tap selection (shown as a box).
        var outline: [CGPoint]?
        var bounds: CGRect
        var transformMode: Bool
        /// The session's revision of the page when this selection was made or last changed by us.
        var revision: UInt64
        /// Set for a tap on one object; the lasso decides otherwise.
        var single: Presentation? = nil

        var presentation: Presentation {
            if let single { return single }
            return transformMode ? .transform : .lasso
        }
    }

    enum DragKind {
        case lasso(start: CGPoint, points: [CGPoint])
        case move
        /// Corner, bounds at the start, and the smallest scale the content allows.
        /// `free`: width and height follow the pointer apart (shapes); else a uniform scale.
        case resize(SelectionTransform.Corner, CGRect, minScale: CGFloat, free: Bool)
        case edge(SelectionTransform.Edge, CGRect)
        case rotate(center: CGPoint)
        /// A text box's side pill: its width.
        case textWidth(SelectionTransform.Edge, CGRect)
        /// Edit Shape: one vertex of the shape.
        case vertex(Int)
        /// The Shapes tool: a shape dragged out, or (AutoShape) a freehand stroke with times.
        case drawShape(start: CGPoint, samples: [ShapeSample])
        /// Crop: a corner or edge of the crop box.
        case crop(SelectionTransform.Corner?, SelectionTransform.Edge?, CGRect)
    }

    struct Drag {
        var kind: DragKind
        var pageID: PageID
        var start: CGPoint
        var transform: CGAffineTransform = .identity
        var began = Date()
    }

    final class TextEdit {
        let pageID: PageID
        var object: TextObject
        let isNew: Bool
        let original: TextObject?
        let textView = NibTextView(usingTextLayoutManager: true)
        var style: TextStyle
        let scale: CGFloat
        /// Width grows with the text only while a new box is typed into.
        var autoWidth: Bool
        /// Text inside a shape: the shape's id; the edit writes the shape's `label`.
        let shapeID: String?

        init(pageID: PageID, object: TextObject, isNew: Bool, scale: CGFloat, shapeID: String? = nil) {
            self.pageID = pageID
            self.object = object
            self.isNew = isNew
            self.original = isNew ? nil : object
            self.style = object.style
            self.scale = scale
            self.shapeID = shapeID
            self.autoWidth = isNew && !object.isSticky && !object.isFullPage && shapeID == nil
        }

        /// The frame stays as it is (sticky notes and shapes); only a text box grows with its text.
        var fixedFrame: Bool { object.isSticky || shapeID != nil }
    }

    /// In-app clipboard. Process wide, so it can paste into another notebook; images then need their
    /// asset bytes. The system pasteboard gets standard types next to it
    /// (`ObjectsController+Clipboard.swift`); `pasteboardChange` tells which one is newer.
    struct Clipboard {
        /// The copied strokes with their creation dates (Nib's own model).
        var ink: NibDrawing
        var items: [(item: PageItem, aboveInk: Bool)]
        var bounds: CGRect
        var sourcePage: PageID
        /// Manifest id and package URL of the notebook the selection came from.
        var sourceNotebook: String
        var sourcePackage: URL?
        /// The images' asset bytes by path, read from the source package right after Copy or Cut, so a
        /// paste elsewhere works after the source closed or moved.
        var assetBytes: Task<[String: Data], Never>?
        /// `UIPasteboard.general.changeCount` right after this was copied.
        var pasteboardChange: Int = -1
    }

    static var clipboard: Clipboard?

    let stack: any ObjectsSurface
    let hostView: UIView
    let host: Host
    private(set) var mode: Mode = .off
    var lastTool: ToolState.Tool?
    var options = LassoOptions.load()
    var textDefaults = TextToolDefaults.load(key: TextToolDefaults.appKey)
    var shapeTool = ShapeToolState.load()
    var selection: Selection?
    var drag: Drag?
    /// The drag in progress resizes keeping proportions: the selection holds a filled ink shape turned off the page's
    /// axes, whose fill cannot follow a one-axis stretch of its outline (the outline skews, the fill cannot).
    var dragKeepsAspect = false
    var isCommitting = false
    var editing: TextEdit?
    var pasteCount = 0
    /// The bar under (or over) a selection.
    let actionBar = ObjectBar(id: "selection.actions")
    /// The bar over a text box being edited.
    let formatBar = ObjectBar(id: "text.format")
    /// Text Style's second bar (Bold, Italic, Underline, Strikethrough, Highlight), over the main one.
    let styleBar = ObjectBar(id: "text.styleBar")
    enum SecondBar { case style, list }
    /// What the second capsule (`styleBar`) shows: Text Style or the list kinds.
    var secondBarKind: SecondBar = .style
    /// The Text and Shapes tools' sub-bars, where the pen options sit.
    let textSubBar = ObjectSubBar(id: "text.subbar")
    let shapeSubBar = ObjectSubBar(id: "shape.subbar")
    let stickySubBar = ObjectSubBar(id: "sticky.subbar")
    var stickyTool = StickyToolState.load()
    /// Set by the editor's hooks: the Sticky Note button shows selected.
    var stickyModeChanged: ((Bool) -> Void)?
    /// The Elements popover opened or closed (the top bar shows Element selected meanwhile).
    var elementsShown: ((Bool) -> Void)?
    /// The Images popover opened or closed (the same for the Image button).
    var imagesShown: ((Bool) -> Void)?
    /// A one-shot tool (Image, Shapes, Sticky Note) was used once: back to Lasso.
    var oneShotFinished: (() -> Void)?
    /// The `Change Color` popover, from an anchor with a colour and a pick callback.
    var changeColor: ((_ current: RGBA, _ anchor: UIView, _ title: String, _ onPick: @escaping (RGBA, Bool) -> Void) -> Void)?
    /// The shape colour popover: `Change Color` with `Fill Color` and `Opacity` under it.
    var changeShapeColor: ((_ current: RGBA, _ anchor: UIView, _ fill: Bool, _ opacity: Double,
                            _ onPick: @escaping (RGBA, Bool) -> Void, _ onFill: @escaping (Bool, Double, _ final: Bool) -> Void) -> Void)?
    /// Where the colour popovers point (`placeBarPopover`), read
    /// by the hosts' `presentShapeColor` and `Change Color`. `shapeColorAnchor` is where they point.
    var shapeColorArrows: UIPopoverArrowDirection = [.up, .down]
    lazy var shapeColorAnchor: UIView = {
        let v = UIView()
        v.isUserInteractionEnabled = false
        v.backgroundColor = .clear
        v.accessibilityElementsHidden = true
        return v
    }()
    /// Scroll to a page (links).
    var goToPage: ((Int) -> Void)?
    /// `Align Objects`: drags snap to other objects and the page centre.
    /// Read at each drag, so the More panel row only saves the setting.
    var alignObjects: Bool { AlignObjectsSetting.load() }
    /// The Text tool waits for a tap (its tips may show: `ObjectsController+Coach.swift`).
    var textToolWaiting = false
    /// Crop mode for the selected image: the crop box in page points.
    var cropBox: CGRect?
    var undoObservers: [NSObjectProtocol] = []
    var keyboardObservers: [NSObjectProtocol] = []
    /// How much of the host view the docked on-screen keyboard covers (`+Keyboard`).
    var keyboardOverlap: CGFloat = 0
    weak var imagesPopover: ImagesPopover?
    lazy var cameraDelegate: CameraDelegate = {
        let d = CameraDelegate()
        d.onImage = { [weak self] data in self?.insertImage(data: data, ext: "jpg") }
        return d
    }()
    /// The long press that opened the paste menu: page and point.
    var longPressTarget: (PageID, CGPoint)?
    var editMenu: UIEditMenuInteraction?
    var objectTap: UITapGestureRecognizer?
    /// One finger dragging the selection with Pencil Only on (`ObjectsController+FingerDrag`), and its page.
    var objectPan: UIPanGestureRecognizer?
    var objectPanPage: PageID?
    /// The selection came from a tap with another tool; clearing it ends lasso mode.
    /// While it lasts the page keeps that tool's input (`holdsTemporarySelection`).
    var temporaryLasso = false {
        // Set after `setMode(.lasso)` (inserted objects, a tap with another tool): the pages go back to the tool at
        // once. Cleared: the `setMode` that follows applies it, so the pages' input never flips to lasso
        // and back while a touch begins (that cancelled the stroke).
        didSet { if temporaryLasso, !oldValue { applyOverlayMode() } }
    }
    /// The put-down observer (`installObjectTap`).
    var putDown: SelectionPutDownObserver?
    /// `More Fonts...` was opened from the Text tool's sub-bar (else from a box).
    var fontPickerToDefaults = false
    var colorPickerTarget: ColorTarget?
    enum ColorTarget { case selection, text, textDefault, shapeTool }
    var pendingImageInsert = false
    /// Edit Shape is on for the selected shape.
    var editingShapeID: String?
    /// The selection hit test in flight (off the main thread).
    var selectTask: Task<Void, Never>?
    /// A board's ink as the model, by page and revision: a board page holds the tagged PencilKit form,
    /// and each read of `EditorPage.ink` there converts the whole board.
    private var boardInk: (doc: ObjectIdentifier, page: PageID, revision: UInt64, ink: NibDrawing)?
    /// Set by the editor's hooks: the tool row's Shapes button and how to show the mode on it.
    var shapeModeChanged: ((Bool) -> Void)?
    /// Boards: a tap on one piece of a group (a template) selects the whole group as a
    /// Transform selection.
    var selectsGroups = false
    /// Boards: their own Align Objects setting instead of the notebook's.
    var alignObjectsOverride: (() -> Bool)?
    /// Boards: Align to Grid, applied to a move before the object guides.
    var gridSnap: ((CGRect, CGAffineTransform) -> CGAffineTransform)?
    /// The anchor views popovers hang from (the tool row buttons), set by the editor's hooks.
    var toolAnchor: ((EditorToolbar.Item) -> UIView?)?
    /// A PDF dragged from Finder over the pages (the Mac): whether the notebook takes it now, and taking it (its pages
    /// go in after the current page, `EditorViewController+FinderDrop`).
    var acceptsPDFDrop: (() -> Bool)?
    var dropPDFs: (([NSItemProvider]) -> Void)?
    /// The notebook is closing (or the editor is gone): no lasso, text or image input, no actions
    /// Edits made now would be refused by the store and silently lost.
    var isBlocked = false {
        didSet {
            guard isBlocked != oldValue else { return }
            if isBlocked {
                endEditing()
                clearSelection()
                if mode == .text || mode == .shape || mode == .sticky { setMode(.off) }
                stack.overlayMode = .off
                formatBar.isHidden = true
                updateSubBars()
            } else {
                setMode(restingMode)
            }
        }
    }

    /// The mode to go back to when nothing blocks or suspends input.
    var restingMode: Mode { (isBlocked || isSuspended || lastTool != .lasso) ? .off : .lasso }

    init(stack: any ObjectsSurface, hostView: UIView, host: Host) {
        self.stack = stack
        self.hostView = hostView
        self.host = host
        super.init()
        stack.overlayDelegate = self
        stack.onSlotRecycle = { [weak self] id in self?.slotWillRecycle(id) }
        for v in [actionBar, formatBar, styleBar, textSubBar, shapeSubBar, stickySubBar] as [UIView] {
            v.isHidden = true
            hostView.addSubview(v)
        }
        // Menus open on the side of the bar away from the selection.
        for bar in [actionBar, formatBar, styleBar] {
            bar.menuOpensAbove = { [weak self, weak bar] in
                guard let self, let bar, let sel = self.selectionFrameInHost() else { return true }
                return bar.frame.midY <= sel.midY
            }
        }
        installObjectTap()
        installObjectPan()
        installDrop()
        installKeyboardAvoidance()
    }

    /// Call once the session is open: undo and redo of any step clear the selection.
    func attach(_ session: any ObjectsDocument) {
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            undoObservers.append(NotificationCenter.default.addObserver(
                forName: name, object: session.undoManager, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.clearSelection() }
                })
        }
        #if DEBUG
        if let path = Self.debugImagePath {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(600))
                self?.insertImage(from: URL(filePath: path))
            }
        }
        #endif
    }

    func detach() {
        undoObservers.forEach(NotificationCenter.default.removeObserver)
        undoObservers = []
        selectTask?.cancel()
    }

    #if DEBUG
    /// `-NibInsertImage <path>`: inserts that image on the current page once the notebook is open.
    static var debugImagePath: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibInsertImage"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
    #endif

    var session: (any ObjectsDocument)? { host.session() }

    // MARK: Modes

    /// The editor's tool changed (top bar, shortcut, popover): Lasso turns the overlay on, any other
    /// tool turns it off (and Text and Shapes mode with it).
    func toolDidChange(_ tool: ToolState.Tool) {
        guard tool != lastTool else { return }
        lastTool = tool
        // The Lasso picked while a selection made with another tool is up: it becomes the lasso's own.
        if tool == .lasso { temporaryLasso = false }
        guard !isSuspended else { return }
        setMode(tool == .lasso ? .lasso : .off)
    }

    /// Read Only (Editing Mode): no lasso, no text boxes, no selection; the overlays take no input.
    /// Turning it off goes back to the mode of the current tool.
    var isSuspended = false {
        didSet {
            guard isSuspended != oldValue else { return }
            setMode(restingMode)
        }
    }

    /// The Text button: tap to create boxes; tapping it again goes back to the current tool.
    func toggleTextMode() {
        guard !isBlocked, !isSuspended else { return }
        if mode == .text {
            endEditing()
            setMode(lastTool == .lasso ? .lasso : .off)
        } else {
            setMode(.text)
        }
    }

    /// The Shapes button: drag on the page to draw the sub-bar's shape (or AutoShape a stroke).
    func toggleShapeMode() {
        guard !isBlocked, !isSuspended else { return }
        if mode == .shape {
            setMode(lastTool == .lasso ? .lasso : .off)
        } else {
            // The pen options give way to the Shapes sub-bar: the tool under Shapes is the Lasso,
            // which is also where the tool goes after a shape is drawn.
            if lastTool != .lasso { host.selectTool(.lasso) }
            setMode(.shape)
        }
    }

    /// The Sticky Note button: tap the page to place a note.
    func toggleStickyMode() {
        guard !isBlocked, !isSuspended else { return }
        if mode == .sticky {
            setMode(lastTool == .lasso ? .lasso : .off)
        } else {
            if lastTool != .lasso { host.selectTool(.lasso) }
            setMode(.sticky)
        }
    }

    /// A tool was picked (button or key): Text, Shapes and Sticky Note mode end, back to the current tool's mode.
    func leaveTextMode() {
        guard mode == .text || mode == .shape || mode == .sticky else { return }
        endEditing()
        setMode(restingMode)
    }

    func setMode(_ new: Mode) {
        if new != .lasso { temporaryLasso = false }
        if new != mode {
            // Callers mark a selection made with another tool (`temporaryLasso = true`) and then switch
            // to lasso mode; clearing the old selection here used to reset that mark, so the editor stayed
            // in lasso mode with the pen (every later pen stroke drew a lasso loop).
            let keepsTemporary = new == .lasso && temporaryLasso
            endEditing()
            clearSelection()
            if keepsTemporary { temporaryLasso = true }
        }
        let old = mode
        mode = new
        defer {
            if (old == .text) != (new == .text) { host.textModeChanged(new == .text) }
            if (old == .shape) != (new == .shape) { shapeModeChanged?(new == .shape) }
            if (old == .sticky) != (new == .sticky) { stickyModeChanged?(new == .sticky) }
            updateSubBars()
        }
        applyOverlayMode()
    }

    /// A selection made while another tool
    /// is current (a finger tap on an object, Circle to Lasso, Object Selection, an inserted template)
    /// used to put every page in lasso mode: the next Pencil stroke drew a lasso loop with the pen
    /// selected, and the selection went at its start (`panBegan`) while the loop went on drawing. Now
    /// such a selection is held by its own overlay with the pages' input left to the tool: only touches
    /// on the selection reach the overlay, and a stroke anywhere else writes and puts the selection down.
    var holdsTemporarySelection: Bool { mode == .lasso && temporaryLasso && lastTool != .lasso }

    /// The pages' overlay mode for `mode` (off while a temporary selection is held, see above), and the
    /// held selection's overlay.
    func applyOverlayMode() {
        guard !isBlocked else {
            stack.overlayMode = .off
            return
        }
        let held = holdsTemporarySelection
        let overlay: SelectionOverlayView.Mode = switch mode {
        case .off: .off
        case .lasso: held ? .off : .lasso
        case .text: .text
        case .shape: .shape
        case .sticky: .sticky
        }
        stack.overlayMode = overlay
        if let sel = selection { stack.objectsSlot(for: sel.pageID)?.overlay.holdsSelection = held }
    }

    /// The touch at `p` (page points) is on the held selection: a handle, the box or the outline
    /// (`heldSelectionTakes`). Only touches there reach the overlay; the rest go to the page and write.
    func overlay(_ overlay: SelectionOverlayView, selectionContains p: CGPoint) -> Bool {
        guard let sel = selection, sel.pageID == overlay.pageID else { return false }
        return heldSelectionTakes(sel, p, overlay: overlay)
    }

    /// Where a held selection takes a touch to move or resize it.
    /// A Pencil stroke that starts INSIDE a selected image writes on it; the image moves only
    /// from its handles or its outline (a band 12 pt on screen inside its edge, and the 8 pt outside it).
    /// Other selections (text boxes, shapes, notes, ink) take touches anywhere in their box, as before.
    /// Only a real image: tape strips and link areas share its presentation and keep the whole box.
    /// The band follows the image's own, possibly rotated, frame: a rotated image's box is wider
    /// than the picture, and a drag from its visible edge wrote.
    func heldSelectionTakes(_ sel: Selection, _ p: CGPoint, overlay: SelectionOverlayView) -> Bool {
        if overlay.grab(at: p) != nil { return true }
        guard contains(sel, p) else { return false }
        // A crop in progress takes its whole box: a tap there finishes the crop, as before.
        if cropBox != nil { return true }
        guard sel.presentation == .image, sel.strokes.isEmpty, sel.objectIDs.count == 1, let session,
              let i = session.index(of: sel.pageID), let objects = session.pages[i].objects,
              let item = PageObjectEditing.items(sel.objectIDs, in: objects).first, case .image = item,
              let h = PageObjectEditing.header(of: item) else { return true }
        let f = PageObjectEditing.hitFrame(of: item)
        let c = CGPoint(x: f.midX, y: f.midY)
        let local = p.applying(CGAffineTransform(translationX: c.x, y: c.y).rotated(by: -h.rotation)
            .translatedBy(x: -c.x, y: -c.y))
        let band = 12 / max(overlay.scale, 0.01)
        return f.insetBy(dx: -8, dy: -8).contains(local) && !f.insetBy(dx: band, dy: band).contains(local)
    }

    /// A touch that writes (the Pencil; a finger when fingers draw) began somewhere in the editor.
    /// Off the held selection it puts the selection down, before the page's ink input sees the touch,
    /// so the stroke writes with the current tool. Nothing about the page's input changes here (the
    /// overlays are already off), so the stroke is never lost.
    func writingTouchBegan(at point: CGPoint, in view: UIView) {
        // Typing in a box opened from such a selection (the overlays are off): a stroke off the
        // box ends typing and writes.
        if mode == .off, let e = editing, !e.textView.bounds.contains(view.convert(point, to: e.textView)) {
            endEditing()
        }
        guard holdsTemporarySelection, drag == nil, let sel = selection else { return }
        if let (pageID, p) = page(at: point, in: view), pageID == sel.pageID,
           let overlay = stack.objectsSlot(for: pageID)?.overlay, heldSelectionTakes(sel, p, overlay: overlay) {
            return
        }
        // Off the selection, or inside a selected image (it writes there): the selection goes down.
        clearSelection()
    }

    /// The lasso button was tapped while Lasso is already on: the "Lasso Tool" options.
    func showLassoOptions(from anchor: UIView) {
        if PopoverToggle.closesInstead(from: anchor) { return }
        let page = LassoOptionsPage(options: options) { [weak self] o in
            self?.options = o
            o.save()
        }
        host.present(PopoverPage.popover(page, from: anchor, style: anchor.traitCollection.userInterfaceStyle))
    }

    /// Presents `vc` as a popover from `anchor` (a popover on iPad and Mac, never a sheet).
    func popover(_ vc: UIViewController, from anchor: UIView, arrow: UIPopoverArrowDirection = .any) {
        // The Mac (pointer first): an arrowless panel at the same place.
        if PointerPanel.adopt(vc, source: anchor, arrows: SubBarDock.arrows(for: anchor) ?? arrow, delegate: PopoverAdaptivity.shared) {
            return host.present(vc)
        }
        vc.modalPresentationStyle = .popover
        vc.popoverPresentationController?.sourceView = anchor
        vc.popoverPresentationController?.sourceRect = anchor.bounds
        vc.popoverPresentationController?.permittedArrowDirections = SubBarDock.arrows(for: anchor) ?? arrow
        // One of Nib's popovers (never a sheet, an outside tap noted for `PopoverToggle`), so it
        // opens and closes on `PopoverMotion` instead of UIKit's 0.53 s.
        vc.popoverPresentationController?.delegate = PopoverAdaptivity.shared
        host.present(vc)
    }

    // MARK: Page changes

    /// The session changed page `index` (load, undo, our own commit) or the page list changed.
    func pagesDidChange() {
        // A shape or connector preview belongs to a drag in progress. With no drag, a
        // leftover preview (the overlay sits above every object, tape included) would show a connector
        // through a strip laid over it until the slot was rebuilt.
        if drag == nil, let session {
            for page in session.pages {
                if let overlay = stack.objectsSlot(for: page.id)?.overlay, overlay.shapePreview != nil { overlay.shapePreview = nil }
            }
        }
        guard let sel = selection else { return layoutChrome() }
        guard let session, let i = session.index(of: sel.pageID) else { return clearSelection() }
        if !isCommitting && session.revision(of: session.pages[i].id) != sel.revision { return clearSelection() }
        showSelection()
    }

    func slotWillRecycle(_ id: PageID) {
        if editing?.pageID == id { endEditing() }
        if selection?.pageID == id || drag?.pageID == id {
            drag = nil
            selection = nil
            editingShapeID = nil
            actionBar.isHidden = true
        }
    }

    /// Scroll or zoom: keep the bars next to their page; editing ends when its page leaves the screen
    /// or the zoom changed (the text view is laid out at one scale).
    func layoutChrome() {
        if let e = editing, stack.objectsSlot(for: e.pageID) == nil || stack.bakedScale != e.scale { endEditing() }
        positionActionBar()
        positionFormatBar()
    }

    // MARK: Overlay input

    func overlay(_ overlay: SelectionOverlayView, pan state: UIGestureRecognizer.State, at p: CGPoint) {
        guard let pageID = overlay.pageID, mode == .lasso || mode == .shape else { return }
        guard !isBlocked else { return clearSelection() }
        switch state {
        case .began:
            mode == .shape ? shapePanBegan(pageID, overlay, p) : panBegan(pageID, overlay, p)
        case .changed: panChanged(overlay, p)
        case .ended: panEnded(overlay, p, cancelled: false)
        case .cancelled, .failed: panEnded(overlay, p, cancelled: true)
        default: break
        }
    }

    private func panBegan(_ pageID: PageID, _ overlay: SelectionOverlayView, _ p: CGPoint) {
        // A held selection takes only drags on itself; it never starts a lasso.
        // The whole box here, not the image band: the Pencil only gets here through hit testing,
        // which applies the band; a finger comes through the stack's finger pan (`fingerTakes`).
        if holdsTemporarySelection,
           !(selection.map { $0.pageID == pageID && (overlay.grab(at: p) != nil || contains($0, p)) } ?? false) { return }
        endEditing()
        if let sel = selection, sel.pageID == pageID, let box = cropBox {
            if let kind = cropGrab(overlay, p) { drag = Drag(kind: kind, pageID: pageID, start: p) }
            else if !box.contains(p) { finishCrop() }
            return
        }
        // A locked selection has no handles and does not move: a drag starts a new lasso.
        if let sel = selection, sel.pageID == pageID, !isSelectionLocked(sel) {
            dragKeepsAspect = holdsTurnedInkFill(sel)
            switch overlay.grab(at: p) {
            case .corner(let corner)?:
                // A shape's corners resize it freely (its edge handles already do one axis);
                // ink, images and mixed selections keep their proportions.
                drag = Drag(kind: .resize(corner, sel.bounds, minScale: contentMinScale(sel),
                                          free: handles(for: sel) == .object(edges: true) && !dragKeepsAspect),
                            pageID: pageID, start: p)
                lift()
                return
            case .edge(let edge)?:
                if sel.presentation == .text {
                    drag = Drag(kind: .textWidth(edge, sel.bounds), pageID: pageID, start: p)
                } else {
                    drag = Drag(kind: .edge(edge, sel.bounds), pageID: pageID, start: p)
                    lift()
                }
                return
            case .rotate?:
                drag = Drag(kind: .rotate(center: CGPoint(x: sel.bounds.midX, y: sel.bounds.midY)), pageID: pageID, start: p)
                lift()
                return
            case .vertex(let i)?:
                drag = Drag(kind: .vertex(i), pageID: pageID, start: p)
                return
            case nil:
                break
            }
            if contains(sel, p) {
                drag = Drag(kind: .move, pageID: pageID, start: p)
                lift()
                return
            }
        }
        clearSelection()
        drag = Drag(kind: .lasso(start: p, points: [p]), pageID: pageID, start: p)
        overlay.lasso = [p]
    }

    private func panChanged(_ overlay: SelectionOverlayView, _ p: CGPoint) {
        guard var d = drag else { return }
        let flags = overlay.modifierFlags
        switch d.kind {
        case .lasso(let start, var points):
            if options.mode == .rectangular {
                points = LassoPolygon.rectangle(CGRect(x: start.x, y: start.y, width: p.x - start.x,
                                                       height: p.y - start.y)).points
                overlay.lasso = points + [points[0]]
            } else {
                let min = 2 / max(overlay.scale, 0.01)
                if let last = points.last, hypot(p.x - last.x, p.y - last.y) >= min { points.append(p) }
                overlay.lasso = points
            }
            d.kind = .lasso(start: start, points: points)
        case .move:
            d.transform = CGAffineTransform(translationX: p.x - d.start.x, y: p.y - d.start.y)
            d.transform = snapped(d.transform, overlay)
            preview(d.transform)
        case .resize(let corner, let bounds, _, let free) where free && !flags.contains(.shift):
            d.transform = SelectionTransform.resizeFree(bounds, corner: corner, to: p, fromCenter: flags.contains(.alternate))
            preview(d.transform)
        case .resize(let corner, let bounds, let minScale, _):
            if flags.contains(.alternate) {
                d.transform = SelectionTransform.resizeFromCenter(bounds, corner: corner, to: p, minScale: minScale)
            } else {
                let r = SelectionTransform.resize(bounds, corner: corner, to: p, minScale: minScale)
                d.transform = SelectionTransform.scale(r.scale, about: r.anchor)
            }
            preview(d.transform)
        case .edge(let edge, let bounds):
            d.transform = SelectionTransform.resize(bounds, edge: edge, to: p,
                                                    proportional: flags.contains(.shift) || dragKeepsAspect,
                                                    fromCenter: flags.contains(.alternate))
            preview(d.transform)
        case .rotate(let center):
            d.transform = SelectionTransform.rotate(SelectionTransform.rotation(about: center, from: d.start, to: p), about: center)
            preview(d.transform)
        case .textWidth(let edge, let bounds):
            d.transform = SelectionTransform.resize(bounds, edge: edge, to: p, minSide: 24)
            previewTextWidth(d.transform)
        case .vertex(let i):
            previewVertex(i, to: p)
        case .drawShape:
            shapePanChanged(&d, overlay, p)
        case .crop(let corner, let edge, let start):
            cropBox = cropped(start, corner: corner, edge: edge, to: p)
            showCrop()
        }
        drag = d
    }

    private func panEnded(_ overlay: SelectionOverlayView, _ p: CGPoint, cancelled: Bool) {
        guard let d = drag else { return }
        drag = nil
        overlay.guides = []
        switch d.kind {
        case .crop:
            showCrop()
        case .lasso(_, let points):
            overlay.lasso = nil
            guard !cancelled else { return }
            // An overshoot past the start is cut where it crosses, and the outline closes
            // with a straight line instead of hooks (`lassoOutline`).
            let polygon = options.mode == .rectangular ? LassoPolygon(points: points)
                : LassoPolygon(points: LassoGeometry.trimmedLoop(LassoGeometry.simplify(points, minDistance: 2 / max(overlay.scale, 0.01))))
            select(in: polygon, pageID: d.pageID,
                   outline: options.mode == .rectangular ? polygon.points : LassoGeometry.smoothedOpen(polygon.points))
        case .move:
            finishDrag(d.transform, actionName: "Move", cancelled: cancelled)
        case .resize, .edge:
            finishDrag(d.transform, actionName: "Resize", cancelled: cancelled)
        case .rotate:
            finishDrag(d.transform, actionName: "Rotate", cancelled: cancelled)
        case .textWidth:
            finishTextWidth(d.transform, cancelled: cancelled)
        case .vertex(let i):
            finishVertex(i, to: p, cancelled: cancelled)
        case .drawShape(let start, let samples):
            finishShape(overlay, start: start, end: p, samples: samples, pageID: d.pageID, cancelled: cancelled)
        }
    }

    /// A moved selection's box snaps to other objects' edges and centres and to the page's
    /// centre within 6 screen points; the guides show while it is held.
    func snapped(_ t: CGAffineTransform, _ overlay: SelectionOverlayView) -> CGAffineTransform {
        var t = t
        if let gridSnap, let sel = selection { t = gridSnap(sel.bounds, t) }
        guard alignObjectsOverride?() ?? alignObjects, let sel = selection, let session, let i = session.index(of: sel.pageID) else {
            overlay.guides = []
            return t
        }
        let page = session.pages[i]
        let others = page.objects.map { o in
            PageObjectEditing.lassoObjects(o, includeLocked: true).filter { !sel.objectIDs.contains($0.id) }
                .map { LassoGeometry.bounds(of: $0.frame, rotation: $0.rotation) }
        } ?? []
        let moved = sel.bounds.applying(t)
        let r = AlignmentGuides.snap(moved, to: others, page: CGSize(width: page.size.w, height: page.size.h),
                                     tolerance: 6 / max(stack.bakedScale, 0.1))
        overlay.guides = r.guides
        return t.concatenating(CGAffineTransform(translationX: r.offset.dx, y: r.offset.dy))
    }

    func overlay(_ overlay: SelectionOverlayView, tapAt p: CGPoint) {
        guard !isBlocked, let pageID = overlay.pageID, let session, let i = session.index(of: pageID) else { return }
        let page = session.pages[i]
        switch mode {
        case .off:
            return
        case .shape:
            return
        case .sticky:
            placeStickyNote(at: p, page: page)
        case .text:
            if editing != nil {
                // A tap outside the box being edited ends it; the next tap makes a new box.
                endEditing()
                return
            }
            if let objects = page.objects,
               let id = LassoGeometry.hitObject(at: p, in: PageObjectEditing.lassoObjects(objects).filter { $0.kind == .text }),
               case .text(let t)? = PageObjectEditing.item(id, in: objects) {
                // Like a new box: the unpinned Text tool hands over to the Lasso.
                if !textDefaults.pinned { textToolFinished() }
                beginEditing(t, pageID: page.id, isNew: false)
            } else {
                createTextBox(at: p, page: page)
            }
        case .lasso:
            endEditing()
            if cropBox != nil { return finishCrop() }
            if let sel = selection, sel.pageID == pageID, contains(sel, p) {
                // A tap on a selected text box or sticky note starts typing in it.
                if (sel.presentation == .text || sel.presentation == .sticky), !isSelectionLocked(sel),
                   let id = sel.objectIDs.first, let objects = page.objects,
                   case .text(let t)? = PageObjectEditing.item(id, in: objects) {
                    if t.sticky?.collapsed == true { return setCollapsed(false) }
                    clearSelection()
                    beginEditing(t, pageID: page.id, isNew: false)
                }
                if sel.presentation == .shape {
                    // A tap on a shape in point editing ends it; otherwise the edit menu.
                    if editingShapeID != nil { editingShapeID = nil; showSelection() } else { showShapeEditMenu() }
                }
                return
            }
            clearSelection()
            // With the Lasso a tap selects a linked box like any other (it opened
            // Safari at once); Open Link is in the box's More menu.
            selectObject(at: p, page: page, session: session)
        }
    }

    /// Selects the topmost object under `p` (a tap), if the lasso filter includes its kind.
    @discardableResult
    func selectObject(at p: CGPoint, page: EditorPage, session: any ObjectsDocument) -> Bool {
        guard let (page, id, kind) = objectHit(at: p, pageID: page.id) else { return false }
        setSelection(singleSelection(id, kind: kind, page: page, session: session))
        return true
    }

    /// The topmost selectable object under `p`: shapes by their outline and fill, others by frame.
    func objectHit(at p: CGPoint, pageID: PageID) -> (EditorPage, String, LassoObject.Kind)? {
        guard let session, let i = session.index(of: pageID), let objects = session.pages[i].objects else { return nil }
        let page = session.pages[i]
        // Locked objects too: a tap shows them with their outline and lock.
        // Not tape: a finger tap on a strip reveals it (TapeController); the lasso loop selects tape.
        let candidates = PageObjectEditing.lassoObjects(objects, includeLocked: true)
            .filter { $0.kind != .tape && options.filter.includes($0.kind) }
        for o in candidates.reversed() {
            if o.kind == .shape || o.kind == .arrow {
                guard case .shape(let s)? = PageObjectEditing.item(o.id, in: objects),
                      ShapeGeometry.hit(s, at: p, tolerance: 8 / max(stack.bakedScale, 0.1)) else { continue }
                return (page, o.id, o.kind)
            }
            if LassoGeometry.hitObject(at: p, in: [o]) != nil { return (page, o.id, o.kind) }
        }
        return nil
    }

    func singleSelection(_ id: String, kind: LassoObject.Kind, page: EditorPage, session: any ObjectsDocument) -> Selection {
        if selectsGroups, let objects = page.objects, let group = groupMembers(of: id, in: objects), group.count > 1 {
            return Selection(pageID: page.id, strokes: [], objectIDs: group, outline: nil,
                             bounds: objectsBounds(group, objects) ?? .zero, transformMode: true,
                             revision: session.revision(of: page.id))
        }
        // A note under the ink is selected with the handwriting inside it.
        let strokes = kind == .sticky ? noteInk(id, page: page) : []
        let bounds = page.objects.flatMap { objectsBounds([id], $0) } ?? .zero
        let single: Presentation = switch kind {
        case .text: .text
        case .shape, .arrow: .shape
        case .image, .tape, .link: .image
        case .sticky: .sticky
        }
        return Selection(pageID: page.id, strokes: strokes, objectIDs: [id], outline: nil, bounds: bounds,
                         transformMode: true, revision: session.revision(of: page.id), single: single)
    }

    /// The unlocked objects sharing `id`'s `groupId`, back to front (nil when it has none).
    func groupMembers(of id: String, in objects: PageObjects) -> [String]? {
        guard let item = PageObjectEditing.item(id, in: objects), let gid = PageObjectEditing.header(of: item)?.groupId else { return nil }
        return PageObjectEditing.drawable(objects).map(\.item).filter {
            guard let h = PageObjectEditing.header(of: $0) else { return false }
            return h.groupId == gid && !h.locked
        }.map(\.id)
    }

    /// Selects `ids` as one Transform selection (a template just added, imported images), in lasso
    /// mode for as long as the selection lasts when another tool is current.
    func selectObjects(_ ids: [String], pageID: PageID) {
        guard !isBlocked, !isSuspended, !ids.isEmpty, let session, let i = session.index(of: pageID),
              let objects = session.pages[i].objects, let bounds = objectsBounds(ids, objects) else { return }
        if mode != .lasso {
            setMode(.lasso)
            temporaryLasso = lastTool != .lasso
        }
        setSelection(Selection(pageID: pageID, strokes: [], objectIDs: ids, outline: nil, bounds: bounds,
                               transformMode: true, revision: session.revision(of: pageID)))
    }

    func overlay(_ overlay: SelectionOverlayView, doubleTapAt p: CGPoint) {
        guard !isBlocked, mode != .off, mode != .shape, let pageID = overlay.pageID, let session,
              let i = session.index(of: pageID), let objects = session.pages[i].objects else { return }
        // A double tap on a sticky note collapses it or opens it again.
        if let id = LassoGeometry.hitObject(at: p, in: PageObjectEditing.lassoObjects(objects).filter { $0.kind == .sticky }),
           case .text(let note)? = PageObjectEditing.item(id, in: objects) {
            setSelection(singleSelection(id, kind: .sticky, page: session.pages[i], session: session))
            return setCollapsed(note.sticky?.collapsed != true)
        }
        let texts = PageObjectEditing.lassoObjects(objects).filter { $0.kind == .text }
        guard let id = LassoGeometry.hitObject(at: p, in: texts),
              case .text(let t)? = PageObjectEditing.item(id, in: objects) else { return }
        clearSelection()
        beginEditing(t, pageID: session.pages[i].id, isNew: false)
    }

    // MARK: Tap an object with any tool

    /// A finger tap on an object selects it whatever the tool (Object Selection), when
    /// the finger does not draw (otherwise the tap is a dot of ink; with the Object Selection setting
    /// on, a dot on an image or a text box selects it, `objectSelectionTap`). The selection then works as with
    /// the lasso until it is cleared, and the tool stays what it was.
    func installObjectTap() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(objectTapped(_:)))
        tap.cancelsTouchesInView = false
        tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        stack.addGestureRecognizer(tap)
        objectTap = tap
        let observer = SelectionPutDownObserver()
        observer.writes = { [weak self] touch in
            guard let self else { return false }
            return touch.type == .pencil || (touch.type == .direct && stack.fingerDraws)
        }
        observer.onBegan = { [weak self, weak observer] p in
            guard let self, let view = observer?.view else { return }
            writingTouchBegan(at: p, in: view)
        }
        stack.addGestureRecognizer(observer)
        putDown = observer
    }

    @objc func objectTapped(_ g: UITapGestureRecognizer) {
        #if targetEnvironment(macCatalyst)
        return
        #else
        guard !isBlocked, !isSuspended, let session else { return }
        guard let (pageID, p) = page(at: g.location(in: stack), in: stack) else {
            // A tap on the dark canvas beside or between the pages ends typing and clears the
            // selection, as a tap on the page does.
            if editing != nil { endEditing() }
            if selection != nil { clearSelection() }
            return
        }
        // Typing in a box opened from a selection made with another tool (the overlays are off,
        // so the lasso's own tap does not see this): a tap off the box ends typing, as the lasso's does.
        if mode == .off, let e = editing {
            if !e.textView.bounds.contains(g.location(in: e.textView)) { endEditing() }
            return
        }
        // A tap off a held selection (Pencil Only: a finger tap) puts it down, as the lasso's own tap
        // does, and may select what it hit instead.
        if holdsTemporarySelection, let sel = selection {
            // A tap anywhere in its box keeps it (also inside a selected image, where a stroke writes).
            if sel.pageID == pageID, let overlay = stack.objectsSlot(for: pageID)?.overlay,
               overlay.grab(at: p) != nil || contains(sel, p) { return }
            clearSelection()
        }
        guard mode == .off else { return }
        // A finger tap on a link area follows it (with the lasso it selects it instead).
        if !stack.fingerDraws, followLinkArea(at: p, pageID: pageID) { return }
        guard !stack.fingerDraws, let (page, id, kind) = objectHit(at: p, pageID: pageID) else { return }
        temporaryLasso = true
        setMode(.lasso)
        setSelection(singleSelection(id, kind: kind, page: page, session: session))
        #endif
    }

    // MARK: Selecting

    func contains(_ sel: Selection, _ p: CGPoint) -> Bool {
        if sel.bounds.insetBy(dx: -8, dy: -8).contains(p) { return true }
        if let outline = sel.outline { return LassoPolygon(points: outline).containsExact(p) }
        return false
    }

    /// The lasso hit test runs off the main thread: the drawing and objects are values,
    /// so the task works on a snapshot; a page that changed meanwhile drops the result.
    private func select(in polygon: LassoPolygon, pageID: PageID, outline: [CGPoint]) {
        guard polygon.isUsable, let session, let i = session.index(of: pageID) else { return }
        let page = session.pages[i]
        let strokes = ink(of: page)?.strokes ?? []
        let objects = page.objects.map { PageObjectEditing.lassoObjects($0) } ?? []
        let filter = options.filter
        let revision = session.revision(of: page.id)
        selectTask?.cancel()
        let started = ContinuousClock.now
        selectTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                LassoGeometry.select(strokeCount: strokes.count, strokeBounds: { SelectionInk.visibleBounds(strokes[$0]) },
                                     strokeSamples: { SelectionInk.lassoSamples(of: strokes[$0]) },
                                     strokeRadius: { SelectionInk.inkRadius(of: strokes[$0]) },
                                     objects: objects, polygon: polygon, filter: filter)
            }.value
            guard let self, !Task.isCancelled, let session = self.session, session.revision(of: pageID) == revision,
                  let j = session.index(of: pageID) else { return }
            Self.lastLassoMilliseconds = Self.ms(ContinuousClock.now - started)
            #if DEBUG
            NSLog("[NibPerf] lasso %.1f ms off main (%d strokes, %d selected)", Self.lastLassoMilliseconds,
                  strokes.count, result.strokes.count)
            #endif
            guard !result.strokes.isEmpty || !result.objects.isEmpty else { return }
            let bounds = selectionBounds(strokes: result.strokes, objectIDs: result.objects, page: session.pages[j])
            setSelection(Selection(pageID: pageID, strokes: result.strokes, objectIDs: result.objects,
                                   outline: outline, bounds: bounds, transformMode: false, revision: revision))
        }
    }

    /// The last lasso hit test, wall clock from the lasso's end to the result (DEBUG status).
    static var lastLassoMilliseconds: Double = 0
    static func ms(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    func objectsBounds(_ ids: [String], _ objects: PageObjects) -> CGRect? {
        var r: CGRect?
        for item in PageObjectEditing.items(ids, in: objects) {
            guard let h = PageObjectEditing.header(of: item) else { continue }
            let b = LassoGeometry.bounds(of: PageObjectEditing.hitFrame(of: item), rotation: h.rotation)
            r = r.map { $0.union(b) } ?? b
        }
        return r
    }

    /// The ink of `page`, which must be the page as the session holds it now (a selection's indices, bounds and
    /// commits are made against it). A notebook page holds the model itself. A board's page holds the tagged
    /// PencilKit form; its conversion is kept per board revision and always made from the board as
    /// the session holds it now, never from the page value passed in, so an older copy of the page (a pasteboard
    /// image drawn later) cannot be kept as the board's current ink.
    func ink(of page: EditorPage) -> NibDrawing? {
        guard let session, session is BoardObjectsDocument else { return page.ink }
        guard let i = session.index(of: page.id) else { return page.ink }
        let doc = ObjectIdentifier(session), revision = session.revision(of: page.id)
        if let b = boardInk, b.doc == doc, b.page == page.id, b.revision == revision { return b.ink }
        guard let d = session.pages[i].ink else { return nil }
        boardInk = (doc, page.id, revision, d)
        return d
    }

    /// The ink of the page `sel` is on.
    func ink(_ sel: Selection) -> NibDrawing? {
        guard let session, let i = session.index(of: sel.pageID) else { return nil }
        return ink(of: session.pages[i])
    }

    func selectionBounds(strokes: IndexSet, objectIDs: [String], page: EditorPage) -> CGRect {
        var r: CGRect?
        if !strokes.isEmpty, let d = ink(of: page) {
            for i in strokes where d.strokes.indices.contains(i) {
                let b = SelectionInk.visibleBounds(d.strokes[i])
                r = r.map { $0.union(b) } ?? b
            }
        }
        if let o = page.objects, let b = objectsBounds(objectIDs, o) { r = r.map { $0.union(b) } ?? b }
        return r ?? .zero
    }

    func setSelection(_ sel: Selection) {
        let sel = wholeInkShapes(sel)
        if let old = selection, old.pageID != sel.pageID { stack.objectsSlot(for: old.pageID)?.overlay.reset() }
        if sel.objectIDs.first != editingShapeID || sel.objectIDs.count != 1 { editingShapeID = nil }
        selection = sel
        showSelection()
    }

    /// A shape snapped from ink with Fill Color is an ink outline plus a fill object (`InkFills`); a tap on
    /// it selected the fill alone, and a lasso could catch one without the other. Every selection takes
    /// whole ink shapes. A fill tapped alone keeps its shape presentation (the shape bar: Shape Style,
    /// Lock Shape, Edit Text) while it carries its outline: moves, resizes and rotations take both, and the
    /// shape bar's Color recolours the ink outline with the fill (one shape).
    func wholeInkShapes(_ sel: Selection) -> Selection {
        guard let session, let i = session.index(of: sel.pageID) else { return sel }
        let page = session.pages[i]
        let fills = InkFills.fills(in: page.objects)
        guard !fills.isEmpty, let d = ink(of: page) else { return sel }
        let whole = InkFills.wholeShapes(strokes: sel.strokes, objectIDs: sel.objectIDs, fills: fills,
                                         in: Self.fillRuleStrokes(d, fills: fills))
        guard whole.strokes != sel.strokes || whole.objectIDs != sel.objectIDs else { return sel }
        var out = sel
        out.strokes = whole.strokes
        out.objectIDs = whole.objectIDs
        out.bounds = selectionBounds(strokes: whole.strokes, objectIDs: whole.objectIDs, page: page)
        return out
    }

    /// The filled ink shapes in `sel`, each its fill id and its outline strokes (`InkFills.units`).
    func inkShapeUnits(_ sel: Selection) -> [(id: String, strokes: IndexSet)] {
        guard let session, let i = session.index(of: sel.pageID) else { return [] }
        let fills = InkFills.fills(in: session.pages[i].objects)
        guard !fills.isEmpty, let d = ink(of: session.pages[i]) else { return [] }
        return InkFills.units(strokes: sel.strokes, objectIDs: sel.objectIDs, fills: fills,
                              in: Self.fillRuleStrokes(d, fills: fills))
    }

    /// The selection holds a filled ink shape (its fill object): the shape bar's object-only controls are off.
    var selectionHasInkFill: Bool { selectedShapes().contains(where: InkFills.isInkFill) }

    /// The selection holds a filled ink shape turned off the page's axes (not a whole number of quarter turns).
    func holdsTurnedInkFill(_ sel: Selection) -> Bool {
        guard let session, let i = session.index(of: sel.pageID) else { return false }
        let ids = Set(sel.objectIDs)
        return InkFills.fills(in: session.pages[i].objects).contains {
            ids.contains($0.header.id) && abs(sin(2 * $0.header.rotation)) > 0.0001
        }
    }

    /// The selected strokes that are not the outline of a selected filled ink shape.
    func looseStrokes(_ sel: Selection) -> IndexSet {
        var out = sel.strokes
        for u in inkShapeUnits(sel) { out.subtract(u.strokes) }
        return out
    }

    // What the ink-fill rules see of strokes: `fillRuleStrokes(_:fills:)` in NibDrawingEditing.swift.

    /// What Copy and Duplicate take: a locked filled shape's outline too. Its selection let the outline go (so
    /// the locked bar shows), but a copy is the whole shape.
    func withLockedOutlines(_ sel: Selection) -> Selection {
        guard let session, let i = session.index(of: sel.pageID) else { return sel }
        let ids = Set(sel.objectIDs)
        let locked = InkFills.fills(in: session.pages[i].objects).filter {
            $0.header.locked && ids.contains($0.header.id) && InkFills.outlineDate($0) != nil
        }
        guard !locked.isEmpty, let d = ink(of: session.pages[i]) else { return sel }
        let strokes = Self.fillRuleStrokes(d, fills: locked)
        var out = sel
        for f in locked { out.strokes.formUnion(IndexSet(InkFills.outline(of: f, in: strokes))) }
        return out
    }

    func clearSelection() {
        if let d = drag {
            // A move or resize in progress: put the model's page back on screen.
            switch d.kind {
            case .lasso, .drawShape: break
            default: if let i = session?.index(of: d.pageID) { stack.reloadPage(i) }
            }
        }
        drag = nil
        editingShapeID = nil
        if let sel = selection { stack.objectsSlot(for: sel.pageID)?.overlay.reset() }
        // The shape's Add Link menu goes with the shape (the long-press menu has no selection).
        if selection?.presentation == .shape { editMenu?.dismissMenu() }
        selection = nil
        actionBar.isHidden = true
        styleBar.isHidden = true
        if !shapeSubBar.isHidden, mode != .shape { updateSubBars() }
        if temporaryLasso {
            // A tap selection made with another tool: back to that tool's mode.
            temporaryLasso = false
            if mode == .lasso, lastTool != .lasso { setMode(restingMode) }
        }
    }

    var hasSelection: Bool { selection != nil }

    func showSelection() {
        guard let sel = selection, let overlay = stack.objectsSlot(for: sel.pageID)?.overlay else {
            actionBar.isHidden = true
            return
        }
        overlay.holdsSelection = holdsTemporarySelection
        overlay.previewTransform = .identity
        overlay.outline = sel.outline
        if sel.presentation == .sticky {
            let r = overlay.convert(overlay.view(sel.bounds), to: hostView)
            overlay.stickyRotateAbove = r.maxY + SelectionOverlayView.rotateGap(.sticky) + 30 > hostView.bounds.maxY - keyboardOverlap
        }
        overlay.selectionBounds = sel.bounds
        let h = handles(for: sel)
        overlay.objectRotateAbove = (h == .transform || h == .object(edges: true) || h == .object(edges: false))
            && overlay.rotateHandleLeavesPage(sel.bounds, handles: h)
        overlay.handles = h
        updateActionBar()
        positionActionBar()
        if shapeSelectionShowsTools || !shapeSubBar.isHidden { updateSubBars() }
    }

    func handles(for sel: Selection) -> SelectionOverlayView.Handles {
        if let id = editingShapeID, sel.objectIDs == [id], let pts = shapeVertices(id, sel.pageID) { return .vertices(pts) }
        if cropBox != nil { return .transform }
        if isSelectionLocked(sel) { return .locked }
        if sel.presentation == .sticky, selectedItems().contains(where: { if case .text(let t) = $0 { t.sticky?.collapsed == true } else { false } }) {
            return .locked
        }
        // A connector shows a handle on each end, not a box with 8 handles and
        // a rotate handle; dragging an end re-attaches it (`finishVertex`).
        if sel.presentation == .shape, sel.strokes.isEmpty, sel.objectIDs.count == 1, let id = sel.objectIDs.first,
           selectedShapes().first?.route != nil, let ends = shapeVertices(id, sel.pageID), ends.count == 2 {
            return .vertices(ends)
        }
        switch sel.presentation {
        case .lasso: return .none
        case .transform: return .transform
        case .text: return .textBox
        case .shape: return .object(edges: true)
        case .image: return .object(edges: false)
        case .sticky: return .sticky
        }
    }

    /// Every selected object is locked (and nothing else is selected): no handles, no moving.
    func isSelectionLocked(_ sel: Selection) -> Bool {
        guard sel.strokes.isEmpty || sel.single == .sticky, !sel.objectIDs.isEmpty else { return false }
        let items = selectedItems()
        return !items.isEmpty && items.allSatisfy { PageObjectEditing.header(of: $0)?.locked == true }
    }

    func positionActionBar() {
        // Edit Shape shows the shape's points and no bar.
        guard !isBlocked, let sel = selection, drag == nil, editingShapeID == nil, let slot = stack.objectsSlot(for: sel.pageID) else {
            actionBar.isHidden = true
            styleBar.isHidden = true
            return
        }
        // Clear of the dashed lasso outline too, not only of the selected ink and objects.
        var area = sel.bounds
        if let outline = sel.outline, let first = outline.first {
            area = outline.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
                .union(area)
        }
        // A connector's bar also clears the shapes its ends are attached to (it sat on
        // the top border of the rectangle a new connector started from).
        if sel.presentation == .shape, sel.objectIDs.count == 1, let connector = selectedShapes().first,
           connector.route != nil, let session, let i = session.index(of: sel.pageID), let objects = session.pages[i].objects {
            let attached = [connector.start?.objectId, connector.end?.objectId].compactMap { $0 }
            if !attached.isEmpty, let ends = objectsBounds(attached, objects) { area = area.union(ends) }
        }
        var r = slot.overlay.convert(slot.overlay.view(area), to: hostView)
        let below = handles(for: sel)
        // Below the rotate handle when there is one; text and shapes put it above.
        let stickyRotateBelow = below == .sticky && !slot.overlay.stickyRotateAbove
        // The handle flipped above the box near the page's bottom edge.
        let objectRotateAbove = slot.overlay.objectRotateAbove
            && (below == .transform || below == .object(edges: true) || below == .object(edges: false))
        let rotateReach = SelectionOverlayView.rotateGap(below) + SelectionOverlayView.rotateSize / 2
        if objectRotateAbove {
            r.origin.y -= rotateReach
            r.size.height += rotateReach
        } else if below == .transform || below == .object(edges: false) || stickyRotateBelow {
            r.size.height += rotateReach
        }
        let size = actionBar.fittedSize(in: hostView)
        // A placed group (a template) has its bar over the
        // selection, inside its top edge when there is no room above, never docked at the screen's bottom.
        let group = isOneGroup(sel)
        let above = sel.presentation == .text || sel.presentation == .shape || sel.presentation == .sticky || below == .locked
            || group
        // Gaps between the bar and the object: text 14.5 pt, shape 40 pt (room for the top edge dot),
        // sticky note 72 pt (the rotate handle sits between).
        let gap: CGFloat = switch sel.presentation {
        case .shape: objectRotateAbove ? 16 : 40
        case .sticky: below == .sticky ? (stickyRotateBelow ? 40 : 72) : 16
        case .text: 14.5
        default: 16
        }
        var y = above ? r.minY - gap - size.height : r.maxY + 16
        if !above, y + size.height > hostView.bounds.maxY - 12 { y = r.minY - 16 - size.height }
        if above, y < hostView.safeAreaInsets.top + 100 {
            y = group ? max(r.minY, hostView.safeAreaInsets.top + 100) : r.maxY + 16 + (sel.presentation == .shape ? 90 : 0)
        }
        y = min(max(y, hostView.safeAreaInsets.top + 100), hostView.bounds.maxY - size.height - 12)
        // Inside the page column when the bar fits there, always inside the screen.
        let page = slot.convert(slot.bounds, to: hostView).intersection(hostView.bounds.insetBy(dx: 12, dy: 0))
        let column = page.width >= size.width + 16 ? page.insetBy(dx: 8, dy: 0) : hostView.bounds.insetBy(dx: 12, dy: 0)
        var x = r.midX - size.width / 2
        x = min(max(x, column.minX), column.maxX - size.width)
        actionBar.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
        actionBar.isHidden = false
        hostView.bringSubviewToFront(actionBar)
        positionStyleBar(over: actionBar)
    }

    /// The selection is exactly the members of one group (a template or another placement), no ink.
    func isOneGroup(_ sel: Selection) -> Bool {
        guard sel.strokes.isEmpty, sel.objectIDs.count > 1, let session, let i = session.index(of: sel.pageID),
              let objects = session.pages[i].objects,
              let members = groupMembers(of: sel.objectIDs[0], in: objects) else { return false }
        return Set(members) == Set(sel.objectIDs)
    }

    func toggleTransform() {
        guard var sel = selection else { return }
        sel.transformMode.toggle()
        if sel.single != nil { sel.single = nil }
        selection = sel
        showSelection()
    }

    func selectedItems() -> [PageItem] {
        guard let sel = selection, let session, let i = session.index(of: sel.pageID),
              let o = session.pages[i].objects else { return [] }
        return PageObjectEditing.items(sel.objectIDs, in: o)
    }

    // MARK: Move, resize, rotate

    /// The lifted Nib Ink highlighter strokes of the drag in progress and the page's others.
    private var liftedHighlights: (page: PageID, rest: [EngineStroke], lifted: [EngineStroke])?

    /// Lift the selected ink off the canvas into the overlay (rendered once), so a drag only moves
    /// layers (spec 2.5).
    func lift() {
        guard let sel = selection, let session, let i = session.index(of: sel.pageID),
              let slot = stack.objectsSlot(for: sel.pageID) else { return }
        actionBar.isHidden = true
        styleBar.isHidden = true
        guard !sel.strokes.isEmpty, let pageInk = ink(of: session.pages[i]) else { return }
        var restInk = pageInk
        restInk.remove(sel.strokes)
        let rest = restInk.strokes
        let lifted = pageInk.subset(sel.strokes).strokes
        stack.previewInk(restInk, without: sel.strokes, for: sel.pageID)
        // Nib Ink highlighter strokes stay in the page's highlighter layer while they move, which
        // multiplies them with the page as once placed. In the overlay's image they drew their swatch at half
        // opacity over the ink under them, and Core Animation ignored a multiply filter there (simulator, four
        // ways).
        let marks = { (strokes: [EngineStroke]) in strokes.filter { $0.tool == .highlighter } }
        let liftedMarks = marks(lifted)
        let moving = liftedMarks.isEmpty ? lifted : lifted.filter { $0.tool != .highlighter }
        if liftedMarks.isEmpty {
            liftedHighlights = nil
        } else {
            liftedHighlights = (sel.pageID, marks(rest), liftedMarks)
            stack.previewHighlights(marks(rest) + liftedMarks, for: sel.pageID)
        }
        let rect = lifted.reduce(CGRect.null) { $0.union($1.bounds) }.insetBy(dx: -2, dy: -2)
        let screen = hostView.window?.screen.scale ?? 2
        // Nib Ink strokes move on an engine surface in the overlay (same pieces, same shader).
        // The surface draws the lifted strokes' whole box
        // (drawing only the part on screen cut off a long stroke dragged into view)
        // and nothing more (a window-sized surface held about 48 MB of drawables). A box larger
        // than two screens of pixels (a big selection at a high zoom) goes in the image instead.
        let ledgerPage = slot.engineLiftLedgerPage
        let inkBox = moving.reduce(CGRect.null) { $0.union($1.bounds) }.insetBy(dx: -4, dy: -4)
        let px = (stack.bakedScale * screen) * (stack.bakedScale * screen)
        let screenPixels = (hostView.window?.bounds.width ?? 1194) * (hostView.window?.bounds.height ?? 834) * screen * screen
        let engineLift = !moving.isEmpty && ledgerPage != nil && InkSurfaceView.isSupported
            && !inkBox.isNull && inkBox.width * inkBox.height * px <= 2 * screenPixels
            // Each side also fits a Metal texture (16384 px, InkSurfaceView.makeCamera): a long narrow box passes
            // the area rule but the surface would not draw it, and the lifted ink would vanish during the drag.
            && ceil(max(inkBox.width, inkBox.height) * stack.bakedScale * screen) + 2 <= 16384
        let image = engineLift || moving.isEmpty ? nil
            : SelectionInk.image(of: moving, rect: rect, scale: min(stack.bakedScale * screen, 8))
        slot.overlay.setLifted(image, rect: rect)
        if engineLift { slot.overlay.setLiftedInk(moving, visible: inkBox, ledgerPage: ledgerPage ?? 0) }
    }

    /// The smallest resize scale that keeps the selection's text and strokes visible.
    func contentMinScale(_ sel: Selection) -> CGFloat {
        var sizes: [Double] = []
        for case .text(let t) in selectedItems() {
            sizes.append(t.style.size)
            sizes += t.runs.compactMap(\.size)
        }
        let widths = selectedInk(sel).strokes.map { CGFloat(SelectionInk.widestLine(of: $0)) }
        return SelectionTransform.minimumScale(textSizes: sizes, strokeWidths: widths)
    }

    func preview(_ t: CGAffineTransform) {
        guard let sel = selection, let session, let i = session.index(of: sel.pageID),
              let slot = stack.objectsSlot(for: sel.pageID) else { return }
        slot.overlay.previewTransform = t
        if let h = liftedHighlights, h.page == sel.pageID {
            let moved = h.lifted.map { s -> EngineStroke in
                var m = s
                m.transform = s.transform.concatenating(t)
                return m
            }
            stack.previewHighlights(h.rest + moved, for: h.page)
        }
        if let objects = session.pages[i].objects, !sel.objectIDs.isEmpty {
            let items = PageObjectEditing.items(sel.objectIDs, in: objects)
            let ids = Set(sel.objectIDs)
            slot.objectsBelow.preview(ids, transform: t, scale: slot.objectsScale, items: items)
            slot.objectsAbove.preview(ids, transform: t, scale: slot.objectsScale, items: items)
        }
    }

    func finishDrag(_ t: CGAffineTransform, actionName: String, cancelled: Bool) {
        guard var sel = selection, let session, let i = session.index(of: sel.pageID) else { return }
        stack.objectsSlot(for: sel.pageID)?.overlay.setLifted(nil, rect: .zero)
        liftedHighlights = nil
        if cancelled || t.isIdentity {
            stack.reloadPage(i)
            showSelection()
            return
        }
        let page = session.pages[i]
        var drawing: NibDrawing?
        if !sel.strokes.isEmpty, let d = ink(of: page) {
            drawing = d.transformed(sel.strokes, using: t)
        }
        var objects: PageObjects?
        if !sel.objectIDs.isEmpty, var o = page.objects {
            let ids = Set(sel.objectIDs)
            let moved = PageObjectEditing.items(sel.objectIDs, in: o).map { item -> PageItem in
                // A connector moved without the object at an end comes loose there.
                guard case .shape(var s) = SelectionTransform.apply(t, to: item) else { return SelectionTransform.apply(t, to: item) }
                if let a = s.start, !ids.contains(a.objectId) { s.start = nil }
                if let a = s.end, !ids.contains(a.objectId) { s.end = nil }
                return .shape(s)
            }
            PageObjectEditing.replace(moved, in: &o)
            PageObjectEditing.replace(Connectors.follow(ids, in: o), in: &o)
            objects = o
        }
        guard commit(sel.pageID, ink: drawing, objects: objects, actionName: actionName),
              let j = session.index(of: sel.pageID) else {
            stack.reloadPage(i)
            return clearSelection()
        }
        sel.outline = sel.outline?.map { $0.applying(t) }
        sel.bounds = selectionBounds(strokes: sel.strokes, objectIDs: sel.objectIDs, page: session.pages[j])
        sel.revision = session.revision(of: sel.pageID)
        selection = sel
        showSelection()
    }

    /// Commits through the session without the change clearing our own selection.
    @discardableResult
    func commit(_ id: PageID, ink: NibDrawing?, objects: PageObjects?, actionName: String) -> Bool {
        guard let session else { return false }
        isCommitting = true
        defer { isCommitting = false }
        let ok = session.commitPage(id, ink: ink, objects: objects, actionName: actionName)
        if ok, var sel = selection, sel.pageID == id { sel.revision = session.revision(of: id); selection = sel }
        host.refresh()
        return ok
    }

    // MARK: Actions

    func cut() {
        copySelection()
        deleteSelection(actionName: "Cut")
    }

    func deleteSelection(actionName: String = "Delete") {
        guard !isBlocked, let sel = selection, let session, let i = session.index(of: sel.pageID) else { return }
        let page = session.pages[i]
        var drawing: NibDrawing?
        if !sel.strokes.isEmpty, var d = ink(of: page) {
            d.remove(sel.strokes)
            drawing = d
        }
        var objects: PageObjects?
        if !sel.objectIDs.isEmpty, var o = page.objects {
            // Locked objects stay.
            let unlocked = PageObjectEditing.items(sel.objectIDs, in: o).filter { PageObjectEditing.header(of: $0)?.locked != true }
            PageObjectEditing.remove(Set(unlocked.map(\.id)), from: &o)
            if o != page.objects { objects = o }
        }
        guard drawing != nil || objects != nil else { return }
        clearSelection()
        commit(page.id, ink: drawing, objects: objects, actionName: actionName)
    }

    func duplicate() {
        guard !isBlocked, let held = selection else { return }
        let sel = withLockedOutlines(held)
        let offset = CGVector(dx: 20, dy: 20)
        place(ink: selectedInk(sel), items: currentItems(sel), on: sel.pageID, offset: offset,
              actionName: "Duplicate", outline: sel.outline?.map { CGPoint(x: $0.x + 20, y: $0.y + 20) })
    }

    /// The selected strokes with their dates, in drawing order.
    func selectedInk(_ sel: Selection) -> NibDrawing {
        guard !sel.strokes.isEmpty, let d = ink(sel) else { return NibDrawing() }
        return d.subset(sel.strokes)
    }

    func currentItems(_ sel: Selection) -> [(item: PageItem, aboveInk: Bool)] {
        guard let session, let i = session.index(of: sel.pageID), let o = session.pages[i].objects else { return [] }
        let ids = Set(sel.objectIDs)
        return PageObjectEditing.drawable(o).filter { ids.contains($0.item.id) }
    }

    /// Adds copies of strokes and objects to a page (one undo step) and selects them.
    func place(ink strokes: NibDrawing, items: [(item: PageItem, aboveInk: Bool)], on pageID: PageID,
                       offset: CGVector, actionName: String, outline: [CGPoint]?) {
        guard let session, let i = session.index(of: pageID) else { return }
        let (strokes, items) = Self.redatingInkShapes(ink: strokes, items: items)
        let page = session.pages[i]
        let t = CGAffineTransform(translationX: offset.dx, y: offset.dy)
        var drawing: NibDrawing?
        var newStrokes = IndexSet()
        if !strokes.isEmpty, var d = ink(of: page), page.isWritable {
            // Every Nib Ink stroke can be saved on any page (the `.nibink` file has no content versions to refuse).
            let start = d.count
            d.append(contentsOf: strokes.transformed(using: t))
            newStrokes = IndexSet(start..<d.count)
            drawing = d
        }
        var objects: PageObjects?
        var newIDs: [String] = []
        if !items.isEmpty, var o = page.objects, page.objectsWritable {
            newIDs = (try? PageObjectEditing.paste(items, into: &o, offset: offset)) ?? []
            objects = o
        }
        guard drawing != nil || objects != nil else {
            host.showError("This page cannot be changed.")
            return
        }
        guard commit(page.id, ink: drawing, objects: objects, actionName: actionName),
              let j = session.index(of: page.id) else { return }
        let bounds = selectionBounds(strokes: newStrokes, objectIDs: newIDs, page: session.pages[j])
        setSelection(Selection(pageID: page.id, strokes: newStrokes, objectIDs: newIDs, outline: outline,
                               bounds: bounds, transformMode: outline == nil,
                               revision: session.revision(of: page.id)))
    }

    /// Copies of filled ink shapes get outline dates of their own (`InkFills.redated`): a copy placed near
    /// the original (Duplicate, paste) otherwise matched the original's outline and a move took both.
    static func redatingInkShapes(ink strokes: NibDrawing, items: [(item: PageItem, aboveInk: Bool)])
        -> (NibDrawing, [(item: PageItem, aboveInk: Bool)]) {
        var fills: [ShapeObject] = []
        var slots: [Int] = []
        for (k, entry) in items.enumerated() {
            if case .shape(let s) = entry.item, InkFills.isInkFill(s), InkFills.outlineDate(s) != nil {
                fills.append(s)
                slots.append(k)
            }
        }
        guard !fills.isEmpty else { return (strokes, items) }
        let dates = InkFills.redated(&fills, strokes: fillRuleStrokes(strokes), now: Date().timeIntervalSinceReferenceDate)
        var outItems = items
        for (n, k) in slots.enumerated() { outItems[k].item = .shape(fills[n]) }
        var outStrokes = strokes
        for (k, d) in dates where outStrokes.strokes.indices.contains(k) {
            outStrokes.replace(k, with: outStrokes.strokes[k], createdAt: Date(timeIntervalSinceReferenceDate: d))
        }
        return (outStrokes, outItems)
    }

    func reorder(toFront: Bool) {
        guard var sel = selection, let session, let i = session.index(of: sel.pageID) else { return }
        let page = session.pages[i]
        var drawing: NibDrawing?
        if !sel.strokes.isEmpty, let d = ink(of: page) {
            let picked = d.subset(sel.strokes)
            var rest = d
            rest.remove(sel.strokes)
            var out = toFront ? rest : picked
            out.append(contentsOf: toFront ? picked : rest)
            drawing = out
            sel.strokes = toFront ? IndexSet(rest.count..<(rest.count + picked.count)) : IndexSet(0..<picked.count)
        }
        var objects: PageObjects?
        if !sel.objectIDs.isEmpty, var o = page.objects {
            // A filled ink shape's fill stays under the ink (its outline comes to the front of the ink).
            let fills = Set(InkFills.fills(in: o).filter { InkFills.outlineDate($0) != nil }.map(\.header.id))
            if toFront { try? PageObjectEditing.bringToFront(Set(sel.objectIDs), in: &o, belowInk: fills) }
            else { try? PageObjectEditing.sendToBack(Set(sel.objectIDs), in: &o) }
            objects = o
        }
        selection = sel
        guard commit(page.id, ink: drawing, objects: objects,
                     actionName: toFront ? "Bring to Front" : "Send to Back") else { return clearSelection() }
        showSelection()
    }

    func recolor(_ rgba: RGBA) {
        guard let sel = selection, let session, let i = session.index(of: sel.pageID) else { return }
        let page = session.pages[i]
        var drawing: NibDrawing?
        if !sel.strokes.isEmpty, let d = ink(of: page) {
            drawing = Self.recolored(d, sel.strokes, to: rgba)
        }
        var objects: PageObjects?
        if !sel.objectIDs.isEmpty, var o = page.objects {
            PageObjectEditing.recolor(Set(sel.objectIDs), to: rgba, in: &o)
            if o != page.objects { objects = o }
        }
        guard drawing != nil || objects != nil else { return }
        commit(page.id, ink: drawing, objects: objects, actionName: "Color")
        showSelection()
    }

    /// `ink` with the strokes at `indices` (all of them when nil) in `rgba`, on the ink file's colour grid (as the file
    /// reads it back).
    static func recolored(_ ink: NibDrawing, _ indices: IndexSet? = nil, to rgba: RGBA) -> NibDrawing {
        guard let c = rgba.components else { return ink }
        let color = InkGrid.snapped(InkColor(r: c.red, g: c.green, b: c.blue, a: c.alpha))
        var out = ink
        for k in indices ?? IndexSet(ink.strokes.indices) where out.strokes.indices.contains(k) {
            var s = out.strokes[k]
            s.color = color
            out.replace(k, with: s)
        }
        return out
    }

    // MARK: Keyboard

    /// Escape ends editing or clears the selection; Delete deletes the selection. True when handled.
    func handleKey(_ key: UIKeyboardHIDUsage) -> Bool {
        switch key {
        case .keyboardEscape:
            if editing != nil { endEditing(); return true }
            if selection != nil { clearSelection(); return true }
            return false
        case .keyboardDeleteOrBackspace, .keyboardDeleteForward:
            guard editing == nil, selection != nil else { return false }
            deleteSelection()
            return true
        #if DEBUG
        case .keyboardF19 where EditorTestHooks.isEnabled:
            // Test hook (notebooks and boards, which have no `objects` debug command): another app asks for the
            // copied selection's image, as a paste would (it once ran with the page as it was at Copy).
            requestCopiedImage()
            return true
        #endif
        default:
            return false
        }
    }

    #if DEBUG
    /// The PNG of the last copied selection, loaded from the pasteboard as another app would (logged).
    func requestCopiedImage() {
        guard let p = UIPasteboard.general.itemProviders.first,
              p.hasItemConformingToTypeIdentifier(UTType.png.identifier) else { return NSLog("[NibTest] no copied image") }
        _ = p.loadDataRepresentation(forTypeIdentifier: UTType.png.identifier) { data, _ in
            NSLog("[NibTest] copied image %d bytes", data?.count ?? 0)
        }
    }
    #endif

    /// The arrow keys move the selection 1 pt, 10 pt with Shift. True when handled.
    func handleArrow(_ key: UIKeyboardHIDUsage, shift: Bool) -> Bool {
        guard editing == nil, let sel = selection, !isSelectionLocked(sel) else { return false }
        let step: CGFloat = shift ? 10 : 1
        let v: CGVector
        switch key {
        case .keyboardLeftArrow: v = CGVector(dx: -step, dy: 0)
        case .keyboardRightArrow: v = CGVector(dx: step, dy: 0)
        case .keyboardUpArrow: v = CGVector(dx: 0, dy: -step)
        case .keyboardDownArrow: v = CGVector(dx: 0, dy: step)
        default: return false
        }
        finishDrag(CGAffineTransform(translationX: v.dx, y: v.dy), actionName: "Move", cancelled: false)
        return true
    }

}

/// Sees where every touch in the editor begins (never recognises, never delays or cancels a touch)
/// and reports those that write, so a selection held for another tool goes before the stroke draws.
final class SelectionPutDownObserver: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var writes: ((UITouch) -> Bool)?
    var onBegan: ((CGPoint) -> Void)?

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
        name = "nib.selection.putDown"
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        // A touch that does not write (a finger with Pencil Only on) is ignored rather than failing
        // the observer, so a Pencil touch that follows in the same sequence still puts the selection down.
        let writing = touches.filter { writes?($0) == true }
        for t in touches.subtracting(writing) { ignore(t, for: event) }
        guard let t = writing.first, let view else { return }
        onBegan?(t.location(in: view))
        state = .failed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .possible { state = .failed }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .possible { state = .failed }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
