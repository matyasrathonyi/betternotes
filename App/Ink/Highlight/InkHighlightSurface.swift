import UIKit
import Metal
import QuartzCore
import NibStroke

/// The highlighter strokes of one page slot on Nib Ink, in their own Metal layer under the ink
/// layer.
///
/// The layer is opaque and holds a factor image (`InkHighlightPass`); its `compositingFilter` is multiply, so
/// the paper, the PDF and the page background under it are multiplied. Pen ink
/// lives in the ink layer above it and is not tinted. The surface owns the camera: it calls `encode` with
/// the frame's uniforms and drawable in the same command buffer and transaction as the ink layer, so both
/// layers always show the same camera and the same moment.
///
/// Strokes follow the surface's lifecycle: the page's finished highlighter strokes, the ones that ended under
/// the pen and wait for the editor (`ended`, drawn with the pieces their frames drew, so a lift changes no
/// pixel), and the stroke under the pen.
@MainActor final class InkHighlightSurface {
    let layer = CAMetalLayer()
    /// Built on first use, not when a page slot is made: its pipelines compile in `InkMetalWarmup` off the main
    /// thread from launch, and a synchronous compile in the first open held the main thread for seconds.
    private var pass: InkHighlightPass? { InkHighlightPass.shared }
    private var multiplyMode: InkHighlightPass.Mode { InkHighlightPass.shared?.defaultMode ?? .passes }
    /// Always the multiply route: the highlighter is a Nib Ink tool in every build (the
    /// engine tool set that could take it off, and with it the plain overlay route of defaults v5, is gone).
    private var mode: InkHighlightPass.Mode { multiplyMode }

    private var finished: [InkHighlightPass.Stroke] = []
    private var finishedSources: [EngineStroke] = []
    private var ended: [(stroke: EngineStroke, drawn: InkHighlightPass.Stroke)] = []
    private var current: InkSurfaceInk.LiveStroke?
    private var currentColor = HighlighterInk.yellow
    /// Changes with every change of what the layer shows (the surface redraws the layer only then, or when
    /// the camera moves).
    var version: Int { revision }
    private var revision = 0

    static var isSupported: Bool { InkHighlightPass.shared != nil }

    init() {
        layer.device = InkRenderer.shared?.device
        layer.pixelFormat = InkHighlightPass.colorFormat
        // Not framebuffer-only: the drawable ring copies presented frames out of it.
        layer.framebufferOnly = false
        layer.isOpaque = true
        layer.compositingFilter = "multiplyBlendMode"
        layer.isHidden = true
        layer.maximumDrawableCount = 3
        layer.name = "Nib highlighter"
    }

    /// Anything to draw (the surface hides the layer otherwise: an opaque white layer is still a multiply).
    var hasInk: Bool { !finished.isEmpty || !ended.isEmpty || current != nil }
    var isDrawing: Bool { current != nil }
    var count: Int { finished.count }
    /// The frame ledger's page id (the surface's), for the strokes' bounds records.
    var ledgerPage: UInt64 = 0

    /// Frame ledger: each stroke's page bounds, as the ink layer records its own (the handoff detectors box
    /// the stroke with them).
    private func noteStrokeInfo<S: Sequence>(_ strokes: S) where S.Element == EngineStroke {
        guard InkFrameLedger.isEnabled else { return }
        for s in strokes { InkFrameLedger.strokeInfo(InkSurfaceInk.id(s), page: ledgerPage, bounds: s.bounds) }
    }

    /// Highlighter strokes are the engine's `.highlighter` tool.
    nonisolated static func owns(_ s: EngineStroke) -> Bool { s.tool == .highlighter }

    /// The highlighter's ink: Nib's three swatches (`ToolState.defaultHighlighter`: #F6E34F, #7EDC74, #6CCFF0)
    /// draw as yellow (1, 1, 0.212), green (0.361, 1, 0.165) and blue (0.302, 0.882, 1), all at opacity 0.5;
    /// any other colour draws as picked at opacity 0.5. The
    /// stored stroke keeps the preset's colour.
    nonisolated static func ink(_ c: InkColor) -> InkColor { HighlighterInk.ink(c) }

    // MARK: Changes (page slot)

    /// Full replace; strokes that ended under the pen stay on top until the editor appends or drops them.
    /// The same highlighter strokes as shown leave the version alone (an erase step,
    /// undo or reload that touches only pen ink re-presented an unchanged highlighter layer).
    func setFinished(_ strokes: [EngineStroke]) {
        let sources = strokes.filter(Self.owns)
        noteStrokeInfo(sources)
        guard sources != finishedSources else { return }
        finishedSources = sources
        finished = sources.map { InkHighlightPass.Stroke($0, color: Self.ink($0.color)) }
        revision &+= 1
    }

    /// The editor's commit. True when it is the oldest ended stroke, which stays as drawn.
    @discardableResult
    func append(_ s: EngineStroke) -> Bool {
        guard Self.owns(s) else { return false }
        if let i = ended.firstIndex(where: { $0.stroke == s }) {
            let e = ended.remove(at: i)
            finishedSources.append(e.stroke)
            finished.append(e.drawn)
            return true
        }
        finishedSources.append(s)
        finished.append(InkHighlightPass.Stroke(s, color: Self.ink(s.color)))
        revision &+= 1
        noteStrokeInfo(CollectionOfOne(s))
        return false
    }

    /// The editor will not commit the ended strokes. True when any was dropped.
    @discardableResult
    func dropEnded() -> Bool {
        guard !ended.isEmpty else { return false }
        ended.removeAll()
        revision &+= 1
        return true
    }

    // MARK: The stroke under the pen

    func strokeChanged(_ builder: StrokeBuilder) {
        if current == nil {
            current = InkSurfaceInk.LiveStroke(style: builder.style)
            currentColor = Self.ink(builder.style.color)
        }
        current?.update(from: builder)
        revision &+= 1
    }

    /// Lift (`stroke` is what the builder finished) or cancel (nil). The finished stroke keeps the pieces
    /// the last frame drew.
    func strokeEnded(_ stroke: EngineStroke?) {
        guard var s = current else { return }
        current = nil
        revision &+= 1
        guard let stroke else { return }
        s.finishTail()
        ended.append((stroke, InkHighlightPass.Stroke(segments: s.pieces, color: currentColor)))
        noteStrokeInfo(CollectionOfOne(stroke))
    }

    // MARK: Frames

    /// Every highlighter stroke for one frame: finished, ended, then the stroke under the pen.
    func frameStrokes() -> [InkHighlightPass.Stroke] {
        var all = finished
        all.append(contentsOf: ended.map(\.drawn))
        if var c = current {
            c.fitTail()
            all.append(InkHighlightPass.Stroke(segments: c.pieces + c.tail, color: currentColor))
        }
        return all
    }

    /// Frame ledger ids of the strokes a frame shows (finished, then ended), as the ink layer lists its own.
    func appendIDs(into out: inout [UInt64]) {
        guard InkFrameLedger.isEnabled else { return }
        for s in finishedSources { out.append(InkSurfaceInk.id(s)) }
        for e in ended { out.append(InkSurfaceInk.id(e.stroke)) }
    }

    /// Encodes one frame into `drawable` (the caller presents it with the ink layer's frame).
    func encode(uniforms: InkGPUUniforms, viewport: MTLViewport?, target: MTLTexture, in cb: MTLCommandBuffer) {
        let m = mode
        applyCompositing(m)
        pass?.encode(frameStrokes(), mode: m, uniforms: uniforms, target: target, viewport: viewport, in: cb)
    }

    /// The layer multiplies (opaque factor image) or overlays (transparent, plain source over).
    private func applyCompositing(_ m: InkHighlightPass.Mode) {
        let overlay = m == .overlay
        guard layer.isOpaque == overlay else { return }
        layer.isOpaque = !overlay
        layer.compositingFilter = overlay ? nil : "multiplyBlendMode"
    }
}
