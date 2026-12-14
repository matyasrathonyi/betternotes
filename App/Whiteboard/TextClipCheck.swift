import UIKit
import NibFormat
import NibEditing

#if DEBUG
/// Template text cut-off (a descender cut off in a template's text box): draws a text box
/// with the board's own `PageObjectsRenderer.drawText` and compares its ink with the same text drawn unclipped (no
/// bottom limit) at the same place. Board test command `bclip?` (`BoardTestHooks`) runs it on every text item of every
/// template and on a user's own boxes, at 100, 200 and 537 percent.
@MainActor
enum TextClipCheck {
    struct Result {
        /// Ink of the full text inside the box that the box's drawing lost (pixels).
        var clipped = 0
        /// Ink of the full text below the box's bottom edge (pixels): the text does not fit the box.
        var overflow = 0
    }

    static let scales: [CGFloat] = [1, 2, 5.37]

    /// `checked=<boxes x scales>;clipped=<count>;overflow=<count>;first=<template>#<item>@<scale>,...`
    static func report() -> String {
        var checked = 0, clipped: [String] = [], overflow: [String] = []
        var boxes: [(name: String, text: TextObject)] = []
        for b in Blueprint.all {
            for (i, item) in b.build().enumerated() {
                if case .text(let t) = item, !t.text.isEmpty, t.sticky?.collapsed != true { boxes.append(("\(b.id)#\(i)", t)) }
            }
        }
        boxes += userBoxes()
        for box in boxes {
            for s in scales {
                checked += 1
                let r = check(box.text, scale: s)
                if r.clipped > 0 { clipped.append(String(format: "%@@%g:%d", box.name, s, r.clipped)) }
                if r.overflow > 0 { overflow.append(String(format: "%@@%g:%d", box.name, s, r.overflow)) }
            }
        }
        return "checked=\(checked);clipped=\(clipped.count);overflow=\(overflow.count)"
            + ";clippedList=\(clipped.prefix(8).joined(separator: ","));overflowList=\(overflow.prefix(8).joined(separator: ","))"
    }

    /// A user's own boxes with descenders on their last line: as the text tool makes them (auto height, the text's
    /// height plus the padding) and one fixed at 1.6 times its size, the template labels' height.
    static func userBoxes() -> [(name: String, text: TextObject)] {
        var out: [(name: String, text: TextObject)] = []
        for size in [17.0, 20, 40] {
            var t = TextObject(header: ObjectHeader(z: "a1", frame: Rect(x: 0, y: 0, w: 400, h: 100)), text: "gypsy jqy",
                               style: TextStyle(size: size))
            let h = TextAttributes.size(of: TextAttributes.attributed(t, scale: 1), maxWidth: 400 - 2 * t.style.padding).height
            t.header.frame.h = h + 2 * t.style.padding
            out.append(("user.auto\(Int(size))", t))
            var fixed = t
            fixed.style.autoHeight = false
            fixed.header.frame.h = size * 1.6
            out.append(("user.fixed\(Int(size))", fixed))
        }
        return out
    }

    static func check(_ text: TextObject, scale: CGFloat) -> Result {
        var t = text
        // Only the glyphs: no fill, border or shadow, in one colour.
        t.style.background = nil
        t.style.border = nil
        t.style.shadow = false
        let w = Int((t.header.frame.w * scale).rounded(.up)) + 2
        let boxH = Int((t.header.frame.h * scale).rounded(.down))
        let h = Int(((t.header.frame.h + t.style.size * 4) * scale).rounded(.up))
        let drawn = render(width: w, height: h) { ctx in PageObjectsRenderer.drawText(t, in: ctx, origin: .zero, scale: scale) }
        let full = render(width: w, height: h) { ctx in
            ctx.scaleBy(x: scale, y: scale)
            let p = t.style.padding
            TextAttributes.attributed(t, scale: 1).draw(with: CGRect(x: p, y: p, width: t.header.frame.w - 2 * p, height: 100_000),
                                                     options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }
        var r = Result()
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                guard full[i] > 128 else { continue }
                if y >= boxH { r.overflow += 1 } else if drawn[i] < 26 { r.clipped += 1 }
            }
        }
        return r
    }

    /// The alpha of `draw` in a `width` x `height` bitmap (top-left origin, as UIKit draws).
    private static func render(width: Int, height: Int, _ draw: (CGContext) -> Void) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(ctx)
            draw(ctx)
            UIGraphicsPopContext()
        }
        return stride(from: 3, to: bytes.count, by: 4).map { bytes[$0] }
    }
}
#endif
