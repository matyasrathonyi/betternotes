import UIKit
import NibFormat
import NibEditing

/// Sticky notes: the Sticky Note tool's sub-bar of pastels, a tap places a 150 pt
/// note selected with the tool back on Lasso, the note bar (colour, collapse, cut, duplicate, delete,
/// more), its More menu, typing in it and the collapsed icon. A note is a `text` item with a
/// `sticky` member (FORMAT.md section 4).
extension ObjectsController {
    // MARK: Tool

    func stickySubBarItems() -> [ObjectSubBar.Item] {
        var items: [ObjectSubBar.Item] = []
        for (i, c) in StickyNotes.colors.enumerated() {
            if i == StickyNotes.pastels.count { items.append(.divider) }
            items.append(.swatch(id: "stickyTool.color.\(i)", label: StickyNotes.name(of: c), color: c.uiColor,
                                 selected: stickyTool.color == c) { [weak self] _ in
                guard let self else { return }
                stickyTool.color = c
                stickyTool.save()
                updateSubBars()
            })
        }
        return items
    }

    func placeStickyNote(at p: CGPoint, page: EditorPage) {
        guard page.objectsWritable, var objects = page.objects, let session else {
            return host.showError("Sticky notes cannot be added to this page.")
        }
        // Timed from the tap (`-NibPerfLog` logs it): `sticky.place` is the work on the main
        // thread, `sticky.visible` runs to the next frame, when the note is on screen.
        let start = CACurrentMediaTime()
        let note = StickyNotes.note(at: p, color: stickyTool.color, pageSize: CGSize(width: page.size.w, height: page.size.h))
        do { try PageObjectEditing.insert(.text(note), into: &objects, placement: .aboveInk) } catch { return }
        guard PerfLog.measure("sticky.commit", { commit(page.id, ink: nil, objects: objects, actionName: "Add Sticky Note") }),
              let j = session.index(of: page.id) else { return }
        // The note is selected and the tool goes back to Lasso.
        PerfLog.measure("sticky.tool") {
            setMode(.lasso)
            oneShotFinished?()
            setMode(.lasso)
        }
        setSelection(singleSelection(note.header.id, kind: .sticky, page: session.pages[j], session: session))
        PerfLog.log("sticky.place", since: start)
        guard PerfLog.isLogging else { return }
        let touch = stack.objectsSlot(for: page.id)?.overlay.tapTouchStart ?? start
        NextFrame.run {
            PerfLog.log("sticky.visible", since: start)
            PerfLog.log("sticky.touchToVisible", since: touch)
        }
    }

    // MARK: Bar

    func selectedNotes() -> [TextObject] {
        selectedItems().compactMap { if case .text(let t) = $0, t.isSticky { t } else { nil } }
    }

    /// Colour square, collapse, comment, handwriting in the note, divider, Cut, Duplicate, Delete,
    /// More. The fourth button is the handwriting toggle, lit while on.
    func stickyItems() -> [ObjectBar.Item] {
        let note = selectedNotes().first
        let color = note?.style.background ?? StickyNotes.defaultColor
        if isSelectionLocked(selection!) { return lockedItems(colorItem: stickyColorItem(color)) }
        let writing = stickyWritingOn
        return [
            stickyColorItem(color),
            .button(id: "sticky.collapse", symbol: note?.sticky?.collapsed == true ? "arrow.up.left.and.arrow.down.right"
                        : "arrow.down.right.and.arrow.up.left", label: note?.sticky?.collapsed == true ? "Expand" : "Collapse") { [weak self] in
                self?.setCollapsed(self?.selectedNotes().first?.sticky?.collapsed != true)
            },
            .button(id: "sticky.comment", symbol: hasComment ? "text.bubble.fill" : "text.bubble",
                    label: hasComment ? "Edit Comment" : "Add Comment") { [weak self] in self?.askForComment() },
            // A pen with a scribble, not a hand (which reads as panning).
            .button(id: "sticky.handwriting", symbol: "writing", label: "Handwriting in Note",
                    style: writing ? .selected : .normal) { [weak self] in self?.setStickyWriting(!writing) },
            .divider,
        ] + editActions(more: { [weak self] in self?.stickyMoreMenu() ?? [] })
    }

    /// The selected note lies under the ink, so the pen writes on it, and the writing inside
    /// it moves, resizes, copies and deletes with it (a tap selects the note with that ink).
    var stickyWritingOn: Bool {
        guard let id = selectedNotes().first?.header.id, let sel = selection, let session,
              let i = session.index(of: sel.pageID), let o = session.pages[i].objects else { return false }
        return PageObjectEditing.drawable(o).first { $0.item.id == id }?.aboveInk == false
    }

    func setStickyWriting(_ on: Bool) {
        guard let sel = selection, let session, let i = session.index(of: sel.pageID), var o = session.pages[i].objects else { return }
        let ids = Set(selectedNotes().map(\.header.id))
        do { try PageObjectEditing.setPlacement(ids, on ? .belowInk : .aboveInk, in: &o) } catch { return }
        guard commit(sel.pageID, ink: nil, objects: o, actionName: on ? "Handwriting in Note" : "No Handwriting in Note"),
              let j = session.index(of: sel.pageID) else { return clearSelection() }
        // Turning handwriting on hands over to the last writing tool, so a drag on the note
        // writes on it (with the note still selected under the Lasso, a finger drag moved the whole note).
        // The note stays under the ink; the Lasso moves it (with its handwriting) as before.
        if on {
            clearSelection()
            host.selectTool(host.tools().lastWritingTool)
            return
        }
        setSelection(singleSelection(sel.objectIDs[0], kind: .sticky, page: session.pages[j], session: session))
    }

    /// The strokes lying inside a note that is under the ink (its handwriting).
    func noteInk(_ id: String, page: EditorPage) -> IndexSet {
        guard let o = page.objects, let d = ink(of: page),
              let entry = PageObjectEditing.drawable(o).first(where: { $0.item.id == id }), !entry.aboveInk,
              case .text(let t) = entry.item, t.isSticky, t.sticky?.collapsed != true, !t.header.locked else { return [] }
        let box = LassoGeometry.bounds(of: CGRect(t.header.frame), rotation: t.header.rotation).insetBy(dx: -2, dy: -2)
        return IndexSet(d.strokes.indices.filter { box.contains(d.strokes[$0].bounds) })
    }

    /// The typing bar of a note starts with the note's style (its colour) and a divider.
    func stickyTypingLead() -> [ObjectBar.Item] {
        [
            .menu(id: "sticky.style", symbol: "sliders", label: "Sticky Note Style") { [weak self] in
                guard let self, let e = editing else { return [] }
                let current = e.style.background
                return [UIMenu(options: .displayInline, preferredElementSize: .small, children: StickyNotes.colors.map { c in
                    UIAction(title: StickyNotes.name(of: c), image: Self.square(c.uiColor), state: c == current ? .on : .off) { [weak self] _ in
                        guard let self, let e = editing else { return }
                        e.style.background = c
                        applyBoxLook(e)
                    }
                })]
            },
            .divider,
        ]
    }

    func stickyColorItem(_ color: RGBA) -> ObjectBar.Item {
        .square(id: "sticky.color", label: "Sticky Note Color", color: color.uiColor) { [weak self] in
            self?.stickyColorMenu() ?? []
        }
    }

    func stickyColorMenu() -> [UIMenuElement] {
        let current = selectedNotes().first?.style.background
        let swatches = StickyNotes.colors.map { c in
            UIAction(title: StickyNotes.name(of: c), image: Self.square(c.uiColor), state: c == current ? .on : .off) { [weak self] _ in
                self?.restyleNotes("Sticky Note Color") { $0.style.background = c }
            }
        }
        return [UIMenu(options: .displayInline, preferredElementSize: .small, children: swatches)]
    }

    /// Cut, Front, Back; Copy, Duplicate, Paste, Paste and Match Style, Lock Sticky Note; Writing
    /// Tools, Create Element; Edit Text; Collapse. Size and Shape are gone from
    /// the menu (the handles resize a note).
    func stickyMoreMenu() -> [UIMenuElement] {
        let note = selectedNotes().first
        let collapsed = note?.sticky?.collapsed == true
        var out: [UIMenuElement] = [topRow()] + editingRows(lock: lockAction("Lock Sticky Note"))
        // Writing Tools, Add to Image Playground (where the device has it) and Create Element;
        // Edit Text.
        out.append(UIMenu(options: .displayInline, children: [
            UIAction(title: "Writing Tools", image: NibIcon.image("apple.writing.tools")) { [weak self] _ in
                guard let self else { return }
                editSelectedText()
                guard let tv = editing?.textView else { return }
                tv.selectedRange = NSRange(location: 0, length: tv.textStorage.length)
                tv.showWritingTools(tv)
            },
        ] + imagePlaygroundRow() + [
            UIAction(title: "Create Element", image: NibIcon.image("star.square.on.square")) { [weak self] _ in self?.createElement() },
        ]))
        out.append(UIMenu(options: .displayInline, children: [
            UIAction(title: "Edit Text", image: NibIcon.image("character.cursor.ibeam")) { [weak self] _ in
                self?.editSelectedText()
            },
        ]))
        out.append(UIMenu(options: .displayInline, children: [
            UIAction(title: collapsed ? "Expand" : "Collapse",
                     image: NibIcon.image(collapsed ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left")) { [weak self] _ in
                self?.setCollapsed(!collapsed)
            },
        ]))
        return out
    }

    // MARK: Changes

    func restyleNotes(_ actionName: String, _ change: (inout TextObject) -> Void) {
        guard var sel = selection, let session, let i = session.index(of: sel.pageID), var o = session.pages[i].objects else { return }
        var changed: [PageItem] = []
        for var t in selectedNotes() {
            let before = t
            change(&t)
            guard t != before else { continue }
            t.header.modifiedAt = .nibNow()
            changed.append(.text(t))
        }
        guard !changed.isEmpty else { return }
        PageObjectEditing.replace(changed, in: &o)
        guard commit(sel.pageID, ink: nil, objects: o, actionName: actionName), let j = session.index(of: sel.pageID) else {
            return clearSelection()
        }
        sel.bounds = selectionBounds(strokes: sel.strokes, objectIDs: sel.objectIDs, page: session.pages[j])
        selection = sel
        showSelection()
    }

    /// Collapse a note to its icon, or open it again.
    func setCollapsed(_ collapsed: Bool) {
        restyleNotes(collapsed ? "Collapse" : "Expand") { t in
            var s = t.sticky ?? StickyNote()
            s.collapsed = collapsed
            t.sticky = s
        }
        // A collapsed note is left as its small icon, not
        // selected under a full bar.
        if collapsed { clearSelection() }
    }

    /// A rounded square in `color` (the note bar's colour button and its menu).
    static func square(_ color: UIColor) -> UIImage {
        let size = CGSize(width: 24, height: 24)
        return UIGraphicsImageRenderer(size: size).image { _ in
            color.setFill()
            let p = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1), cornerRadius: 5)
            p.fill()
            UIColor(white: 0, alpha: 0.15).setStroke()
            p.lineWidth = 0.5
            p.stroke()
        }.withRenderingMode(.alwaysOriginal)
    }
}

/// The collapsed note icon, drawn in code: a small rounded square in the note's colour with a dark
/// outline and a folded bottom-right corner (14 pt with a 1 pt near-black
/// outline; Nib drew a 20 pt shadowed note). Drawn inset in the 24 pt icon
/// area, which stays the tap target.
nonisolated enum StickyIcon {
    static func draw(_ color: RGBA, in ctx: CGContext, rect: CGRect) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let r = rect.insetBy(dx: rect.width * 0.14, dy: rect.height * 0.14)
        let line = r.width * 0.07
        let body = r.insetBy(dx: line / 2, dy: line / 2)
        let radius = body.width * 0.24
        let fold = body.width * 0.3
        // The outline: rounded on three corners, the bottom-right cut for the fold.
        let p = CGMutablePath()
        p.move(to: CGPoint(x: body.minX + radius, y: body.minY))
        p.addArc(tangent1End: CGPoint(x: body.maxX, y: body.minY), tangent2End: CGPoint(x: body.maxX, y: body.maxY), radius: radius)
        p.addLine(to: CGPoint(x: body.maxX, y: body.maxY - fold))
        p.addLine(to: CGPoint(x: body.maxX - fold, y: body.maxY))
        p.addArc(tangent1End: CGPoint(x: body.minX, y: body.maxY), tangent2End: CGPoint(x: body.minX, y: body.minY), radius: radius)
        p.addArc(tangent1End: CGPoint(x: body.minX, y: body.minY), tangent2End: CGPoint(x: body.maxX, y: body.minY), radius: radius)
        p.closeSubpath()
        ctx.setFillColor(color.uiColor.cgColor)
        ctx.addPath(p)
        ctx.fillPath()
        // The folded flap, a shade darker, outlined like the note.
        let f = CGMutablePath()
        f.move(to: CGPoint(x: body.maxX, y: body.maxY - fold))
        f.addLine(to: CGPoint(x: body.maxX - fold, y: body.maxY - fold))
        f.addLine(to: CGPoint(x: body.maxX - fold, y: body.maxY))
        f.closeSubpath()
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.18))
        ctx.addPath(f)
        ctx.fillPath()
        let ink = CGColor(gray: 0.1, alpha: 0.9)
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(line)
        ctx.setLineJoin(.round)
        ctx.addPath(p)
        ctx.addPath(f)
        ctx.strokePath()
    }
}

/// DEBUG timing (`-NibPerfLog`): runs `work` at the next display frame, the first one that shows what
/// the current run loop turn changed (a transaction's completion would wait for its animations too).
@MainActor
private final class NextFrame: NSObject {
    private var work: (() -> Void)?
    private var link: CADisplayLink?

    static func run(_ work: @escaping () -> Void) {
        let probe = NextFrame()
        probe.work = work
        let link = CADisplayLink(target: probe, selector: #selector(fire))
        probe.link = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func fire() {
        link?.invalidate()
        link = nil
        work?()
        work = nil
    }
}
