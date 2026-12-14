import UIKit

/// DEBUG: probe steps `film:<name>` and `filmstop` (`MacProbe`). Between them the key window is drawn once per display
/// frame as it is on screen (`drawHierarchy`, so animations in flight show), and each frame is written to
/// `<probe dir>/<name>/f<index>_<ms>.png`, ms from the `film:` step. For checking motion frame by frame where the
/// screen cannot be recorded. At most 6 s per film.
@MainActor
enum MacProbeFilm {
    #if DEBUG
    private static var link: CADisplayLink?
    private static var target: Ticker?
    private static var start: CFTimeInterval = 0
    private static var index = 0
    private static var folder: URL?
    private static let writer = DispatchQueue(label: "nib.probe.film", qos: .utility)
    private static let writes = DispatchGroup()

    private final class Ticker: NSObject {
        @objc func tick(_ link: CADisplayLink) { MacProbeFilm.frame() }
    }

    static func begin(_ name: String, in directory: URL) -> String {
        stopLink()
        let dir = directory.appending(path: name, directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        folder = dir
        index = 0
        start = CACurrentMediaTime()
        let t = Ticker()
        let l = CADisplayLink(target: t, selector: #selector(Ticker.tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        target = t
        frame()
        return "film \(name)"
    }

    static func end() async -> String {
        stopLink()
        let n = index
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in writes.notify(queue: .main) { c.resume() } }
        return "filmstop \(n) frames in \(folder?.lastPathComponent ?? "-")"
    }

    private static func stopLink() {
        link?.invalidate()
        link = nil
        target = nil
    }

    private static func frame() {
        let ms = Int(((CACurrentMediaTime() - start) * 1000).rounded())
        guard ms < 6000, let folder, let window = MacMenu.keyWindowScene()?.windows.first(where: { $0.isKeyWindow })
            ?? MacMenu.keyWindowScene()?.windows.first else { stopLink(); return }
        let format = UIGraphicsImageRendererFormat()
        format.scale = window.screen.scale
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        let url = folder.appending(path: String(format: "f%03d_%d.png", index, ms))
        index += 1
        writes.enter()
        writer.async {
            try? image.pngData()?.write(to: url)
            writes.leave()
        }
    }
    #endif
}
