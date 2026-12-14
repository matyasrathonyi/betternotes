import UIKit
import NibEditing
import NibFormat
import NibStroke
import NibInk
import NibInkFile

/// Whiteboards on Nib Ink: the board editor's side of the engine, as
/// `EditorViewController+Ink.swift` is the notebook's. Strokes and erasers work on the board's model (`NibDrawing`, in
/// `BoardInkLayer`); every ink change lands in the board's document as one undo step (`BoardObjectsDocument.apply`),
/// holding the same value.
extension WhiteboardViewController {
    /// Hooks the board view's engine callbacks to the editor. Called once from `viewDidLoad`.
    /// PencilKit conversions on the pen and eraser paths count for the board (`EngineInk.countsScope`, stage 5f tests).
    func connectBoardInk() {
        boardView.onEngineStroke = { [weak self] stroke in
            EngineInk.$countsScope.withValue(true) { self?.commitBoardStroke(stroke) }
        }
        boardView.onEraserTouches = { [weak self] phase, points in
            EngineInk.$countsScope.withValue(true) { self?.boardEraserTouches(phase, points) }
        }
    }

    /// Whether the board takes ink now (writable, not Read Only, not the laser, and the device takes ink at all).
    private var boardTakesInk: Bool {
        boardView.inkEnabled && isWritable && !isViewOnly && current != nil && InkInputMode.allowsInk
    }

    /// Pushes the current tool to the board view: its engine style (or none: the tool draws nothing), Nib's eraser,
    /// and the hover shadow's look. Part of `applyTools`.
    func applyBoardInkTool() {
        boardView.nibErases = tools.tool == .eraser
        boardView.engineStyle = Self.boardEngineStyle(for: tools)
        boardView.inkInput.usesPrediction = tools.reducesLatency(.pen)
        // A board has no page width: widths are the reference page's (FORMAT.md section 10), as the input draws them.
        boardHoverLook = tools.tool == .tape ? nil : boardView.engineStyle.map(EditorViewController.hoverLook)
        HoverShadow.applyAll()
    }

    /// The board's engine style: a page's (`InkEngine.editorStyle`), except tape. A board has no live strip preview, so
    /// tape draws its stroke in the tape's colour and width while the pen is down (as PencilKit's monoline did), and
    /// the stroke becomes a strip at the lift.
    static func boardEngineStyle(for tools: ToolState) -> StrokeStyle? {
        guard var style = InkEngine.editorStyle(for: tools) else { return nil }
        if tools.tool == .tape {
            let preset = tools.activePreset ?? ToolState.defaultPen
            let c = preset.color.components ?? (0, 0, 0, 1)
            style.color = InkColor(r: c.red, g: c.green, b: c.blue, a: c.alpha)
            style.width = max(1, Double(preset.width))
        }
        return style
    }

    // MARK: Strokes

    /// A finished engine stroke: tape becomes a strip; any other stroke stays on the surface (already drawn with the
    /// same pieces) and lands in the board's document as one "Ink" step.
    func commitBoardStroke(_ stroke: EngineStroke?) {
        let layer = boardView.ink
        guard let stroke, !stroke.points.isEmpty, boardTakesInk else {
            if stroke != nil { layer.dropLive() }
            return
        }
        if tools.tool == .tape {
            layer.dropLive()
            engineTape(stroke.pagePoints.map { CGPoint(x: $0.x, y: $0.y) })
            return
        }
        // The document's ink plus the stroke: while the board shows something else (a lifted
        // selection's preview) that is not what is committed. When it shows the document's ink, the layer's model is
        // exactly that plus the stroke, and the document takes the same value (the arrays stay shared).
        let date = Date()
        let showsModel = layer.model.sharesStorage(with: doc.committedInk)
        layer.append(stroke, createdAt: date)
        if showsModel {
            doc.apply(ink: layer.model, items: nil, actionName: "Ink", shown: true)
        } else {
            doc.apply(ink: doc.committedInk.appending(stroke, createdAt: date), items: nil, actionName: "Ink")
        }
    }

    // MARK: Erasers

    /// Eraser touches on the board (content points): Nib's circle, every mode, as on a page (`engineEraserTouches`).
    /// The board shows the result at once; the document takes the gesture at the lift as one "Erase" step.
    func boardEraserTouches(_ phase: UITouch.Phase, _ points: [CGPoint]) {
        guard tools.tool == .eraser, boardView.nibErases, boardTakesInk, boardView.overlayMode == .off else {
            if phase == .ended || phase == .cancelled { boardErase = nil }
            return
        }
        let layer = boardView.ink
        switch phase {
        case .began:
            // The eraser starts from the document's ink, never from a lifted selection's preview.
            if !layer.model.sharesStorage(with: doc.committedInk) { boardView.setDrawingQuietly(doc.committedInk) }
            var e = layer.beginErase(cached: boardEraseCache)
            boardEraseCache = nil
            e?.last = points.last
            boardErase = BoardErase(ink: e)
            eraseBoard(along: points)
        case .moved:
            eraseBoard(along: points)
        case .ended:
            eraseBoard(along: points)
            guard let e = boardErase else { return }
            boardErase = nil
            boardEraseCache = e.ink?.session
            if e.ink?.changed == true {
                doc.apply(ink: layer.model, items: nil, actionName: "Erase", shown: true)
            }
            // Auto-Deselect: back to the tool before the eraser (PencilKit's tool-use callback never comes).
            var t = tools
            if t.finishedErasing() { DispatchQueue.main.async { [weak self] in self?.apply(t) } }
        default:
            if let ink = boardErase?.ink { layer.cancelErase(ink) }
            boardErase = nil
        }
    }

    /// Undo or redo while the Pencil is still erasing. The gesture held the strokes from before the
    /// undo and would put the undone ink back at the next move and commit it at the lift; it ends here instead (what
    /// it erased so far is already shown and the undo replaces it).
    func dropEraseInProgress() {
        boardErase = nil
        boardEraseCache = nil
    }

    /// The eraser's radius in content points: its size on screen at the board's zoom.
    var boardEraserRadius: Double { tools.eraserRadius(screenScale: Double(boardView.zoom)) }

    private func eraseBoard(along points: [CGPoint]) {
        guard var e = boardErase, !points.isEmpty else { return }
        boardErase = nil
        defer { boardErase = e }
        let layer = boardView.ink
        let rule = EraserRule(tools)
        let radius = boardEraserRadius
        if var ink = e.ink {
            e.ink = nil
            layer.erase(&ink, along: points, radius: radius, mode: EngineInkLayer.eraseMode(tools), erases: { rule.takes($0) })
            e.ink = ink
        }
    }
}

/// One eraser gesture on a board (nil when the board has no strokes).
struct BoardErase {
    var ink: BoardInkLayer.Erase?
}

extension WhiteboardViewController: HoverShadowHost {
    var hoverShadowLook: HoverShadow.Look? {
        EditorViewController.hoverShadowLook(tools, eraserRadius: boardEraserRadius, engineLook: boardHoverLook)
    }

    var toolShadowSilhouette: ToolSilhouette? {
        ToolSilhouette.held(tools, laser: laser.isActive, objectsMode: objects.mode)
    }
}
