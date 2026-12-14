#if NIB_INK
import UIKit
import QuartzCore

/// Low-resolution pictures of the whole window while the pages move. The frame ledger
/// sees only the engine's own frames; these show what the person saw: PencilKit, the paper, the chrome and
/// the ink together. While a pinch, scroll, snap or bake runs and for `linger` seconds after, one snapshot
/// every `interval` seconds goes to `Field/frames/window-<launch>/<media time>.jpg` (the field folder's
/// rolling cap applies). The last 10 s are copied into a Mark Ink Problem folder (`InkFieldMark`).
///
/// Off by default; `-inkWindowSnapshots YES` turns them on. Measured on the iPad: the
/// snapshots do hold the Metal ink, but one `drawHierarchy` costs about 24 ms of main thread (487 ms for 20),
/// three refreshes at 120 Hz, so at 10 Hz during a pinch they cost a quarter of the main thread. Cost per
/// gesture is in the field log's `snapshots` event.
@MainActor final class InkWindowSnapshots {
    static let shared: InkWindowSnapshots? = InkFrameLedger.isEnabled && enabled ? InkWindowSnapshots() : nil
    static let enabled: Bool = ProcessInfo.processInfo.arguments.contains("-inkWindowSnapshots")
        && UserDefaults.standard.bool(forKey: "inkWindowSnapshots")
    static let interval: TimeInterval = 0.1
    static let linger: TimeInterval = 0.5
    /// Pixels per point of a snapshot.
    static let pixelScale: CGFloat = 0.5

    private var timer: Timer?
    private var until: CFTimeInterval = 0
    private weak var window: UIWindow?
    private let writer = DispatchQueue(label: "com.matyasrathonyi.nib.ink.snapshots", qos: .utility)
    private let directory: URL?
    /// Snapshots written this launch, and their main-thread cost.
    private(set) var taken = 0
    private(set) var mainSeconds: Double = 0
    private var gestureTaken = 0
    private var gestureMain: Double = 0

    private init() {
        guard let frames = InkFieldStream.shared?.framesDirectory else { directory = nil; return }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let d = frames.appending(path: "window-\(f.string(from: Date()))", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        directory = d
    }

    /// The pages moved this transaction (`PageStackView`, gesture camera records).
    func pagesMoved(in window: UIWindow?) {
        guard let window, directory != nil else { return }
        self.window = window
        until = CACurrentMediaTime() + Self.linger
        guard timer == nil else { return }
        // No snapshot here (this runs in the pre-commit flush); the first one comes from
        // the timer, outside the commit.
        let t = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        guard CACurrentMediaTime() <= until else {
            timer?.invalidate()
            timer = nil
            InkFieldRecorder.event("snapshots", ["count": gestureTaken, "mainMs": (gestureMain * 1000 * 100).rounded() / 100,
                                                 "total": taken])
            gestureTaken = 0
            gestureMain = 0
            return
        }
        snap()
    }

    private func snap() {
        guard let window, let directory, window.bounds.width > 0 else { return }
        let start = CACurrentMediaTime()
        let format = UIGraphicsImageRendererFormat()
        format.scale = Self.pixelScale
        format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        let cost = CACurrentMediaTime() - start
        taken += 1
        gestureTaken += 1
        mainSeconds += cost
        gestureMain += cost
        let name = String(format: "%.3f.jpg", start)
        writer.async {
            guard let data = image.jpegData(compressionQuality: 0.7) else { return }
            try? data.write(to: directory.appending(path: name))
        }
    }

    /// Copies the snapshots of the last `seconds` into `into` (a Mark Ink Problem folder). Returns the count.
    func copyRecent(seconds: Double, into: URL) -> Int {
        guard let directory else { return 0 }
        let now = CACurrentMediaTime()
        var n = 0
        writer.sync {
            let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for u in items where u.pathExtension == "jpg" {
                guard let t = Double(u.deletingPathExtension().lastPathComponent), now - t <= seconds else { continue }
                if (try? FileManager.default.copyItem(at: u, to: into.appending(path: u.lastPathComponent))) != nil { n += 1 }
            }
        }
        return n
    }
}

/// More > Mark Ink Problem. Keeps the last 10 s: a `mark` event in the ledger (the chunk holding it
/// is closed at once and kept past the folder's cap), the drawable ring's frames, and the window snapshots,
/// in `Field/frames/<stamp>-mark/`.
@MainActor enum InkFieldMark {
    private(set) static var count = 0

    static func mark() {
        guard let stream = InkFieldStream.shared else { return }
        count += 1
        let now = CACurrentMediaTime()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let name = "\(f.string(from: Date()))-mark"
        let folder = stream.framesDirectory.appending(path: name, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ring = InkDrawableRing.shared?.dump(reason: "mark-ring") ?? ""
        let snaps = InkWindowSnapshots.shared?.copyRecent(seconds: 10, into: folder) ?? 0
        InkFieldRecorder.event("mark", ["at": now, "seconds": 10, "ring": ring, "window": "frames/" + name, "snapshots": snaps])
        var keep = ["frames/" + name]
        if !ring.isEmpty { keep.append(ring) }
        stream.keep(keep, closingChunk: true)
    }
}
#endif
