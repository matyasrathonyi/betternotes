import UIKit
import ImageIO
import UniformTypeIdentifiers
import NibFormat
import NibPerf
import NibRender

/// Low-resolution paper previews for PDF and image pages (scrolling quickly through a long imported PDF
/// showed white pages).
///
/// Why: the imported PDFs measured are scans. One page drawn at the fit takes 314 / 978 ms (p50 / p90) on the Mac, up
/// to 6.6 s, and even a 208 px drawing takes 75 to 125 ms at p50, because the page's whole scan image is decoded either
/// way. No drawing made when the page comes on screen can show in a frame or two. So
/// every PDF or image page gets a small picture (`pixelWidth` wide, paper only, the tiles' own routine), drawn once
/// in the background from the current page outward and kept as a JPEG in the app's caches folder; the pages around
/// the current one are kept decoded in memory, so a page coming on screen shows its preview in the same frame. The
/// sharp picture and the tiles draw over it as before.
///
/// `-NibScrollPreviewOff YES` (every build): no previews and no deferral during fast scrolls (the old behaviour).
@MainActor
enum PagePreview {
    struct Key: Hashable, Sendable {
        let file: String
        let paper: Paper
        let size: Size
        let assetRoot: URL

        /// The file name says which picture it is; hashing only it keeps the per-page sets cheap.
        func hash(into h: inout Hasher) { h.combine(file) }
    }

    static let isOff = UserDefaults.standard.bool(forKey: "NibScrollPreviewOff")
    /// Preview width in pixels: a sixth of the 11 inch iPad's landscape fit, soft but readable as the page, and decoded
    /// in a few ms.
    nonisolated static let pixelWidth = 400
    /// Previews kept decoded around the current page, most of them ahead of the scroll (about 0.9 MB each for A4).
    static let memoryCount = 48

    /// The preview key of a page's paper: PDF and image paper from a file, unturned (others draw fast enough).
    static func key(paper: Paper, size: Size, rotation: Int, assetRoot: URL?) -> Key? {
        guard !isOff, let root = assetRoot, PageRotation.normalized(rotation) == 0, paper.kind == .pdf || paper.kind == .image,
              let asset = paper.asset, size.w > 0, size.h > 0 else { return nil }
        let name = (asset as NSString).lastPathComponent
        // The paper colour shows around a PDF page that does not fill it: part of the name (FNV-1a, stable across launches).
        var colour: UInt32 = 2166136261
        for b in String(describing: paper.rgba).utf8 { colour = (colour ^ UInt32(b)) &* 16777619 }
        let file = "\(name)-p\(paper.pageIndex ?? 0)-\(paper.box ?? "crop")-\(Size.wholePoints(size.w))x\(Size.wholePoints(size.h))-c\(String(colour, radix: 16))-w\(pixelWidth).jpg"
        return Key(file: file, paper: paper, size: size, assetRoot: root)
    }

    // MARK: Memory

    private static var memory: [Key: CGImage] = [:]
    private static var recent: [Key] = []
    private static var waiting: [Key: [(CGImage) -> Void]] = [:]
    private static var observer: NSObjectProtocol?

    /// The decoded preview, if it is in memory now.
    static func image(_ key: Key) -> CGImage? {
        guard let image = memory[key] else { return nil }
        if let i = recent.firstIndex(of: key) { recent.remove(at: i) }
        recent.append(key)
        return image
    }

    /// Whether the preview is in memory (no reordering; the blank watch's reasons).
    static func has(_ key: Key) -> Bool { memory[key] != nil }
    static func isDecoding(_ key: Key) -> Bool { decoding.contains(key) }
    static func isDrawing(_ key: Key) -> Bool { drawing.contains(key) }

    /// `done` gets the preview when it is in memory (from the work below); nothing if it never is.
    static func whenReady(_ key: Key, _ done: @escaping (CGImage) -> Void) {
        if let image = memory[key] { return done(image) }
        waiting[key, default: []].append(done)
    }

    private static func keep(_ key: Key, _ image: CGImage) {
        observe()
        memory[key] = image
        if let i = recent.firstIndex(of: key) { recent.remove(at: i) }
        recent.append(key)
        while recent.count > memoryCount {
            let gone = recent.removeFirst()
            memory[gone] = nil
        }
        for w in waiting.removeValue(forKey: key) ?? [] { w(image) }
    }

    private static func observe() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                                          object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                memory.removeAll()
                recent.removeAll()
            }
        }
    }

    // MARK: Work

    /// Previews to decode into memory (pages near the current one, ahead of the scroll first) and to draw on disk
    /// (every page of the notebook, nearest first). Both lists are replaced by each `focus`, so work for pages the
    /// scroll left is dropped before it starts (work already running finishes).
    private static var toLoad: [Key] = []
    private static var toDraw: [Key] = []
    /// Keys whose decoded preview is wanted now (the load list plus urgent pages): a drawn preview of one is kept at once.
    private static var wanted: Set<Key> = []
    private static var loading = 0
    /// Decoding a preview takes a few ms; two at a time keep ahead of a fast fling (about 20 pages a second).
    static let loaders = 2
    /// Previews decoded on the main thread for pages on screen, per run loop turn (`urgent`).
    static let syncPerTurn = 2
    private static var syncThisTurn = 0
    private static var drawing: Set<Key> = []
    /// Files known to exist, and known to be missing (no file check per item on later passes).
    private static var onDisk: Set<String> = []
    private static var missing: Set<String> = []
    /// Drawing previews of scanned pages costs 75 to 180 ms each (the scan is decoded whole): three at a time, at low
    /// priority, so a 341-page notebook has all its previews a few seconds after it opens.
    static let drawers = 3
    private nonisolated static let loader = DispatchQueue(label: "nib.pagePreview.load", qos: .userInitiated, attributes: .concurrent)
    private static var decoding: Set<Key> = []
    private nonisolated static let drawQueue = DispatchQueue(label: "nib.pagePreview.draw", qos: .utility, attributes: .concurrent)

    /// The pages of the open notebook in preview order (`PreviewOrder`, ahead of the scroll first): the first
    /// `memoryCount` are kept decoded, all are drawn on disk if missing.
    static func focus(_ keys: [Key]) {
        guard !isOff else { return }
        let near = keys.prefix(memoryCount)
        wanted = Set(near)
        waiting = waiting.filter { wanted.contains($0.key) }
        toLoad = near.filter { memory[$0] == nil && !missing.contains($0.file) }
        toDraw = keys.filter { !onDisk.contains($0.file) && !drawing.contains($0) }
        pump()
    }

    /// A page on screen without its preview in memory: decoded now when it may be on disk (a 400 px JPEG
    /// takes about 2 ms; at most `syncPerTurn` per main run loop turn), else first in both lines.
    static func urgent(_ key: Key) {
        guard !isOff, memory[key] == nil else { return }
        if !missing.contains(key.file), !drawing.contains(key), syncThisTurn < syncPerTurn {
            if syncThisTurn == 0 { DispatchQueue.main.async { MainActor.assumeIsolated { syncThisTurn = 0 } } }
            syncThisTurn += 1
            if let image = load(key, in: folder) {
                onDisk.insert(key.file)
                wanted.insert(key)
                keep(key, image)
                return
            }
            missing.insert(key.file)
        }
        wanted.insert(key)
        toLoad.removeAll { $0 == key }
        toDraw.removeAll { $0 == key }
        if !missing.contains(key.file) { toLoad.insert(key, at: 0) }
        if !onDisk.contains(key.file), !drawing.contains(key) { toDraw.insert(key, at: 0) }
        pump()
    }

    private static func pump() {
        let dir = folder
        // Decode from disk (a few ms each).
        while loading < loaders, let i = toLoad.firstIndex(where: { memory[$0] == nil && !decoding.contains($0) }) {
            let key = toLoad[i]
            toLoad.removeSubrange(0...i)
            loading += 1
            decoding.insert(key)
            loader.async {
                let image = load(key, in: dir)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        loading -= 1
                        decoding.remove(key)
                        if let image {
                            onDisk.insert(key.file)
                            if wanted.contains(key) { keep(key, image) }
                        } else {
                            missing.insert(key.file)
                        }
                        pump()
                    }
                }
            }
        }
        // Draw what is not on disk yet, a few at a time.
        while drawing.count < drawers, let key = toDraw.first {
            toDraw.removeFirst()
            if onDisk.contains(key.file) || drawing.contains(where: { $0.file == key.file }) { continue }
            drawing.insert(key)
            drawQueue.async {
                let image = draw(key, in: dir)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        drawing.remove(key)
                        onDisk.insert(key.file)
                        missing.remove(key.file)
                        if let image, wanted.contains(key), memory[key] == nil { keep(key, image) }
                        pump()
                    }
                }
            }
        }
    }

    private static let folder: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appending(path: "NibPagePreview", directoryHint: .isDirectory)
        #if DEBUG
        // `-NibPagePreviewClear YES`: start without any stored preview (the first scroll after an import).
        if UserDefaults.standard.bool(forKey: "NibPagePreviewClear") { try? FileManager.default.removeItem(at: dir) }
        #endif
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// The preview from disk, decoded now (off the main thread); nil when it is not there.
    private nonisolated static func load(_ key: Key, in dir: URL) -> CGImage? {
        let url = dir.appending(path: key.file)
        let opts = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        #if DEBUG
        PaperWork.add { $0.previewLoads += 1 }
        #endif
        return CGImageSourceCreateImageAtIndex(src, 0, opts)
    }

    /// Draws the preview with the tiles' own paper routine and writes it (an existing file is read instead).
    private nonisolated static func draw(_ key: Key, in dir: URL) -> CGImage? {
        let url = dir.appending(path: key.file)
        if FileManager.default.fileExists(atPath: url.path) { return load(key, in: dir) }
        let t = CACurrentMediaTime()
        #if DEBUG
        let cpu0 = PaperWork.threadMs()
        defer { let ms = PaperWork.threadMs() - cpu0; PaperWork.add { $0.previews += 1; $0.previewMs += ms } }
        #endif
        guard let image = PaperRenderer.makeImage(key.paper, pageSize: key.size, pixelWidth: pixelWidth,
                                                  minimumLineWidth: 0.6, assetRoot: key.assetRoot) else { return nil }
        let drawMs = (CACurrentMediaTime() - t) * 1000
        // Written beside and moved into place: a reader never sees half a file.
        let temp = dir.appending(path: ".\(UUID().uuidString).tmp")
        if let dest = CGImageDestinationCreateWithURL(temp as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
            if CGImageDestinationFinalize(dest), rename(temp.path, url.path) == 0 {} else { try? FileManager.default.removeItem(at: temp) }
        }
        DispatchQueue.main.async { MainActor.assumeIsolated { stats.made += 1; stats.drawMs.append(drawMs) } }
        return image
    }

    // MARK: Test hook

    private static var stats = (made: 0, drawMs: [Double]())

    /// `previews?`: previews drawn this launch, their median draw time, kept in memory, queued.
    static var summary: String {
        let s = stats.drawMs.sorted()
        let p50 = s.isEmpty ? 0 : s[s.count / 2]
        return String(format: "made=%d;drawP50=%.0f;memory=%d;toDraw=%d;onDisk=%d;off=%@", stats.made, p50, memory.count,
                      toDraw.count, onDisk.count, isOff ? "yes" : "no")
    }
}
