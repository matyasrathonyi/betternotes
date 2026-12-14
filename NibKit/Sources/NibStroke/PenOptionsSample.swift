import Foundation

/// The pen options popover's sample stroke (`ToolPopoverController.engineImage` in the app), here so tests shape
/// exactly what the popover shows (Tip Sharpness must visibly change the sample).
public enum PenOptionsSample {
    /// The sample image's size in points.
    public static let imageWidth = 220.0, imageHeight = 100.0

    /// The ink's scale in the sample: 2.2 times the ink's size, like the PencilKit sample; the fountain and the brush
    /// 4.4 times (at 2.2 their Tip Sharpness changed about 5% of the sample's ink between 50 and 100, two
    /// 16 point tips on a 200 point stroke, too little to see in the sample).
    /// The same curve, so the stroke is half as long on the page and its ends a larger share of it.
    public static func scale(_ tool: EngineTool) -> Double { tool == .fountainPen || tool == .brushPen ? 4.4 : 2.2 }

    /// The sample's curve (in the 220 x 100 pt image, which sits 86.5 pt in from the popover's left and 81 pt
    /// under its top): it starts high at (13, 47), hooks down into a trough at (47, 72.5),
    /// rises to a crest at (145, 23) and ends falling at (206, 51) (centre line; the old sine started low and flat
    /// and peaked 17.5 pt too far right). Image points, `t` 0...1.
    public static func curve(_ t: Double) -> (x: Double, y: Double) {
        let keys: [(Double, Double)] = [(13, 47), (47, 72.5), (145, 23), (206, 51)]
        let x = keys[0].0 + (keys[3].0 - keys[0].0) * t
        let i = x < keys[1].0 ? 0 : (x < keys[2].0 ? 1 : 2)
        let a = keys[i], b = keys[i + 1]
        let u = (x - a.0) / (b.0 - a.0)
        let e: Double
        switch i {
        case 0: e = sin(u * .pi / 2)               // leaves the start already falling
        case 1: e = (1 - cos(u * .pi)) / 2           // level at the trough and the crest
        default: e = 1 - cos(u * .pi / 2)            // still falling at the end
        }
        return (x, a.1 + (b.1 - a.1) * e)
    }

    /// The engine's input: the curve at ink size (page points), as a Pencil stroke with a pressure swell and a
    /// little hand tremor (so Stroke Stabilization shows), for a sample drawn `scale` times the ink's size. Above
    /// 2.2 times the curve is drawn 0.86 times as wide about the image's centre, so a Blunt start's blob stays inside.
    public static func samples(scale: Double) -> [InkSample] {
        let narrow = scale > 2.2 ? 0.86 : 1
        return SyntheticInk.stroke(name: "preview", duration: 0.7, jitter: 0.25, seed: 7,
                                   force: { u in 0.2 + 0.6 * sin(u * .pi) }) { u in
            let p = curve(u)
            return ((imageWidth / 2 + (p.x - imageWidth / 2) * narrow) / scale, p.y / scale)
        }.samples
    }

    /// The finished sample stroke for `style` with `tuning`, as the popover draws it (lifted, then finished), in
    /// page points: the popover draws it `scale(style.tool)` times larger.
    public static func stroke(_ style: StrokeStyle, tuning: StrokeBuilder.FilterTuning) -> EngineStroke? {
        var builder = StrokeBuilder(style: style, tuning: tuning)
        for sample in samples(scale: scale(style.tool)) { builder.add([sample]) }
        builder.dropPrediction()
        return builder.finish()
    }
}
