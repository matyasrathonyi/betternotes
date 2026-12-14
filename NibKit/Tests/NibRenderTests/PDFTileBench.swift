import CoreGraphics
import CoreText
import Darwin
import Foundation
import ImageIO
import NibFormat
import NibRender
import Synchronization
import Testing

/// PDF and image paper: host benchmark of how paper tiles cost today versus a raster ladder.
///
///     NIB_SPEED_BENCH=1 swift test -c release --filter PDFTileBench
///
/// Optional `NIB_SPEED_BENCH_OUT=<file.md>` also writes the result table there. Skipped without
/// `NIB_SPEED_BENCH=1`, so normal test runs are unaffected. Fixtures are generated in a temp folder and removed.
///
/// Geometry: an 11 inch iPad window in portrait (834 x 1194 pt at 2x, page stack side margin 27, top inset 60,
/// bottom inset 25), a Letter page at the stack's fit scale. Tiles are drawn the way `PaperTiledLayer.draw` draws
/// them: a y-down context per tile, clipped to the tile, scaled to pixels, then `PDFExporter.drawPaper` for the
/// whole page. Host Core Graphics is not the iPad's: read the ratios, not the milliseconds.
@Suite(.serialized) struct PDFTileBench {
    static var enabled: Bool { ProcessInfo.processInfo.environment["NIB_SPEED_BENCH"] == "1" }

    @Test(.enabled(if: PDFTileBench.enabled)) func paperTiles() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "nib-speed-bench-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "assets"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var out = Bench.Report()
        out.line("PDFTileBench, host \(Bench.hostLine()), load at start \(Bench.load())")
        let started = Bench.now()

        let fixtures: [(name: String, paper: Paper, note: String)] = [
            ("text only", .pdf(asset: "assets/plain.pdf", pageIndex: 0),
             try BenchFixtures.textVectorPDF(root.appending(path: "assets/plain.pdf"), curves: 0, shapes: 0, hairlines: false)),
            ("text+vector", .pdf(asset: "assets/text.pdf", pageIndex: 0),
             try BenchFixtures.textVectorPDF(root.appending(path: "assets/text.pdf"))),
            ("scan JPEG", .pdf(asset: "assets/scan.pdf", pageIndex: 0),
             try BenchFixtures.scanPDF(root.appending(path: "assets/scan.pdf"))),
            ("many images", .pdf(asset: "assets/images.pdf", pageIndex: 0),
             try BenchFixtures.manyImagesPDF(root.appending(path: "assets/images.pdf"))),
            ("image paper", .image(asset: "assets/photo.jpg"),
             try BenchFixtures.photoJPEG(root.appending(path: "assets/photo.jpg"))),
        ]
        for f in fixtures { out.line("fixture \(f.name): \(f.note)") }
        out.line("")
        // `NIB_SPEED_BENCH_ONLY=scan,images`: only fixtures whose name contains one of these; `NIB_SPEED_BENCH_ROUNDS=n`.
        let env = ProcessInfo.processInfo.environment
        let only = (env["NIB_SPEED_BENCH_ONLY"] ?? "").split(separator: ",").map(String.init)
        let rounds = max(1, Int(env["NIB_SPEED_BENCH_ROUNDS"] ?? "") ?? 1)
        for round in 1...rounds {
            for f in fixtures where only.isEmpty || only.contains(where: { f.name.contains($0) }) {
                if rounds > 1 { out.line("round \(round)") }
                try Bench.run(f.name, paper: f.paper, root: root, into: &out)
            }
        }
        if only.isEmpty || only.contains("multi") {
            let note = try BenchFixtures.multiScanPDF(root.appending(path: "assets/multi.pdf"), pages: 10)
            Bench.multipage(note: note, asset: "assets/multi.pdf", pages: 10, root: root, into: &out)
        }
        out.line("")
        out.line(String(format: "total %.1f s, load at end %@, footprint peak %.0f MB", (Bench.now() - started) / 1000,
                        Bench.load(), Bench.footprint().peak))
        print(out.text)
        if let path = ProcessInfo.processInfo.environment["NIB_SPEED_BENCH_OUT"], !path.isEmpty {
            try out.text.write(to: URL(fileURLWithPath: path), atomically: true, encoding: .utf8)
        }
    }
}

// MARK: - Measurement

enum Bench {
    static let repeats = 9
    static let coldRepeats = 5
    static let page = Size.letter
    /// 11 inch portrait: viewport (834 - 2 x 27) x (1194 - 60 - 25) pt, fit scale x 2 px per pt.
    static let fitDensity: CGFloat = {
        let viewport = CGSize(width: 834 - 54, height: 1194 - 85)
        return min(viewport.width / page.w, viewport.height / page.h) * 2
    }()
    static let zoom: CGFloat = 3
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    struct Report {
        var text = ""
        mutating func line(_ s: String) { text += s + "\n" }
    }

    static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

    static func load() -> String {
        var l = [Double](repeating: 0, count: 3)
        getloadavg(&l, 3)
        return String(format: "%.2f %.2f %.2f", l[0], l[1], l[2])
    }

    /// Percent of memory the kernel counts as available (lower means more pressure); -1 if unavailable.
    static func memoryLevel() -> Int {
        var v: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_level", &v, &size, nil, 0) == 0 ? Int(v) : -1
    }

    static func hostLine() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(String(cString: model)), macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion), "
            + "\(ProcessInfo.processInfo.activeProcessorCount) cores"
    }

    static func footprint() -> (now: Double, peak: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (-1, -1) }
        return (Double(info.phys_footprint) / 1_048_576, Double(info.ledger_phys_footprint_peak) / 1_048_576)
    }

    /// Median, min and max of a sample, in ms.
    static func stat(_ xs: [Double]) -> String {
        guard !xs.isEmpty else { return "-" }
        let s = xs.sorted()
        let med = s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
        return String(format: "%.2f (%.2f to %.2f)", med, s.first!, s.last!)
    }

    static func median(_ xs: [Double]) -> Double {
        let s = xs.sorted()
        guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    static func time(_ body: () -> Void) -> Double {
        let t = now()
        body()
        return now() - t
    }

    // MARK: Contexts and tiles

    static func context(_ w: Int, _ h: Int) -> CGContext {
        CGContext(data: nil, width: max(w, 1), height: max(h, 1), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    }

    /// A context for the page-pixel rect `r`, y down, clipped to `r`, in page pixels (as CATiledLayer hands a tile).
    static func tileContext(_ r: CGRect) -> CGContext {
        let ctx = context(Int(r.width), Int(r.height))
        ctx.translateBy(x: 0, y: r.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: -r.minX, y: -r.minY)
        ctx.clip(to: r)
        return ctx
    }

    /// Today's path: the whole page through `PDFExporter.drawPaper`, clipped to `r`, at `d` px per page point.
    @discardableResult
    static func replay(_ r: CGRect, d: CGFloat, paper: Paper, root: URL) -> CGContext {
        let ctx = tileContext(r)
        ctx.scaleBy(x: d, y: d)
        PDFExporter.drawPaper(paper, size: page, rotation: 0, in: ctx, assetRoot: root)
        return ctx
    }

    /// The same page placement as `PDFPaperRenderer.drawPage` / `drawImagePaper`, with a chosen interpolation quality
    /// (the app sets `.high` for PDF and `.medium` for image paper and cannot be overridden from outside).
    static func replay(_ r: CGRect, d: CGFloat, paper: Paper, root: URL, quality: CGInterpolationQuality) -> CGContext {
        let ctx = tileContext(r)
        ctx.scaleBy(x: d, y: d)
        let pageRect = CGRect(x: 0, y: 0, width: page.w, height: page.h)
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(pageRect)
        if paper.kind == .image, let asset = paper.asset,
           let image = ImageAssetCache.shared.image(at: root.appending(path: asset)) {
            let iw = CGFloat(image.width), ih = CGFloat(image.height)
            let scale = max(pageRect.width / iw, pageRect.height / ih)
            let drawn = CGRect(x: (pageRect.width - iw * scale) / 2, y: (pageRect.height - ih * scale) / 2,
                               width: iw * scale, height: ih * scale)
            ctx.clip(to: pageRect)
            ctx.translateBy(x: 0, y: drawn.minY + drawn.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = quality
            ctx.draw(image, in: drawn)
            return ctx
        }
        guard let asset = paper.asset, let doc = PDFAssetCache.shared.document(at: root.appending(path: asset)),
              let pdfPage = doc.page(at: (paper.pageIndex ?? 0) + 1) else { return ctx }
        let box = PDFPaperRenderer.box(for: paper)
        let shown = PDFPaperRenderer.displayedSize(of: pdfPage, box: box)
        let scale = min(pageRect.width / shown.width, pageRect.height / shown.height)
        ctx.clip(to: pageRect)
        ctx.translateBy(x: 0, y: pageRect.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: (pageRect.width - shown.width * scale) / 2, y: (pageRect.height - shown.height * scale) / 2)
        ctx.scaleBy(x: scale, y: scale)
        ctx.concatenate(pdfPage.getDrawingTransform(box, rect: CGRect(origin: .zero, size: shown), rotate: 0,
                                                    preserveAspectRatio: true))
        ctx.clip(to: pdfPage.getBoxRect(box))
        ctx.interpolationQuality = quality
        ctx.drawPDFPage(pdfPage)
        return ctx
    }

    /// Ladder path: tile `r` (page pixels at the target density) cut 1:1 from `image`, which covers `src`.
    @discardableResult
    static func slice(_ r: CGRect, from image: CGImage, covering src: CGRect) -> CGContext {
        let ctx = context(Int(r.width), Int(r.height))
        if let crop = image.cropping(to: CGRect(x: r.minX - src.minX, y: r.minY - src.minY, width: r.width, height: r.height)) {
            ctx.draw(crop, in: CGRect(origin: .zero, size: r.size))
        }
        return ctx
    }

    /// Ladder path without cropping: the whole level image drawn into the tile's clipped context at `dest`
    /// (page pixels at the target density), scaled when the level's density differs.
    @discardableResult
    static func drawLevel(_ r: CGRect, image: CGImage, dest: CGRect, quality: CGInterpolationQuality) -> CGContext {
        let ctx = tileContext(r)
        ctx.translateBy(x: 0, y: dest.minY + dest.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = quality
        ctx.draw(image, in: dest)
        return ctx
    }

    /// Tiles of `size` px in the layer's grid that meet `visible`, each cut to the page.
    static func grid(page px: CGSize, tile: CGFloat, visible: CGRect) -> [CGRect] {
        let bounds = CGRect(origin: .zero, size: px)
        let v = visible.intersection(bounds)
        guard !v.isNull else { return [] }
        var rects: [CGRect] = []
        var y = (v.minY / tile).rounded(.down) * tile
        while y < v.maxY {
            var x = (v.minX / tile).rounded(.down) * tile
            while x < v.maxX {
                let r = CGRect(x: x, y: y, width: tile, height: tile).intersection(bounds)
                if !r.isNull, r.width >= 1, r.height >= 1 { rects.append(r) }
                x += tile
            }
            y += tile
        }
        return rects
    }

    static func pagePixels(_ d: CGFloat) -> CGSize {
        CGSize(width: (page.w * d).rounded(.up), height: (page.h * d).rounded(.up))
    }

    /// Mean absolute channel difference, max difference and share of pixels off by more than 8 levels, of `tile`
    /// (covering page pixels `r`) against `full` (covering the page from the origin).
    static func diff(_ tile: CGContext, _ r: CGRect, against full: CGContext) -> (mean: Double, max: Int, share: Double) {
        guard let td = tile.data, let fd = full.data else { return (-1, -1, -1) }
        let tb = td.assumingMemoryBound(to: UInt8.self), fb = fd.assumingMemoryBound(to: UInt8.self)
        let w = Int(r.width), h = Int(r.height), x0 = Int(r.minX), y0 = Int(r.minY)
        var sum = 0, mx = 0, off = 0
        for y in 0..<h where y0 + y < full.height {
            for x in 0..<w where x0 + x < full.width {
                var px = 0
                for c in 0..<4 {
                    let a = Int(tb[y * tile.bytesPerRow + x * 4 + c]), b = Int(fb[(y0 + y) * full.bytesPerRow + (x0 + x) * 4 + c])
                    let dd = abs(a - b)
                    sum += dd
                    px = max(px, dd)
                }
                mx = max(mx, px)
                if px > 8 { off += 1 }
            }
        }
        let n = max(1, w * h)
        return (Double(sum) / Double(n * 4), mx, Double(off) / Double(n))
    }

    static func clearCaches() {
        PDFAssetCache.shared.removeAll()
        ImageAssetCache.shared.removeAll()
    }

    // MARK: One fixture

    static func run(_ name: String, paper: Paper, root: URL, into out: inout Report) throws {
        let d = fitDensity
        let fitPx = pagePixels(d)
        let fitRect = CGRect(origin: .zero, size: fitPx)
        let tiles512 = grid(page: fitPx, tile: 512, visible: fitRect)
        let tiles1024 = grid(page: fitPx, tile: 1024, visible: fitRect)
        let r = repeats

        out.line("### \(name)")
        out.line("load \(load()), kern.memorystatus_level \(memoryLevel())%, footprint \(Int(footprint().now)) MB")
        out.line(String(format: "fit density %.3f px/pt, page %.0f x %.0f px, %d tiles of 512, %d of 1024; repeats %d (cold %d); "
                        + "ms as median (min to max)", d, fitPx.width, fitPx.height, tiles512.count, tiles1024.count, r, coldRepeats))
        out.line("")
        out.line("| Row | ms | Note |")
        out.line("|---|---|---|")
        let foot0 = footprint().now

        // Cold: document (or decoded image) opened for this draw.
        var cold: [Double] = [], coldTile: [Double] = []
        for _ in 0..<coldRepeats {
            clearCaches()
            cold.append(time { replay(fitRect, d: d, paper: paper, root: root) })
            clearCaches()
            coldTile.append(time { replay(tiles512[tiles512.count / 2], d: d, paper: paper, root: root) })
        }
        out.line("| A. full page at fit, cold (document or image opened) | \(stat(cold)) | |")
        out.line("| A2. one 512 tile, cold | \(stat(coldTile)) | |")

        // Warm up once, then the full page.
        _ = replay(fitRect, d: d, paper: paper, root: root)
        var full: [Double] = []
        var fullCtx: CGContext?
        for _ in 0..<r { full.append(time { fullCtx = replay(fitRect, d: d, paper: paper, root: root) }) }
        let fullMed = median(full)
        out.line("| B. full page at fit, warm | \(stat(full)) | the reference for the ratios below |")

        // Today: every 512 tile replays the page.
        var sum512: [Double] = [], perTile: [Double] = [], wall512: [Double] = []
        for _ in 0..<r {
            var s = 0.0
            for t in tiles512 {
                let ms = time { replay(t, d: d, paper: paper, root: root) }
                perTile.append(ms)
                s += ms
            }
            sum512.append(s)
        }
        let footBefore = footprint().now
        let sampled = Mutex(0.0)
        for _ in 0..<r {
            let tiles = tiles512
            wall512.append(time {
                DispatchQueue.concurrentPerform(iterations: tiles.count) { i in
                    replay(tiles[i], d: d, paper: paper, root: root)
                    let f = footprint().now
                    sampled.withLock { $0 = max($0, f) }
                }
            })
        }
        out.line(String(format: "| C. fit, %d tiles of 512, serial sum (today) | %@ | %.1fx the full page |", tiles512.count,
                        stat(sum512), median(sum512) / max(fullMed, 0.001)))
        out.line(String(format: "| C2. one 512 tile (all tiles pooled) | %@ | %.2fx the full page per tile |", stat(perTile),
                        median(perTile) / max(fullMed, 0.001)))
        out.line(String(format: "| C3. fit, %d tiles of 512, %d threads, wall | %@ | host threads, not CATiledLayer's; footprint up to %+.0f MB while drawing |",
                        tiles512.count, ProcessInfo.processInfo.activeProcessorCount, stat(wall512), sampled.withLock { $0 } - footBefore))

        var sum1024: [Double] = []
        for _ in 0..<r { sum1024.append(tiles1024.reduce(0) { acc, t in acc + time { replay(t, d: d, paper: paper, root: root) } }) }
        out.line(String(format: "| D. fit, %d tiles of 1024, serial sum | %@ | %.1fx the full page |", tiles1024.count,
                        stat(sum1024), median(sum1024) / max(fullMed, 0.001)))

        // Fixed cost per draw: an 8 px tile in the middle of the page.
        let tiny = CGRect(x: (fitPx.width / 2).rounded(), y: (fitPx.height / 2).rounded(), width: 8, height: 8)
        var tinyMs: [Double] = []
        for _ in 0..<r { tinyMs.append(time { replay(tiny, d: d, paper: paper, root: root) }) }
        out.line(String(format: "| F. 8 px tile (fixed cost of one replay) | %@ | %.2fx the full page |", stat(tinyMs),
                        median(tinyMs) / max(fullMed, 0.001)))

        // Ladder: the fit level rendered once, tiles cut from it.
        let base = fullCtx!.makeImage()!
        var sliceSum: [Double] = [], levelSum: [Double] = []
        for _ in 0..<r { sliceSum.append(tiles512.reduce(0) { acc, t in acc + time { slice(t, from: base, covering: fitRect) } }) }
        for _ in 0..<r { levelSum.append(tiles512.reduce(0) { acc, t in acc + time { drawLevel(t, image: base, dest: fitRect, quality: .none) } }) }
        out.line(String(format: "| E. fit, %d tiles of 512 cut from the once-rendered fit bitmap (crop) | %@ | plus B once: %.1f ms vs C %.1f ms |",
                        tiles512.count, stat(sliceSum), fullMed + median(sliceSum), median(sum512)))
        out.line(String(format: "| E2. same, whole bitmap drawn into each clipped tile, 1:1 | %@ | |", stat(levelSum)))

        // Seams: tiles replayed vs the full render; ladder slices are byte copies of it.
        var worst = (mean: 0.0, max: 0, share: 0.0)
        for t in tiles512 {
            let c = diff(replay(t, d: d, paper: paper, root: root), t, against: fullCtx!)
            worst = (max(worst.mean, c.mean), max(worst.max, c.max), max(worst.share, c.share))
        }
        out.line(String(format: "| J. 512 replayed tiles vs full render, worst tile | - | mean %.3f, max %d levels, %.2f%% px > 8 |",
                        worst.mean, worst.max, worst.share * 100))

        // Interpolation quality on the page draw itself (PDF: the images inside; image paper: the photo).
        for q in [CGInterpolationQuality.none, .low, .medium, .high] {
            var xs: [Double] = []
            _ = replay(fitRect, d: d, paper: paper, root: root, quality: q)
            for _ in 0..<r { xs.append(time { _ = replay(fitRect, d: d, paper: paper, root: root, quality: q) }) }
            let dq = diff(replay(fitRect, d: d, paper: paper, root: root, quality: q), fitRect, against: fullCtx!)
            out.line(String(format: "| H. full page at fit, interpolation %@ | %@ | vs app path: mean %.3f, max %d |",
                            qualityName(q), stat(xs), dq.mean, dq.max))
        }

        // Ladder level above the density, drawn down: a 2x fit level cut into fit tiles.
        let d2 = d * 2
        var level2: CGImage?
        let level2Ms = time { level2 = replay(CGRect(origin: .zero, size: pagePixels(d2)), d: d2, paper: paper, root: root).makeImage() }
        out.line(String(format: "| I0. 2x fit level render (%.0f x %.0f px, %.0f MB) | %.2f | once |", pagePixels(d2).width,
                        pagePixels(d2).height, pagePixels(d2).width * pagePixels(d2).height * 4 / 1_048_576, level2Ms))
        for q in [CGInterpolationQuality.none, .low, .medium, .high] {
            var xs: [Double] = []
            for _ in 0..<r { xs.append(tiles512.reduce(0) { acc, t in acc + time { drawLevel(t, image: level2!, dest: fitRect, quality: q) } }) }
            var w = (mean: 0.0, max: 0, share: 0.0)
            for t in tiles512 {
                let c = diff(drawLevel(t, image: level2!, dest: fitRect, quality: q), t, against: fullCtx!)
                w = (max(w.mean, c.mean), max(w.max, c.max), max(w.share, c.share))
            }
            out.line(String(format: "| I. fit tiles of 512 from the 2x level, %@ | %@ | vs vector: worst tile mean %.3f, max %d, %.2f%% px > 8 |",
                            qualityName(q), stat(xs), w.mean, w.max, w.share * 100))
        }
        level2 = nil

        // Zoomed in 3x the fit, settled: the visible viewport's tiles.
        let dz = d * zoom
        let zPx = pagePixels(dz)
        let view = CGSize(width: (834 - 54) * 2.0, height: (1194 - 85) * 2.0)
        let visible = CGRect(x: ((zPx.width - view.width) / 2).rounded(), y: ((zPx.height - view.height) / 2).rounded(),
                             width: view.width, height: view.height)
        let z512 = grid(page: zPx, tile: 512, visible: visible)
        let z1024 = grid(page: zPx, tile: 1024, visible: visible)
        var zs512: [Double] = [], zs1024: [Double] = [], zDetail: [Double] = [], zDetailNoMargin: [Double] = [], zSlice: [Double] = []
        for _ in 0..<r { zs512.append(z512.reduce(0) { acc, t in acc + time { replay(t, d: dz, paper: paper, root: root) } }) }
        for _ in 0..<r { zs1024.append(z1024.reduce(0) { acc, t in acc + time { replay(t, d: dz, paper: paper, root: root) } }) }
        let margin = visible.insetBy(dx: -visible.width * 0.25, dy: -visible.height * 0.25).intersection(CGRect(origin: .zero, size: zPx)).integral
        var detail: CGImage?
        for _ in 0..<r { zDetail.append(time { detail = replay(margin, d: dz, paper: paper, root: root).makeImage() }) }
        for _ in 0..<r { zDetailNoMargin.append(time { _ = replay(visible, d: dz, paper: paper, root: root).makeImage() }) }
        for _ in 0..<r { zSlice.append(z512.reduce(0) { acc, t in acc + time { slice(t, from: detail!, covering: margin) } }) }
        out.line(String(format: "| G. zoom %.0fx (%.0f px/pt), %d visible tiles of 512, serial sum (today) | %@ | |", zoom, dz,
                        z512.count, stat(zs512)))
        out.line(String(format: "| G2. zoom, %d visible tiles of 1024, serial sum | %@ | |", z1024.count, stat(zs1024)))
        out.line(String(format: "| G3. zoom, one detail render of the viewport (%.0f x %.0f px) | %@ | |", visible.width,
                        visible.height, stat(zDetailNoMargin)))
        out.line(String(format: "| G4. zoom, one detail render of viewport + 25%% each side (%.0f x %.0f px, %.0f MB) | %@ | |",
                        margin.width, margin.height, margin.width * margin.height * 4 / 1_048_576, stat(zDetail)))
        out.line(String(format: "| G5. zoom, %d tiles of 512 cut from the detail bitmap | %@ | G4 + G5: %.1f ms vs G %.1f ms |",
                        z512.count, stat(zSlice), median(zDetail) + median(zSlice), median(zs512)))
        detail = nil
        fullCtx = nil

        let foot = footprint()
        out.line(String(format: "| K. footprint now vs fixture start | - | %+.0f MB (now %.0f MB, process peak so far %.0f MB) |",
                        foot.now - foot0, foot.now, foot.peak))
        out.line("")
    }

    /// Does Core Graphics keep a decoded image for every page drawn? Ten scanned pages drawn once each at fit
    /// (footprint after each), then all ten again (fast means still cached), then the document dropped.
    static func multipage(note: String, asset: String, pages: Int, root: URL, into out: inout Report) {
        let d = fitDensity
        let rect = CGRect(origin: .zero, size: pagePixels(d))
        clearCaches()
        out.line("### multipage scan (\(note))")
        out.line("load \(load()), kern.memorystatus_level \(memoryLevel())%")
        out.line("")
        out.line("| Page | first draw ms | footprint MB after | second pass ms |")
        out.line("|---|---|---|---|")
        let f0 = footprint().now
        var first: [Double] = [], after: [Double] = []
        for i in 0..<pages {
            first.append(time { replay(rect, d: d, paper: .pdf(asset: asset, pageIndex: i), root: root) })
            after.append(footprint().now - f0)
        }
        var second: [Double] = []
        for i in 0..<pages { second.append(time { replay(rect, d: d, paper: .pdf(asset: asset, pageIndex: i), root: root) }) }
        for i in 0..<pages {
            out.line(String(format: "| %d | %.1f | %+.0f | %.1f |", i + 1, first[i], after[i], second[i]))
        }
        clearCaches()
        out.line(String(format: "| document dropped | - | %+.0f | - |", footprint().now - f0))
        out.line("")
    }

    static func qualityName(_ q: CGInterpolationQuality) -> String {
        switch q {
        case .none: "none"
        case .low: "low"
        case .medium: "medium"
        case .high: "high"
        default: "default"
        }
    }
}

// MARK: - Fixtures (generated, nothing personal)

enum BenchFixtures {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    struct Rng {
        var s: UInt64
        mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
        mutating func unit() -> CGFloat { CGFloat(next() % 10_000) / 10_000 }
    }

    static let words = ["lorem", "ipsum", "dolor", "sit", "amet", "consectetur", "adipiscing", "elit", "sed", "do",
                        "eiusmod", "tempor", "incididunt", "ut", "labore", "et", "dolore", "magna", "aliqua", "enim",
                        "minim", "veniam", "quis", "nostrud", "exercitation", "ullamco", "laboris", "nisi", "aliquip",
                        "commodo", "consequat", "duis", "aute", "irure", "reprehenderit", "voluptate", "velit"]

    static func paragraph(_ rng: inout Rng, words n: Int) -> String {
        (0..<n).map { _ in words[Int(rng.next() % UInt64(words.count))] }.joined(separator: " ")
    }

    static func writePDF(_ url: URL, size: CGSize = CGSize(width: 612, height: 792), _ draw: (CGContext) -> Void) throws -> Int {
        let data = NSMutableData()
        let consumer = CGDataConsumer(data: data as CFMutableData)!
        var media = CGRect(origin: .zero, size: size)
        let ctx = CGContext(consumer: consumer, mediaBox: &media, nil)!
        ctx.beginPDFPage(nil)
        draw(ctx)
        ctx.endPDFPage()
        ctx.closePDF()
        try (data as Data).write(to: url)
        return data.length
    }

    static func text(_ s: String, font: CTFont, color: CGColor, in rect: CGRect, ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        let setter = CTFramesetterCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: rect, transform: nil), nil)
        CTFrameDraw(frame, ctx)
    }

    /// (a) Two columns of 7.5 pt text in three fonts; by default also 600 stroked curves across the page, 400 filled
    /// shapes and a hairline grid (a heavy vector page). `curves: 0, shapes: 0, hairlines: false` is a plain text page.
    static func textVectorPDF(_ url: URL, curves: Int = 600, shapes: Int = 400, hairlines: Bool = true) throws -> String {
        var rng = Rng(s: 0x9E37_79B9_7F4A_7C15)
        var strokes = 0
        let bytes = try writePDF(url) { ctx in
            let fonts = ["Helvetica", "Times-Roman", "Courier"].map { CTFontCreateWithName($0 as CFString, 7.5, nil) }
            let black = CGColor(srgbRed: 0.1, green: 0.1, blue: 0.12, alpha: 1)
            for col in 0..<2 {
                for block in 0..<6 {
                    let rect = CGRect(x: 36 + CGFloat(col) * 276, y: 36 + CGFloat(block) * 120, width: 264, height: 116)
                    text(paragraph(&rng, words: 150), font: fonts[(col + block) % 3], color: black, in: rect, ctx: ctx)
                }
            }
            if hairlines {
                ctx.setLineWidth(0.25)
                ctx.setStrokeColor(CGColor(srgbRed: 0.6, green: 0.7, blue: 0.8, alpha: 1))
                for i in stride(from: 0, through: 612, by: 9) { ctx.move(to: CGPoint(x: CGFloat(i), y: 0)); ctx.addLine(to: CGPoint(x: CGFloat(i), y: 792)) }
                for i in stride(from: 0, through: 792, by: 9) { ctx.move(to: CGPoint(x: 0, y: CGFloat(i))); ctx.addLine(to: CGPoint(x: 612, y: CGFloat(i))) }
                ctx.strokePath()
            }
            for _ in 0..<curves {
                ctx.setStrokeColor(CGColor(srgbRed: rng.unit(), green: rng.unit() * 0.5, blue: rng.unit(), alpha: 0.8))
                ctx.setLineWidth(0.3 + rng.unit() * 1.5)
                ctx.move(to: CGPoint(x: rng.unit() * 612, y: rng.unit() * 792))
                for _ in 0..<4 {
                    ctx.addCurve(to: CGPoint(x: rng.unit() * 612, y: rng.unit() * 792),
                                 control1: CGPoint(x: rng.unit() * 612, y: rng.unit() * 792),
                                 control2: CGPoint(x: rng.unit() * 612, y: rng.unit() * 792))
                }
                ctx.strokePath()
                strokes += 1
            }
            for _ in 0..<shapes {
                ctx.setFillColor(CGColor(srgbRed: rng.unit(), green: rng.unit(), blue: rng.unit(), alpha: 0.35))
                let r = CGRect(x: rng.unit() * 600, y: rng.unit() * 780, width: 2 + rng.unit() * 14, height: 2 + rng.unit() * 14)
                if rng.next() % 2 == 0 { ctx.fillEllipse(in: r) } else { ctx.fill(r) }
            }
        }
        return "Letter, 1800 words in 3 fonts, \(strokes) curves of 4 segments, \(shapes) shapes, \(hairlines ? 158 : 0) hairlines; \(bytes / 1024) KB"
    }

    /// Grey page with dark text lines and sensor-like noise, as a 300 dpi scan.
    static func scanBitmap(width w: Int, height h: Int, seed: UInt64) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.95, blue: 0.92, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        var rng = Rng(s: seed)
        let font = CTFontCreateWithName("Times-Roman" as CFString, CGFloat(w) / 612 * 10, nil)
        let ink = CGColor(srgbRed: 0.15, green: 0.15, blue: 0.18, alpha: 1)
        let margin = CGFloat(w) * 0.08
        text((0..<12).map { _ in paragraph(&rng, words: 120) }.joined(separator: "\n\n"), font: font, color: ink,
             in: CGRect(x: margin, y: margin, width: CGFloat(w) - 2 * margin, height: CGFloat(h) - 2 * margin), ctx: ctx)
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        for i in 0..<(w * h) {
            let n = Int(rng.next() % 13) - 6
            for c in 0..<3 { p[i * 4 + c] = UInt8(clamping: Int(p[i * 4 + c]) + n) }
        }
        return ctx.makeImage()!
    }

    static func jpeg(_ image: CGImage, quality: CGFloat) -> Data {
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    static func jpegImage(_ data: Data) -> CGImage {
        CGImage(jpegDataProviderSource: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: true,
                intent: .defaultIntent)!
    }

    static func containsDCT(_ url: URL) -> Bool {
        guard let d = try? Data(contentsOf: url) else { return false }
        return d.range(of: Data("DCTDecode".utf8)) != nil
    }

    /// (b) One 2550 x 3300 JPEG filling the page (a 300 dpi Letter scan).
    static func scanPDF(_ url: URL) throws -> String {
        let jpg = jpeg(scanBitmap(width: 2550, height: 3300, seed: 42), quality: 0.8)
        let image = jpegImage(jpg)
        let bytes = try writePDF(url) { ctx in ctx.draw(image, in: CGRect(x: 0, y: 0, width: 612, height: 792)) }
        return "Letter, one 2550 x 3300 JPEG (\(jpg.count / 1024) KB) drawn full page; PDF \(bytes / 1024) KB, "
            + "DCTDecode passthrough \(containsDCT(url) ? "yes" : "no")"
    }

    /// Several scanned pages, each its own JPEG.
    static func multiScanPDF(_ url: URL, pages: Int) throws -> String {
        let images = (0..<pages).map { jpegImage(jpeg(scanBitmap(width: 2550, height: 3300, seed: UInt64(100 + $0)), quality: 0.8)) }
        let data = NSMutableData()
        var media = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &media, nil)!
        for image in images {
            ctx.beginPDFPage(nil)
            ctx.draw(image, in: media)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        try (data as Data).write(to: url)
        return "\(pages) Letter pages, one 2550 x 3300 JPEG each, \(data.length / 1024) KB"
    }

    /// (c) 300 distinct 96 x 96 images (half JPEG, half raw) in a 15 x 20 grid with labels.
    static func manyImagesPDF(_ url: URL) throws -> String {
        var rng = Rng(s: 7)
        let bytes = try writePDF(url) { ctx in
            let font = CTFontCreateWithName("Helvetica" as CFString, 5, nil)
            let black = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
            for i in 0..<300 {
                let col = i % 15, row = i / 15
                let cell = CGRect(x: 36 + CGFloat(col) * 36, y: 36 + CGFloat(row) * 36, width: 32, height: 26)
                let bmp = CGContext(data: nil, width: 96, height: 96, bitsPerComponent: 8, bytesPerRow: 96 * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                bmp.setFillColor(CGColor(srgbRed: rng.unit(), green: rng.unit(), blue: rng.unit(), alpha: 1))
                bmp.fill(CGRect(x: 0, y: 0, width: 96, height: 96))
                let p = bmp.data!.assumingMemoryBound(to: UInt8.self)
                for k in 0..<(96 * 96 * 4) where k % 4 != 3 { p[k] = UInt8(clamping: Int(p[k]) + Int(rng.next() % 41) - 20) }
                let img = bmp.makeImage()!
                ctx.draw(i % 2 == 0 ? jpegImage(jpeg(img, quality: 0.8)) : img, in: cell)
                text("figure \(i)", font: font, color: black,
                     in: CGRect(x: cell.minX, y: cell.minY - 8, width: 34, height: 8), ctx: ctx)
            }
        }
        return "Letter, 300 distinct 96 x 96 px images (150 JPEG, 150 raw) with 300 labels; PDF \(bytes / 1024) KB, "
            + "DCTDecode \(containsDCT(url) ? "yes" : "no")"
    }

    /// (d) A 3024 x 4032 photo-like JPEG used as image paper (decoded once to 2400 px by `ImageAssetCache`).
    static func photoJPEG(_ url: URL) throws -> String {
        let w = 3024, h = 4032
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let g = CGGradient(colorsSpace: space, colors: [CGColor(srgbRed: 0.2, green: 0.4, blue: 0.7, alpha: 1),
                                                       CGColor(srgbRed: 0.9, green: 0.7, blue: 0.4, alpha: 1)] as CFArray,
                           locations: [0, 1])!
        ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: w, y: h), options: [])
        var rng = Rng(s: 99)
        for _ in 0..<300 {
            ctx.setFillColor(CGColor(srgbRed: rng.unit(), green: rng.unit(), blue: rng.unit(), alpha: 0.4))
            ctx.fillEllipse(in: CGRect(x: rng.unit() * CGFloat(w), y: rng.unit() * CGFloat(h), width: 40 + rng.unit() * 400,
                                       height: 40 + rng.unit() * 400))
        }
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        for i in 0..<(w * h) {
            let n = Int(rng.next() % 9) - 4
            for c in 0..<3 { p[i * 4 + c] = UInt8(clamping: Int(p[i * 4 + c]) + n) }
        }
        let data = jpeg(ctx.makeImage()!, quality: 0.85)
        try data.write(to: url)
        return "3024 x 4032 JPEG (\(data.count / 1024) KB), aspect-filled on the Letter page"
    }
}
