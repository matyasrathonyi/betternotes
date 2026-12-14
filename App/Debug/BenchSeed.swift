#if DEBUG || NIB_INK
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import NibFormat
import NibStore
import NibInk
import NibStroke
import NibEditing

/// `-NibBenchSeed [dense=PxS,long=PxS]` with `-NibStorageRoot <name>` (a test library; DEBUG and ink field
/// builds): before the library loads, wipes that test library and writes the benchmark's fixed documents in the
/// current formats, so they never have to be drawn by hand or by scripted finger strokes again after a format
/// change. In the folder "Nib bench":
/// - "Nib bench light": one blank page;
/// - "Nib bench dense": P pages (default 2) of S strokes each (default 500), handwriting-like lines 14 pt apart in
///   the pencil, then 30 highlighter strokes per page;
/// - "Nib bench long": P pages (default 8) of S strokes each (default 140), lines 26 pt apart;
/// - "Nib bench text": a 300-page A4 PDF of generated prose; "Nib bench images": a 40-page A4 PDF, one
///   photo-like JPEG per page (both made by `BenchPDF` below).
/// Strokes are Nib Ink engine strokes built here and saved with `PageInk.encode(engine:)` (no PencilKit). Every
/// stroke is seeded, so a seed run writes the same documents every time. Never runs on the real library.
@MainActor
enum BenchSeed {
    static let argument = "-NibBenchSeed"
    static let folderName = "Nib bench"

    struct Spec: Equatable {
        var densePages = 2, denseStrokes = 500, longPages = 8, longStrokes = 140

        /// `dense=2x500,long=8x140` (either part optional).
        init(_ value: String?) {
            for part in (value ?? "").split(separator: ",") {
                let kv = part.split(separator: "=")
                guard kv.count == 2 else { continue }
                let n = kv[1].split(separator: "x").compactMap { Int($0) }
                guard n.count == 2, n[0] > 0, n[1] >= 0 else { continue }
                if kv[0] == "dense" { densePages = n[0]; denseStrokes = n[1] }
                if kv[0] == "long" { longPages = n[0]; longStrokes = n[1] }
            }
        }
    }

    /// Called by `StorageSession.start()` for a forced local root, before the `LibraryStore` exists.
    static func seedIfRequested(_ root: StorageRoot?) async {
        let args = ProcessInfo.processInfo.arguments
        guard let root, let i = args.firstIndex(of: argument), LaunchArguments.testLibrary(in: args) != nil else { return }
        let value = i + 1 < args.count && !args[i + 1].hasPrefix("-") ? args[i + 1] : nil
        let spec = Spec(value)
        let clock = ContinuousClock()
        let fm = FileManager.default
        for url in [root.documents, root.support, root.trash] { try? fm.removeItem(at: url) }
        do {
            try root.prepareLocalFolders()
            let folder = root.documents.appending(path: folderName, directoryHint: .isDirectory)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let took = try await clock.measure {
                try await notebook(root, folder, "Nib bench light", pages: 1, strokes: 0, lineHeight: 26, highlights: 0)
                try await notebook(root, folder, "Nib bench dense", pages: spec.densePages, strokes: spec.denseStrokes,
                                   lineHeight: 14, highlights: 30)
                try await notebook(root, folder, "Nib bench long", pages: spec.longPages, strokes: spec.longStrokes,
                                   lineHeight: 26, highlights: 0)
                try await importPDF(root, folder, "Nib bench text", data: BenchPDF.text(pages: 300))
                try await importPDF(root, folder, "Nib bench images", data: BenchPDF.images(pages: 40))
            }
            NSLog("[NibBenchSeed] seeded: dense \(spec.densePages)x\(spec.denseStrokes), long "
                  + "\(spec.longPages)x\(spec.longStrokes), two PDFs, in \(took)")
        } catch {
            NSLog("[NibBenchSeed] seeding failed: \(error)")
        }
    }

    private static func notebook(_ root: StorageRoot, _ folder: URL, _ title: String, pages: Int, strokes: Int,
                                 lineHeight: Double, highlights: Int) async throws {
        let package = try await NotebookPackage.create(in: folder, title: title, root: root)
        var ids = await package.manifest.pages.map(\.id)
        while ids.count < pages { ids.append(try await package.addPage()) }
        let size = await package.manifest.defaults.pageSize
        for (p, id) in ids.enumerated() where strokes > 0 || highlights > 0 {
            var rng = SeedRNG(seed: UInt64(p + 1) &* 0x9E37_79B9 &+ UInt64(lineHeight))
            var page = BenchInk.handwriting(count: strokes, page: CGSize(width: size.w, height: size.h),
                                            lineHeight: lineHeight, rng: &rng)
            page += BenchInk.highlights(count: highlights, page: CGSize(width: size.w, height: size.h), rng: &rng)
            _ = try await package.stage(page: id, data: PageInk.encode(engine: page).data,
                                        contentVersion: PageInk.contentVersion, editGeneration: UInt64(p + 1))
        }
        _ = try await package.close()
    }

    private static func importPDF(_ root: StorageRoot, _ folder: URL, _ title: String, data: Data) async throws {
        let package = try await NotebookPackage.create(fromPDF: data, in: folder, title: title, root: root)
        _ = try await package.close()
    }
}

/// A small deterministic generator (xorshift), so seeded documents are byte-stable across runs.
struct SeedRNG {
    private var s: UInt64
    init(seed: UInt64) { s = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }
    mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
    /// 0 ..< 1
    mutating func unit() -> Double { Double(next() % 1_000_000) / 1_000_000 }
    mutating func range(_ a: Double, _ b: Double) -> Double { a + (b - a) * unit() }
}

/// Handwriting-like engine strokes: one stroke per "word", a wavy pencil line along text lines.
enum BenchInk {
    static let margin = 28.0
    static let pencilWidth = 2.0

    static func handwriting(count: Int, page: CGSize, lineHeight: Double, rng: inout SeedRNG) -> [EngineStroke] {
        guard count > 0 else { return [] }
        var out: [EngineStroke] = []
        out.reserveCapacity(count)
        var x = margin, y = margin + lineHeight
        var pass = 0.0
        while out.count < count {
            let length = rng.range(14, 54)
            if x + length > page.width - margin {
                x = margin
                y += lineHeight
                if y > page.height - margin {
                    pass += 1
                    y = margin + lineHeight + pass * lineHeight / 3      // a full page writes over itself, offset
                }
            }
            out.append(word(from: CGPoint(x: x, y: y), length: length, height: lineHeight * 0.55, rng: &rng))
            x += length + rng.range(4, 10)
        }
        return out
    }

    static func highlights(count: Int, page: CGSize, rng: inout SeedRNG) -> [EngineStroke] {
        (0..<count).map { _ in
            let y = rng.range(margin + 20, page.height - margin)
            let x0 = rng.range(margin, page.width / 2)
            let x1 = min(page.width - margin, x0 + rng.range(60, page.width / 2))
            let points = (0..<24).map { i -> StrokePoint in
                let t = Double(i) / 23
                return StrokePoint(x: x0 + (x1 - x0) * t, y: y + sin(t * 3) * 1.5, t: Double(i) * 0.012, r: 7, force: 1)
            }
            return EngineStroke(tool: .highlighter, color: InkColor(r: 1, g: 0.86, b: 0.2, a: 0.5), width: 14,
                                points: points)
        }
    }

    private static func word(from o: CGPoint, length: Double, height: Double, rng: inout SeedRNG) -> EngineStroke {
        let n = max(8, Int(length))          // a point per page point, as finger-drawn handwriting (about 35 per word)
        let freq = rng.range(0.25, 0.6), phase = rng.range(0, 6.28)
        let points = (0..<n).map { i -> StrokePoint in
            let t = Double(i) / Double(n - 1)
            let x = o.x + length * t + sin(Double(i) * freq * 3.1 + phase) * 1.2
            let y = o.y - abs(sin(Double(i) * freq + phase)) * height + height * 0.2
            return StrokePoint(x: x, y: y, t: Double(i) * 0.008, r: pencilWidth / 2, force: rng.range(0.3, 0.8))
        }
        return EngineStroke(tool: .pencil, color: InkColor(r: 0.1, g: 0.1, b: 0.12), width: pencilWidth, points: points)
    }
}

/// The benchmark's two PDFs.
enum BenchPDF {
    static let a4 = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
    static let words = """
    the of and to in a is that for it as was with be by on not he this are or his from at which but have an they you
    were her she there one all we their been has when who will more no if out so said what up its about into than them
    can only other new some could time these two may then do first any my now such like our over man me even most made
    after also did many before must through back years where much your way well down should because each just those
    people how too little state good very make world still own see men work long get here between both life being under
    river mountain garden harbour engine valley letter window market station library village bridge winter summer
    """.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)

    static func text(pages: Int) -> Data {
        var rng = SeedRNG(seed: 0x9E37_79B9_7F4A_7C15)
        return document("Nib bench text") { ctx in
            for p in 1...pages {
                ctx.beginPDFPage(nil)
                draw("Nib bench text, page \(p)", in: CGRect(x: 50, y: 790, width: 495, height: 20), size: 9, ctx)
                for col in 0..<2 {
                    var t = ""
                    for para in 0..<5 {
                        t += (0..<(4 + Int(rng.next() % 4))).map { _ in sentence(&rng) }.joined() + (para < 4 ? "\n\n" : "")
                    }
                    draw(t, in: CGRect(x: 50 + CGFloat(col) * 255, y: 50, width: 240, height: 730), size: 11, ctx)
                }
                ctx.endPDFPage()
            }
        }
    }

    static func images(pages: Int) -> Data {
        var rng = SeedRNG(seed: 0x9E37_79B9_7F4A_7C15)
        let w = 1654, h = 2339
        return document("Nib bench images") { ctx in
            let cs = CGColorSpaceCreateDeviceRGB()
            for p in 1...pages {
                guard let img = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
                let c1 = CGColor(red: rng.unit(), green: rng.unit(), blue: rng.unit(), alpha: 1)
                let c2 = CGColor(red: rng.unit(), green: rng.unit(), blue: rng.unit(), alpha: 1)
                if let grad = CGGradient(colorsSpace: cs, colors: [c1, c2] as CFArray, locations: [0, 1]) {
                    img.drawLinearGradient(grad, start: .zero, end: CGPoint(x: w, y: h), options: [])
                }
                for _ in 0..<400 {
                    img.setFillColor(CGColor(red: rng.unit(), green: rng.unit(), blue: rng.unit(), alpha: 0.25 + 0.5 * rng.unit()))
                    let r = CGFloat(20 + rng.next() % 400)
                    img.fillEllipse(in: CGRect(x: CGFloat(rng.next() % UInt64(w)), y: CGFloat(rng.next() % UInt64(h)),
                                               width: r, height: r * CGFloat(0.5 + rng.unit())))
                }
                if let data = img.data?.assumingMemoryBound(to: UInt8.self) {      // fine noise: photo-like detail
                    let bpr = img.bytesPerRow
                    for y in 0..<h {
                        for x in 0..<w {
                            let o = y * bpr + x * 4, n = Int(rng.next() % 21) - 10
                            for k in 0..<3 { data[o + k] = UInt8(max(0, min(255, Int(data[o + k]) + n))) }
                        }
                    }
                }
                guard let cg = img.makeImage() else { continue }
                ctx.beginPDFPage(nil)
                ctx.draw(jpeg(cg) ?? cg, in: CGRect(x: 30, y: 60, width: 535.28, height: 757))
                draw("Nib bench images, page \(p)", in: CGRect(x: 30, y: 20, width: 535, height: 30), size: 12, ctx)
                ctx.endPDFPage()
            }
        }
    }

    private static func document(_ title: String, _ body: (CGContext) -> Void) -> Data {
        let data = NSMutableData()
        var box = a4
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box,
                                  [kCGPDFContextTitle as String: title] as CFDictionary) else { return Data() }
        body(ctx)
        ctx.closePDF()
        return data as Data
    }

    private static func sentence(_ rng: inout SeedRNG) -> String {
        let n = 6 + Int(rng.next() % 14)
        var s = (0..<n).map { _ in words[Int(rng.next() % UInt64(words.count))] }.joined(separator: " ")
        s = s.prefix(1).uppercased() + s.dropFirst()
        return s + (rng.next() % 5 == 0 ? "? " : ". ")
    }

    private static func draw(_ text: String, in rect: CGRect, size: CGFloat, _ ctx: CGContext) {
        let font = CTFontCreateWithName("Times-Roman" as CFString, size, nil)
        let attr = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        let fs = CTFramesetterCreateWithAttributedString(attr)
        CTFrameDraw(CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), CGPath(rect: rect, transform: nil), nil), ctx)
    }

    /// The page image as a JPEG (quality 0.8), so the PDF holds photo-like compressed images as a camera PDF does.
    private static func jpeg(_ image: CGImage) -> CGImage? {
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, image, [kCGImageDestinationLossyCompressionQuality as String: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dst), let provider = CGDataProvider(data: out) else { return nil }
        return CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
#endif
