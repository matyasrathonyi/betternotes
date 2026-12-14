import UIKit
import NibEditing
import NibStroke
import NibInk

/// Nib's own stroke engine, Nib Ink: the only ink engine. Every pen
/// (ball, fountain, brush), the highlighter, the pencil, Draw Shape and tape draw through it in every build, the App
/// Store Release build included. PencilKit never takes the pen: page canvases keep its drawing gesture off.
///
/// Without Nib's Metal renderer (`InkRenderer.shared == nil`: no Metal device or a pipeline failed to build) no tool
/// draws: `style(for:)` is nil, so the page input stays off, and PencilKit's gesture is off as for every tool. The
/// page's stored ink is untouched and still saved as it was.
enum InkEngine {
    /// Nib Ink can draw: its Metal renderer exists.
    static var isAvailable: Bool { InkRenderer.shared != nil }

    /// The engine tool for the editor's tool, nil for tools that have none (eraser, lasso, tape, shapes).
    static func engineTool(for tools: ToolState) -> EngineTool? {
        switch tools.tool {
        case .pen:
            switch tools.penType {
            case .ball: .ballPen
            case .fountain: .fountainPen
            case .brush: .brushPen
            }
        case .highlighter: .highlighter
        case .pencil: .pencil
        case .lasso, .eraser, .tape, .drawShape: nil
        }
    }

    /// Whether `tools`' width slot draws at fixed millimetres now (`SlotWidths.millimetres(slotPoints:)`):
    /// every pen, the highlighter and the pencil. Then the
    /// toolbar labels show those millimetres and the slider spans 0.10 to 2.00 mm
    /// (`SlotWidths.slotSliderPoints`).
    static func drawsMillimetreSlots(_ tools: ToolState) -> Bool {
        engineTool(for: tools) != nil
    }

    /// The millimetres a slot of `tools` draws at with millimetre widths, nil when it does not
    /// (`drawsMillimetreSlots`).
    static func slotMillimetres(slotPoints: Double, for tools: ToolState) -> Double? {
        guard drawsMillimetreSlots(tools) else { return nil }
        switch engineTool(for: tools) {
        case .highlighter: return HighlighterInk.widthUnits(slot: slotPoints) * SlotWidths.millimetresPerUnit
        case .pencil: return PencilGrain.widthUnits(slot: slotPoints) * SlotWidths.millimetresPerUnit
        default: return SlotWidths.millimetres(slotPoints: slotPoints)
        }
    }

    /// The thickness slider's range for `tools` when it draws with millimetre widths, else nil.
    static func millimetreSliderPoints(for tools: ToolState) -> ClosedRange<Double>? {
        guard drawsMillimetreSlots(tools) else { return nil }
        switch engineTool(for: tools) {
        case .highlighter: return HighlighterInk.sliderPoints
        case .pencil: return PencilGrain.sliderPoints
        default: return SlotWidths.slotSliderPoints
        }
    }

    /// The engine style for the current tool, or nil when it has none (eraser, lasso, tape, Draw Shape) or Nib Ink
    /// cannot draw (`isAvailable`).
    static func style(for tools: ToolState) -> StrokeStyle? {
        guard isAvailable, let tool = engineTool(for: tools) else { return nil }
        let preset = tools.activePreset ?? ToolState.defaultPen
        let c = preset.color.components ?? (0x1E / 255, 0x1B / 255, 0x1B / 255, 1)
        let color = InkColor(r: c.red, g: c.green, b: c.blue, a: c.alpha)
        switch tool {
        case .ballPen:
            let feel = tools.feel(for: .ball)
            let width = SlotWidths.ballPenWidth(slotPoints: preset.width, pageWidth: referencePageWidth)
            return StrokeStyle(tool: .ballPen, color: color, width: width,
                               // The ball pen: constant width, Stroke Stabilization only (the one slider its
                               // popover shows, fix/pen-sliders-nib-ink).
                               stabilization: feel.stabilization)
        case .fountainPen, .brushPen:
            // The width model is the pen's pressure profile (`tuning(for:pageWidth:)`): `width` is the width at
            // pressure 0.5 for the slot's millimetres (SlotWidths.pressurePenWidth), for
            // `referencePageWidth`; `feel` carries Tip Flatness for the fountain's nib, which turns with the
            // Pencil Pro's roll under React to Pen Rotation.
            let pen: PressurePen = tool == .fountainPen ? .fountain : .brush
            let feel = tools.feel(for: tool == .fountainPen ? .fountain : .brush)
            // fix/pen-sliders-nib-ink: every slider the popover shows changes the ink (StrokeBuilder: the width
            // model's tapers and pressure swing, the nib's flatness); at the defaults the ink is as before.
            return StrokeStyle(tool: tool, color: color,
                               width: SlotWidths.pressurePenWidth(pen, slotPoints: preset.width,
                                                                       pageWidth: referencePageWidth),
                               stabilization: feel.stabilization,
                               feel: InkFeel(tipSharpness: feel.tipSharpness, pressureSensitivity: feel.pressureSensitivity,
                                             tipFlatness: feel.tipFlatness),
                               followsRoll: tool == .fountainPen && tools.reactToPenRotation)
        case .highlighter:
            // Constant width, slots of 12, 24, 36 units (2.3, 4.6, 6.9 mm) at Nib's three
            // slots. The colour stays the preset's; the highlighter surface draws its swatch at opacity
            // 0.5 (InkHighlightSurface.ink).
            return StrokeStyle(tool: tool, color: color, width: HighlighterInk.lineWidth(slot: preset.width),
                               stabilization: tools.highlighterStabilization)
        case .pencil:
            // Pencil slots (0.3, 0.9, 1.5 mm) at Nib's three slots; the swatches draw as their
            // stored colours. The stamp model reads force, tilt and finger per stroke.
            InkGraphitePass.startLoading()
            return StrokeStyle(tool: tool, color: color, width: PencilGrain.lineWidth(slot: preset.width),
                               stabilization: 0)
        }
    }

    /// The engine style for an editor's tool (notebook pages and whiteboards), nil for tools that draw no ink (eraser,
    /// lasso) or when Nib Ink cannot draw (`isAvailable`): the per-tool styles of `style(for:)`, plus Draw Shape.
    /// Draw Shape draws even-width lines, which is the ball pen's look, at the Draw Shape preset's width and
    /// colour and without the pen's feel. Its strokes are stored as ball pen strokes.
    ///
    /// Tape takes the pen through the engine input too, so its points are the engine's: the live strip
    /// (`TapeController`'s preview) and the strip made at the lift come from the same points. Its engine stroke is
    /// fully transparent: the strip preview is what shows, and the stroke never reaches the ink.
    static func editorStyle(for tools: ToolState) -> StrokeStyle? {
        // The colour on the ink file's 8-bit grid from the first point: the stroke the page holds is the one its file
        // reads back, and nothing rounds it twice.
        guard var s = unsnappedEditorStyle(for: tools) else { return nil }
        s.color = InkGrid.snapped(s.color)
        return s
    }

    private static func unsnappedEditorStyle(for tools: ToolState) -> StrokeStyle? {
        guard tools.tool == .drawShape || tools.tool == .tape else {
            // The pens draw their Stroke Settings style (dashed, dotted) on Nib Ink.
            guard var s = style(for: tools) else { return nil }
            if tools.tool == .pen { s.dash = EditorViewController.penDash(tools.penDash) }
            return s
        }
        guard isAvailable else { return nil }
        if tools.tool == .tape { return StrokeStyle(tool: .ballPen, color: InkColor(r: 0, g: 0, b: 0, a: 0), width: 1) }
        let preset = tools.activePreset ?? ToolState.defaultPen
        let c = preset.color.components ?? (0x1E / 255, 0x1B / 255, 0x1B / 255, 1)
        // The ball pen's width rule.
        let width = SlotWidths.ballPenWidth(slotPoints: preset.width, pageWidth: referencePageWidth)
        return StrokeStyle(tool: .ballPen, color: InkColor(r: c.red, g: c.green, b: c.blue, a: c.alpha), width: width)
    }

    /// The builder's shaping for a stroke of `style` on a page `pageWidth` points wide (the input asks per
    /// stroke). Ball pen: `tunedBallPen`; fountain and brush: the pressure pen profiles.
    nonisolated static func tuning(for style: StrokeStyle, pageWidth: Double) -> StrokeBuilder.FilterTuning {
        let w = pageWidth.isFinite && pageWidth > 0 ? pageWidth : referencePageWidth
        var t: StrokeBuilder.FilterTuning
        switch style.tool {
        case .ballPen: t = .tunedBallPen(pageWidth: w)
        case .highlighter, .pencil: return .standard
        case .fountainPen: t = .tunedFountainPen(pageWidth: w)
        case .brushPen: t = .tunedBrushPen(pageWidth: w)
        }
        if straightTipTail { t.tipTail = .straight }
        return t
    }

    /// `-inkTipTail r7` at launch: the predicted tail drawn the older way (UIKit's points, one straight piece)
    /// instead of laid along the pen's curvature (`StrokeBuilder.TipTail.arc`), for an A/B on the device.
    nonisolated static let straightTipTail: Bool = UserDefaults.standard.string(forKey: "inkTipTail") == "r7"

    /// `style` for a page `pageWidth` points wide (the input asks per stroke, before `tuning`). Pen
    /// widths scale with the page (`SlotWidths`): `style(for:)` gives them for `referencePageWidth`.
    nonisolated static func style(_ style: StrokeStyle, pageWidth: Double) -> StrokeStyle {
        let slotWidthApplies = style.tool == .fountainPen || style.tool == .brushPen || style.tool == .ballPen
        guard slotWidthApplies, pageWidth.isFinite, pageWidth > 0, pageWidth != referencePageWidth else { return style }
        var s = style
        s.width *= pageWidth / referencePageWidth
        return s
    }

    /// The page width `style(for:)` sizes pen widths for (US Letter, Nib's default page).
    nonisolated static let referencePageWidth = 612.0
}

extension EngineTool {
    // shortName and init(shortName:) live in NibStroke (EngineToolNames.swift).

    /// The tool's name in the editor.
    var title: String {
        switch self {
        case .ballPen: "Ball Pen"
        case .fountainPen: "Fountain Pen"
        case .brushPen: "Brush Pen"
        case .highlighter: "Highlighter"
        case .pencil: "Pencil"
        }
    }
}

/// Target of a canvas's hover recognisers (recordings, the engine's hover wake, the field log). In every build
/// the engine's hover wake (`onHoverForEngine`) is part of Nib Ink's input.
final class InkHoverTarget: NSObject {
    var onHover: ((UIHoverGestureRecognizer) -> Void)?
    var onHoverForEngine: ((UIHoverGestureRecognizer) -> Void)?
    var onFieldHover: ((UIHoverGestureRecognizer) -> Void)?
    @objc func hovered(_ g: UIHoverGestureRecognizer) { onHover?(g) }
    @objc func hoveredForEngine(_ g: UIHoverGestureRecognizer) { onHoverForEngine?(g) }
}

/// Whether the Apple Pencil hovers close over a page (no settle work just before it
/// lands). Fed by a hover recogniser on each page canvas (Pencil only, DEBUG builds where the engine
/// exists; Apple Pencil Pro and the 2nd generation on M-series iPads report hover).
@MainActor enum InkHover {
    /// zOffset (0 at the glass, 1 at the top of the hover range) under which the Pencil counts as near.
    static let nearZ = 0.5
    private static var last: (time: CFTimeInterval, z: Double, inside: Bool) = (0, 1, false)

    static func note(_ g: UIHoverGestureRecognizer) {
        let inside = g.state == .began || g.state == .changed
        last = (CACurrentMediaTime(), Double(g.zOffset), inside)
    }

    /// Near now: inside the hover range, low, and reported within the last 0.25 s.
    static var isNear: Bool {
        last.inside && last.z < nearZ && CACurrentMediaTime() - last.time < 0.25
    }
}
