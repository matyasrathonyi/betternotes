import AppKit
import CoreGraphics
import CoreText
import Foundation
import Testing
import Vision
import NibInkFile
import NibStroke
@testable import NibInk

/// Export, replay and search read Nib's own page model (`NibDrawing`) instead of the
/// tagged `PKDrawing` form. Each reader must give what it gave from the tagged form: the same export and replay pixels,
/// the same OCR raster (search finds the same words), and a `nib.ink` document with the same members that imports back
/// to the same page.
@Suite struct NibDrawingReadersTests {
    /// Every tool, a masked stroke, a dashed shape stroke, a highlighter over ink, and moved, rotated and resized strokes
    /// (a lasso transform), read from the file as the editor holds a page.
    static func page() throws -> NibDrawing {
        var d = try PageInkRoundTripTests.samplePage()
        var over = PageInkRoundTripTests.drawn(.highlighter, seed: 41) { u in (70 + 380 * u, 92 + 6 * sin(3 * u)) }
        over.color = InkGrid.snapped(over.color)
        d.append(over, createdAt: Date(timeIntervalSinceReferenceDate: 815_000_100))
        let rotate = CGAffineTransform(translationX: 300, y: 400).rotated(by: 0.4).scaledBy(x: 1.3, y: 1.3)
            .translatedBy(x: -300, y: -400)
        d = d.transformed(IndexSet([0, 2]), using: CGAffineTransform(translationX: 12.5, y: 140))
            .transformed(IndexSet([1, 3]), using: rotate)
        return try NibDrawing(fileData: d.fileData())
    }

    static func pixels(_ image: CGImage?, w: Int, h: Int) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        guard let image else { return buf }
        buf.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return buf
    }

    // MARK: Export and replay image

    /// An empty page draws a transparent image, as the tagged form's did.
    @Test func emptyPageImageIsTransparent() {
        let img = EngineInk.image(of: NibDrawing(), rect: CGRect(x: 0, y: 0, width: 20, height: 20), scale: 2)
        #expect(img != nil)
        #expect(Self.pixels(img, w: 40, h: 40).allSatisfy { $0 == 0 })
    }

    // MARK: OCR raster

    static func gray(_ image: CGImage?, w: Int, h: Int) -> [UInt8] {
        var buf = [UInt8](repeating: 255, count: w * h)
        guard let image else { return buf }
        buf.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return buf
    }

    /// Handwriting-like strokes spelling `text`: each glyph outline's subpaths as ball pen strokes (points every 1 pt),
    /// `size` pt letters with the baseline at `origin`, page points (y down).
    static func written(_ text: String, size: CGFloat = 36, origin: CGPoint = CGPoint(x: 60, y: 120)) -> NibDrawing {
        let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font]))
        var d = NibDrawing()
        var t = 0.0
        for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
            let n = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: n), positions = [CGPoint](repeating: .zero, count: n)
            CTRunGetGlyphs(run, CFRange(location: 0, length: n), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: n), &positions)
            for (g, p) in zip(glyphs, positions) {
                guard let outline = CTFontCreatePathForGlyph(font, g, nil) else { continue }
                var subpaths: [[CGPoint]] = []
                var current: [CGPoint] = []
                func add(_ q: CGPoint) {
                    let page = CGPoint(x: origin.x + p.x + q.x, y: origin.y - q.y)
                    if let last = current.last {
                        let steps = max(1, Int(hypot(page.x - last.x, page.y - last.y).rounded(.up)))
                        for k in 1...steps {
                            let u = CGFloat(k) / CGFloat(steps)
                            current.append(CGPoint(x: last.x + (page.x - last.x) * u, y: last.y + (page.y - last.y) * u))
                        }
                    } else {
                        current.append(page)
                    }
                }
                var start = CGPoint.zero, pen = CGPoint.zero
                outline.applyWithBlock { e in
                    let el = e.pointee
                    switch el.type {
                    case .moveToPoint:
                        if current.count > 1 { subpaths.append(current) }
                        current = []
                        start = el.points[0]; pen = start; add(start)
                    case .addLineToPoint:
                        pen = el.points[0]; add(pen)
                    case .addQuadCurveToPoint:
                        let c = el.points[0], to = el.points[1]
                        for k in 1...8 {
                            let u = CGFloat(k) / 8, v = 1 - u
                            add(CGPoint(x: v * v * pen.x + 2 * v * u * c.x + u * u * to.x, y: v * v * pen.y + 2 * v * u * c.y + u * u * to.y))
                        }
                        pen = to
                    case .addCurveToPoint:
                        let c1 = el.points[0], c2 = el.points[1], to = el.points[2]
                        for k in 1...8 {
                            let u = CGFloat(k) / 8, v = 1 - u
                            let x = v * v * v * pen.x + 3 * v * v * u * c1.x + 3 * v * u * u * c2.x + u * u * u * to.x
                            let y = v * v * v * pen.y + 3 * v * v * u * c1.y + 3 * v * u * u * c2.y + u * u * u * to.y
                            add(CGPoint(x: x, y: y))
                        }
                        pen = to
                    case .closeSubpath:
                        add(start); pen = start
                    @unknown default: break
                    }
                }
                if current.count > 1 { subpaths.append(current) }
                for sub in subpaths {
                    let pts = sub.map { q -> StrokePoint in
                        t += 1.0 / 240
                        return StrokePoint(x: Double(q.x), y: Double(q.y), t: t, r: 0.9, force: 1)
                    }
                    d.append(EngineStroke(tool: .ballPen, color: .inkBlack, width: 1.8 / BallPen.widthFactor,
                                          points: InkGrid.snapped(pts, tool: .ballPen)))
                }
            }
        }
        return d
    }

    static func recognize(_ image: CGImage) async throws -> String {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let observations = try await request.perform(on: image)
        return observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    /// Search finds a handwritten word: Vision reads the model's OCR raster of written strokes, as it read the tagged
    /// form's. The highlighter over the word is left out of the raster.
    @Test func searchReadsAHandwrittenWordFromTheModel() async throws {
        _ = InkHost.ready
        var d = Self.written("Notebook search")
        let box = d.bounds
        d.append(EngineStroke(tool: .highlighter, color: NibStroke.InkColor(r: 1, g: 0.9, b: 0.2), width: 10,
                              points: [StrokePoint(x: box.minX, y: box.midY, t: 0, r: 9, force: 1),
                                       StrokePoint(x: box.maxX, y: box.midY, t: 0.2, r: 9, force: 1)]))
        let readable = InkOCRRaster.readable(d.strokes)
        #expect(readable.count == d.count - 1)
        let rect = InkOCRRaster.bounds(readable).insetBy(dx: -12, dy: -12)
        let scale = min(3, 4096 / max(rect.width, rect.height))
        let new = try #require(InkOCRRaster.image(readable, in: rect, scale: scale))
        let text = try await Self.recognize(new).lowercased()
        #expect(text.contains("notebook") && text.contains("search"), "read \(text)")
    }

    // MARK: nib.ink

    /// The model's export imports back to the same page, through its JSON bytes.
    @Test func nibInkRoundTripsToTheSamePage() throws {
        _ = InkHost.ready
        let d = try Self.page()
        let json = try d.nibInkDocument.jsonData()
        let (back, dropped) = NibDrawing.fromNibInk(try NibInkDocument(jsonData: json))
        #expect(dropped == 0 && back.count == d.count)
        for i in d.strokes.indices {
            #expect(back.strokes[i] == d.strokes[i], "stroke \(i) \(d.strokes[i].tool)")
            #expect(abs(back.dates[i].timeIntervalSince(d.dates[i])) < 1e-6, "date \(i)")
        }
        #expect(back.fileData() == d.fileData())
    }
}

/// `PDFExporter.inkScale` (4 px per point), without importing NibRender here.
enum PDFInkScale { static let value: CGFloat = 4 }
