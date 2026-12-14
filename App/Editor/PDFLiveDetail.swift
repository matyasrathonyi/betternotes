import UIKit
import NibFormat
import NibRender

/// PDF text sharp during a pinch. Frame by frame a screen recording showed the text sharp 17 to 80 ms after every zoom came to rest:
/// the soft text was the pinch itself, where the page's old paper tiles (drawn for the zoom before, often the fit)
/// were stretched by up to 5x for the whole 200 to 450 ms gesture.
///
/// While a pinch (or Nib's snap or settle after it) zooms a PDF page in past a step, `PaperView` asks for a picture of
/// only the page's visible part at the live zoom (`Job`). It is drawn here, off the main thread, with the tiles' own
/// routine (`PDFExporter.drawPaper`), and shown over the stretched tiles when it lands. Never on the frame path: the main
/// thread only queues a job and sets the finished image; a picture that comes late simply is not shown (the stretched
/// tiles stay), and a newer job of the same page replaces one that has not started (cancellable, latest wins).
///
/// Bounded: one picture per page view, about the screen's size in pixels (the visible part only; at most
/// `maxPixels`), and every picture together at most `maxBytes`; a memory warning drops them all. The pictures go when
/// the fresh tiles after the bake cover the view, so nothing stays at rest.
///
/// An exception to the rule of no paper re-render during a pinch, for PDF paper only; template
/// paper keeps the old rule.
enum PDFLiveDetail {
    /// What to draw: the page's paper (as `PaperTiledLayer` draws it: page points times `scale`, y down) over `region`
    /// (the paper view's points), at `density` pixels per paper-view point.
    nonisolated struct Job: Sendable {
        let paper: Paper
        let size: Size
        let rotation: Int
        let assetRoot: URL?
        let scale: CGFloat
        let region: CGRect
        let density: CGFloat
    }

    /// A step: a new picture is asked for when the zoom needs this many times the density shown now.
    nonisolated static let step: CGFloat = 1.2
    /// Drawn this much ahead of the zoom while zooming in, so the next step comes later.
    nonisolated static let ahead: CGFloat = 1.15
    /// Largest picture: the 13 inch iPad's screen (2752 x 2064 px, 5.7 MP) and a little more. Past it the density drops.
    nonisolated static let maxPixels: CGFloat = 6_000_000
    /// Every live picture together (two visible pages, each with one on screen and one drawing).
    nonisolated static let maxBytes = 64 << 20

    /// `-NibPDFLiveOff YES` (every build, the field install too) or `probe pdflive old` (DEBUG): the old logic (the
    /// stretched tiles for the whole pinch), for paired runs on the iPad in one build. The `zoom` event says which ran
    /// (`pdfLiveOn`).
    static var isOff = UserDefaults.standard.bool(forKey: "NibPDFLiveOff")
    /// `-NibPDFLiveKeepAway YES` (every build): pages off screen or out of the window keep their pictures until a
    /// memory warning or a new page, the older behaviour (paired runs).
    static let keepsAway = UserDefaults.standard.bool(forKey: "NibPDFLiveKeepAway")
    #if DEBUG
    /// `-NibPDFLiveSlow <seconds>`: delays every picture, to see a late picture is never shown.
    nonisolated(unsafe) static var slow = UserDefaults.standard.double(forKey: "NibPDFLiveSlow")
    #endif

    /// Main thread: bytes of the pictures shown or being drawn.
    @MainActor private(set) static var bytes = 0
    @MainActor private static var observer: NSObjectProtocol?
    /// Main thread: every page view with a picture, to drop them all on a memory warning.
    @MainActor private static let holders = NSHashTable<PaperView>.weakObjects()

    /// Field `zoom` event: pictures asked for, drawn, shown, dropped (stale or late), the slowest draw, the most bytes.
    @MainActor static var stats = Stats()
    struct Stats {
        /// `evicted`: pictures of pages off screen or out of the window dropped to keep the budget for the pages shown.
        var asked = 0, drawn = 0, shown = 0, dropped = 0, skipped = 0, evicted = 0
        var slowestMs = 0.0, peakBytes = 0
    }

    nonisolated private static let queue = DispatchQueue(label: "nib.pdf.live", qos: .userInitiated)
    /// Jobs not started yet, one per page view (a newer one replaces it).
    private nonisolated(unsafe) static var waiting: [ObjectIdentifier: (Job, @Sendable (CGImage?, Double) -> Void)] = [:]
    nonisolated private static let lock = NSLock()

    /// Pixels a job draws.
    nonisolated static func pixels(_ job: Job) -> (w: Int, h: Int) {
        (Int((job.region.width * job.density).rounded(.up)), Int((job.region.height * job.density).rounded(.up)))
    }

    /// Queues `job` for `owner`, replacing its job that has not started. `done` runs on the main thread with the picture
    /// (nil when it could not be drawn) and the draw's ms. False when the byte budget has no room (nothing queued).
    @MainActor
    static func request(_ job: Job, for owner: PaperView, done: @escaping @MainActor @Sendable (CGImage?, Double) -> Void) -> Bool {
        let (w, h) = pixels(job)
        let cost = w * h * 4
        // Full: the pictures of pages not on screen go first (furthest first is the same as all of them: none shows).
        if bytes + cost > maxBytes, !keepsAway {
            for v in holders.allObjects where v !== owner && v.holdsLive && !v.isOnScreen {
                v.dropLive()
                stats.evicted += 1
            }
        }
        guard w > 0, h > 0, bytes + cost <= maxBytes else {
            stats.skipped += 1
            return false
        }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                                              object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { for v in holders.allObjects { v.dropLive() } }
            }
        }
        holders.add(owner)
        bytes += cost
        stats.asked += 1
        // Field log: live pictures asked for during an open or tab switch (none expected at rest).
        FieldPerf.add("liveAsked")
        stats.peakBytes = max(stats.peakBytes, bytes)
        let key = ObjectIdentifier(owner)
        let finish: @Sendable (CGImage?, Double) -> Void = { image, ms in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    bytes -= cost
                    if image != nil { stats.drawn += 1; stats.slowestMs = max(stats.slowestMs, ms) }
                    done(image, ms)
                }
            }
        }
        lock.lock()
        let replaced = waiting.updateValue((job, finish), forKey: key)
        lock.unlock()
        // The replaced job never starts: its bytes come back now.
        if let replaced { replaced.1(nil, 0) }
        queue.async {
            lock.lock()
            let next = waiting.removeValue(forKey: key)
            lock.unlock()
            guard let (job, finish) = next else { return }   // already taken by an earlier block
            let start = CACurrentMediaTime()
            let image = draw(job)
            finish(image, (CACurrentMediaTime() - start) * 1000)
        }
        return true
    }

    /// Bytes of a picture now shown (it holds them until dropped).
    @MainActor static func hold(_ cost: Int) {
        bytes += cost
        stats.peakBytes = max(stats.peakBytes, bytes)
    }

    @MainActor static func release(_ cost: Int) { bytes = max(0, bytes - cost) }

    /// The job's region of the page, as `PaperTiledLayer.draw(in:)` draws it: the paper view's points, y down, on a pixel
    /// grid starting at the region's top left. sRGB, 8 bits, premultiplied (the tiles' backing).
    nonisolated static func draw(_ job: Job) -> CGImage? {
        #if DEBUG
        if slow > 0 { Thread.sleep(forTimeInterval: slow) }
        #endif
        let (w, h) = pixels(job)
        guard w > 0, h > 0, job.scale > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: job.density, y: -job.density)
        ctx.translateBy(x: -job.region.minX, y: -job.region.minY)
        ctx.scaleBy(x: job.scale, y: job.scale)
        PDFExporter.drawPaper(job.paper, size: job.size, rotation: job.rotation, in: ctx, assetRoot: job.assetRoot)
        return ctx.makeImage()
    }
}
