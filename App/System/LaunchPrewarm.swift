import UIKit
import NibFormat
import NibEditing
import NibInkFile

/// Launch idle prewarm: the first notebook open of a launch paid more than a later one for
/// one-time setup: the first page slot in a window, and the editor chrome's classes,
/// fonts and symbol images (the Metal pipelines are built off the main thread from app init, `InkMetalWarmup`).
/// Once the library is on screen this does that work before the user asks for it, in small main-thread slices with a
/// main-loop turn between them, so a tap on a cover waits at most one slice (the longest, the pages sidebar, about
/// 60 ms on the simulator).
///
/// - Starts `startDelay` after the library is first shown; never while the library scrolls (it waits for the scroll
///   to end); stops for good when any editor loads (a library open, a restored tab, a new notebook): what is left is
///   then done by that open, as before.
/// - The warmed page slots stay in `PageSlotView`'s spare pool, which the first page stack takes its slots from.
/// - One `prewarm` field event per launch: each slice's ms, the outcome, and the footprint before and after.
/// - `-NibPrewarmOff`: none of it (paired measurements).
@MainActor
enum LaunchPrewarm {
    static let isOff = ProcessInfo.processInfo.arguments.contains("-NibPrewarmOff")
    /// After the library's first frame: its covers load first.
    static let startDelay: TimeInterval = 0.6
    /// Between slices: one main-loop turn and a little room for input.
    static let gap: TimeInterval = 0.03

    private static var started = false
    private static var finished = false
    private static var scrolling = false
    private static var slices: [(name: String, run: () -> Void)] = []
    private static var timings: [String: Double] = [:]
    private static var footprintBefore = 0.0
    private static var startedAt: CFTimeInterval = 0
    /// Offscreen host in the window for the slots being warmed.
    private static var host: UIView?

    /// The library is on screen (`LibraryPerf.markLibraryLoaded`, once per launch).
    static func libraryShown() {
        guard !isOff, !started, !finished else { return }
        started = true
        DispatchQueue.main.asyncAfter(deadline: .now() + startDelay) {
            MainActor.assumeIsolated { begin() }
        }
    }

    /// The library's grid scrolls: slices wait for it to stop.
    static func libraryScrolling(_ moving: Bool) {
        scrolling = moving
    }

    /// An editor is loading: the open does the rest of the one-time work itself, so stop here.
    static func editorLoading() {
        guard !finished else { return }
        // An editor before the library (a restored tab): it pays the one-time cost itself, nothing to warm after it.
        guard started else { finished = true; return }
        finish(outcome: "cancelled")
    }

    private static func begin() {
        guard !finished else { return }
        startedAt = CACurrentMediaTime()
        footprintBefore = InkRunReport.footprintMB()
        // The Metal pipelines are built off the main thread from app init (`InkMetalWarmup`, #73).
        let page = EditorPage(id: PageID("prewarm"), size: Size(w: 612, h: 792), paper: .blank,
                              ink: NibDrawing(), state: .blank)
        var warmed: [PageSlotView] = []
        let tools = ToolStateStore(key: EditorTestHooks.toolStateKey).load()
        slices = [
            ("surface", { _ = InkSurfaceView() }),
            ("slot", { warmed.append(PageSlotView()) }),
            ("slotShown", { if let s = warmed.first { show(s, page: page) } }),
            ("slot2", { warmed.append(PageSlotView()) }),
            ("slot2Shown", { if warmed.count > 1 { show(warmed[1], page: page) } }),
            ("spares", {
                for s in warmed { PageSlotView.addSpare(reset(s)) }
                warmed = []
            }),
            ("topBar", {
                let bar = EditorTopBar(onAddPage: {}, onSidebar: {}, onEditingMode: {})
                bar.update(tool: tools.tool)
                bar.update(writing: tools.tool.isInking ? tools.tool : tools.lastWritingTool, penType: tools.penType)
                warmChrome(bar)
            }),
            ("toolOptions", {
                let bar = ToolOptionsBar()
                bar.update(tools)
                warmChrome(bar)
            }),
            ("sidebar", { warmChrome(PagesSidebar()) }),
            ("chrome", {
                warmChrome(UndoCapsule(onUndo: {}, onRedo: {}))
                warmChrome(PageNumberPill())
                warmChrome(PageStackView())
            }),
        ]
        next()
    }

    private static func next() {
        DispatchQueue.main.asyncAfter(deadline: .now() + gap) {
            MainActor.assumeIsolated {
                guard !finished else { return }
                if scrolling { return next() }
                guard !slices.isEmpty else { return finish(outcome: "done") }
                let slice = slices.removeFirst()
                let t = CACurrentMediaTime()
                slice.run()
                timings[slice.name] = (CACurrentMediaTime() - t) * 1000
                next()
            }
        }
    }

    /// Puts a slot in the window, out of sight, sized and laid out as a page, and commits it: its Metal layers,
    /// canvas and paper meet the window once (the first-time cost of a page slot).
    private static func show(_ slot: PageSlotView, page: EditorPage) {
        guard let h = offscreenHost() else { return }
        let scale = min(h.bounds.width / page.size.w, 2)
        slot.frame = CGRect(x: 0, y: 0, width: page.size.w * scale, height: page.size.h * scale)
        h.addSubview(slot)
        slot.apply(scale: scale, page: page)
        slot.show(ink: NibDrawing(), pageOpen: true)
        slot.updateViewport(visible: slot.bounds)
        slot.layoutIfNeeded()
        CATransaction.flush()
    }

    /// The slot as a page stack recycles it: no page, out of the window.
    private static func reset(_ slot: PageSlotView) -> PageSlotView {
        slot.canvas.pageID = nil
        slot.index = -1
        slot.removeFromSuperview()
        return slot
    }

    /// A view in the key window, out of sight (left of the screen), that takes no touches and is not read aloud.
    private static func offscreenHost() -> UIView? {
        if let host { return host }
        guard let window = keyWindow else { return nil }
        let v = UIView(frame: CGRect(x: -4 * max(window.bounds.width, 1000), y: 0,
                                     width: window.bounds.width, height: window.bounds.height))
        v.isUserInteractionEnabled = false
        v.accessibilityElementsHidden = true
        window.insertSubview(v, at: 0)
        host = v
        return v
    }

    /// Lays a chrome view out and draws it once (fonts, symbol images, materials) out of sight; it is dropped
    /// afterwards.
    private static func warmChrome(_ view: UIView) {
        guard let h = offscreenHost() else { return }
        view.translatesAutoresizingMaskIntoConstraints = true
        view.frame = CGRect(x: 0, y: 0, width: h.bounds.width, height: max(view.intrinsicContentSize.height, 60))
        h.addSubview(view)
        view.layoutIfNeeded()
        CATransaction.flush()
        view.removeFromSuperview()
    }

    private static var keyWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
    }

    private static func finish(outcome: String) {
        guard !finished else { return }
        finished = true
        slices = []
        host?.removeFromSuperview()
        host = nil
        guard startedAt > 0 else { return }
        var fields: [String: Any] = ["outcome": outcome,
                                     "ms": ((CACurrentMediaTime() - startedAt) * 1000).rounded(),
                                     "footprintBeforeMB": footprintBefore.rounded(),
                                     "footprintAfterMB": InkRunReport.footprintMB().rounded(),
                                     "spares": PageSlotView.spareCount]
        for (k, v) in timings { fields[k] = (v * 10).rounded() / 10 }
        FieldPerf.emit("prewarm", fields)
    }
}
