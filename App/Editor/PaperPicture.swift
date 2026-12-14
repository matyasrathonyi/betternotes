import UIKit
import NibFormat
import NibRender

/// Instant paper (before it, two new notebooks showed only the paper colour for
/// 3.75 s, because the paper's tiled layer got its first tile request that late while the main thread was free).
/// A page's paper no longer waits for tile requests: `PaperView` shows a picture of the whole page, drawn with the
/// tiles' own routine (`PDFExporter.drawPaper`) at the tiles' pixel scale, in the same transaction that shows the page.
/// The tiles draw on top as before; the picture goes once they cover the view. Same routine, same pixel grid (the
/// picture's pixels start at the view's origin, as tile 0's do), so nothing moves or changes when they take over
/// (0-difference screenshot check at the fit).
///
/// Paper without a file (blank, ruled, grid, dotted, templates, cover designs) draws in a few ms on the main thread
/// and is cached: most notebooks have one paper for every page, so the next page's picture costs nothing. PDF, image
/// and file cover paper draw on a background queue (their cost depends on the file) and show when ready, still without
/// waiting for Core Animation; until then the paper colour shows, as before.
@MainActor
enum PaperPicture {
    struct Key: Hashable, Sendable {
        let paper: Paper
        let size: Size
        let rotation: Int
        let assetRoot: URL?
        /// The stack's scale (view points per page point), the view's size in points (page size times it) and the
        /// pixels per point it is drawn at.
        let scale: CGFloat
        let points: CGSize
        let pixelScale: CGFloat

        nonisolated func hash(into h: inout Hasher) {
            h.combine(paper); h.combine(size); h.combine(rotation); h.combine(assetRoot); h.combine(scale)
            h.combine(points.width); h.combine(points.height); h.combine(pixelScale)
        }
    }

    /// Largest picture in pixels (36 MB). Past it the picture is drawn at a lower pixel scale: softer until the tiles
    /// land, never larger. The 11 inch iPad's landscape fit-width page is about 7.4 MP; its portrait fit 1.2 MP.
    nonisolated static let maxPixels: CGFloat = 9_000_000
    /// Pictures kept for the next page: count and bytes.
    static let cacheCount = 3
    static let cacheBytes = 72 << 20

    #if DEBUG
    /// `-NibPaperPictureOff YES`: the old logic (paper colour until the first tile), for paired runs in one build.
    static let isOff = UserDefaults.standard.bool(forKey: "NibPaperPictureOff")
    /// `-NibPaperPictureOnly YES`: no tiles at all, only the picture (0-difference screenshot check against tiles only).
    static let isOnly = UserDefaults.standard.bool(forKey: "NibPaperPictureOnly")
    #else
    static let isOff = false
    static let isOnly = false
    #endif

    private static var cache: [(key: Key, image: CGImage)] = []
    private static var pending: [Key: [(CGImage?) -> Void]] = [:]
    private static var observer: NSObjectProtocol?

    /// Paper whose picture needs a file (drawn off the main thread).
    nonisolated static func needsFile(_ paper: Paper) -> Bool {
        if paper.kind == .pdf || paper.kind == .image { return paper.asset != nil }
        if let cover = paper.coverValue, cover.kind == .pdf || cover.kind == .image { return cover.asset != nil }
        return false
    }

    /// The pixel scale for a view of `points` shown at `screenScale`: the screen's, lower only past `maxPixels`.
    nonisolated static func pixelScale(points: CGSize, screenScale: CGFloat) -> CGFloat {
        let area = points.width * points.height * screenScale * screenScale
        guard area > maxPixels, area > 0 else { return screenScale }
        return screenScale * (maxPixels / area).squareRoot()
    }

    /// The picture for `key`: at once from the cache or drawn now (paper without a file), else drawn off the main
    /// thread and handed to `done` later (nil: nothing to show).
    static func picture(_ key: Key, done: @escaping (CGImage?) -> Void) -> CGImage? {
        if let image = lookup(key) {
            #if DEBUG
            PaperWork.add { $0.pictureHits += 1 }
            #endif
            return image
        }
        #if DEBUG
        PaperWork.add { $0.pictureMisses += 1 }
        #endif
        if !needsFile(key.paper) {
            let image = draw(key)
            if let image { store(key, image) }
            return image
        }
        if pending[key] != nil {
            pending[key]?.append(done)
            return nil
        }
        pending[key] = [done]
        DispatchQueue.global(qos: .userInitiated).async {
            let image = draw(key)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let image { store(key, image) }
                    let waiting = pending.removeValue(forKey: key) ?? []
                    for w in waiting { w(image) }
                }
            }
        }
        return nil
    }

    /// The cached or kept picture for exactly `key`.
    private static func lookup(_ key: Key) -> CGImage? {
        if let i = cache.firstIndex(where: { $0.key == key }) {
            let hit = cache.remove(at: i)
            cache.append(hit)
            return hit.image
        }
        // A tab's page kept when the tab was left (`pin`): back in the cache too, so it stays while the page shows.
        if let hit = pins.last(where: { $0.key == key }) {
            store(key, hit.image)
            pinStats.hits += 1
            FieldPerf.add("tabPicture")
            return hit.image
        }
        return nil
    }

    /// Draws `key`'s picture off the main thread ahead of the page that will show it (the Add Page panel's template
    /// cards, add page speed), so that page's first frame takes it from the cache instead of drawing it on
    /// the main thread. Nothing when it is cached or already being drawn.
    static func warm(_ key: Key) {
        guard !isOff, pending[key] == nil, !cache.contains(where: { $0.key == key }), !pins.contains(where: { $0.key == key })
        else { return }
        pending[key] = []
        DispatchQueue.global(qos: .userInitiated).async {
            let image = draw(key)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let image { store(key, image) }
                    let waiting = pending.removeValue(forKey: key) ?? []
                    for w in waiting { w(image) }
                }
            }
        }
    }

    private static func store(_ key: Key, _ image: CGImage) {
        observe()
        cache.append((key, image))
        var bytes = cache.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height }
        while cache.count > cacheCount || (bytes > cacheBytes && cache.count > 1) {
            let gone = cache.removeFirst()
            bytes -= gone.image.bytesPerRow * gone.image.height
        }
    }

    private static var observers: [NSObjectProtocol] = []

    /// A memory warning drops every picture; the app going to the background drops the tab pictures.
    private static func observe() {
        guard observers.isEmpty else { return }
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                                                object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                cache.removeAll()
                dropPins()
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                                object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { dropPins() }
        })
    }

    // MARK: Tab pictures

    // Tab switch to a heavy PDF (measured on the iPad): Nib's switch had landed (cut or fade at about 220 ms), but the incoming PDF page showed bare paper
    // colour until its picture or tiles were drawn again, because the three-picture cache above had long given the
    // tab's page up to the other tab's pages. Now the pictures of the pages a notebook tab showed when it was left are
    // kept for that tab, so the switch back sets them in the editor's first pass: the paper is final at once, and the
    // switch cuts to the final page as soon as the ink is presented (`EditorTabsController.newPageReady`).
    //
    // Never stale: a picture is found only by its full key (the page's paper with its content-addressed asset and PDF
    // page, page size, rotation, the stack's scale, the view's size and the pixel scale). A page that changed paper, a
    // different page, zoom or size simply misses and draws as before. Scroll does not matter (the picture is the whole
    // page). Only paper is in it: ink stays on Nib Ink's own layer.
    //
    // Bounded: only paper that needs a file (PDF, image), only pictures at the screen's pixel scale (a softer one would
    // not let the switch cut anyway), the last `pinTabs` tabs left and `pinBytes` together. Images are shared with the
    // cache above, not copied. Dropped on a memory warning, when the app goes to the background, when the tab closes,
    // and replaced each time the tab is left.

    /// Tabs whose pictures are kept, and the bytes of every kept picture together (each image counted once).
    static let pinTabs = 4
    static let pinBytes = 64 << 20
    /// `-NibTabPicturesOff YES` (every build, the field install too): nothing is kept per tab (the switch back draws the
    /// page's picture again, as before), for paired runs on the iPad in one build.
    static let pinsOff = UserDefaults.standard.bool(forKey: "NibTabPicturesOff")

    /// DEBUG `tabpics check` runs with the switches above ignored.
    private static var selfChecking = false

    private struct Pin {
        let owner: String
        let key: Key
        let image: CGImage
    }
    /// Oldest tab first; one tab's pins are always together.
    private static var pins: [Pin] = []
    /// Keys a tab wants kept whose pictures were still being drawn when it was left.
    private static var wanted: [String: [Key]] = [:]
    /// Test hook `probe tabpics?`: pins made, switches that found one.
    static var pinStats = (pinned: 0, hits: 0)

    /// The tab `owner` was left showing the pages with `keys`: their pictures are kept for it (replacing what it had).
    /// A picture still being drawn is kept when it lands; one neither cached nor drawing is drawn now, at a lower
    /// priority than the next tab's tiles.
    static func pin(_ keys: [Key], for owner: String) {
        guard selfChecking || (!pinsOff && !isOff) else { return }
        observe()
        let before = pins.filter { $0.owner == owner }
        pins.removeAll { $0.owner == owner }
        wanted[owner] = nil
        var missing: [Key] = []
        for key in keys where needsFile(key.paper) {
            let image = cache.last(where: { $0.key == key })?.image ?? before.first(where: { $0.key == key })?.image
                ?? pins.last(where: { $0.key == key })?.image
            if let image {
                pins.append(Pin(owner: owner, key: key, image: image))
            } else {
                missing.append(key)
            }
        }
        pinStats.pinned += keys.count - missing.count
        trimPins()
        guard !missing.isEmpty else { return }
        wanted[owner] = missing
        for key in missing {
            let landed: (CGImage?) -> Void = { image in
                guard let image, wanted[owner]?.contains(key) == true else { return }
                wanted[owner]?.removeAll { $0 == key }
                // Together with the tab's other pins (one tab's pins stay next to each other).
                let at = (pins.lastIndex { $0.owner == owner }).map { $0 + 1 } ?? pins.count
                pins.insert(Pin(owner: owner, key: key, image: image), at: at)
                pinStats.pinned += 1
                trimPins()
            }
            if pending[key] != nil {
                pending[key]?.append(landed)
                continue
            }
            pending[key] = [landed]
            DispatchQueue.global(qos: .utility).async {
                let image = draw(key)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if let image { store(key, image) }
                        let waiting = pending.removeValue(forKey: key) ?? []
                        for w in waiting { w(image) }
                    }
                }
            }
        }
    }

    /// Tab `owner` closed (or will never come back): its pictures go.
    static func unpin(_ owner: String) {
        pins.removeAll { $0.owner == owner }
        wanted[owner] = nil
    }

    static func dropPins() {
        pins.removeAll()
        wanted.removeAll()
    }

    /// Bytes of the kept pictures, each image once.
    static var pinnedBytes: Int {
        var seen = Set<ObjectIdentifier>()
        var bytes = 0
        for p in pins where seen.insert(ObjectIdentifier(p.image)).inserted { bytes += p.image.bytesPerRow * p.image.height }
        return bytes
    }

    /// Debug summary: tabs, pictures, MB, pins made, pin hits.
    static var pinSummary: String {
        String(format: "tabs=%d;pics=%d;mb=%.1f;pinned=%d;hits=%d", Set(pins.map(\.owner)).count, pins.count,
               Double(pinnedBytes) / 1_048_576, pinStats.pinned, pinStats.hits)
    }

    #if DEBUG
    /// `paperwork`: pictures in the cache and their MB.
    static var debugCacheSummary: String {
        String(format: "%d/%.1fMB", cache.count, Double(cache.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height }) / 1_048_576)
    }

    /// Test hook command `tabpics check` (TabPicturesUITests): the stale-content and budget rules on the real store, with
    /// small fake pictures; the store is put back as it was afterwards. "ok" or the failed checks, separated by ";".
    static func debugSelfCheck() -> String {
        let savedPins = pins, savedWanted = wanted, savedCache = cache, savedStats = pinStats
        selfChecking = true
        defer { pins = savedPins; wanted = savedWanted; cache = savedCache; pinStats = savedStats; selfChecking = false }
        pins = []; wanted = [:]; cache = []
        var failed: [String] = []
        func check(_ ok: Bool, _ name: String) { if !ok { failed.append(name) } }
        func image(_ w: Int, _ h: Int) -> CGImage {
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            return ctx.makeImage()!
        }
        let root = URL(filePath: "/tmp/nib-selfcheck.nibnote")
        func key(page: Int = 0, asset: String = "a.pdf", scale: CGFloat = 1.5, w: CGFloat = 893, rotation: Int = 0,
                 px: CGFloat = 2, root r: URL? = nil) -> Key {
            Key(paper: .pdf(asset: asset, pageIndex: page), size: Size(w: 595, h: 842), rotation: rotation, assetRoot: r ?? root,
                scale: scale, points: CGSize(width: w, height: w * 842 / 595), pixelScale: px)
        }
        let k = key()
        store(k, image(8, 8))
        pin([k], for: "t1")
        cache.removeAll()   // the cache gave it up: only the pin has it now
        check(lookup(k) != nil, "exact key found after the cache dropped it")
        cache.removeAll()
        // A different page, PDF, zoom, size, rotation, package or pixel scale never gets this picture.
        let others: [(String, Key)] = [("page turned", key(page: 1)), ("other file", key(asset: "b.pdf")),
                                       ("zoom changed", key(scale: 2)), ("size changed", key(w: 900)),
                                       ("rotated", key(rotation: 90)), ("other package", key(root: URL(filePath: "/tmp/x.nibnote"))),
                                       ("softer picture", key(px: 1.5))]
        for (name, o) in others { check(lookup(o) == nil, "\(name) missed") }
        // Template paper is cheap to draw again and is never kept.
        let template = Key(paper: .blank, size: Size(w: 595, h: 842), rotation: 0, assetRoot: nil, scale: 1, points: CGSize(width: 595, height: 842), pixelScale: 2)
        pin([template], for: "t9")
        check(!pins.contains { $0.owner == "t9" }, "template paper not kept")
        // Leaving again replaces the tab's pictures; closing it drops them.
        let k2 = key(page: 5)
        store(k2, image(8, 8))
        pin([k2], for: "t1")
        check(pins.filter { $0.owner == "t1" }.map(\.key) == [k2], "pins replaced when left again")
        unpin("t1")
        check(pins.isEmpty, "closed tab dropped")
        // At most `pinTabs` tabs, the oldest goes first.
        for t in 0...pinTabs {
            let kt = key(page: 10 + t)
            store(kt, image(8, 8))
            pin([kt], for: "tab\(t)")
        }
        check(Set(pins.map(\.owner)).count == pinTabs && !pins.contains { $0.owner == "tab0" }, "at most \(pinTabs) tabs, oldest dropped")
        // At most `pinBytes`: two tabs of 40 MB each keep only the newer.
        pins = []
        let big1 = key(page: 30), big2 = key(page: 31)
        store(big1, image(3200, 3277)); pin([big1], for: "b1")
        store(big2, image(3200, 3277)); pin([big2], for: "b2")
        check(pins.map(\.owner) == ["b2"] && pinnedBytes <= pinBytes, "byte budget keeps the newer tab")
        // Memory warning and background drop everything.
        dropPins()
        check(pins.isEmpty, "drop")
        return failed.isEmpty ? "ok" : failed.joined(separator: ";")
    }
    #endif

    /// Oldest tabs go first until at most `pinTabs` tabs and `pinBytes` are kept; a single tab over the budget keeps only
    /// the pictures that fit, first ones first (its current page is first).
    private static func trimPins() {
        var owners: [String] = []
        for p in pins where !owners.contains(p.owner) { owners.append(p.owner) }
        while owners.count > pinTabs || (owners.count > 1 && pinnedBytes > pinBytes) {
            let gone = owners.removeFirst()
            pins.removeAll { $0.owner == gone }
        }
        while pinnedBytes > pinBytes, !pins.isEmpty { pins.removeLast() }
    }

    /// The picture's size in pixels. By default whole points of the view at the pixel scale, as before. With
    /// `-NibPaperPictureStandsIn YES`, at a whole pixel scale, what the tiled layer draws of the view: whole device
    /// pixels of the bounds, rounded down, stretched over the bounds (iPad simulator at 2x, `paperwork grid`:
    /// 100.2 pt tall gave tiles for 100 pt, 100.5 to 100.9999 gave 100.5). Whole points left a page 1009.9999 pt tall
    /// 2018 px against the tiles' 2019, so the picture differed from the tiles over most of the page.
    /// Default only once proven at 3x and for fractional widths.
    nonisolated static func pixelSize(_ key: Key) -> (Int, Int) {
        let s = key.pixelScale
        if PaperView.pictureStandsIn, s >= 1, s == s.rounded() {
            // No tolerance: the tiled layer floors exactly. The fit's page here is 2019.9999 px tall and its tiles cover
            // 2019; a picture floored with a 1e-4 px tolerance was 2020 px and differed over a third of the page (job 4).
            return (Int((key.points.width * s).rounded(.down)), Int((key.points.height * s).rounded(.down)))
        }
        return (Int((key.points.width.rounded(.down) * s).rounded()), Int((key.points.height.rounded(.down) * s).rounded()))
    }

    /// The paper's file opens (the PDF or image the paper or its cover draws from).
    nonisolated static func assetOpens(_ paper: Paper, root: URL?) -> Bool {
        guard let root else { return false }
        let isPDF: Bool, asset: String?
        if paper.kind == .pdf || paper.kind == .image { isPDF = paper.kind == .pdf; asset = paper.asset }
        else if let c = paper.coverValue, c.kind == .pdf || c.kind == .image { isPDF = c.kind == .pdf; asset = c.asset }
        else { return false }
        guard let asset else { return false }
        let url = root.appending(path: asset)
        return isPDF ? PDFAssetCache.shared.document(at: url) != nil : ImageAssetCache.shared.image(at: url) != nil
    }

    /// The page's paper as the tiles draw it: `drawPaper` in page points, y down, scaled by the stack's scale, on the
    /// tiled layer's pixel grid. That grid starts at the view's top left, and the tiled layer draws only whole device
    /// pixels of fractional bounds, rounded down (`pixelSize`): a view 1009.41 pt tall at 2x gets tiles for 1009 pt
    /// (2018 px), which Core Animation stretches over the 1009.41 pt (simulator, `-NibPaperGeoLog`: the last
    /// tile row's context was 241 pt for 241.41). A picture drawn over the full fractional height differed on every
    /// horizontal ruling, so this one covers the tiles' grid too (by default whole points, see `pixelSize`) and its view
    /// stretches it over the bounds the same way (`frame` = the view's bounds). sRGB, 8 bits, premultiplied: the tiled
    /// layer's default backing.
    nonisolated static func draw(_ key: Key) -> CGImage? {
        #if DEBUG
        let traceStart = CACurrentMediaTime()
        defer { OpenTrace.add(String(format: "pic %.4f %.4f %u", traceStart, CACurrentMediaTime(), pthread_mach_thread_np(pthread_self()))) }
        #endif
        let (w, h) = pixelSize(key)
        // With the picture standing in for the tiles, a file that cannot be opened (not downloaded yet, damaged) gives
        // no picture, so the tiles draw instead and pick the file up when it can be read.
        if PaperView.pictureStandsIn, needsFile(key.paper), !assetOpens(key.paper, root: key.assetRoot) { return nil }
        #if DEBUG
        let cpu0 = PaperWork.threadMs()
        defer { let ms = PaperWork.threadMs() - cpu0; PaperWork.add { $0.pictures += 1; $0.picturePixels += w * h; $0.pictureMs += ms } }
        #endif
        guard w > 0, h > 0, key.size.w > 0, key.size.h > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Bitmap contexts are y up: page y 0 at the bitmap's top row.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: key.pixelScale, y: -key.pixelScale)
        // As `PaperTiledLayer.draw(in:)`: the stack's scale, then the paper in page points.
        ctx.scaleBy(x: key.scale, y: key.scale)
        PDFExporter.drawPaper(key.paper, size: key.size, rotation: key.rotation, in: ctx, assetRoot: key.assetRoot)
        return ctx.makeImage()
    }
}

/// Field log (fresh-page wait, part B): what the paper's tiled layer was in when it was made and when its first tile
/// came, and what happened between, so the next slow open says why Core Animation asked late. Main thread only; a few
/// stores per page shown, never on the pen or frame path (touch and hover notes are one append per change).
@MainActor
enum PaperTrail {
    /// Recent events: short name and `CACurrentMediaTime`. Capped; read at the first tile of a fresh tiled layer.
    private static var events: [(name: String, at: CFTimeInterval)] = []
    /// Canvas touches began and not yet ended (a canvas removed mid-touch leaves one here: a stale "pen down").
    private(set) static var touchesDown = 0
    private(set) static var hoverNear = false

    private static var observers: [NSObjectProtocol] = []

    static func note(_ name: String) {
        if observers.isEmpty { observeApp() }
        events.append((name, CACurrentMediaTime()))
        if events.count > 24 { events.removeFirst(events.count - 24) }
    }

    /// App state changes: a layer tree is not displayed while the app is inactive or in the background.
    private static func observeApp() {
        let names: [(Notification.Name, String)] = [(UIApplication.didBecomeActiveNotification, "active"),
                                                    (UIApplication.willResignActiveNotification, "resign"),
                                                    (UIApplication.didEnterBackgroundNotification, "bg"),
                                                    (UIApplication.willEnterForegroundNotification, "fg")]
        for (n, label) in names {
            observers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { note(label) }
            })
        }
    }

    static func touch(_ down: Bool) {
        touchesDown = max(0, touchesDown + (down ? 1 : -1))
        note(down ? "touch+" : "touch-")
    }

    static func hover(_ near: Bool) {
        guard near != hoverNear else { return }
        hoverNear = near
        note(near ? "hover+" : "hover-")
    }

    /// Events from `from` to `to` as "name@ms" (ms since `from`), the last `limit`, plus the one just before `from`.
    static func between(_ from: CFTimeInterval, _ to: CFTimeInterval, limit: Int = 8) -> String {
        let inside = events.filter { $0.at >= from && $0.at <= to }.suffix(limit)
        var parts = inside.map { String(format: "%@@%.0f", $0.name, ($0.at - from) * 1000) }
        if let before = events.last(where: { $0.at < from }) {
            parts.insert(String(format: "%@@%.0f", before.name, (before.at - from) * 1000), at: 0)
        }
        return parts.isEmpty ? "-" : parts.joined(separator: ",")
    }

    /// The view's display state, compact: in a window, bounds and contents scale, the product of the layer clock speeds
    /// up to the window (the cover's 2x clock shows here), clock offsets, hidden or transparent ancestors, running
    /// animations on the way up, the app's state, canvas touches down and Pencil hover.
    static func state(of view: UIView) -> String {
        var speed: Float = 1
        var offset = false
        var hidden = false
        var clear = false
        var animations = 0
        var layer: CALayer? = view.layer
        while let l = layer {
            speed *= l.speed
            if l.timeOffset != 0 || l.beginTime != 0 { offset = true }
            if l.isHidden { hidden = true }
            if l.opacity < 0.01 { clear = true }
            animations += l.animationKeys()?.count ?? 0
            layer = l.superlayer
        }
        let app: String
        switch UIApplication.shared.applicationState {
        case .active: app = "a"
        case .inactive: app = "i"
        case .background: app = "b"
        @unknown default: app = "?"
        }
        return String(format: "win %d, %.0fx%.0f@%.1f, speed %.2f%@%@%@, anim %d, app %@, down %d, hover %d",
                      view.window == nil ? 0 : 1, view.bounds.width, view.bounds.height, view.layer.contentsScale,
                      speed, offset ? " offset" : "", hidden ? " hidden" : "", clear ? " clear" : "", animations, app,
                      touchesDown, hoverNear ? 1 : 0)
    }
}
