import UIKit
import NibFormat
import NibEditing
import NibShapes

/// The Shapes tool and shape objects: the sub-bar, drawing a shape by dragging
/// (the tool then goes back to Lasso with the shape selected), AutoShape (a freehand stroke recognised
/// into a shape), the shape bar's colour, Stroke Settings and Edit Shape.
extension ObjectsController {
    // MARK: Sub-bar

    func shapeSubBarItems() -> [ObjectSubBar.Item] {
        let t = shapeTool
        func tile(_ mode: ShapeToolState.Mode, _ symbol: String, _ id: String) -> ObjectSubBar.Item {
            .tile(id: "shapeTool.\(id)", symbol: symbol, label: mode.title, selected: t.mode == mode) { [weak self] _ in
                guard let self else { return }
                shapeTool.mode = mode
                shapeTool.save()
                // With a shape selected (the sub-bar stays up under Lasso), a tile
                // changes the selected shape's type or connector route.
                if shapeSelectionShowsTools { convertSelectedShapes(to: mode) }
                updateSubBars()
            }
        }
        return [
            tile(.autoShape, "shapeAuto", "autoShape"),
            tile(.elbow, "shapeElbow", "elbow"),
            tile(.curved, "shapeCurved", "curved"),
            .divider,
            tile(.rectangle, "shapeRectangle", "rectangle"),
            tile(.ellipse, "shapeEllipse", "ellipse"),
            tile(.triangle, "shapeTriangle", "triangle"),
            tile(.diamond, "shapeDiamond", "diamond"),
            tile(.roundedRectangle, "shapeRoundedRect", "roundedRectangle"),
            .divider,
            // The Stroke Settings panel (was a native width menu).
            .tile(id: "shapeTool.thickness", symbol: "stroke", label: "Stroke Settings", selected: false) { [weak self] v in
                self?.showShapeToolStroke(from: v)
            },
            .color(id: "shapeTool.color", label: "Color", color: t.rgba.uiColor) { [weak self] v in self?.pickColor(.shapeTool, from: v) },
        ]
    }

    // MARK: Drawing

    func shapePanBegan(_ pageID: PageID, _ overlay: SelectionOverlayView, _ p: CGPoint) {
        clearSelection()
        drag = Drag(kind: .drawShape(start: p, samples: [ShapeSample(p, t: 0)]), pageID: pageID, start: p)
    }

    func shapePanChanged(_ d: inout Drag, _ overlay: SelectionOverlayView, _ p: CGPoint) {
        guard case .drawShape(let start, var samples) = d.kind else { return }
        if shapeTool.mode == .autoShape {
            let last = samples.last?.point ?? start
            if hypot(p.x - last.x, p.y - last.y) >= 1.5 / max(overlay.scale, 0.01) {
                samples.append(ShapeSample(p, t: Date().timeIntervalSince(d.began)))
            }
            let path = CGMutablePath()
            path.addLines(between: samples.map(\.point))
            overlay.shapePreview = path
        } else if let route = shapeTool.mode.route {
            let c = connector(from: start, to: p, route: route, pageID: d.pageID)
            overlay.shapePreview = ShapeGeometry.path(c, in: CGRect(c.header.frame))
        } else if let kind = shapeTool.mode.kind {
            let s = shapeTool.shape(kind, frame: Self.dragFrame(start, p))
            overlay.shapePreview = ShapeGeometry.path(s, in: CGRect(s.header.frame))
        }
        d.kind = .drawShape(start: start, samples: samples)
    }

    /// The rectangle dragged out, at least a few points across.
    static func dragFrame(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    func finishShape(_ overlay: SelectionOverlayView, start: CGPoint, end: CGPoint, samples: [ShapeSample],
                     pageID: PageID, cancelled: Bool) {
        overlay.shapePreview = nil
        guard !cancelled, let session, let i = session.index(of: pageID) else { return }
        let page = session.pages[i]
        guard page.objectsWritable, var objects = page.objects else { return host.showError("Shapes cannot be added to this page.") }
        let shape: ShapeObject
        if shapeTool.mode == .autoShape {
            // AutoShape: the recogniser's clean shape, or the stroke as drawn (an open polyline).
            let result = ShapeRecognizer.recognize(samples)
            if let fitted = result.shape, let s = AutoShape.object(from: fitted, tool: shapeTool) {
                shape = s
            } else {
                let pts = LassoGeometry.simplify(samples.map(\.point), minDistance: 2)
                guard pts.count >= 2 else { return }
                let xs = pts.map(\.x), ys = pts.map(\.y)
                let f = CGRect(x: xs.min()!, y: ys.min()!, width: max(xs.max()! - xs.min()!, 1), height: max(ys.max()! - ys.min()!, 1))
                var s = shapeTool.shape(.polygon, frame: f)
                s.points = pts.map { [Double(($0.x - f.minX) / f.width), Double(($0.y - f.minY) / f.height)] }
                s.closed = false
                s.fill = nil
                shape = s
            }
        } else if let route = shapeTool.mode.route {
            // A connector from where the drag started to where it ended, its ends attached
            // to the objects they were dropped on.
            guard hypot(end.x - start.x, end.y - start.y) >= 6 else { return }
            shape = connector(from: start, to: end, route: route, pageID: pageID)
        } else if let kind = shapeTool.mode.kind {
            var f = Self.dragFrame(start, end)
            // A tap (or a tiny drag) makes a default-size shape, a 142 pt rectangle.
            if f.width < 6 && f.height < 6 { f = CGRect(x: start.x - 71, y: start.y - 71, width: 142, height: 142) }
            shape = shapeTool.shape(kind, frame: f)
        } else {
            return
        }
        do { try PageObjectEditing.insert(.shape(shape), into: &objects, placement: .aboveInk) } catch { return }
        guard commit(pageID, ink: nil, objects: objects, actionName: "Add Shape"), let j = session.index(of: pageID) else { return }
        // A drawn shape sends the tool back to Lasso with the shape selected; AutoShape stays on Shapes
        // for the next stroke.
        guard shapeTool.mode != .autoShape else { return }
        setMode(.lasso)
        finishOneShot()
        setMode(.lasso)
        setSelection(singleSelection(shape.header.id, kind: .shape, page: session.pages[j], session: session))
        // A drawn shape gets the Zoom | Add Link | Add Comment menu under its bar.
        // A new connector does not; its bar sits on the line and the menu
        // stacked over the bar and both shapes.
        if shapeTool.mode.route == nil { showShapeEditMenu() }
    }

    /// The shapes sub-bar stays under the toolbar while a shape is selected with Lasso.
    /// Only with the Lasso as the tool. A finger tap on a shape while a writing tool is on
    /// selects it under a temporary lasso, and the tool's own sub-bar stays up; the Shapes bar then
    /// sat over it (two sub-bars never show at once).
    var shapeSelectionShowsTools: Bool {
        mode == .lasso && lastTool == .lasso && !temporaryLasso && editing == nil && cropBox == nil
            && selection?.presentation == .shape && !selectionHasInkFill
    }

    /// A closed shape takes the tile's type in the same frame; a line takes the connector's
    /// route. AutoShape changes nothing.
    func convertSelectedShapes(to mode: ShapeToolState.Mode) {
        restyleSelectedShapes("Change Shape") { s in
            // A filled ink shape's outline is ink: its fill cannot take another type alone.
            guard !InkFills.isInkFill(s) else { return }
            if let kind = mode.kind, s.shape != .line {
                guard s.shape != kind else { return }
                s.shape = kind
                s.points = nil
                s.closed = nil
                s.cornerRadius = nil
                s.contours = nil
            } else if let route = mode.route, s.shape == .line {
                s.route = route
                // Only a curved connector runs through middle points; other routes keep the ends.
                if route != .curved, let p = s.points, p.count > 2, let a = p.first, let b = p.last { s.points = [a, b] }
            }
        }
    }

    /// The system edit menu by the bar of a new or tapped shape (Zoom, Add Link, Add Comment). The menu's
    /// centre sits 97 pt right of the bar's left end. Under the bar
    /// it landed on the shape's top edge and handles, because Nib's bar sits 33 pt over the shape and the
    /// menu is 41 pt tall. It now opens on the bar's far side from the shape (above a bar over the shape),
    /// and when there is no room there, under the shape and its rotate handle: never over the handles or
    /// the bar.
    func showShapeEditMenu() {
        guard shapeSelectionShowsTools, editingShapeID == nil, let sel = selection, !isSelectionLocked(sel),
              let slot = stack.objectsSlot(for: sel.pageID) else { return }
        let r = slot.overlay.convert(slot.overlay.view(sel.bounds), to: hostView)
        let bar = actionBar.isHidden ? CGRect(x: r.midX - 97, y: r.minY - 6, width: 0, height: 0) : actionBar.frame
        let menuHeight: CGFloat = 44, gap: CGFloat = 8
        let x = bar.minX + 97
        let source: CGPoint
        let arrow: UIEditMenuArrowDirection
        // The selection with its handles: edge dots 13 pt out, the rotate handle 60 pt under it.
        let handles = CGRect(x: r.minX - 20, y: r.minY - 20, width: r.width + 40,
                             height: r.height + 20 + SelectionOverlayView.rotateGap(.object(edges: true)) + SelectionOverlayView.rotateSize / 2)
        let barAbove = bar.midY < r.midY
        let top = chromeBottom() + gap
        let bottom = min(hostView.bounds.maxY - hostView.safeAreaInsets.bottom, hostView.keyboardLayoutGuide.layoutFrame.minY) - gap
        if barAbove, bar.minY - gap - menuHeight >= top {
            (source, arrow) = (CGPoint(x: x, y: bar.minY - gap / 2), .down)
        } else if !barAbove, bar.maxY + gap + menuHeight <= bottom {
            (source, arrow) = (CGPoint(x: x, y: bar.maxY + gap / 2), .up)
        } else {
            let cluster = handles.union(bar)
            (source, arrow) = cluster.maxY + gap + menuHeight <= bottom
                ? (CGPoint(x: x, y: cluster.maxY + gap / 2), .up) : (CGPoint(x: x, y: cluster.minY - gap / 2), .down)
        }
        let config = UIEditMenuConfiguration(identifier: "shape.editMenu" as NSString, sourcePoint: source)
        config.preferredArrowDirection = arrow
        longPressTarget = nil
        editMenu?.presentEditMenu(with: config)
    }

    // MARK: Styling

    func selectedShapes() -> [ShapeObject] {
        selectedItems().compactMap { if case .shape(let s) = $0 { s } else { nil } }
    }

    func restyleSelectedShapes(_ actionName: String, _ change: (inout ShapeObject) -> Void) {
        guard let sel = selection, let session, let i = session.index(of: sel.pageID), var o = session.pages[i].objects else { return }
        PageObjectEditing.restyleShapes(Set(sel.objectIDs), in: &o, change)
        guard o != session.pages[i].objects else { return }
        guard commit(sel.pageID, ink: nil, objects: o, actionName: actionName) else { return clearSelection() }
        showSelection()
    }

    /// The shape bar's colour: `Change Color` with `Fill Color` and `Opacity` under the grid.
    func pickShapeColor(from anchor: UIView) {
        // The Zoom | Add Link | Add Comment menu goes when a bar button opens its popover.
        editMenu?.dismissMenu()
        let shape = selectedShapes().first
        let current = shape.flatMap(ShapeStyling.color(of:)) ?? shapeTool.rgba
        let fillOn = shape?.fill != nil
        let alpha = shape?.fill?.components?.alpha ?? ShapeStyling.defaultFillAlpha
        guard let changeShapeColor else { return showColorPicker(.selection) }
        // It opens beside the shape and its bar when it fits over
        // or under neither, never over the bar or the toolbar.
        let place = placeBarPopover(from: anchor, size: Self.shapeColorPopoverSize)
        shapeColorArrows = place.arrows
        changeShapeColor(current, place.anchor, fillOn, alpha, { [weak self] c, final in
            guard final else { return }
            self?.recolor(c)
        }, { [weak self] on, opacity, final in
            self?.setSelectedFill(on: on, opacity: opacity, final: final)
        })
    }

    /// Fill Color on or off and its Opacity for the selected shapes. A filled ink shape's fill turned off goes
    /// (its ink outline stays as drawn); before, it became a second, object outline under the ink.
    func setSelectedFill(on: Bool, opacity: Double, final: Bool) {
        let change: (inout ShapeObject) -> Void = { s in
            guard let c = ShapeStyling.color(of: s) else { return }
            s.fill = on ? ShapeStyling.defaultFill(for: c, alpha: opacity) : nil
            if s.fill == nil && s.stroke == nil && !InkFills.isInkFill(s) {
                s.stroke = ShapeStroke(rgba: c, width: ShapeToolState.defaultWidth)
            }
        }
        guard final else { return previewSelectedShapes(change) }
        guard !on, let sel = selection, let session, let i = session.index(of: sel.pageID), var o = session.pages[i].objects,
              case let gone = Set(selectedShapes().filter(InkFills.isInkFill).map(\.header.id)), !gone.isEmpty else {
            return restyleSelectedShapes("Fill", change)
        }
        PageObjectEditing.restyleShapes(Set(sel.objectIDs).subtracting(gone), in: &o, change)
        PageObjectEditing.remove(gone, from: &o)
        clearSelection()
        _ = commit(sel.pageID, ink: nil, objects: o, actionName: "Fill")
    }

    /// Shows the selected shapes restyled by `change` without committing (the Opacity slider
    /// while it is dragged). The release commits once through `restyleSelectedShapes`, which redraws
    /// the page from the model.
    func previewSelectedShapes(_ change: (inout ShapeObject) -> Void) {
        guard let sel = selection, let slot = stack.objectsSlot(for: sel.pageID) else { return }
        for var s in selectedShapes() {
            change(&s)
            for layer in [slot.objectsBelow, slot.objectsAbove] {
                (layer.view(for: s.header.id) as? ShapeObjectView)?.update(s, scale: slot.objectsScale)
            }
        }
    }

    // MARK: Connectors

    /// A connector between two page points; each end attaches to the object it is on or near.
    func connector(from a: CGPoint, to b: CGPoint, route: ConnectorRoute, pageID: PageID, excluding: String? = nil) -> ShapeObject {
        var targets: [Connectors.Target] = []
        if let session, let i = session.index(of: pageID), let o = session.pages[i].objects {
            targets = PageObjectEditing.lassoObjects(o, includeLocked: true).filter { $0.id != excluding }.map {
                Connectors.Target(id: $0.id, frame: Rect($0.frame), rotation: $0.rotation)
            }
        }
        let tolerance = 16 / max(stack.bakedScale, 0.1)
        let start = Connectors.attachment(near: a, targets: targets, tolerance: tolerance)
        let end = Connectors.attachment(near: b, targets: targets.filter { $0.id != start?.0.objectId }, tolerance: tolerance)
        var c = Connectors.shape(from: start?.1 ?? a, to: end?.1 ?? b, route: route, start: start?.0, end: end?.0,
                                 stroke: shapeTool.stroke)
        // Stroke Settings' arrowheads, once any is chosen (connectors otherwise keep their
        // filled end head).
        if shapeTool.startHead != nil || shapeTool.endHead != nil {
            c.startHead = shapeTool.startHead
            c.endHead = shapeTool.endHead
            c.arrowEnd = shapeTool.endHead != nil
        }
        return c
    }

    // MARK: Text inside shapes

    /// Edit Text on a shape: its label opens for typing, centred in the shape.
    func editShapeText() {
        guard let sel = selection, let s = selectedShapes().first else { return }
        clearSelection()
        var style = s.label?.style ?? TextStyle(font: textDefaults.style.font, size: 22, rgba: RGBA(hex: "#1C1C1EFF")!,
                                                align: .center, autoHeight: false, padding: 8)
        style.autoHeight = false
        let t = TextObject(header: ObjectHeader(id: "label-" + s.header.id, z: "a0", frame: s.header.frame),
                           text: s.label?.text ?? "", style: style, runs: s.label?.runs ?? [], paragraphs: s.label?.paragraphs ?? [])
        beginEditing(t, pageID: sel.pageID, isNew: false, shapeID: s.header.id)
    }

    /// Writes an edited label back into its shape (empty text removes the label).
    func applyShapeLabel(_ t: TextObject, shapeID: String, pageID: PageID) -> Bool {
        guard let session, let i = session.index(of: pageID), var o = session.pages[i].objects,
              case .shape(var s)? = PageObjectEditing.item(shapeID, in: o) else { return false }
        let empty = t.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let label = empty ? nil : ShapeLabel(text: t.text, style: t.style, runs: t.runs, paragraphs: t.paragraphs,
                                             extra: s.label?.extra ?? [:])
        guard label != s.label else { stack.reloadPage(i); return true }
        s.label = label
        s.header.modifiedAt = .nibNow()
        PageObjectEditing.replace([.shape(s)], in: &o)
        guard commit(pageID, ink: nil, objects: o, actionName: "Edit Text"), let j = session.index(of: pageID) else { return false }
        setSelection(singleSelection(shapeID, kind: .shape, page: session.pages[j], session: session))
        return true
    }

    /// `Format and Align` (Bold, Italic, Underline, Strikethrough | Bulleted, Numbered |
    /// Left, Center, Right), then Highlight and Link.
    func shapeTextRows() -> [UIMenuElement] {
        guard let label = selectedShapes().first?.label else { return [] }
        let t = TextObject(header: ObjectHeader(z: "a0", frame: Rect(x: 0, y: 0, w: 1, h: 1)), text: label.text, style: label.style,
                           runs: label.runs, paragraphs: label.paragraphs)
        let spans = TextRuns.spans(of: t)
        func all(_ f: (TextSpan) -> Bool) -> Bool { !spans.isEmpty && spans.allSatisfy(f) }
        func labelEdit(_ name: String, _ change: @escaping (inout TextObject) -> Void) -> () -> Void {
            { [weak self] in self?.restyleShapeLabel(name, change) }
        }
        func trait(_ title: String, _ symbol: String, _ on: Bool, _ apply: @escaping (inout TextSpan, Bool) -> Void) -> UIAction {
            UIAction(title: title, image: NibIcon.image(symbol), state: on ? .on : .off) { _ in
                labelEdit(title) { t in
                    let new = TextRuns.spans(of: t).map { s -> TextSpan in var s = s; apply(&s, !on); return s }
                    t.runs = TextRuns.runs(from: new, style: t.style)
                }()
            }
        }
        let list = TextLists.self
        func listAction(_ title: String, _ symbol: String, _ kind: ListStyle) -> UIAction {
            let on = !label.paragraphs.isEmpty && label.paragraphs.allSatisfy { $0.list == kind }
            return UIAction(title: title, image: NibIcon.image(symbol), state: on ? .on : .off) { _ in
                labelEdit(title) { t in t = list.toggledList(t, kind, on: !on) }()
            }
        }
        let aligns: [(String, TextAlign)] = [("Left", .left), ("Center", .center), ("Right", .right)]
        let format = UIMenu(title: "Format and Align", image: NibIcon.image("textformat"), children: [
            UIMenu(options: .displayInline, children: [
                trait("Bold", "bold", all(\.bold)) { $0.bold = $1 },
                trait("Italic", "italic", all(\.italic)) { $0.italic = $1 },
                trait("Underline", "underline", all(\.underline)) { $0.underline = $1 },
                trait("Strikethrough", "strikethrough", all(\.strike)) { $0.strike = $1 },
            ]),
            UIMenu(options: .displayInline, children: [
                listAction("Bulleted", "list.bullet", .bullet),
                listAction("Numbered", "list.number", .number),
            ]),
            UIMenu(options: .displayInline, children: aligns.map { title, a in
                UIAction(title: title, image: NibIcon.image(Self.alignSymbol(a)), state: label.style.align == a ? .on : .off) { _ in
                    labelEdit("Alignment") { $0.style.align = a }()
                }
            }),
        ])
        let highlighted = all { $0.highlight != nil }
        return [
            format,
            UIAction(title: "Highlight", image: NibIcon.image("highlighter"), state: highlighted ? .on : .off) { _ in
                labelEdit("Highlight") { t in
                    let new = TextRuns.spans(of: t).map { s -> TextSpan in var s = s; s.highlight = highlighted ? nil : Self.textHighlight; return s }
                    t.runs = TextRuns.runs(from: new, style: t.style)
                }()
            },
            UIAction(title: "Link", image: NibIcon.image("link")) { [weak self] _ in self?.askForLink(applyToShape: true) },
        ]
    }

    func restyleShapeLabel(_ actionName: String, _ change: (inout TextObject) -> Void) {
        restyleSelectedShapes(actionName) { s in
            guard let label = s.label else { return }
            var t = TextObject(header: s.header, text: label.text, style: label.style, runs: label.runs, paragraphs: label.paragraphs)
            change(&t)
            s.label = ShapeLabel(text: t.text, style: t.style, runs: t.runs, paragraphs: t.paragraphs, extra: label.extra)
        }
    }

    /// Stroke Settings: None, Solid, Dashed, Dotted, and WIDTH in mm.
    func showStrokeSettings(from anchor: UIView) {
        editMenu?.dismissMenu()
        guard let shape = selectedShapes().first else { return }
        let vc = StrokeSettingsPopover(stroke: shape.stroke) { [weak self] stroke in self?.setSelectedStroke(stroke) }
        // Above the bar when the shape is under it (`placeBarPopover`).
        barPopover(vc, from: anchor)
    }

    /// Stroke Settings' choice for the selected shapes. A filled ink shape keeps its ink outline: its fill does not
    /// get an object outline of its own under the ink.
    func setSelectedStroke(_ stroke: ShapeStroke?) {
        restyleSelectedShapes("Stroke") { s in
            guard !InkFills.isInkFill(s) else { return }
            if let stroke {
                let color = s.stroke?.rgba ?? ShapeStyling.color(of: s) ?? RGBA(hex: "#1E1B1BFF")!
                s.stroke = ShapeStroke(rgba: color, width: stroke.width, dash: stroke.dash, extra: s.stroke?.extra ?? [:])
            } else {
                // No outline and no fill would make the shape invisible: keep a fill then.
                if s.fill == nil, let c = ShapeStyling.color(of: s) { s.fill = ShapeStyling.defaultFill(for: c) }
                s.stroke = nil
            }
        }
    }

    /// The shape's Change Color popover with Fill Color and Opacity (about 393 x 467 pt).
    static let shapeColorPopoverSize = CGSize(width: 393, height: 467)
    /// The plain Change Color popover (about 393 x 290 pt).
    static let colorPopoverSize = CGSize(width: 393, height: 290)

    // MARK: Edit Shape (vertices)

    /// Vertices of a shape that Edit Shape can move, normalised to the frame; nil for ellipses and
    /// rounded rectangles (curves, not corners).
    static func editableVertices(_ s: ShapeObject) -> [[Double]]? {
        switch s.shape {
        case .rectangle: [[0, 0], [1, 0], [1, 1], [0, 1]]
        case .triangle: [[0.5, 0], [1, 1], [0, 1]]
        case .diamond: [[0.5, 0], [1, 0.5], [0.5, 1], [0, 0.5]]
        case .line, .polygon: s.points.flatMap { $0.count >= 2 && $0.count <= 64 ? $0 : nil }
        default: nil
        }
    }

    /// Edit Shape's handles in page points (unrotated shapes; a turned shape edits as its frame).
    func shapeVertices(_ id: String, _ pageID: PageID) -> [CGPoint]? {
        guard let session, let i = session.index(of: pageID), let o = session.pages[i].objects,
              case .shape(let s)? = PageObjectEditing.item(id, in: o), let v = Self.editableVertices(s) else { return nil }
        let f = CGRect(s.header.frame)
        let c = CGPoint(x: f.midX, y: f.midY)
        let t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: s.header.rotation).translatedBy(x: -c.x, y: -c.y)
        return v.map { CGPoint(x: f.minX + f.width * $0[0], y: f.minY + f.height * $0[1]).applying(t) }
    }

    func toggleEditShape() {
        guard let sel = selection, sel.objectIDs.count == 1, sel.strokes.isEmpty, let s = selectedShapes().first,
              Self.editableVertices(s) != nil else { return }
        editingShapeID = editingShapeID == nil ? s.header.id : nil
        // In point editing only the corner handles show (no bar, no edit menu).
        editMenu?.dismissMenu()
        showSelection()
    }

    func previewVertex(_ i: Int, to p: CGPoint) {
        guard let sel = selection, let id = sel.objectIDs.first, var pts = shapeVertices(id, sel.pageID), pts.indices.contains(i),
              let overlay = stack.objectsSlot(for: sel.pageID)?.overlay else { return }
        pts[i] = p
        overlay.handles = .vertices(pts)
        if var c = selectedShapes().first, c.route != nil {
            // A connector previews along its route (a curved one through its middle points).
            Connectors.setPoints(&c, pts)
            overlay.shapePreview = ShapeGeometry.path(c, in: CGRect(c.header.frame))
            return
        }
        let path = CGMutablePath()
        path.addLines(between: pts)
        if let s = selectedShapes().first, !ShapeGeometry.isOpen(s) { path.closeSubpath() }
        overlay.shapePreview = path
    }

    /// Moving a vertex turns the shape into a polygon (or keeps it a line) through the new points.
    func finishVertex(_ i: Int, to p: CGPoint, cancelled: Bool) {
        guard var sel = selection, let session, let k = session.index(of: sel.pageID), let id = sel.objectIDs.first,
              var o = session.pages[k].objects, case .shape(var s)? = PageObjectEditing.item(id, in: o),
              var pts = shapeVertices(id, sel.pageID), pts.indices.contains(i) else { return showSelection() }
        stack.objectsSlot(for: sel.pageID)?.overlay.shapePreview = nil
        guard !cancelled else { return showSelection() }
        pts[i] = p
        if let route = s.route, pts.count >= 2 {
            // A connector's dragged end attaches to the object it is dropped on or near (077); a middle
            // point of a curved connector just moves.
            if i == 0 || i == pts.count - 1 {
                let c = connector(from: pts[0], to: pts[pts.count - 1], route: route, pageID: sel.pageID, excluding: id)
                guard let (a, b) = Connectors.ends(c) else { return showSelection() }
                s.start = c.start
                s.end = c.end
                pts[0] = a
                pts[pts.count - 1] = b
            }
            Connectors.setPoints(&s, pts)
            s.header.modifiedAt = .nibNow()
            PageObjectEditing.replace([.shape(s)], in: &o)
            guard commit(sel.pageID, ink: nil, objects: o, actionName: "Move"), let j = session.index(of: sel.pageID) else {
                return clearSelection()
            }
            sel.bounds = selectionBounds(strokes: [], objectIDs: sel.objectIDs, page: session.pages[j])
            selection = sel
            return showSelection()
        }
        // Back into the shape's own (unrotated) space about its old centre, then a new frame.
        let f0 = CGRect(s.header.frame)
        let c = CGPoint(x: f0.midX, y: f0.midY)
        let undo = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: -s.header.rotation).translatedBy(x: -c.x, y: -c.y)
        let local = pts.map { $0.applying(undo) }
        let xs = local.map(\.x), ys = local.map(\.y)
        var f = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        f = f.insetBy(dx: f.width < 1 ? -0.5 : 0, dy: f.height < 1 ? -0.5 : 0)
        // Keep the turned shape where it is: the new frame's centre goes through the rotation too.
        let newCenterLocal = CGPoint(x: f.midX, y: f.midY)
        let redo = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: s.header.rotation).translatedBy(x: -c.x, y: -c.y)
        let newCenter = newCenterLocal.applying(redo)
        let frame = CGRect(x: newCenter.x - f.width / 2, y: newCenter.y - f.height / 2, width: f.width, height: f.height)
        s.points = local.map { [Double((($0.x - f.minX) / f.width)), Double((($0.y - f.minY) / f.height))] }
        if s.shape != .line {
            s.closed = s.shape == .polygon ? s.closed : nil
            s.shape = .polygon
        }
        s.header.frame = Rect(frame)
        s.header.modifiedAt = .nibNow()
        PageObjectEditing.replace([.shape(s)], in: &o)
        guard commit(sel.pageID, ink: nil, objects: o, actionName: "Edit Shape"), let j = session.index(of: sel.pageID) else {
            return clearSelection()
        }
        sel.bounds = selectionBounds(strokes: [], objectIDs: sel.objectIDs, page: session.pages[j])
        selection = sel
        showSelection()
    }
}
