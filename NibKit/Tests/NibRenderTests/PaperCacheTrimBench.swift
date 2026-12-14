import CoreGraphics
import Darwin
import Foundation
import NibFormat
@testable import NibRender
import Synchronization
import Testing

/// Old against new cache policy, same host, same run. Run:
///
///     cd NibKit
///     NIB_SPEED_BENCH=1 swift test -c release --filter PaperCacheTrimBench
///
/// Optional `NIB_SPEED_BENCH_OUT=<file.md>`. Skipped without `NIB_SPEED_BENCH=1`. Reuses `PDFTileBench`'s
/// fixtures (synthetic, written to a temp folder and removed). Host Core Graphics is not the iPad's:
/// read the ratios, not the milliseconds.
@Suite(.serialized) struct PaperCacheTrimBench {
    @Test(.enabled(if: PDFTileBench.enabled)) func trimPolicy() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "nib-trim-bench-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "assets"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var out = Bench.Report()
        out.line("PaperCacheTrimBench, host \(Bench.hostLine()), load at start \(Bench.load()), "
                 + "kern.memorystatus_level \(Bench.memoryLevel())%")
        let scanNote = try BenchFixtures.scanPDF(root.appending(path: "assets/scan.pdf"))
        let otherNote = try BenchFixtures.multiScanPDF(root.appending(path: "assets/other.pdf"), pages: 2)
        let photoNote = try BenchFixtures.photoJPEG(root.appending(path: "assets/photo.jpg"))
        out.line("fixture scan: \(scanNote)")
        out.line("fixture off-screen PDF: \(otherNote)")
        out.line("fixture image paper: \(photoNote)")
        out.line("")
        // (c) first, so its footprint reading is not muddied by the decodes of (a) and (b).
        try imageTrimBytes(root: root, into: &out)
        pdfRedraw(root: root, into: &out)
        try imageDecodes(root: root, into: &out)
        out.line(String(format: "load at end %@, footprint peak %.0f MB", Bench.load(), Bench.footprint().peak))
        print(out.text)
        if let path = ProcessInfo.processInfo.environment["NIB_SPEED_BENCH_OUT"], !path.isEmpty {
            try out.text.write(to: URL(fileURLWithPath: path), atomically: true, encoding: .utf8)
        }
    }

    static func cpuMs() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &ts)
        return Double(ts.tv_sec) * 1000 + Double(ts.tv_nsec) / 1e6
    }

    /// (a) D1: the visible scanned page redrawn right after a memory warning, old policy (every document
    /// dropped) against new (the visible page's document kept, the off-screen one dropped).
    func pdfRedraw(root: URL, into out: inout Bench.Report) {
        let paper = Paper.pdf(asset: "assets/scan.pdf", pageIndex: 0)
        let other = Paper.pdf(asset: "assets/other.pdf", pageIndex: 0)
        let visible = Set(PaperRenderer.cachedAssetURLs(for: paper, assetRoot: root))
        let d = Bench.fitDensity
        let px = Bench.pagePixels(d)
        let fit = CGRect(origin: .zero, size: px)
        let tiles = Bench.grid(page: px, tile: 512, visible: fit)
        let cache = PDFAssetCache.shared
        let repeats = 7

        func warm() {
            cache.removeAll()
            Bench.replay(fit, d: d, paper: paper, root: root)
            Bench.replay(fit, d: d, paper: other, root: root)
        }
        func tilesWall() -> Double {
            Bench.time { DispatchQueue.concurrentPerform(iterations: tiles.count) { Bench.replay(tiles[$0], d: d, paper: paper, root: root) } }
        }
        var oldFull: [Double] = [], newFull: [Double] = [], oldTiles: [Double] = [], newTiles: [Double] = []
        var oldTilesCPU: [Double] = [], newTilesCPU: [Double] = [], kept: [Int] = [], dropped: [Int] = []
        for _ in 0..<repeats {
            warm(); cache.removeAll()
            oldFull.append(Bench.time { Bench.replay(fit, d: d, paper: paper, root: root) })
            warm(); dropped.append(cache.removeAll(keeping: visible)); kept.append(cache.openURLs.count)
            newFull.append(Bench.time { Bench.replay(fit, d: d, paper: paper, root: root) })

            warm(); cache.removeAll()
            var c = Self.cpuMs()
            oldTiles.append(tilesWall()); oldTilesCPU.append(Self.cpuMs() - c)
            warm(); cache.removeAll(keeping: visible)
            c = Self.cpuMs()
            newTiles.append(tilesWall()); newTilesCPU.append(Self.cpuMs() - c)
        }
        out.line("### (a) D1: visible scanned PDF page redrawn after a memory warning")
        out.line("load \(Bench.load()); fit density \(String(format: "%.3f", d)) px/pt, \(tiles.count) tiles of 512; "
                 + "repeats \(repeats), old and new alternated; ms as median (min to max)")
        out.line("new policy kept \(Set(kept)) and dropped \(Set(dropped)) of 2 open documents (visible scan kept, off-screen PDF dropped)")
        out.line("")
        out.line("| Row | Old: cache emptied | New: visible document kept | Ratio (medians) |")
        out.line("|---|---|---|---|")
        func row(_ name: String, _ o: [Double], _ n: [Double]) {
            out.line("| \(name) | \(Bench.stat(o)) | \(Bench.stat(n)) | "
                     + String(format: "%.1fx", Bench.median(o) / max(Bench.median(n), 0.001)) + " |")
        }
        row("full page at fit, serial", oldFull, newFull)
        row("\(tiles.count) tiles at fit, parallel, wall", oldTiles, newTiles)
        row("\(tiles.count) tiles at fit, parallel, process CPU", oldTilesCPU, newTilesCPU)
        out.line("")
    }

    /// (b) D2: N tile threads asking for one image paper at once. Old: every thread that misses decodes
    /// (the old `image(at:)` decoded outside the lock), reproduced by N concurrent calls of the same decode.
    /// New: `ImageAssetCache.image(at:)` with its in-flight entry.
    func imageDecodes(root: URL, into out: inout Bench.Report) throws {
        let url = root.appending(path: "assets/photo.jpg")
        let n = 8, repeats = 5, maxPixel = 2400
        var oldWall: [Double] = [], newWall: [Double] = [], oldCPU: [Double] = [], newCPU: [Double] = []
        var oldDecodes: [Int] = [], newDecodes: [Int] = []
        var identical = true
        for _ in 0..<repeats {
            let count = Atomic<Int>(0)
            let oldImages = Mutex([CGImage?](repeating: nil, count: n))
            var c = Self.cpuMs()
            oldWall.append(Bench.time {
                DispatchQueue.concurrentPerform(iterations: n) { i in
                    count.add(1, ordering: .relaxed)
                    let image = LockedAssets.imageSource(at: url).flatMap { ImageAssetCache.downsample($0, maxPixel: maxPixel) }
                    oldImages.withLock { $0[i] = image }
                }
            })
            oldCPU.append(Self.cpuMs() - c)
            oldDecodes.append(count.load(ordering: .relaxed))

            let cache = ImageAssetCache(limit: 4, maxPixel: maxPixel)
            let newImages = Mutex([CGImage?](repeating: nil, count: n))
            c = Self.cpuMs()
            newWall.append(Bench.time {
                DispatchQueue.concurrentPerform(iterations: n) { i in
                    let image = cache.image(at: url)
                    newImages.withLock { $0[i] = image }
                }
            })
            newCPU.append(Self.cpuMs() - c)
            newDecodes.append(cache.decodeCount)
            let a = oldImages.withLock { $0 }, b = newImages.withLock { $0 }
            if let o = a[0], let m = b[0], let od = o.dataProvider?.data, let md = m.dataProvider?.data {
                identical = identical && (od as Data) == (md as Data) && b.allSatisfy { $0 === m }
            } else { identical = false }
        }
        let sample = try #require(ImageAssetCache(limit: 1, maxPixel: maxPixel).image(at: url))
        let bytes = sample.bytesPerRow * sample.height
        out.line("### (b) D2: \(n) tile threads request one image paper at once (cold)")
        out.line("load \(Bench.load()); decode \(sample.width) x \(sample.height) px, \(bytes / 1_048_576) MB per copy; "
                 + "repeats \(repeats); ms as median (min to max)")
        out.line("")
        out.line("| Row | Old: each miss decodes | New: one in-flight decode | Ratio (medians) |")
        out.line("|---|---|---|---|")
        out.line("| decodes performed | \(Set(oldDecodes).sorted()) | \(Set(newDecodes).sorted()) | |")
        out.line("| wall | \(Bench.stat(oldWall)) | \(Bench.stat(newWall)) | "
                 + String(format: "%.1fx", Bench.median(oldWall) / max(Bench.median(newWall), 0.001)) + " |")
        out.line("| process CPU | \(Bench.stat(oldCPU)) | \(Bench.stat(newCPU)) | "
                 + String(format: "%.1fx", Bench.median(oldCPU) / max(Bench.median(newCPU), 0.001)) + " |")
        out.line("| decoded bytes made (ESTIMATED: decodes x bytes per copy) | "
                 + String(format: "%.0f MB | %.0f MB | |", Bench.median(oldDecodes.map(Double.init)) * Double(bytes) / 1_048_576,
                          Bench.median(newDecodes.map(Double.init)) * Double(bytes) / 1_048_576))
        out.line("")
        out.line("pixels: new decode byte-identical to old and one shared object for all threads: \(identical ? "yes" : "NO")")
        out.line("")
    }

    /// (c) D2 / M7: bytes released by the image cache trim with 4 image papers decoded and one on screen.
    func imageTrimBytes(root: URL, into out: inout Bench.Report) throws {
        let source = root.appending(path: "assets/photo.jpg")
        var urls: [URL] = []
        for i in 1...4 {
            let u = root.appending(path: "assets/photo\(i).jpg")
            try FileManager.default.copyItem(at: source, to: u)
            urls.append(u)
        }
        let cache = ImageAssetCache(limit: 4, maxPixel: 2400)
        let foot0 = Bench.footprint().now
        for u in urls { _ = cache.image(at: u) }
        let foot1 = Bench.footprint().now
        let oldReleased = 0 // the editor's old warning handler never touched this cache
        let released = cache.removeAll(keeping: [urls[0]])
        let foot2 = Bench.footprint().now
        out.line("### (c) D2 / M7: image cache trim at a memory warning, 4 image papers decoded, 1 on screen")
        out.line("load \(Bench.load())")
        out.line("")
        out.line("| Row | Old handler | New handler |")
        out.line("|---|---|---|")
        out.line("| bytes released by the trim (decoded bytes of dropped entries) | \(oldReleased) | "
                 + String(format: "%.1f MB", Double(released) / 1_048_576) + " |")
        out.line("| entries left | 4 | \(cache.cachedURLs.count) |")
        out.line(String(format: "| process footprint: before decodes %.0f MB, after 4 decodes %.0f MB, after trim %.0f MB | | |",
                        foot0, foot1, foot2))
        out.line("")
    }
}
