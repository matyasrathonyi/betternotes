import CoreGraphics
import Foundation
import Testing
import NibStroke
import NibEditing
@testable import NibInk

// The highlighter and the pencil in PDF export and thumbnails, stored as follows
// (highlighter: its swatch at /CA 0.5 with /BM /Multiply; pencil: one image per stroke with a soft mask, 512 px on
// its long side). The PDF is parsed back and compared with the stored strokes; the thumbnail's pixels are
// compared with the CPU twins.
@Suite(.serialized) @MainActor struct EngineInkMarksTests {
    init() { _ = InkHost.ready }

    static let paper: (UInt8, UInt8, UInt8) = (249, 247, 233)
    static let grid: (UInt8, UInt8, UInt8) = (218, 218, 216)
    static let yellowPreset = NibStroke.InkColor(r: 0xF6 / 255.0, g: 0xE3 / 255.0, b: 0x4F / 255.0)

    let hlWidth = HighlighterInk.lineWidth(slot: 18)
    let pencilWidth = PencilGrain.lineWidth(slot: 4)

    func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, r: Double, force: Double = 0, n: Int = 120) -> [StrokePoint] {
        (0...n).map { i in
            let u = Double(i) / Double(n)
            return StrokePoint(x: x0 + (x1 - x0) * u, y: y0 + (y1 - y0) * u, t: u, r: r, force: force, altitude: force > 0 ? 1 : .pi / 2)
        }
    }

    /// A black pen line, a yellow highlighter over it, a green highlighter loop over itself, a pencil curve apart.
    func strokes() -> [EngineStroke] {
        let pen = EngineStroke(tool: .ballPen, color: NibStroke.InkColor(r: 0, g: 0, b: 0), width: 2, points: line(200, 170, 200, 230, r: 1))
        let hl = EngineStroke(tool: .highlighter, color: Self.yellowPreset, width: hlWidth, points: line(100, 200, 400, 200, r: hlWidth / 2))
        let loop = EngineStroke(tool: .highlighter, color: NibStroke.InkColor(r: 0x7E / 255.0, g: 0xDC / 255.0, b: 0x74 / 255.0), width: hlWidth,
                                points: (0...200).map { i in
                                    let u = Double(i) / 200 * 2 * .pi * 1.2
                                    return StrokePoint(x: 300 + 6 * cos(u), y: 320 + 6 * sin(u), t: u, r: hlWidth / 2)
                                })
        let pencil = EngineStroke(tool: .pencil, color: NibStroke.InkColor(r: 0x1E / 255.0, g: 0x1B / 255.0, b: 0x1B / 255.0), width: pencilWidth,
                                  points: (0...400).map { i in
                                      let u = Double(i) / 400
                                      return StrokePoint(x: 100 + 300 * u, y: 450 + 30 * sin(8 * u), t: u, r: pencilWidth / 2,
                                                         force: 0.3 + 3 * u, altitude: 1)
                                  })
        return [pen, hl, loop, pencil]
    }

    /// The page: paper with one vertical grid line at x 250.
    func drawPaper(_ ctx: CGContext) {
        func c(_ v: (UInt8, UInt8, UInt8)) -> CGColor {
            CGColor(srgbRed: CGFloat(v.0) / 255, green: CGFloat(v.1) / 255, blue: CGFloat(v.2) / 255, alpha: 1)
        }
        ctx.setFillColor(c(Self.paper))
        ctx.fill(CGRect(x: 0, y: 0, width: 612, height: 792))
        ctx.setFillColor(c(Self.grid))
        ctx.fill(CGRect(x: 249.5, y: 0, width: 1, height: 792))
    }

    /// Expected highlighter pixel at full coverage over `under`.
    func multiplied(_ under: (UInt8, UInt8, UInt8), _ c: NibStroke.InkColor) -> (Int, Int, Int) {
        let f = HighlighterInk.factor(HighlighterInk.ink(c), coverage: 1)
        return (Int((Double(under.0) * f.r).rounded()), Int((Double(under.1) * f.g).rounded()), Int((Double(under.2) * f.b).rounded()))
    }

    final class Bitmap {
        let w: Int, h: Int
        let ctx: CGContext
        init(width: Int, height: Int) {
            w = width; h = height
            ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        }
        /// RGB at pixel (x, y), row 0 at the top.
        func px(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let p = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
            let i = (y * w + x) * 4
            return (Int(p[i]), Int(p[i + 1]), Int(p[i + 2]))
        }
    }

    func close(_ a: (Int, Int, Int), _ b: (Int, Int, Int), _ tol: Int) -> Bool {
        abs(a.0 - b.0) <= tol && abs(a.1 - b.1) <= tol && abs(a.2 - b.2) <= tol
    }

    // MARK: PDF

    struct PDFFacts {
        var multiplyStates = 0, halfAlphaStates = 0
        var images: [(w: Int, h: Int, mask: Bool)] = []
        var lineWidths: [Double] = []
        var imagePlacements: [[Double]] = []
    }

    func exportPDF(_ strokes: [EngineStroke]) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.translateBy(x: 0, y: 792)
        ctx.scaleBy(x: 1, y: -1)
        drawPaper(ctx)
        EngineInk.drawVector(strokes, in: ctx)
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }

    func facts(_ page: CGPDFPage) -> PDFFacts {
        var f = PDFFacts()
        guard let dict = page.dictionary else { return f }
        var res: CGPDFDictionaryRef?
        CGPDFDictionaryGetDictionary(dict, "Resources", &res)
        guard let res else { return f }
        var gs: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(res, "ExtGState", &gs), let gs {
            CGPDFDictionaryApplyBlock(gs, { _, obj, _ in
                var d: CGPDFDictionaryRef?
                guard CGPDFObjectGetValue(obj, .dictionary, &d), let d else { return true }
                var name: UnsafePointer<CChar>?
                if CGPDFDictionaryGetName(d, "BM", &name), let name, String(cString: name) == "Multiply" { f.multiplyStates += 1 }
                var ca: CGPDFReal = 0
                if CGPDFDictionaryGetNumber(d, "CA", &ca), abs(ca - 0.5) < 1e-3 { f.halfAlphaStates += 1 }
                return true
            }, nil)
        }
        var xo: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(res, "XObject", &xo), let xo {
            CGPDFDictionaryApplyBlock(xo, { _, obj, _ in
                var st: CGPDFStreamRef?
                guard CGPDFObjectGetValue(obj, .stream, &st), let st, let d = CGPDFStreamGetDictionary(st) else { return true }
                var sub: UnsafePointer<CChar>?
                guard CGPDFDictionaryGetName(d, "Subtype", &sub), let sub, String(cString: sub) == "Image" else { return true }
                var w: CGPDFInteger = 0, h: CGPDFInteger = 0
                CGPDFDictionaryGetInteger(d, "Width", &w)
                CGPDFDictionaryGetInteger(d, "Height", &h)
                var m: CGPDFStreamRef?
                f.images.append((Int(w), Int(h), CGPDFDictionaryGetStream(d, "SMask", &m)))
                return true
            }, nil)
        }
        // Content: line widths, and the matrix in force at each image draw.
        final class Box { var f: PDFFacts; var cm: [[Double]] = [[1, 0, 0, 1, 0, 0]]; init(_ f: PDFFacts) { self.f = f } }
        let box = Box(f)
        let table = CGPDFOperatorTableCreate()!
        CGPDFOperatorTableSetCallback(table, "w") { s, info in
            var v: CGPDFReal = 0
            if CGPDFScannerPopNumber(s, &v) { Unmanaged<Box>.fromOpaque(info!).takeUnretainedValue().f.lineWidths.append(Double(v)) }
        }
        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            let b = Unmanaged<Box>.fromOpaque(info!).takeUnretainedValue(); b.cm.append(b.cm.last!)
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            let b = Unmanaged<Box>.fromOpaque(info!).takeUnretainedValue(); if b.cm.count > 1 { b.cm.removeLast() }
        }
        CGPDFOperatorTableSetCallback(table, "cm") { s, info in
            var v = [CGPDFReal](repeating: 0, count: 6)
            for i in (0..<6).reversed() { CGPDFScannerPopNumber(s, &v[i]) }
            let b = Unmanaged<Box>.fromOpaque(info!).takeUnretainedValue()
            let m = b.cm.removeLast(), n = v.map(Double.init)
            // n x m (PDF: the new matrix applies first).
            b.cm.append([n[0] * m[0] + n[1] * m[2], n[0] * m[1] + n[1] * m[3], n[2] * m[0] + n[3] * m[2], n[2] * m[1] + n[3] * m[3],
                         n[4] * m[0] + n[5] * m[2] + m[4], n[4] * m[1] + n[5] * m[3] + m[5]])
        }
        CGPDFOperatorTableSetCallback(table, "Do") { _, info in
            let b = Unmanaged<Box>.fromOpaque(info!).takeUnretainedValue(); b.f.imagePlacements.append(b.cm.last!)
        }
        let stream = CGPDFContentStreamCreateWithPage(page)
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(box).toOpaque())
        CGPDFScannerScan(scanner)
        return box.f
    }

    @Test func pdfStoresTheHighlighterMultipliedAndThePencilAsOneImagePerRun() throws {
        let strokes = strokes()
        let data = exportPDF(strokes)
        let doc = try #require(CGPDFDocument(CGDataProvider(data: data as CFData)!))
        let page = try #require(doc.page(at: 1))
        let f = facts(page)
        print("[marks pdf] \(data.count) bytes, multiply states \(f.multiplyStates), CA 0.5 states \(f.halfAlphaStates), images \(f.images.map { "\($0.w)x\($0.h)\($0.mask ? "+mask" : "")" }), line widths \(f.lineWidths.map { ($0 * 100).rounded() / 100 })")
        #expect(f.multiplyStates >= 1)
        #expect(f.halfAlphaStates >= 1)
        // Graphite (the only pencil look): one image for the run of pencil strokes (here one stroke), on the
        // export grid (`GraphiteImage.exportScale`), with its soft mask.
        #expect(f.images.filter(\.mask).count == 1)
        // The stored widths: the highlighter at 2 r, the pen at its width (CoreGraphics writes a width once while
        // it stays the same, so both highlighter strokes share one).
        #expect(f.lineWidths.contains { abs($0 - hlWidth) < 0.01 } && f.lineWidths.contains { abs($0 - 2) < 0.01 })
        // The image lies on the pencil stroke's stamps (its inked pixels, so inside their bounds, and most of them).
        let b = GraphiteEntry(stroke: strokes[3], pageWidth: 612).bounds
        let m = try #require(f.imagePlacements.first)
        let placed = CGRect(x: 0, y: 0, width: 1, height: 1).applying(CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5]))
        // PDF space is y up: the stamps' page rect flipped.
        let expected = CGRect(x: b.minX, y: 792 - b.maxY, width: b.width, height: b.height)
        print("[marks pdf] image at \(placed), stamps \(expected)")
        #expect(expected.insetBy(dx: -1, dy: -1).contains(placed))
        #expect(placed.width > 0.8 * expected.width && placed.height > 0.8 * expected.height)

        // Rendered back at 2 px per point: the highlighter multiplies paper, grid and ink.
        let k = 2
        let bm = Bitmap(width: 612 * k, height: 792 * k)
        bm.ctx.scaleBy(x: CGFloat(k), y: CGFloat(k))
        bm.ctx.drawPDFPage(page)
        let yRow = 200 * k
        let onPaper = bm.px(150 * k, yRow), onGrid = bm.px(250 * k, yRow), onPen = bm.px(200 * k, yRow)
        let wantPaper = multiplied(Self.paper, Self.yellowPreset), wantGrid = multiplied(Self.grid, Self.yellowPreset)
        print("[marks pdf] paper \(onPaper) want \(wantPaper), grid \(onGrid) want \(wantGrid), pen under it \(onPen)")
        #expect(close(onPaper, wantPaper, 2))
        #expect(close(onGrid, wantGrid, 3))
        #expect(onPen.0 < 10 && onPen.1 < 10 && onPen.2 < 10)
        // The loop over itself: one coverage per pixel (its centre is covered many times).
        let green = NibStroke.InkColor(r: 0x7E / 255.0, g: 0xDC / 255.0, b: 0x74 / 255.0)
        #expect(close(bm.px(300 * k, 320 * k), multiplied(Self.paper, green), 2))
    }

    // MARK: Thumbnails

    @Test func thumbnailPixelsMatchTheTwins() throws {
        let strokes = strokes()
        let k = 2.0
        let bm = Bitmap(width: Int(612 * k), height: Int(792 * k))
        // UIKit's pixel context: y down, the paper already in it.
        bm.ctx.translateBy(x: 0, y: CGFloat(bm.h))
        bm.ctx.scaleBy(x: 1, y: -1)
        bm.ctx.saveGState()
        bm.ctx.scaleBy(x: CGFloat(k), y: CGFloat(k))
        drawPaper(bm.ctx)
        bm.ctx.restoreGState()
        EngineInk.draw(strokes, rect: CGRect(x: 0, y: 0, width: 612, height: 792), scale: CGFloat(k), in: bm.ctx)

        // Highlighter interior against the multiply twin.
        let hl = strokes[1]
        var bad = 0, n = 0
        for x in stride(from: Int(120 * k), to: Int(380 * k), by: 3) where abs(Double(x) / k - 200) > 4 && abs(Double(x) / k - 250) > 2 {
            for y in stride(from: Int((200 - hlWidth / 2 + 1.5) * k), to: Int((200 + hlWidth / 2 - 1.5) * k), by: 2) {
                n += 1
                if !close(bm.px(x, y), multiplied(Self.paper, hl.color), 2) { bad += 1 }
            }
        }
        print("[marks thumb] highlighter interior: \(bad) of \(n) pixels off the twin by more than 2")
        #expect(n > 500 && bad == 0)

        // Pencil (graphite, the only look): every pixel against the CPU twin composited over the paper.
        let p = strokes[3]
        let w = bm.w, h = bm.h
        let twin = GraphiteImage.rgba([(GraphiteEntry(stroke: p, pageWidth: 612).stamps, p.color)], width: w, height: h,
                                      origin: .zero, scale: k)
        var worst = 0, over2 = 0, inked = 0
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let a = Double(twin[i + 3]) / 255
                guard a > 0 else { continue }
                inked += 1
                // The grid line (page x 249.5 to 250.5) runs under the pencil.
                let under = (x == 499 || x == 500) ? Self.grid : Self.paper
                let want = (Int((Double(twin[i]) + Double(under.0) * (1 - a)).rounded()),
                            Int((Double(twin[i + 1]) + Double(under.1) * (1 - a)).rounded()),
                            Int((Double(twin[i + 2]) + Double(under.2) * (1 - a)).rounded()))
                let got = bm.px(x, y)
                let d = max(abs(got.0 - want.0), abs(got.1 - want.1), abs(got.2 - want.2))
                worst = max(worst, d)
                if d > 2 { over2 += 1 }
            }
        }
        print("[marks thumb] pencil: \(inked) ink pixels, worst \(worst) levels, \(over2) over 2")
        #expect(inked > 1000 && over2 * 1000 <= inked)
    }

    /// A thumbnail rasters graphite on its own pixels, also in a context that is not a bitmap
    /// (UIGraphicsImageRenderer's reports no width on iOS 27, as this PDF context does): the pencil image is `k`
    /// pixels per page point, not 300 dpi. Before the fix the image was 300 dpi (about 8 times wider here).
    @Test func thumbnailRastersPencilAtItsOwnScale() throws {
        let strokes = strokes()
        let k = 0.5
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612 * k, height: 792 * k)
        let ctx = try #require(CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil))
        ctx.beginPDFPage(nil)
        // UIKit's pixel context: y down, page point (0, 0) at pixel (0, 0).
        ctx.translateBy(x: 0, y: box.height)
        ctx.scaleBy(x: 1, y: -1)
        EngineInk.draw(strokes, rect: CGRect(x: 0, y: 0, width: 612, height: 792), scale: CGFloat(k), in: ctx)
        ctx.endPDFPage()
        ctx.closePDF()
        let doc = try #require(CGPDFDocument(CGDataProvider(data: data as CFData)!))
        let page = try #require(doc.page(at: 1))
        let images = facts(page).images.filter(\.mask)
        let b = GraphiteEntry(stroke: strokes[3], pageWidth: 612).bounds
        print("[marks thumb] pencil image \(images.map { "\($0.w)x\($0.h)" }) for stamps \(Int(b.width))x\(Int(b.height)) pt at \(k) px/pt")
        #expect(images.count == 1)
        let img = try #require(images.first)
        // The stamps' bounds at k pixels per point, within the canvas's margin of a pixel or two on each side.
        #expect(abs(Double(img.w) - b.width * k) <= 6 && abs(Double(img.h) - b.height * k) <= 6)
    }

    /// Draw in Straight Line on Nib Ink: the editor's commit runs the engine stroke through the snapping
    /// (`InkSnapping.plan`, then `EngineInk.replacement`). The straight line stays a Nib Ink highlighter
    /// with the drawn width and colour, from the stroke's first point to its last (turned level within 4 degrees).
    @Test func straightHighlighterLineStaysOnNibInk() throws {
        var points = line(100, 200, 400, 208, r: hlWidth / 2)
        for i in points.indices { points[i].y += 6 * sin(Double(i) / 7) }
        let drawn = EngineStroke(tool: .highlighter, color: Self.yellowPreset, width: hlWidth, points: points)
        let start = drawn.pagePoints.first.map { CGPoint(x: $0.x, y: $0.y) }
        let end = drawn.pagePoints.last.map { CGPoint(x: $0.x, y: $0.y) }
        let plan = InkSnapping.plan(tool: .highlighter, samples: [], liftTime: 1, strokeStart: start, strokeEnd: end,
                                    drawAndHold: false, highlighterStraightLine: true)
        guard case let .replace(_, line) = plan else { Issue.record("no straight line: \(plan)"); return }
        let e = EngineInk.replacement(along: line, like: drawn)
        #expect(e.tool == .highlighter)
        #expect(abs(e.color.r - Self.yellowPreset.r) < 1e-3 && abs(e.color.g - Self.yellowPreset.g) < 1e-3
                && abs(e.color.b - Self.yellowPreset.b) < 1e-3)
        // Radii read back on the ink file's 0.01 pt grid (InkGrid): the width within one step.
        #expect(abs(e.width - hlWidth) <= 0.0101, "width \(e.width) vs \(hlWidth)")
        let ys = e.pagePoints.map(\.y)
        #expect((ys.max()! - ys.min()!) < 1e-4, "level line: y spread \(ys.max()! - ys.min()!)")
        // Points on the ink file's 0.01 pt grid.
        #expect(abs((e.pagePoints.first!.x + e.pagePoints.last!.x) / 2 - (start!.x + end!.x) / 2) < 1e-3)
        #expect(abs(e.pagePoints.first!.x - start!.x) < 0.01 && abs(e.pagePoints.last!.x - end!.x) < 0.01)
    }
}
