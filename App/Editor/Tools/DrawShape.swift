import UIKit
import NibFormat
import NibEditing
import NibShapes
import NibInk
import NibStroke
import NibInkFile
import NibTips

/// `Fill Color`: the light fill a closed snapped shape gets.
struct ShapeFill {
    var fitted: FittedShape
    var color: RGBA
    /// The creation date of every stroke of its outline (the eraser finds the outline by it).
    var outlineDate: Date
}

extension EditorViewController {
    /// Snap to Other Shapes: corners and line ends on page `id`: shapes snapped in this window, and the
    /// unrotated shape objects of the page (line and polygon points, rectangle corners).
    func anchors(on id: PageID) -> [CGPoint] {
        var out = shapeAnchors[id] ?? []
        guard let s = session, let i = s.index(of: id), let objects = s.pages[i].objects else { return out }
        for case .shape(let shape) in PageObjectEditing.drawable(objects).map(\.item) where shape.header.rotation == 0 {
            let f = CGRect(shape.header.frame)
            switch shape.shape {
            case .line, .polygon:
                out += (shape.points ?? []).compactMap { p in
                    p.count >= 2 ? CGPoint(x: f.minX + p[0] * f.width, y: f.minY + p[1] * f.height) : nil
                }
            case .rectangle, .roundedRectangle:
                out += [CGPoint(x: f.minX, y: f.minY), CGPoint(x: f.maxX, y: f.minY),
                        CGPoint(x: f.maxX, y: f.maxY), CGPoint(x: f.minX, y: f.maxY)]
            default:
                break
            }
        }
        return out
    }

    /// The strokes a snapped shape becomes: one along `points`, or with Draw Shape's Dashed or Dotted
    /// style one short stroke per dash or dot (shapes get dashes as short PencilKit
    /// strokes; pen ink waits for the ink renderer). Each is marked as a shape (`EngineInk.markedShape`), for Erase
    /// Shapes and Highlighter. The caller gives them the outline's date.
    func shapeStrokes(along points: [CGPoint], closed: Bool, like template: EngineStroke,
                      arrow: FittedArrow? = nil) -> [EngineStroke] {
        let width = tools.preset(for: .drawShape)?.width ?? 1
        // A dashed arrow: the shaft dashed, the head solid.
        if let arrow, tools.tool == .drawShape, tools.drawShapeDash != .solid {
            let shaft = FittedShape.line(start: arrow.start, end: arrow.tip).outline(spacing: InkSnapping.outlineSpacing).points
            let head = [arrow.barbs[0], arrow.barbs[0], arrow.tip, arrow.tip, arrow.tip, arrow.barbs[1], arrow.barbs[1]]
            let pieces = InkSnapping.dashes(shaft, closed: false, dash: tools.drawShapeDash, width: width) ?? [shaft]
            return (pieces + [head]).map { EngineInk.markedShape(EngineInk.replacement(along: $0, like: template)) }
        }
        guard tools.tool == .drawShape,
              let pieces = InkSnapping.dashes(points, closed: closed, dash: tools.drawShapeDash, width: width) else {
            return [EngineInk.markedShape(EngineInk.replacement(along: points, like: template))]
        }
        return pieces.map { EngineInk.markedShape(EngineInk.replacement(along: $0, like: template)) }
    }

    /// The snapped outline stays ink (erasable like any stroke); the fill is a shape object without an
    /// outline under the ink, made with the AutoShape geometry. Both are one undo step. False when the
    /// page cannot take objects (the caller then records the ink alone).
    func commitShapeFill(_ fill: ShapeFill, drawing: NibDrawing, page: PageID) -> Bool {
        guard let s = session, let i = s.index(of: page), s.pages[i].objectsWritable, s.pages[i].isWritable,
              var objects = s.pages[i].objects else { return false }
        let tool = ShapeToolState(mode: .autoShape, width: 1, rgba: fill.color)
        guard var shape = AutoShape.object(from: fill.fitted, tool: tool) else { return false }
        shape.stroke = nil
        shape.fill = ShapeStyling.defaultFill(for: fill.color)
        InkFills.tag(&shape, outlineDate: fill.outlineDate)
        guard shape.fill != nil else { return false }
        do { try PageObjectEditing.insert(.shape(shape), into: &objects, placement: .belowInk) } catch { return false }
        return s.commitPage(page, ink: drawing, objects: objects, actionName: "Draw Shape")
    }
}

// MARK: Erasing a shape's fill with its outline

extension EditorViewController {
    /// What the eraser rules see of strokes: the selection's view (creation date, drawn box and half width).
    /// Without the half width a thick outline on a small shape did not match its fill, so erasing the outline
    /// left the fill behind.
    static func fillRuleStrokes(_ d: NibDrawing, fills: [ShapeObject]) -> [InkFills.Stroke] {
        ObjectsController.fillRuleStrokes(d, fills: fills)
    }

    /// An erase on page `id` that removed a shape's whole outline (or passed over its fill,
    /// `touched`) removes the fill too, in the same undo step as the ink. A fill whose tool the eraser
    /// filter turns off stays. Returns true when it committed the change itself. `eraser`: the tool state the
    /// gesture erased with (a Nib Ink erase lands 0.12 s after the lift, perhaps after a tool switch).
    /// `tape`: strips the same movement passed over, removed in the same step.
    func commitEraseWithFills(_ id: PageID, before: NibDrawing, after: NibDrawing, touched: Set<String>,
                              tape strips: Set<String> = [], eraser: ToolState? = nil) -> Bool {
        noteTipErase(id, before: before, after: after) // tip 3 counts erases (onboarding L3)
        let tools = eraser ?? self.tools
        guard tools.tool == .eraser, let s = session, let i = s.index(of: id), s.pages[i].objectsWritable,
              var objects = s.pages[i].objects else { return false }
        let tapeGone = strips.isEmpty ? 0 : TapeEditing.remove(strips, from: &objects)
        let fills = InkFills.fills(in: objects)
        guard !fills.isEmpty || tapeGone > 0 else { return false }
        let beforeRule = Self.fillRuleStrokes(before, fills: fills), afterRule = Self.fillRuleStrokes(after, fills: fills)
        let orphaned = fills.isEmpty ? [] : InkFills.orphaned(fills, before: beforeRule, after: afterRule)
        // The eraser filter: a fill belongs to the tool of its outline (Draw Shape draws with the pen's ink). A fill the
        // eraser passed over is a shape: Erase Shapes and Highlighter off keeps it. One whose outline the
        // eraser took goes with it.
        let rule = EraserRule(tools)
        let gone = orphaned.union(touched).filter { fid in
            guard let f = fills.first(where: { $0.header.id == fid }) else { return false }
            let tool = InkFills.outline(of: f, in: beforeRule).first.map { before.strokes[$0].tool.filterTool } ?? .pen
            return orphaned.contains(fid) ? tools.eraserErases(tool) : rule.takesFill(outlineTool: tool)
        }
        guard !gone.isEmpty || tapeGone > 0 else { return false }
        var drawing = after
        // The Stroke eraser takes the outline of a fill it passed over (the shape is one thing).
        if tools.eraserMode == .stroke {
            let outlines = Set(fills.filter { touched.contains($0.header.id) && gone.contains($0.header.id) }
                .flatMap { InkFills.outline(of: $0, in: afterRule) })
            if !outlines.isEmpty {
                drawing = after.filtered { i, _, _ in !outlines.contains(i) }
            }
        }
        if !gone.isEmpty { PageObjectEditing.remove(gone, from: &objects) }
        let inkChanged = drawing != before
        stack.setCanvasPreview(drawing, for: id)
        return s.commitPage(id, ink: inkChanged ? drawing : nil, objects: objects, actionName: "Erase")
    }
}

extension EditorViewController {
    /// The eraser passed over fills that no ink change of its gesture took: they go now, with
    /// their outline for the Stroke eraser, as one step. Fills already gone are skipped.
    func eraseTouchedFills(_ id: PageID, _ ids: Set<String>) {
        // Nib Ink: the engine erase of the same gesture lands 0.12 s later; the fills go with it.
        if joinPendingEngineErase(id, fills: ids) { return }
        guard let s = session, let i = s.index(of: id), let objects = s.pages[i].objects else { return }
        let present = Set(InkFills.fills(in: objects).map(\.header.id)).intersection(ids)
        guard !present.isEmpty else { return }
        let drawing = s.pages[i].ink ?? NibDrawing()
        if commitEraseWithFills(id, before: drawing, after: drawing, touched: present) {
            scheduleThumbnailRefresh(id)
            refresh()
        }
    }
}

// MARK: Snapping while the pen rests

extension EditorViewController {
    /// Draw and Hold: when the pen rests on a stroke that makes a shape, the shape appears
    /// at once, with the pen still down. The stroke in progress is cancelled (it never reaches the page)
    /// and the clean shape goes through the normal ink path, so it is one undo step with its fill, dashes
    /// and Snap to Other Shapes. The rest of the touch draws nothing. A stroke that makes no shape goes on
    /// as drawn (and is judged again when the pen lifts).
    ///
    /// With Nib Ink the engine's live stroke is cancelled through its input (the surface drops
    /// it) and the snapped outline lands as engine strokes in the same run loop turn, so one frame swaps
    /// the drawn stroke for the shape. Only Nib Ink draws, so a hold without a Nib Ink
    /// stroke under the pen (no Metal renderer) snaps nothing, and PencilKit's drawing gesture is never turned on.
    func snapDuringHold(_ canvas: PageCanvasView) {
        guard let id = canvas.pageID, !stack.isInkBlocked, canvas.inkInput.isEnabled,
              let engine = Self.inkEngineStyle(for: tools), canvas.inkInput.builder != nil else { return }
        let straightHighlighter = tools.tool == .highlighter && tools.highlighterStraightLine
        guard tools.tool == .drawShape || (tools.tool.drawsInk && tools.tool != .tape && tools.drawAndHold && !straightHighlighter),
              let s = session, let i = s.index(of: id), s.pages[i].isWritable else { return }
        let samples = canvas.strokeTracker.samples
        let now = CACurrentMediaTime()
        let anchors = tools.snapToOtherShapes ? anchors(on: id) : []
        guard samples.count >= 3,
              InkSnapping.snapShape(samples: samples, liftTime: now, strokePoints: nil, requireHold: true, anchors: anchors,
                                    holdRadius: canvas.holdRadius) != nil
        else { return }
        // The stroke drawn so far, in the tool's ink, with its real timing (the hold trim reads it).
        let t0 = samples[0].t
        let drawn = engineHoldStroke(engine, canvas: canvas, fallback: samples.map { ($0.point, $0.t - t0) })
        // Tracking ends first, so a cancelled stroke reported straight away is not snapped again.
        canvas.strokeTracker.cancel()
        // An earlier engine lift still waiting for its model commit lands first (the page below is complete).
        flushPendingEngineCommit()
        // The page as it was before this stroke, taken before the cancel.
        let full = stack.slot(for: id)?.model ?? s.pages[i].ink ?? NibDrawing()
        // Toggling the input resets it: it reports a cancel (onFinish(nil)), the surface drops the live
        // stroke and the editor commits nothing for it; the rest of the touch is not tracked again.
        canvas.inkInput.isEnabled = false
        canvas.inkInput.isEnabled = true
        processInk(id, drawing: full.appending(drawn),
                   finished: StrokeTracker.Finished(samples: samples, liftTime: now), canvas: canvas, changeStart: now)
        PageCanvasView.noteHoldSnap()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        AppTips.center.used(.shapeHold) // tip 2: held for a clean shape (onboarding L3)
    }
}
