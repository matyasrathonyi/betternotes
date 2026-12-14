#if DEBUG
import UIKit

/// The pages sidebar's motion, frame by frame.
/// - `debug.cmd sidebarflip <ms>`: the sidebar toggled, and toggled back `<ms>` into the first toggle (0: once only).
/// - `debug.cmd sidebarwatch`: only watches for the next 4 s (a UI test then taps the sidebar button twice quickly,
///   a real second tap in the middle of the slide).
/// `sidebarflip?` reads what showed: `steps=<sidebar>,<page>` the largest move from one frame to the next (pt per
/// 60 Hz frame, so a dropped frame does not count as a jump) of the
/// sidebar's left edge and the page's centre (a jump shows as a step far above a plain toggle's), `toggles=<n>,<ms>`
/// how many times it turned and the time between the first two, `end=<shown>,<sidebar tx>,<page tx>` how it settled,
/// `frames=<n>`.
@MainActor
enum SidebarFlipProbe {
    private(set) static var result = "not run"

    static func start(_ editor: EditorViewController, secondTapAfter ms: Double, toggles: Bool = true) -> String {
        result = "running"
        var sidebarX: [CGFloat] = [], pageX: [CGFloat] = [], times: [CFTimeInterval] = []
        var turns: [CFTimeInterval] = []
        // The current page inside the stack (model values, so a relayout inside the stack shows), per frame.
        var inner: [String] = []
        let pageID = editor.session.flatMap { s in s.pages.indices.contains(editor.stack.currentIndex) ? s.pages[editor.stack.currentIndex].id : nil }
        func innerFrame() -> String {
            guard let pageID, let slot = editor.stack.slot(for: pageID) else { return "-" }
            let f = slot.convert(slot.bounds, to: editor.stack)
            let t = editor.stack.layer.presentation()?.affineTransform() ?? editor.stack.transform
            return String(format: "%.0f/%.0f/%.0f@%.3f,%.0f,%.0f", f.minX, f.minY, f.width, t.a, t.tx, t.ty)
        }
        inner.append(innerFrame())
        var shown = editor.isSidebarShown
        let link = FrameSampler {
            times.append(CACurrentMediaTime())
            sidebarX.append(editor.sidebar.layer.presentation()?.frame.minX ?? editor.sidebar.frame.minX)
            pageX.append(editor.stack.layer.presentation()?.frame.midX ?? editor.stack.frame.midX)
            if inner.count < 8 { inner.append(innerFrame()) }
            if editor.isSidebarShown != shown {
                shown = editor.isSidebarShown
                turns.append(CACurrentMediaTime())
            }
        }
        if toggles {
            // Counted here (a loaded simulator can skip frames across both toggles); the sampler counts only a tap's.
            func toggle() {
                editor.toggleSidebar()
                shown = editor.isSidebarShown
                turns.append(CACurrentMediaTime())
            }
            toggle()
            if ms > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000) { toggle() } }
        }
        let watch = toggles ? ms / 1000 + 0.7 : 4
        DispatchQueue.main.asyncAfter(deadline: .now() + watch) {
            link.stop()
            // Per 60 Hz frame: a frame the loaded simulator dropped doubles a raw step without any jump.
            func maxStep(_ xs: [CGFloat], _ times: [CFTimeInterval]) -> CGFloat {
                var m: CGFloat = 0
                for i in xs.indices.dropFirst() {
                    let dt = max(times[i] - times[i - 1], 1.0 / 120)
                    m = max(m, abs(xs[i] - xs[i - 1]) / CGFloat(dt * 60))
                }
                return m
            }
            let gap = turns.count > 1 ? (turns[1] - turns[0]) * 1000 : 0
            result = String(format: "steps=%.1f,%.1f;toggles=%d,%.0f;end=%d,%.1f,%.1f;frames=%d", maxStep(sidebarX, times),
                            maxStep(pageX, times), turns.count, gap, editor.isSidebarShown ? 1 : 0,
                            editor.sidebar.transform.tx, editor.stack.transform.tx, sidebarX.count)
                + ";inner=" + inner.joined(separator: " ")
        }
        return "started"
    }

    private final class FrameSampler: NSObject {
        private var link: CADisplayLink?
        private let tick: () -> Void

        init(_ tick: @escaping () -> Void) {
            self.tick = tick
            super.init()
            let l = CADisplayLink(target: self, selector: #selector(step))
            l.add(to: .main, forMode: .common)
            link = l
        }

        @objc private func step() { tick() }

        func stop() {
            link?.invalidate()
            link = nil
        }
    }
}
#endif
