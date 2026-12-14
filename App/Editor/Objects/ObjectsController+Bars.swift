import UIKit
import NibFormat
import NibEditing
import NibInk
import NibInkFile
import NibStroke

/// The bars and menus of a selection: the lasso bar, the transform bar, the text bar (in `+Text`),
/// the shape bar and their More menus, plus colour.
extension ObjectsController {
    // MARK: Action bar

    func updateActionBar() {
        guard let sel = selection else { return }
        let items: [ObjectBar.Item]
        switch sel.presentation {
        case .lasso: items = lassoItems(sel)
        case .transform: items = transformItems()
        case .image: items = cropBox != nil ? cropItems() : (isSelectionLocked(sel) ? lockedItems(colorItem: nil) : transformItems())
        case .text: items = textItems(currentTextLook(), selected: true)
        case .shape: items = shapeItems()
        case .sticky: items = stickyItems()
        }
        actionBar.setItems(items)
        // The note's write-on-note button is blue while on.
        if sel.presentation == .sticky, let b = actionBar.button("sticky.handwriting"), b.isSelected || b.accessibilityTraits.contains(.selected) {
            b.configuration?.baseForegroundColor = .systemBlue
        }
        actionBar.accessibilityValue = "\(sel.presentation)"
        #if DEBUG
        // UI tests read the selection's page bounds here (resize checks; XCUITest cannot read hints).
        actionBar.accessibilityLabel = "bounds=" + NSCoder.string(for: sel.bounds)
        #endif
    }

    var editActions: [ObjectBar.Item] { editActions(more: { [weak self] in self?.moreMenu() ?? [] }) }

    func editActions(more: @escaping () -> [UIMenuElement]) -> [ObjectBar.Item] {
        [
            .button(id: "selection.cut", symbol: "scissors", label: "Cut") { [weak self] in self?.cut() },
            .button(id: "selection.duplicate", symbol: "duplicate", label: "Duplicate") { [weak self] in self?.duplicate() },
            .button(id: "selection.delete", symbol: "trash", label: "Delete", style: .destructive) { [weak self] in self?.deleteSelection() },
            .menu(id: "selection.more", symbol: "ellipsis.circle", label: "More", menu: more),
        ]
    }

    /// A locked object's bar keeps its look controls, loses Cut, Duplicate and Delete, and
    /// shows the lock (blue, selected); tapping it unlocks.
    func lockedItems(colorItem: ObjectBar.Item?, look: [ObjectBar.Item] = []) -> [ObjectBar.Item] {
        var items: [ObjectBar.Item] = []
        if let colorItem { items.append(colorItem) }
        items += look
        if !items.isEmpty { items.append(.divider) }
        return items + [
            .button(id: "selection.lock", symbol: "lock", label: "Unlock", style: .selected) { [weak self] in self?.setLocked(false) },
            .menu(id: "selection.more", symbol: "ellipsis.circle", label: "More") { [weak self] in self?.lockedMoreMenu() ?? [] },
        ]
    }

    /// Lock Shape / Lock Textbox / Lock Image / Lock Sticky Note.
    func lockAction(_ title: String) -> UIAction {
        UIAction(title: title, image: NibIcon.image("lock")) { [weak self] _ in self?.setLocked(true) }
    }

    func lockedMoreMenu() -> [UIMenuElement] {
        [UIMenu(options: .displayInline, children: [
            UIAction(title: "Copy", image: NibIcon.image("doc.on.doc")) { [weak self] _ in self?.copySelection() },
            UIAction(title: "Duplicate", image: NibIcon.image("duplicate")) { [weak self] _ in self?.duplicate() },
            UIAction(title: "Unlock", image: NibIcon.image("lock.open")) { [weak self] _ in self?.setLocked(false) },
        ])]
    }

    func setLocked(_ locked: Bool) {
        guard var sel = selection, let session, let i = session.index(of: sel.pageID), var o = session.pages[i].objects else { return }
        // A locked object shows its bar alone (otherwise the drawn shape's
        // edit menu stayed under the locked bar).
        editMenu?.dismissMenu()
        PageObjectEditing.setLocked(Set(sel.objectIDs), locked, in: &o)
        guard commit(sel.pageID, ink: nil, objects: o, actionName: locked ? "Lock" : "Unlock") else { return clearSelection() }
        sel.revision = session.revision(of: sel.pageID)
        // A filled ink shape: locked, its fill lets go of the ink outline; unlocked, takes it back.
        sel = wholeInkShapes(sel)
        selection = sel
        showSelection()
    }

    /// One-shot tools (Image, Shapes, Sticky Note) go back to Lasso after one use.
    func finishOneShot() {
        if let oneShotFinished { oneShotFinished() } else { host.selectTool(.lasso) }
    }

    /// Lasso bar: colour wheel, Transform, divider, Cut, Duplicate, Delete (red), More.
    func lassoItems(_ sel: Selection) -> [ObjectBar.Item] {
        let colourable = !sel.strokes.isEmpty || selectedItems().contains { item in
            switch item {
            case .text, .shape: true
            default: false
            }
        }
        var items: [ObjectBar.Item] = []
        if colourable {
            items.append(.color(id: "selection.color", label: "Color", color: nil, wheel: true) { [weak self] v in
                self?.pickColor(.selection, from: v)
            })
        }
        // Edit Handwriting (A with a cursor): the handwriting read on the device, then a text box.
        if selectionHasHandwriting { items.append(editHandwritingItem()) }
        items.append(.button(id: "selection.transform", symbol: "viewfinder", label: "Transform") { [weak self] in
            self?.toggleTransform()
        })
        return items + [.divider] + editActions
    }

    /// Transform bar: Align, divider, Cut, Copy, Duplicate, Delete, More. Edit Handwriting is not in Nib.
    func transformItems() -> [ObjectBar.Item] {
        // A template (one group) has Cut, Copy, Duplicate,
        // Delete and More only; Align lines up separate objects.
        let align: [ObjectBar.Item] = selection.map(isOneGroup) == true ? [] : [
            .menu(id: "selection.align", symbol: "align.horizontal.left", label: "Align") { [weak self] in self?.alignMenu() ?? [] },
            .divider,
        ]
        return (selectionHasHandwriting && selection?.single == nil ? [editHandwritingItem()] : []) + align + [
            .button(id: "selection.cut", symbol: "scissors", label: "Cut") { [weak self] in self?.cut() },
            .button(id: "selection.copy", symbol: "doc.on.doc", label: "Copy") { [weak self] in self?.copySelection() },
            .button(id: "selection.duplicate", symbol: "duplicate", label: "Duplicate") { [weak self] in self?.duplicate() },
            .button(id: "selection.delete", symbol: "trash", label: "Delete", style: .destructive) { [weak self] in self?.deleteSelection() },
            .menu(id: "selection.more", symbol: "ellipsis.circle", label: "More") { [weak self] in self?.moreMenu() ?? [] },
        ]
    }

    /// Shape bar: style, divider, colour, Stroke Settings, Edit Shape; with text inside, divider, size
    /// pill, font, Text Style; then divider and Cut, Duplicate, Delete, More, or (locked) the lit lock
    /// and More. The first button is the shape style (Change Color with Fill Color and Opacity).
    func shapeItems() -> [ObjectBar.Item] {
        let shape = selectedShapes().first
        let color = shape.flatMap(ShapeStyling.color(of:))?.uiColor ?? .black
        // Point editing moves only the shape's own corners: off for a filled ink shape (its outline is ink).
        let editable = (shape.map { Self.editableVertices($0) != nil } ?? false) && selection?.strokes.isEmpty != false
        let style = ObjectBar.Item.button(id: "shape.style", symbol: "sliders", label: "Shape Style") { [weak self] in
            guard let self, let v = actionBar.button("shape.style") else { return }
            pickShapeColor(from: v)
        }
        let colorItem = ObjectBar.Item.color(id: "shape.color", label: "Color", color: color, wheel: false) { [weak self] v in
            self?.pickShapeColor(from: v)
        }
        var look: [ObjectBar.Item] = [
            colorItem,
            // Off for a filled ink shape: its outline is ink, the fill has none.
            .button(id: "shape.stroke", symbol: ObjectBar.strokeGlyph, label: "Stroke Settings",
                    style: selectionHasInkFill ? .disabled : .normal) { [weak self] in
                guard let self, let v = actionBar.button("shape.stroke") else { return }
                showStrokeSettings(from: v)
            },
            .button(id: "shape.edit", symbol: ObjectBar.editShapeGlyph, label: "Edit Shape",
                    style: editingShapeID != nil ? .selected : (editable ? .normal : .disabled)) { [weak self] in
                self?.toggleEditShape()
            },
        ]
        if let label = shape?.label, !label.text.isEmpty {
            look += [
                .divider,
                .pill(id: "text.size", title: sizeTitle(label.style.size), label: "Font Size") { [weak self] v in
                    self?.showFontSize(from: v, toDefaults: false)
                },
                .button(id: "text.font", symbol: "textformat", label: "Font") { [weak self] in
                    guard let self, let v = actionBar.button("text.font") else { return }
                    showFontFamily(from: v, toDefaults: false)
                },
                .button(id: "text.style", symbol: ObjectBar.textStyleGlyph, label: "Text Style",
                        style: secondBar == .style ? .selected : .normal) { [weak self] in self?.toggleStyleBar() },
            ]
        }
        if let sel = selection, isSelectionLocked(sel) {
            return [style, .divider] + look + [
                .divider,
                .button(id: "selection.lock", symbol: "lock", label: "Unlock", style: .selected) { [weak self] in self?.setLocked(false) },
                .menu(id: "selection.more", symbol: "ellipsis.circle", label: "More") { [weak self] in self?.lockedMoreMenu() ?? [] },
            ]
        }
        return [style, .divider] + look + [.divider] + editActions
    }

    func editHandwritingItem() -> ObjectBar.Item {
        .button(id: "selection.editHandwriting", symbol: "character.cursor.ibeam", label: "Edit Handwriting") { [weak self] in
            guard let self, let v = actionBar.button("selection.editHandwriting") else { return }
            showEditHandwriting(from: v)
        }
    }

    // MARK: More menus

    /// The menu's top row (Cut, Front, Back as icon-over-label buttons).
    func topRow() -> UIMenu {
        UIMenu(options: .displayInline, preferredElementSize: .medium, children: [
            UIAction(title: "Cut", image: NibIcon.image("scissors")) { [weak self] _ in self?.cut() },
            UIAction(title: "Front", image: NibIcon.image("square.3.layers.3d.top.filled")) { [weak self] _ in
                self?.reorder(toFront: true)
            },
            UIAction(title: "Back", image: NibIcon.image("square.3.layers.3d.bottom.filled")) { [weak self] _ in
                self?.reorder(toFront: false)
            },
        ])
    }

    /// Copy, Duplicate, Paste, Paste and Match Style.
    func editingRows(lock: UIAction? = nil) -> [UIMenuElement] {
        let canPaste = canPasteAnything
        return [UIMenu(options: .displayInline, children: [
            UIAction(title: "Copy", image: NibIcon.image("doc.on.doc")) { [weak self] _ in
                if let tv = self?.editing?.textView, tv.selectedRange.length > 0 { tv.copy(nil) } else { self?.copySelection() }
            },
            UIAction(title: "Duplicate", image: NibIcon.image("duplicate"),
                     attributes: selection == nil ? .disabled : []) { [weak self] _ in self?.duplicate() },
            UIAction(title: "Paste", image: NibIcon.image("doc.on.clipboard"),
                     attributes: canPaste ? [] : .disabled) { [weak self] _ in self?.paste() },
            // No-break spaces keep the row on one line.
            UIAction(title: "Paste\u{00A0}and\u{00A0}Match\u{00A0}Style", image: NibIcon.image("doc.on.clipboard.fill"),
                     attributes: canPaste ? [] : .disabled) { [weak self] _ in self?.paste(matchStyle: true) },
        ] + (lock.map { [$0] } ?? []))]
    }

    /// Cut, Front, Back; Copy, Duplicate, Paste, Paste and Match Style; Edit
    /// Handwriting; Resize, Color; Take Screenshot, Create Element, Convert. Add to Image Playground
    /// (on the device) leads the Edit Handwriting group. The bar's menus keep this order whichever way
    /// they open.
    /// Shapes: `shapeMoreRows`.
    func moreMenu() -> [UIMenuElement] {
        guard let sel = selection else { return [] }
        // A selected link has the edit rows and its own Open Link and Edit Link.
        if selectionIsOneLink { return [topRow()] + editingRows(lock: nil) + linkMenuRows() }
        let lock: UIAction? = switch sel.presentation {
        case .shape: lockAction("Lock Shape")
        case .image: lockAction("Lock Image")
        default: nil
        }
        var out: [UIMenuElement] = [topRow()] + editingRows(lock: lock)
        // Add to Image Playground and Edit Handwriting in their own group after the paste rows. A
        // shape's menu has its own rows (`shapeMoreRows`).
        let handwriting = sel.presentation != .shape && selectionHasHandwriting
        var aiGroup: [UIMenuElement] = sel.presentation == .shape ? [] : imagePlaygroundRow()
        if handwriting {
            aiGroup.append(
                UIAction(title: "Edit Handwriting", image: NibIcon.image("character.cursor.ibeam")) { [weak self] _ in
                    guard let self else { return }
                    showEditHandwriting(from: actionBar.button("selection.editHandwriting") ?? actionBar.button("selection.more") ?? actionBar)
                })
        }
        if !aiGroup.isEmpty { out.append(UIMenu(options: .displayInline, children: aiGroup)) }
        var arrange: [UIMenuElement] = []
        if sel.presentation == .image {
            arrange.append(UIAction(title: "Crop", image: NibIcon.image("crop"),
                                    attributes: canCrop ? [] : .disabled) { [weak self] _ in self?.beginCrop() })
            arrange.append(UIAction(title: "Share Image", image: NibIcon.image("square.and.arrow.up")) { [weak self] _ in
                self?.shareImage()
            })
        }
        if sel.presentation == .lasso {
            arrange.append(UIAction(title: "Resize", image: NibIcon.image("viewfinder")) { [weak self] _ in self?.toggleTransform() })
        }
        let colourable = !sel.strokes.isEmpty || selectedItems().contains { if case .image = $0 { false } else { true } }
        // A shape's menu: the edit rows, then Edit Shape; its colour is on the bar.
        if colourable && sel.presentation != .shape {
            arrange.append(UIAction(title: "Color", image: NibIcon.image("paintpalette")) { [weak self] _ in
                guard let self else { return }
                pickColor(.selection, from: actionBar.button("selection.more") ?? actionBar)
            })
        }
        if !arrange.isEmpty { out.append(UIMenu(options: .displayInline, children: arrange)) }
        if sel.presentation == .shape { return out + shapeMoreRows() }
        // Add Link over the selection.
        out += linkMenuRows()
        // Take Screenshot, Create Element (Convert is handwriting conversion).
        out.append(UIMenu(options: .displayInline, children: [
            UIAction(title: "Take Screenshot", image: NibIcon.image("camera.viewfinder")) { [weak self] _ in self?.takeScreenshot() },
            UIAction(title: "Create Element", image: NibIcon.image("star.square.on.square")) { [weak self] _ in self?.createElement() },
        ] + createCardRow() + (handwriting ? [convertMenu()] : [])))
        return out
    }

    /// A plain shape: Writing Tools, Add to Image Playground, Create Element; Edit Text; Edit
    /// Shape; Add Comment. With text: the same first group; Format and Align, Highlight, Link,
    /// Edit Text. Writing Tools and Image Playground are Apple's, on the device.
    func shapeMoreRows() -> [UIMenuElement] {
        let shape = selectedShapes().first
        let hasText = !(shape?.label?.text.isEmpty ?? true)
        var out: [UIMenuElement] = [UIMenu(options: .displayInline, children: [
            UIAction(title: "Writing Tools", image: NibIcon.image("apple.writing.tools")) { [weak self] _ in
                guard let self else { return }
                editShapeText()
                guard let tv = editing?.textView else { return }
                if tv.selectedRange.length == 0 { tv.selectedRange = NSRange(location: 0, length: tv.textStorage.length) }
                tv.showWritingTools(tv)
            },
        ] + imagePlaygroundRow() + [
            UIAction(title: "Create Element", image: NibIcon.image("star.square.on.square")) { [weak self] _ in self?.createElement() },
        ])]
        let editText = UIAction(title: "Edit Text", image: NibIcon.image("character.cursor.ibeam")) { [weak self] _ in
            self?.editShapeText()
        }
        if hasText {
            out.append(UIMenu(options: .displayInline, children: shapeTextRows() + [editText]))
            return out
        }
        out.append(UIMenu(options: .displayInline, children: [editText]))
        out.append(UIMenu(options: .displayInline, children: [
            UIAction(title: "Edit Shape", image: NibIcon.image(ObjectBar.editShapeGlyph),
                     attributes: shape.flatMap(Self.editableVertices) == nil || selection?.strokes.isEmpty == false ? .disabled : []) { [weak self] _ in
                self?.toggleEditShape()
            },
        ]))
        out.append(UIMenu(options: .displayInline, children: [commentAction()]))
        return out
    }

    /// The transform bar's Align: line the selected objects up with the selection's box.
    func alignMenu() -> [UIMenuElement] {
        let rows: [(String, String, (CGRect, CGRect) -> CGVector)] = [
            ("Align Left", "align.horizontal.left", { b, f in CGVector(dx: b.minX - f.minX, dy: 0) }),
            ("Align Center", "align.horizontal.center", { b, f in CGVector(dx: b.midX - f.midX, dy: 0) }),
            ("Align Right", "align.horizontal.right", { b, f in CGVector(dx: b.maxX - f.maxX, dy: 0) }),
            ("Align Top", "align.vertical.top", { b, f in CGVector(dx: 0, dy: b.minY - f.minY) }),
            ("Align Middle", "align.vertical.center", { b, f in CGVector(dx: 0, dy: b.midY - f.midY) }),
            ("Align Bottom", "align.vertical.bottom", { b, f in CGVector(dx: 0, dy: b.maxY - f.maxY) }),
        ]
        // A filled ink shape counts once (its fill), not as an object plus ink.
        let loose = selection.map { looseStrokes($0) } ?? IndexSet()
        let enabled = (selection?.objectIDs.count ?? 0) + (loose.isEmpty ? 0 : 1) >= 2
        return rows.enumerated().map { i, row in
            let action = UIAction(title: row.0, image: NibIcon.image(row.1), attributes: enabled ? [] : .disabled) { [weak self] _ in
                self?.align(row.2)
            }
            return i == 3 ? UIMenu(options: .displayInline, children: [action]) : action
        }
    }

    /// Moves each selected object (and the selected ink as one group) by `offset(box, its bounds)`. A filled
    /// ink shape moves as one unit: its outline with its fill, by the fill's offset over their joint bounds.
    func align(_ offset: (CGRect, CGRect) -> CGVector) {
        guard var sel = selection, let session, let i = session.index(of: sel.pageID) else { return }
        let page = session.pages[i]
        let box = sel.bounds
        let units = inkShapeUnits(sel)
        var unitOffsets: [String: CGVector] = [:]
        var drawing: NibDrawing?
        if !sel.strokes.isEmpty, var d = ink(of: page) {
            let loose = looseStrokes(sel)
            if !loose.isEmpty {
                let v = offset(box, selectionBounds(strokes: loose, objectIDs: [], page: page))
                d = d.transformed(loose, using: CGAffineTransform(translationX: v.dx, y: v.dy))
            }
            for u in units {
                let v = offset(box, selectionBounds(strokes: u.strokes, objectIDs: [u.id], page: page))
                unitOffsets[u.id] = v
                d = d.transformed(u.strokes, using: CGAffineTransform(translationX: v.dx, y: v.dy))
            }
            drawing = d
        }
        var objects: PageObjects?
        if !sel.objectIDs.isEmpty, var o = page.objects {
            let moved = PageObjectEditing.items(sel.objectIDs, in: o).map { item -> PageItem in
                guard let h = PageObjectEditing.header(of: item) else { return item }
                let v = unitOffsets[h.id] ?? offset(box, LassoGeometry.bounds(of: CGRect(h.frame), rotation: h.rotation))
                return SelectionTransform.apply(CGAffineTransform(translationX: v.dx, y: v.dy), to: item)
            }
            PageObjectEditing.replace(moved, in: &o)
            objects = o
        }
        guard commit(sel.pageID, ink: drawing, objects: objects, actionName: "Align"),
              let j = session.index(of: sel.pageID) else { return clearSelection() }
        sel.outline = nil
        sel.bounds = selectionBounds(strokes: sel.strokes, objectIDs: sel.objectIDs, page: session.pages[j])
        selection = sel
        showSelection()
    }

    /// Take Screenshot: the selection as a PNG (ink and objects on the page's paper colour left
    /// out), shared with the system share sheet (copy, save to Photos, send).
    func takeScreenshot() {
        guard let sel = selection, let session, let i = session.index(of: sel.pageID),
              let png = selectionImage(sel, page: session.pages[i])?.pngData() else { return }
        let url = FileManager.default.temporaryDirectory.appending(path: "Betternotes Screenshot.png")
        do { try png.write(to: url, options: .atomic) } catch { return host.showError("Betternotes could not make the screenshot.") }
        let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        share.popoverPresentationController?.sourceView = actionBar
        share.popoverPresentationController?.sourceRect = actionBar.bounds
        host.present(share)
    }

    /// The selected ink and objects drawn at 2x on white, from `page`, the current page.
    func selectionImage(_ sel: Selection, page: EditorPage, scale: CGFloat = 2, opaque: Bool = true) -> UIImage? {
        let strokes = sel.strokes.isEmpty ? [] : ink(of: page)?.subset(sel.strokes).strokes ?? []
        let ids = Set(sel.objectIDs)
        let items = page.objects.map { PageObjectEditing.drawable($0).filter { ids.contains($0.item.id) } } ?? []
        return Self.selectionImage(rect: sel.bounds, strokes: strokes, items: items, assetRoot: stack.assetRoot,
                                   scale: scale, opaque: opaque)
    }

    /// The selection image from values in hand, on any thread (the pasteboard asks for it off the main thread, and may
    /// ask while the main thread waits on the pasteboard).
    nonisolated static func selectionImage(rect bounds: CGRect, strokes: [EngineStroke],
                                           items: [(item: PageItem, aboveInk: Bool)], assetRoot root: URL?,
                                           scale: CGFloat = 2, opaque: Bool = true) -> UIImage? {
        let rect = bounds.insetBy(dx: -4, dy: -4)
        guard rect.width > 0, rect.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = opaque
        return UIGraphicsImageRenderer(size: rect.size, format: format).image { ctx in
            if opaque {
                UIColor.white.setFill()
                ctx.fill(CGRect(origin: .zero, size: rect.size))
            }
            PageObjectsRenderer.draw(items.filter { !$0.aboveInk }.map(\.item), in: ctx.cgContext, scale: 1,
                                     offset: rect.origin, assetRoot: root)
            // Nib Ink strokes as Nib draws them (PencilKit drew them as plain monolines),
            // straight into the context so the highlighter multiplies what is under it, in pixels so graphite keeps
            // its full-resolution grid. From the page's model.
            if !strokes.isEmpty {
                let cg = ctx.cgContext
                cg.saveGState()
                cg.scaleBy(x: 1 / scale, y: 1 / scale)
                SelectionInk.draw(strokes, rect: rect, scale: scale, in: cg)
                cg.restoreGState()
            }
            PageObjectsRenderer.draw(items.filter(\.aboveInk).map(\.item), in: ctx.cgContext, scale: 1,
                                     offset: rect.origin, assetRoot: root)
        }
    }

    // MARK: Colour

    /// The `Change Color` popover for a target, from the button tapped. Without the hook
    /// (a test host), the system picker.
    func pickColor(_ target: ColorTarget, from anchor: UIView) {
        let current: RGBA = switch target {
        case .selection: selectedColor() ?? RGBA(hex: "#1C1C1EFF")!
        case .text: RGBA(currentTextLook().color)
        case .textDefault: textDefaults.style.rgba
        case .shapeTool: shapeTool.rgba
        }
        guard let changeColor else { return showColorPicker(target) }
        // Beside or away from the selection, never over the bar (`placeBarPopover`).
        let place = placeBarPopover(from: anchor, size: Self.colorPopoverSize)
        shapeColorArrows = place.arrows
        changeColor(current, place.anchor, "Change Color") { [weak self] c, final in
            guard final else { return }
            self?.applyColor(c, target)
        }
    }

    /// The colour the selection shows (its first text box, shape or stroke).
    func selectedColor() -> RGBA? {
        for item in selectedItems() {
            switch item {
            case .text(let t): return t.style.rgba
            case .shape(let s): if let c = ShapeStyling.color(of: s) { return c }
            default: continue
            }
        }
        guard let sel = selection, let first = sel.strokes.first, let d = ink(sel), d.strokes.indices.contains(first)
        else { return nil }
        let c = d.strokes[first].color
        return RGBA(red: c.r, green: c.g, blue: c.b, alpha: c.a)
    }

    func applyColor(_ c: RGBA, _ target: ColorTarget) {
        switch target {
        case .selection: recolor(c)
        case .text: setTextColor(c)
        case .textDefault: setTextColor(c, toDefaults: true)
        case .shapeTool:
            shapeTool.rgba = c
            shapeTool.save()
            updateSubBars()
        }
    }

    func showColorPicker(_ target: ColorTarget) {
        colorPickerTarget = target
        let picker = UIColorPickerViewController()
        picker.supportsAlpha = false
        picker.delegate = self
        host.present(picker)
    }

    func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor,
                                   continuously: Bool) {
        guard !continuously, let target = colorPickerTarget else { return }
        applyColor(RGBA(color), target)
    }
}
