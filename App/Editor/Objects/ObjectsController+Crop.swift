import UIKit
import NibFormat
import NibEditing
import NibInk
import NibShapes
import NibStroke
import NibInkFile

/// Image crop (rectangle), Share Image and the Pen Gestures (Scribble to
/// Erase; Circle to Lasso).
extension ObjectsController {
    // MARK: Crop

    var selectedImage: ImageObject? {
        guard let sel = selection, sel.objectIDs.count == 1, sel.strokes.isEmpty,
              case .image(let im)? = selectedItems().first else { return nil }
        return im
    }

    /// Unrotated images crop with a rectangle (a turned one would need a turned crop box).
    var canCrop: Bool { selectedImage.map { $0.header.rotation == 0 && !$0.header.locked } ?? false }

    /// The whole image's frame on the page (the crop undone), page points.
    static func uncroppedFrame(_ im: ImageObject) -> CGRect {
        let f = CGRect(im.header.frame)
        guard let c = im.crop, c.w > 0, c.h > 0 else { return f }
        let w = f.width / c.w, h = f.height / c.h
        return CGRect(x: f.minX - c.x * w, y: f.minY - c.y * h, width: w, height: h)
    }

    func beginCrop() {
        guard canCrop, let im = selectedImage, let sel = selection, let slot = stack.objectsSlot(for: sel.pageID) else { return }
        cropBox = CGRect(im.header.frame)
        // The whole image shows while cropping; the box marks what stays.
        if let v = slot.objectsBelow.view(for: im.header.id) ?? slot.objectsAbove.view(for: im.header.id) {
            let full = Self.uncroppedFrame(im)
            v.transform = .identity
            v.frame = CGRect(x: full.minX * slot.objectsScale, y: full.minY * slot.objectsScale,
                             width: full.width * slot.objectsScale, height: full.height * slot.objectsScale)
            v.layer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
            v.alpha = 0.55
        }
        showCrop()
    }

    func showCrop() {
        guard var sel = selection, let box = cropBox, let overlay = stack.objectsSlot(for: sel.pageID)?.overlay else { return }
        sel.bounds = box
        selection = sel
        overlay.previewTransform = .identity
        overlay.outline = nil
        overlay.selectionBounds = box
        overlay.handles = .transform
        updateActionBar()
        positionActionBar()
    }

    /// The crop bar: Done and Reset.
    func cropItems() -> [ObjectBar.Item] {
        [
            .button(id: "crop.reset", symbol: "arrow.counterclockwise", label: "Reset Crop") { [weak self] in
                guard let self, let im = selectedImage else { return }
                cropBox = Self.uncroppedFrame(im)
                showCrop()
            },
            .divider,
            .button(id: "crop.done", symbol: "checkmark", label: "Done", style: .selected) { [weak self] in self?.finishCrop() },
        ]
    }

    func cropGrab(_ overlay: SelectionOverlayView, _ p: CGPoint) -> DragKind? {
        guard let box = cropBox else { return nil }
        switch overlay.grab(at: p) {
        case .corner(let c)?: return .crop(c, nil, box)
        case .edge(let e)?: return .crop(nil, e, box)
        default: return nil
        }
    }

    /// The crop box with a corner or edge moved to `p`, kept inside the whole image, at least 12 pt.
    func cropped(_ start: CGRect, corner: SelectionTransform.Corner?, edge: SelectionTransform.Edge?, to p: CGPoint) -> CGRect {
        guard let im = selectedImage else { return start }
        let full = Self.uncroppedFrame(im)
        var minX = start.minX, minY = start.minY, maxX = start.maxX, maxY = start.maxY
        let x = min(max(p.x, full.minX), full.maxX), y = min(max(p.y, full.minY), full.maxY)
        switch corner {
        case .topLeft?: minX = x; minY = y
        case .topRight?: maxX = x; minY = y
        case .bottomLeft?: minX = x; maxY = y
        case .bottomRight?: maxX = x; maxY = y
        default: break
        }
        switch edge {
        case .left?: minX = x
        case .right?: maxX = x
        case .top?: minY = y
        case .bottom?: maxY = y
        default: break
        }
        if maxX - minX < 12 { if corner == .topLeft || corner == .bottomLeft || edge == .left { minX = maxX - 12 } else { maxX = minX + 12 } }
        if maxY - minY < 12 { if corner == .topLeft || corner == .topRight || edge == .top { minY = maxY - 12 } else { maxY = minY + 12 } }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Ends crop mode: the box becomes the image's frame and crop (one undo step).
    func finishCrop() {
        guard let box = cropBox, let sel = selection, let session, let i = session.index(of: sel.pageID),
              var o = session.pages[i].objects, var im = selectedImage else { cropBox = nil; return }
        cropBox = nil
        let full = Self.uncroppedFrame(im)
        let crop = Rect(x: (box.minX - full.minX) / full.width, y: (box.minY - full.minY) / full.height,
                        w: box.width / full.width, h: box.height / full.height)
        let isWhole = crop.x < 0.001 && crop.y < 0.001 && crop.w > 0.999 && crop.h > 0.999
        let newCrop: Rect? = isWhole ? nil : crop
        if newCrop == im.crop && CGRect(im.header.frame) == box {
            stack.reloadPage(i)
            return showSelection()
        }
        im.crop = newCrop
        im.header.frame = Rect(box)
        im.header.modifiedAt = .nibNow()
        PageObjectEditing.replace([.image(im)], in: &o)
        guard commit(sel.pageID, ink: nil, objects: o, actionName: "Crop"), let j = session.index(of: sel.pageID) else {
            stack.reloadPage(i)
            return clearSelection()
        }
        stack.reloadPage(j)
        setSelection(singleSelection(im.header.id, kind: .image, page: session.pages[j], session: session))
    }

    // MARK: Share Image

    func shareImage() {
        guard let im = selectedImage, let root = stack.assetRoot else { return }
        let source = root.appending(path: im.asset)
        let url = FileManager.default.temporaryDirectory.appending(path: "Betternotes Image." + source.pathExtension)
        do {
            try? FileManager.default.removeItem(at: url)
            try PackageFiles.read(source).write(to: url, options: .atomic)
        } catch {
            return host.showError("Betternotes could not read this image.")
        }
        let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        share.popoverPresentationController?.sourceView = actionBar
        share.popoverPresentationController?.sourceRect = actionBar.bounds
        host.present(share)
    }

    // MARK: Pen Gestures

    /// Hook for the editor's ink path (`canvasViewDrawingDidChange`): after a stroke was added
    /// to `drawing`, a scribble over ink erases what it covers (the scribble goes too) and returns
    /// the new drawing to commit as that one step, with the ids of the filled shapes' fills that go with it
    /// (a filled shape is one thing, `InkFills.scribbled`). A loop around content stays ink. Nil: keep the
    /// drawing as it is.
    func penGesture(after drawing: NibDrawing, pageID: PageID,
                    settings: PenGestureSettings = .load()) -> (drawing: NibDrawing, fills: Set<String>)? {
        if let rest = objectSelectionTap(after: drawing, pageID: pageID) { return (rest, []) }
        guard !isBlocked, !isSuspended, let last = drawing.strokes.last, drawing.count >= 2 else { return nil }
        let points = StrokeSampling.samples(of: last)
        if settings.scribbleToErase, PenGestures.isScribble(points) {
            // The scribble's largest point size (radius plus 2, as its tagged PencilKit form measured it).
            let reach = max(4, StrokeSampling.pointSize(of: last) * 1.5)
            var rest = drawing
            rest.removeLast()
            let strokes = rest.strokes
            var erased = IndexSet()
            let box = last.bounds.insetBy(dx: -reach, dy: -reach)
            // Erase Shapes and Highlighter off keeps snapped ink shapes and highlighter strokes (by their tool).
            func erasable(_ s: EngineStroke) -> Bool {
                !EraserFilter.protects(tool: s.tool.filterTool, shape: s.shape,
                                       eraseShapesAndHighlighter: settings.eraseShapesAndHighlighter)
            }
            for (i, s) in strokes.enumerated() where s.bounds.intersects(box) && erasable(s)
                && PenGestures.coverage(of: StrokeSampling.samples(of: s), by: points, reach: reach) >= 0.5 {
                erased.insert(i)
            }
            // Filled shapes: outline and fill go together, judged on the whole shape.
            var fillIDs = Set<String>()
            if let session, let i = session.index(of: pageID), session.pages[i].objectsWritable {
                let fills = InkFills.fills(in: session.pages[i].objects).filter {
                    LassoGeometry.bounds(of: CGRect($0.header.frame), rotation: $0.header.rotation).intersects(box)
                }
                if !fills.isEmpty {
                    let rule = Self.fillRuleStrokes(rest, fills: fills)
                    // A highlighter outline the scribble may not erase keeps its fill too.
                    let open = fills.filter { f in InkFills.outline(of: f, in: rule).allSatisfy { erasable(strokes[$0]) } }
                    let shapes = InkFills.scribbled(open, strokes: rule, erased: erased,
                                                    outlinePoints: { StrokeSampling.samples(of: strokes[$0]) },
                                                    covered: { PenGestures.coverage(of: $0, by: points, reach: reach) })
                    fillIDs = shapes.fills
                    erased.formUnion(shapes.strokes)
                }
            }
            guard !erased.isEmpty else { return nil }
            return (rest.filtered { i, _, _ in !erased.contains(i) }, fillIDs)
        }
        // A pen loop round content used to show
        // a dashed lasso loop at once and arm a selection. A loop stays plain ink (no dashed loop, no
        // offer, a tap does nothing; a held loop becomes a Draw and Hold circle); Circle to Lasso is to
        // fire only after a Pencil hold (circleToLassoHoldDelay; the trigger is not measured yet). Until
        // it is, a loop stays ink.
        return nil
    }

    /// Settings > Document Editing > Object Selection: with the pen or pencil,
    /// a tap (a dot of ink) on an image or a text box selects it instead of leaving the dot. Returns
    /// the drawing without the dot (no undo step: it equals the saved one); the selection follows
    /// once the editor has applied it.
    func objectSelectionTap(after drawing: NibDrawing, pageID: PageID) -> NibDrawing? {
        guard EditorPreferences.current.objectSelection, !isBlocked, !isSuspended, editing == nil,
              let last = drawing.strokes.last else { return nil }
        var span = CGRect.null
        for point in last.points { span = span.union(CGRect(origin: point.point, size: .zero)) }
        span = span.applying(last.transform)
        guard span.width <= 6, span.height <= 6 else { return nil }
        let center = CGPoint(x: span.midX, y: span.midY)
        guard let (_, id, kind) = objectHit(at: center, pageID: pageID), kind == .image || kind == .text else { return nil }
        DispatchQueue.main.async { [weak self] in
            guard let self, let session, let i = session.index(of: pageID) else { return }
            temporaryLasso = true
            setMode(.lasso)
            setSelection(singleSelection(id, kind: kind, page: session.pages[i], session: session))
        }
        var rest = drawing
        rest.removeLast()
        return rest
    }
}

#if DEBUG
extension ObjectsController {
    static var debugDragPoint: CGPoint?
    /// DEBUG scenes (`objects:<command>` in App/Debug/DebugScene.swift): selection actions that sit
    /// in menus, which a scene cannot tap.
    func debugCommand(_ command: String) {
        let parts = command.split(separator: "=", maxSplits: 1).map(String.init)
        let arg = parts.count > 1 ? parts[1] : ""
        switch parts[0] {
        case "lock": setLocked(true)
        case "front": reorder(toFront: true)
        case "fill": setSelectedFill(on: arg != "off", opacity: ShapeStyling.defaultFillAlpha, final: true)
        case "stroke": setSelectedStroke(Double(arg).map { ShapeStroke(rgba: RGBA(hex: "#1E1B1BFF")!, width: $0) })
        case "convertTo": if let m = ShapeToolState.Mode(rawValue: arg) { convertSelectedShapes(to: m) }
        case "dragHandle", "dragRelease":
            // `objects:dragHandle=<handle>,<dx>,<dy>[,hold]`: the overlay's own pan from that handle (page points), as a
            // finger or the Pencil drives it; `hold` stops before the lift, `dragRelease` lifts.
            guard let sel = selection, let overlay = stack.objectsSlot(for: sel.pageID)?.overlay else { return }
            if parts[0] == "dragRelease" {
                if let p = Self.debugDragPoint { self.overlay(overlay, pan: .ended, at: p) }
                Self.debugDragPoint = nil
                return
            }
            let a = arg.split(separator: ",").map(String.init)
            guard a.count >= 3, let w = overlay.debugHandle(a[0]), let dx = Double(a[1]), let dy = Double(a[2]) else { return }
            let p0 = overlay.page(overlay.convert(w, from: nil))
            let p1 = CGPoint(x: p0.x + dx, y: p0.y + dy)
            self.overlay(overlay, pan: .began, at: p0)
            self.overlay(overlay, pan: .changed, at: CGPoint(x: (p0.x + p1.x) / 2, y: (p0.y + p1.y) / 2))
            self.overlay(overlay, pan: .changed, at: p1)
            Self.debugDragPoint = p1
            if a.count < 4 { self.overlay(overlay, pan: .ended, at: p1); Self.debugDragPoint = nil }
        case "previewScaleBy":
            // `objects:previewScaleBy=<sx>,<sy>`: what a resize shows while the finger is still down (no commit).
            let v = arg.split(separator: ",").compactMap { Double($0) }
            guard v.count == 2, let sel = selection else { return }
            let c = CGPoint(x: sel.bounds.midX, y: sel.bounds.midY)
            lift()
            preview(CGAffineTransform(translationX: c.x, y: c.y).scaledBy(x: v[0], y: v[1]).translatedBy(x: -c.x, y: -c.y))
        case "scaleBy":
            // `objects:scaleBy=<sx>,<sy>`: resizes the selection about its centre.
            let v = arg.split(separator: ",").compactMap { Double($0) }
            guard v.count == 2, let sel = selection else { return }
            let c = CGPoint(x: sel.bounds.midX, y: sel.bounds.midY)
            finishDrag(CGAffineTransform(translationX: c.x, y: c.y).scaledBy(x: v[0], y: v[1]).translatedBy(x: -c.x, y: -c.y),
                       actionName: "Resize", cancelled: false)
        case "back": reorder(toFront: false)
        case "unlock": setLocked(false)
        case "collapse": setCollapsed(true)
        case "expand": setCollapsed(false)
        case "editText": selectedShapes().isEmpty ? editSelectedText() : editShapeText()
        case "type":
            guard let tv = editing?.textView else { return NSLog("[NibScene] type: not editing") }
            for ch in arg.replacingOccurrences(of: "\\n", with: "\n") {
                let s = String(ch)
                let r = tv.selectedRange
                if textView(tv, shouldChangeTextIn: r, replacementText: s) {
                    tv.insertText(s)
                }
            }
        case "endEditing": endEditing()
        case "longPress":
            // `objects:longPress=x,y`: the page long-press menu at a point of the current page.
            let v = arg.split(separator: ",").compactMap { Double($0) }
            guard v.count == 2, let id = session?.pages[safe: stack.currentIndex]?.id,
                  let overlay = stack.objectsSlot(for: id)?.overlay else { return }
            self.overlay(overlay, longPressAt: CGPoint(x: v[0], y: v[1]))
        case "pin":
            // `objects:pin=on`: Pin Text Tool for this launch only (not saved, so later scenes stay unpinned).
            textDefaults.pinned = arg != "off"
            updateSubBars()
        case "comment": setComment(arg)
        case "dismissMenu": editMenu?.dismissMenu()
        case "deselect": clearSelection()
        case "convert": convertSelectionToText()
        case "handwriting": setStickyWriting(arg != "off")
        case "list": applyList(arg == "number" ? .number : .bullet, on: true)
        case "secondBar": toggleSecondBar(arg == "list" ? .list : .style)
        case "crop": beginCrop()
        case "cropTo":
            let v = arg.split(separator: ",").compactMap { Double($0) }
            guard v.count == 4 else { return }
            cropBox = CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
            showCrop()
        case "cropInset":
            guard let box = cropBox, let d = Double(arg) else { return }
            cropBox = box.insetBy(dx: d, dy: d)
            showCrop()
        case "cropDone": finishCrop()
        case "stickyColor":
            guard let i = Int(arg), StickyNotes.colors.indices.contains(i) else { return }
            restyleNotes("Sticky Note Color") { $0.style.background = StickyNotes.colors[i] }
        case "shapeMode":
            guard let m = ShapeToolState.Mode(rawValue: arg) else { return }
            shapeTool.mode = m
            updateSubBars()
        case "link":
            setLink(TextLink(kind: .url, url: arg), toShape: false)
        case "startTyping":
            guard let id = session?.pages[safe: stack.currentIndex]?.id else { return }
            startTyping(on: id, at: .zero)
        case "preset":
            if let p = ParagraphPresets.preset(arg) { applyPreset(p) }
        case "addTape":
            // `objects:addTape=x1,y1,x2,y2`: a tape strip on the current page (scenes and tests).
            let v = arg.split(separator: ",").compactMap { Double($0) }
            guard v.count == 4, let session, let page = session.pages[safe: stack.currentIndex],
                  var o = page.objects else { return }
            let strip = TapeStrip(points: [CGPoint(x: v[0], y: v[1]), CGPoint(x: v[2], y: v[3])], width: 22,
                                  rgba: RGBA(hex: "#FF5E67FF")!)
            try? TapeEditing.add(strip, to: &o)
            commit(page.id, ink: nil, objects: o, actionName: "Tape")
        case "openComment":
            // Opens the first comment mark on screen, as a tap on it does.
            let overlays = (session?.pages ?? []).compactMap { stack.objectsSlot(for: $0.id)?.overlay }
            for overlay in overlays {
                guard let mark = overlay.subviews.lazy.compactMap({ $0 as? CommentMarkView }).first else { continue }
                self.overlay(overlay, commentTapped: mark.objectID, from: mark)
                return
            }
        case "rotateBy":
            // `objects:rotateBy=<degrees>`: rotates the selection about its centre.
            guard let deg = Double(arg), let sel = selection else { return }
            let c = CGPoint(x: sel.bounds.midX, y: sel.bounds.midY)
            finishDrag(CGAffineTransform(translationX: c.x, y: c.y).rotated(by: deg * .pi / 180).translatedBy(x: -c.x, y: -c.y),
                       actionName: "Rotate", cancelled: false)
        case "moveBy":
            let v = arg.split(separator: ",").compactMap { Double($0) }
            guard v.count == 2 else { return }
            finishDrag(CGAffineTransform(translationX: v[0], y: v[1]), actionName: "Move", cancelled: false)
        case "done":
            // A marker the UI tests wait for: every scene step before it has run.
            let marker = UIView(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
            marker.alpha = 0.02
            marker.isAccessibilityElement = true
            marker.accessibilityIdentifier = "scene.done"
            hostView.addSubview(marker)
        default:
            NSLog("[NibScene] unknown objects command \(command)")
        }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
#endif
