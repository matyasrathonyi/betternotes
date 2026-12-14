import UIKit

/// DEBUG, `-NibTabSwitchProbe` (TabSwitchUITests): watches the screen during each tab switch. From the moment the tab
/// container replaces the editor until 1.8 s later (past the longest hold), every frame renders the window at 1/8 size and counts it as
/// blank when most of the page area shows the editor's bare surround colour (no page). The totals are the value of
/// a `debug.tabSwitch` element: `switches=..;frames=..;blank=..;holds=<ms,...>;blankAt=<switch@ms,...>`.
/// `-NibTabSwitchOld YES` brings back the old switch (no held picture), so a test can show the probe catches it.
@MainActor
final class TabSwitchProbe {
    static let shared: TabSwitchProbe? = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-NibTabSwitchProbe") ? TabSwitchProbe() : nil
        #else
        nil
        #endif
    }()

    /// The old switch: the new editor shows at once, with nothing held over it.
    static var oldLogic: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "NibTabSwitchOld")
        #else
        false
        #endif
    }

    private let element = UIView(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
    private weak var container: UIView?
    private var link: CADisplayLink?
    private var start: CFTimeInterval = 0
    private var switches = 0
    private var frames = 0
    private var blank = 0
    private var holds: [Int] = []
    /// Each blank frame as `<switch>@<ms after the swap>`.
    private var blankAt: [String] = []

    private init() {
        element.isUserInteractionEnabled = false
        element.isAccessibilityElement = true
        element.accessibilityIdentifier = "debug.tabSwitch"
        element.alpha = 0.02
        publish()
    }

    /// Keeps the element in the tab container, above the editor.
    func attach(to view: UIView) {
        container = view
        view.addSubview(element)
    }

    func keepOnTop() {
        container?.bringSubviewToFront(element)
    }

    /// The tab container is replacing the editor (a switch, a closed tab).
    func began() {
        switches += 1
        start = CACurrentMediaTime()
        keepOnTop()
        guard link == nil else { return publish() }
        let l = CADisplayLink(target: Ticker(self), selector: #selector(Ticker.tick))
        l.add(to: .main, forMode: .common)
        link = l
        publish()
    }

    func revealed(ready: Bool, held: CFTimeInterval) {
        holds.append(Int((held * 1000).rounded()) * (ready ? 1 : -1))
        publish()
    }

    fileprivate func tick() {
        guard CACurrentMediaTime() - start < 1.8 else {
            link?.invalidate()
            link = nil
            return publish()
        }
        guard let view = container, let window = view.window else { return }
        frames += 1
        if isBlank(window: window, area: view.convert(view.bounds, to: window)) {
            blank += 1
            blankAt.append("\(switches)@\(Int((CACurrentMediaTime() - start) * 1000))")
        }
        publish()
    }

    /// Most of the page area (the middle of the screen under the bars) is the editor's surround colour.
    private func isBlank(window: UIWindow, area: CGRect) -> Bool {
        let k: CGFloat = 8
        let w = Int((window.bounds.width / k).rounded()), h = Int((window.bounds.height / k).rounded())
        guard w > 0, h > 0 else { return false }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        pixels.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            UIGraphicsPushContext(ctx)
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            window.drawHierarchy(in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)), afterScreenUpdates: false)
            UIGraphicsPopContext()
        }
        let surround = EditorPalette.surround.resolvedColor(with: window.traitCollection)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        surround.getRed(&r, green: &g, blue: &b, alpha: &a)
        let s = [Int(r * 255), Int(g * 255), Int(b * 255)]
        // The page area: under the tab and tool rows and the pen bar, clear of the page's side margins.
        let x0 = Int((area.minX + area.width * 0.15) / k), x1 = Int((area.maxX - area.width * 0.15) / k)
        let y0 = Int((area.minY + area.height * 0.22) / k), y1 = Int((area.maxY - area.height * 0.1) / k)
        guard x1 > x0, y1 > y0 else { return false }
        var bare = 0, total = 0
        for y in max(0, y0)..<min(h, y1) {
            for x in max(0, x0)..<min(w, x1) {
                let i = (y * w + x) * 4
                total += 1
                if abs(Int(pixels[i]) - s[0]) <= 6, abs(Int(pixels[i + 1]) - s[1]) <= 6, abs(Int(pixels[i + 2]) - s[2]) <= 6 {
                    bare += 1
                }
            }
        }
        return total > 0 && Double(bare) / Double(total) > 0.6
    }

    private func publish() {
        let covers = container?.subviews.filter { $0.tag == TabSwitchMotion.heldTag }.count ?? 0
        element.accessibilityValue = "switches=\(switches);frames=\(frames);blank=\(blank);running=\(link == nil ? 0 : 1);covers=\(covers);holds="
            + holds.map(String.init).joined(separator: ",") + ";blankAt=" + blankAt.joined(separator: ",")
    }

    /// The display link's target, holding the probe weakly.
    private final class Ticker: NSObject {
        weak var probe: TabSwitchProbe?
        init(_ probe: TabSwitchProbe) { self.probe = probe }
        @MainActor @objc func tick() { probe?.tick() }
    }
}
