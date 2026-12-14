import UIKit
import Synchronization

#if DEBUG
/// PDF paper: how often a page's paper is rasterised, by whom, and at what cost, for the
/// simulator runs that count the work per page shown (`PDFPaperWorkUITests`, debug command `paperwork` /
/// `paperwork reset`). Thread CPU is the drawing thread's own user plus system time around each draw. DEBUG only.
nonisolated enum PaperWork {
    struct Counts: Sendable {
        /// Whole-page pictures drawn (`PaperPicture.draw`), their pixels and thread CPU ms.
        var pictures = 0, picturePixels = 0, pictureMs = 0.0
        /// Picture lookups by `PaperView` (cache or tab pin hit, miss).
        var pictureHits = 0, pictureMisses = 0
        /// Tiles drawn (`PaperTiledLayer.draw`), their pixels (the tile's clip at the layer's contents scale), thread CPU ms.
        var tiles = 0, tilePixels = 0, tileMs = 0.0
        /// Low-resolution previews rasterised (`PagePreview.draw`, not the disk reads) and decoded from disk.
        var previews = 0, previewMs = 0.0, previewLoads = 0
        /// File paper pages attached to a slot (a new page in a `PaperView`), and of those deferred by a fast scroll.
        var pagesShown = 0, pagesDeferred = 0
        /// Pages whose tiles were skipped because the picture covers them (the new path).
        var tilesSkipped = 0
        /// Per page: ms from its tiles being made (or a deferred page resuming) to its paper being final (first 10,000).
        var sharpMs: [Double] = []
        /// New path: why a file paper page kept its tiles (`skipTilesUnderPicture`, `useTiles`).
        var tileReasons: [String: Int] = [:]
    }
    static let counts = Mutex(Counts())

    static func add(_ change: (inout Counts) -> Void) { counts.withLock { change(&$0) } }

    static func reset() { counts.withLock { $0 = Counts() } }

    /// CPU time of the calling thread in ms.
    static func threadMs() -> Double {
        let port = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, port) }
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
        }
        guard r == KERN_SUCCESS else { return 0 }
        return Double(info.user_time.seconds + info.system_time.seconds) * 1000
            + Double(info.user_time.microseconds + info.system_time.microseconds) / 1000
    }

    /// The process's physical footprint in MB (what jetsam counts).
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return r == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    /// One line: `key=value;` pairs since the last reset.
    static var summary: String {
        let c = counts.withLock { $0 }
        return String(format: "mem=%.0f;", footprintMB()) + String(format: "pages=%d;deferred=%d;pictures=%d;picMP=%.1f;picMs=%.0f;picHits=%d;picMisses=%d;"
                      + "tiles=%d;tileMP=%.1f;tileMs=%.0f;tilesSkipped=%d;previews=%d;previewMs=%.0f;previewLoads=%d;",
                      c.pagesShown, c.pagesDeferred, c.pictures, Double(c.picturePixels) / 1e6, c.pictureMs, c.pictureHits,
                      c.pictureMisses, c.tiles, Double(c.tilePixels) / 1e6, c.tileMs, c.tilesSkipped, c.previews, c.previewMs,
                      c.previewLoads) + sharp(c.sharpMs)
            + "kept=" + c.tileReasons.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ",") + ";"
    }

    /// `paperwork grid`: which whole points a tiled layer draws for fractional bounds. Puts tiled views of height
    /// 100 + f (f in `fractions`) in `window` for 2 s; each records the clip of the tile it drew. Read with `paperwork grid?`.
    static let fractions: [CGFloat] = [0.2, 0.41, 0.5, 0.51, 0.7, 0.9, 0.99, 0.9999]
    static let gridResult = Mutex([String]())
    @MainActor static func probeGrid(in window: UIView) {
        gridResult.withLock { $0 = [] }
        for (i, f) in fractions.enumerated() {
            let v = GridView(frame: CGRect(x: 10 + CGFloat(i) * 60, y: 200, width: 50, height: 100 + f))
            v.tiled.tag = f
            window.addSubview(v)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { v.removeFromSuperview() }
        }
    }
    private final class GridLayer: CATiledLayer, @unchecked Sendable {
        nonisolated(unsafe) var tag: CGFloat = 0
        override func draw(in ctx: CGContext) {
            let r = ctx.boundingBoxOfClipPath
            let line = String(format: "%.4f:%.2f", tag, r.maxY)
            PaperWork.gridResult.withLock { $0.append(line) }
            ctx.setFillColor(UIColor.white.cgColor); ctx.fill(r)
        }
    }
    private final class GridView: UIView {
        override class var layerClass: AnyClass { GridLayer.self }
        var tiled: GridLayer { layer as! GridLayer }
        override init(frame: CGRect) { super.init(frame: frame); tiled.tileSize = CGSize(width: 512, height: 512) }
        required init?(coder: NSCoder) { fatalError() }
    }

    private static func sharp(_ ms: [Double]) -> String {
        let s = ms.sorted()
        guard !s.isEmpty else { return "sharpN=0;" }
        func q(_ f: Double) -> Double { s[min(s.count - 1, Int(Double(s.count) * f))] }
        return String(format: "sharpN=%d;sharpP50=%.0f;sharpP90=%.0f;sharpMax=%.0f;", s.count, q(0.5), q(0.9), s.last!)
    }
}
#endif
