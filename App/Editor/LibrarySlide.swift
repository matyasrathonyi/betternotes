import SwiftUI
import NibEditing

/// The one switch between a window's library and its editor: every switch from library to editor is the editor
/// sliding up from the bottom, the same animation for an open, a new notebook or a Quick Note.
///
/// Every path that brings up the editor over the library (a cover, list row, recents, search hit, bookmark, New
/// Notebook, Quick Note, whiteboard, text document, imports, scan, Open Tabs, a window's restored tabs, Handoff, a new
/// window) changes the tab list through `present`, and every way back (Home, closing the last tab) through `dismiss`.
/// The way up is the editor cover's system slide from the bottom edge, its clock run `NibMotion.coverSpeed` times
/// faster (`retime`, a 2.75x slide): one duration and one curve for every path.
/// Before, new documents appeared in one frame. The way back is the matching reverse: the same system slide
/// down, its clock run as fast (`retimeDown`).
///
/// Why the system slide and not an own Core Animation slide of explicit length (tried first):
/// UIKit finishes an unanimated presentation (`viewDidAppear`, taking the library out of the window)
/// before the editor's first frame, and only an animated one defers that to the slide's end. On the simulator the own
/// slide's first frame came about 130 ms later and the page's ink showed only after the editor was at rest, on every
/// run; with the system slide the ink is on the page while it slides.
///
/// The slide starts once the page's ink is on it (`holdForPages`, at most `holdLimit`): its clock stands at
/// the first frame meanwhile, so the page arrives whole instead of as paper with the ink appearing partway up.
///
/// SwiftUI presents the cover over full screen (`modalPresentationStyle` 5, the cover event's `n.style`): the library
/// stays in the window under the editor. It is hidden once the slide ends, so it is not drawn under the page, and shown
/// again before the slide down.
///
/// DEBUG builds stop (`assertionFailure`) when the editor appears or goes another way (`EditorSeam` checks each change
/// of `showsEditor`, `EditorTabsController` each presentation). Reduce Motion: the system's own presentation (no
/// speed-up), the convention of the platform.
///
/// Launch argument `-NibOpenMotion system` (any build) brings back the behaviour before this change: new documents in
/// one frame, the library not hidden under the editor. `-NibCoverSpeed <x>` changes
/// the pace (1: the system's).
@MainActor
enum LibrarySlide {
    enum Style: String { case slide, system }

    static let standard: Style = .slide

    static let inUse: Style = {
        UserDefaults.standard.string(forKey: "NibOpenMotion").flatMap(Style.init(rawValue:)) ?? standard
    }()

    // MARK: The library side

    /// The window's tab list is changed by `change` and the editor slides up over the library. With the editor already
    /// up (a tab opened from inside it) this is a tab matter: the change applies as it is (`EditorTabsController`
    /// switches tabs with its own cut).
    /// `isNew`: a document just made (only `-NibOpenMotion system` treats it differently: one frame, as before).
    static func present(_ seam: EditorSeam, isNew: Bool = false, _ change: (inout DocumentTabs) -> Void) {
        var tabs = seam.tabs
        change(&tabs)
        tabs.showsEditor = tabs.active != nil
        guard !seam.showsEditor, tabs.showsEditor else { return seam.tabs = tabs }
        presenting = true
        defer { presenting = false }
        if inUse == .system, isNew {
            var t = Transaction()
            t.disablesAnimations = true
            return withTransaction(t) { seam.tabs = tabs }
        }
        if inUse == .slide { requested = CACurrentMediaTime() }
        // Field log (open, create): the editor's cover is asked for now.
        FieldPerf.mark("present")
        // SwiftUI presents the cover with the system slide; the editor retimes it (`retime`).
        seam.tabs = tabs
    }

    /// The editor goes back to the library: `change` (Home, the last tab closing) leaves it hidden and the editor
    /// slides down off the screen over the library.
    static func dismiss(_ seam: EditorSeam, _ change: (inout DocumentTabs) -> Void = { _ in }) {
        var tabs = seam.tabs
        change(&tabs)
        tabs.showsEditor = false
        dismissing = true
        defer { dismissing = false }
        showLibrary()
        seam.tabs = tabs
    }

    // MARK: The routing check

    private static var presenting = false
    private static var dismissing = false

    /// `EditorSeam`: `showsEditor` changed from `was` to `now`. DEBUG builds stop when that happened outside `present`
    /// or `dismiss` (a path that would show or hide the editor another way). The tab list's own rule (the last tab
    /// closing hides the editor) counts only inside `dismiss`.
    static func check(was: Bool, now: Bool) {
        guard was != now else { return }
        #if DEBUG
        if now, !presenting {
            assertionFailure("The editor came up outside LibrarySlide.present (rule: library to editor is always the slide)")
        }
        if !now, !dismissing, !tolerated {
            assertionFailure("The editor went away outside LibrarySlide.dismiss")
        }
        #endif
    }

    /// A tab list change that may hide the editor without the slide's routing (a library reload dropping every tab of
    /// a window: the notebooks are gone). Runs `change` with the check off.
    static func tolerate(_ change: () -> Void) {
        tolerated = true
        defer { tolerated = false }
        change()
    }

    private static var tolerated = false

    // MARK: The editor side

    /// The time `present` asked for the slide (taken by the editor's first `viewWillAppear`).
    private static var requested: CFTimeInterval?

    /// The editor's cover is being presented: whether `present` asked for the slide (a request older than 10 s is
    /// dropped: the presentation did not happen then). `requestAge`: how long ago it was asked for, for the DEBUG check's
    /// message.
    ///
    /// The window was 1 s. On a loaded simulator SwiftUI took longer than that from `present` to the cover's
    /// `viewWillAppear` (first opens after an install: about 2.8 s from the tap in one crashed run), so the DEBUG
    /// routing check stopped the app on legitimate opens, in CoverOpenSpeedUITests, PDFOpenTimeUITests
    /// and PaperPictureUITests runs among others.
    /// Every crash came after `present` (the routing check on `showsEditor`, `check`, never fired), so the path was the
    /// slide and only the clock was too strict. Only that check reads this.
    static func take() -> Bool {
        defer { requested = nil }
        guard let r = requested else {
            requestAge = nil
            return false
        }
        requestAge = CACurrentMediaTime() - r
        return CACurrentMediaTime() - r < 10
    }

    private(set) static var requestAge: CFTimeInterval?

    /// Runs the cover's system slide up (`coordinator`) `NibMotion.coverSpeedInUse` times
    /// faster. Returns the speed applied (1: none: not animated, interactive, Reduce Motion, or `-NibCoverSpeed 1`).
    ///
    /// The slide is a spring that keeps moving the screen until about 470 ms after it starts (iOS 26: 600 ms
    /// settling), so its container's clock runs faster while it runs and goes back to normal after.
    @discardableResult
    static func retime(_ coordinator: UIViewControllerTransitionCoordinator) -> Float {
        guard coordinator.isAnimated, !coordinator.isInteractive, !UIAccessibility.isReduceMotionEnabled else { return 1 }
        let speed = NibMotion.coverSpeedInUse
        let layer = coordinator.containerView.layer
        guard layer.speed == 1, speed != 1 else { return 1 }
        #if DEBUG
        NibMotion.applyDebugClockLag(to: coordinator.containerView.window?.layer)
        #endif
        let now = CACurrentMediaTime()
        layer.timeOffset = layer.convertTime(now, from: nil)
        // The layer's beginTime is in its parent's time, not the global clock: with an ancestor whose clock is behind
        // (an iPad after a return from the background: the slide and the paper tiles waited about
        // 1 s), `now` lay that far in the parent's future and the cover stood still until the parent's clock reached it.
        layer.beginTime = layer.superlayer?.convertTime(now, from: nil) ?? now
        #if DEBUG
        if NibMotion.coverClockOld { layer.beginTime = now }
        #endif
        layer.speed = speed
        PaperTrail.note("cover2x")
        let mine = holdForPages(layer, speed: speed, coordinator: coordinator)
        coordinator.animate(alongsideTransition: nil) { _ in
            // Only this slide's own hold (another window's slide may hold meanwhile).
            if let mine, hold === mine { releaseHold() }
            PaperTrail.note("coverEnd")
            // Back to the global clock: animations added later with CACurrentMediaTime() begin times
            // (the laser trail) expect it.
            layer.speed = 1
            layer.timeOffset = 0
            layer.beginTime = 0
        }
        return speed
    }

    // MARK: The hold before the slide

    /// The slide waits at its first frame (the editor still below the screen, the library as it was) until the page's
    /// ink is on it (`pageReady`), at most `holdLimit`, and then runs as always: one duration, one curve, from the start.
    /// Its clock (`retime`) stands still meanwhile and starts where it stood.
    ///
    /// Why (content jumped and flickered during the open): the editor's pages were
    /// placed before the cover's first frame, but the page's ink is read only once they are placed, so every library
    /// open slid up with bare paper and the ink appeared partway up: on the iPad 37 to 86 ms after the slide started
    /// (field log, `ink` minus `coverStart`, the 2.75x slide is about 210 ms), on the simulator about 40 ms in (frames).
    /// Now the page arrives whole, paper and ink, in the slide's first moving frame.
    /// The cost: the slide starts that much later (the ink's read), at most `holdLimit`.
    ///
    /// Only when the notebook is open by the cover's first frame (its pages are placed then: opened before the cover,
    /// or claimed from the open off the main thread). When the open itself is still running (an iCloud open slower than
    /// `LibraryStore.openAheadWait`), it slides at once as before: holding there delayed the slide without bringing the
    /// page (simulator, `-NibSlowOpenMs 300`). Not for the first notebook of a launch (its first page views cost
    /// hundreds of ms of the main thread: it slides at once and the pages follow, as before), whiteboards and text
    /// documents (no notebook pages), Reduce Motion and interactive presentations (no `retime`).
    /// `-NibSlideHold NO` (any build): no hold, as before. `-NibSlideHoldMs <ms>`: the longest hold.
    static let holdsForPages: Bool = UserDefaults.standard.object(forKey: "NibSlideHold") == nil
        || UserDefaults.standard.bool(forKey: "NibSlideHold")

    /// The next slide up can hold (`retime` runs and holds).
    static var holdApplies: Bool {
        holdsForPages && inUse == .slide && NibMotion.coverSpeedInUse != 1 && !UIAccessibility.isReduceMotionEnabled
    }

    /// 100 ms: the ink's read after the pages are placed took 37 to 86 ms on the iPad (field log, n 8); past
    /// it the slide runs and the ink follows, as before.
    static let holdLimit: TimeInterval = {
        let v = UserDefaults.standard.object(forKey: "NibSlideHoldMs") as? Double
            ?? (UserDefaults.standard.string(forKey: "NibSlideHoldMs")).flatMap(Double.init)
        return (v ?? 100) / 1000
    }()

    private final class Hold: NSObject {
        weak var layer: CALayer?
        weak var editor: EditorViewController?
        let speed: Float
        let start = CACurrentMediaTime()
        var link: CADisplayLink?

        init(layer: CALayer, editor: EditorViewController, speed: Float) {
            self.layer = layer
            self.editor = editor
            self.speed = speed
        }

        @objc func tick(_ link: CADisplayLink) {
            MainActor.assumeIsolated {
                if LibrarySlide.pageReady(editor) || CACurrentMediaTime() - start > LibrarySlide.holdLimit {
                    LibrarySlide.releaseHold()
                }
            }
        }
    }

    private static var hold: Hold?

    /// `retime` set the slide's clock running: it stands still instead until the editor's page is ready (`pageReady`).
    private static func holdForPages(_ layer: CALayer, speed: Float,
                                     coordinator: UIViewControllerTransitionCoordinator) -> Hold? {
        guard holdApplies, PageSlotView.wasBuilt, hold == nil,
              let to = coordinator.viewController(forKey: .to), let editor = notebookEditor(in: to),
              opensBeforeFirstFrame(editor), !pageReady(editor)
        else { return nil }
        // The clock as `retime` left it, standing at its first frame: local time is `timeOffset` while speed is 0.
        layer.speed = 0
        let h = Hold(layer: layer, editor: editor, speed: speed)
        let link = EnergyRegistry.displayLink("librarySlide", target: h, selector: #selector(Hold.tick(_:)))
        link.add(to: .main, forMode: .common)
        h.link = link
        hold = h
        PaperTrail.note("slideHold")
        return h
    }

    /// The hold ends (the page ready, `holdLimit`, or the slide ended some other way): the clock runs from where it
    /// stood, at the slide's speed.
    private static func releaseHold() {
        guard let h = hold else { return }
        hold = nil
        h.link?.invalidate()
        h.link = nil
        let held = (CACurrentMediaTime() - h.start) * 1000
        if let layer = h.layer, layer.speed == 0 {
            let now = CACurrentMediaTime()
            layer.beginTime = layer.superlayer?.convertTime(now, from: nil) ?? now
            layer.speed = h.speed
        }
        // Field log (open, create): how long the slide stood at its first frame, and whether the page was ready then
        // (0: `holdLimit` ran out).
        FieldPerf.set("slideHoldMs", held)
        FieldPerf.set("slideHoldReady", h.editor?.hasShownDocument == true && pageReady(h.editor) ? 1 : 0)
        PaperTrail.note("slideGo")
    }

    /// The editor placed its notebook's pages (`EditorViewController.attach`): a hold for it whose page is ready (its
    /// ink already loaded) ends in this main thread turn, so the frame that commits the pages is also the slide's first
    /// moving frame. Otherwise the display link checks each frame.
    static func pagesAttached(_ editor: EditorViewController) {
        guard let h = hold, h.editor === editor, pageReady(editor) else { return }
        releaseHold()
    }

    /// The editor's notebook is open, or will be by the cover's first frame (`attachPreopened` in `viewIsAppearing`
    /// places the pages of a notebook opened ahead or claimed from the open off the main thread).
    private static func opensBeforeFirstFrame(_ editor: EditorViewController) -> Bool {
        editor.hasShownDocument || editor.preopened != nil || editor.claimable != nil
    }

    /// The held editor's page can be seen: the notebook open, its pages placed and the current page's ink presented
    /// (`fieldReadiness`, the field log's `ink`). Also true when there is nothing to wait for: the open failed or the
    /// editor is gone.
    static func pageReady(_ editor: EditorViewController?) -> Bool {
        guard let editor else { return true }
        if editor.isOpening { return false }
        guard editor.hasShownDocument, let s = editor.session else { return true }
        if editor.fieldReadiness(page: nil)?.ink == true { return true }
        let i = editor.stack.currentIndex
        guard s.pages.indices.contains(i) else { return true }
        let page = s.pages[i]
        // Read with no strokes (a new notebook's page: about 40 ms until its empty ink layer presents, field log
        // `create`), or read and left without ink (not downloaded, unreadable, not found): nothing more will show.
        if let ink = page.ink { return ink.strokes.isEmpty }
        return !page.isLoading && page.state != .notLoaded
    }

    /// The notebook editor in the presented cover (nil for whiteboards and text documents).
    private static func notebookEditor(in vc: UIViewController) -> EditorViewController? {
        if let e = vc as? EditorViewController { return e }
        for child in vc.children { if let e = notebookEditor(in: child) { return e } }
        return nil
    }

    /// The slide down (`EditorTabsController.viewWillDisappear`, the cover itself leaving): the same system spring as
    /// the way up, its clock run `NibMotion.coverSpeedInUse` times faster, so the editor leaves in the time it came
    /// (about 185 ms on screen instead of the spring's 500 ms).
    ///
    /// Why not `retime(coordinator)` as on the way up: the coordinator the editor sees in `viewWillDisappear` on the way
    /// down is a placeholder (duration 0, no container view; simulator log); UIKit adds the
    /// real 0.4 s transition with its spring about 25 ms later, so a speed-up through that coordinator never reached
    /// the sliding layer. The speed is set on the layer the editor's view slides in (its
    /// superview, the container the way up speeds too), and put back when the editor is gone (`downEnded`).
    ///
    /// Not with Reduce Motion, an interactive dismissal or `-NibSlideDownOld YES` (any build): the system's own pace.
    static func retimeDown(_ presented: UIViewController, coordinator: UIViewControllerTransitionCoordinator?) {
        downBegan = CACurrentMediaTime()
        let speed = NibMotion.coverSpeedInUse
        var applied: Float = 1
        defer {
            // Field log `slideDown`: from here to the editor gone (`gone`). Not over an action still in flight (an open
            // or create waiting for its page would end as replaced).
            if FieldPerf.action == nil {
                FieldPerf.begin("slideDown", kind: applied == 1 ? "system" : "slide", ends: ["gone"],
                                start: downBegan ?? CACurrentMediaTime())
                FieldPerf.set("speed", Double(applied))
            }
        }
        guard inUse == .slide, !slideDownOld, speed != 1, !UIAccessibility.isReduceMotionEnabled,
              coordinator?.isAnimated ?? true, !(coordinator?.isInteractive ?? false),
              let layer = presented.view.superview?.layer, layer.speed == 1 else { return }
        let now = CACurrentMediaTime()
        layer.timeOffset = layer.convertTime(now, from: nil)
        layer.beginTime = layer.superlayer?.convertTime(now, from: nil) ?? now
        layer.speed = speed
        downLayer = layer
        applied = speed
    }

    /// The editor's cover is gone (`viewDidDisappear`): the container's clock goes back to the global clock (the way up
    /// reuses it and checks `speed == 1`).
    static func downEnded() {
        if let layer = downLayer {
            layer.speed = 1
            layer.timeOffset = 0
            layer.beginTime = 0
        }
        downLayer = nil
        if downBegan != nil, FieldPerf.action == "slideDown" { FieldPerf.mark("gone") }
        downBegan = nil
    }

    private static weak var downLayer: CALayer?
    private static var downBegan: CFTimeInterval?

    /// `-NibSlideDownOld YES` (any build): the slide down at the system's pace, as it used to.
    static let slideDownOld = UserDefaults.standard.bool(forKey: "NibSlideDownOld")

    /// The presentation keeps the presenting view (the library) in the window.
    static func keepsLibrary(_ presented: UIViewController) -> Bool {
        switch presented.modalPresentationStyle {
        case .overFullScreen, .overCurrentContext: true
        default: false
        }
    }

    /// The slide up ended with the editor at rest over the library (`presented`): the library is hidden under it, so
    /// it is not drawn under the page.
    static func hideLibrary(under presented: UIViewController) {
        guard inUse == .slide, keepsLibrary(presented), presented.view.window != nil,
              let library = presented.presentingViewController?.view else { return }
        library.isHidden = true
        hiddenLibrary = library
    }

    /// The library shows again (the slide down starts, or the editor went some other way). Never left hidden.
    static func showLibrary() {
        guard let library = hiddenLibrary else { return }
        library.isHidden = false
        hiddenLibrary = nil
    }

    private static weak var hiddenLibrary: UIView?

    // MARK: Work after the slide

    /// Work that waits for the slide up to end (runs on the next main turn when nothing slides): no touch reaches the
    /// editor before then anyway.
    static func afterLanding(_ work: @escaping () -> Void) {
        guard sliding > 0 else {
            DispatchQueue.main.async { work() }
            return
        }
        landingWork.append(work)
    }

    private static var sliding = 0
    private static var landingWork: [() -> Void] = []

    /// A slide up runs now (paper tiles made during it are one row tall, `PaperView`).
    static var isSliding: Bool { sliding > 0 }

    /// A slide up started (`EditorTabsController.viewWillAppear`).
    static func began() { sliding += 1 }

    /// A slide up ended.
    static func landed() {
        sliding = max(0, sliding - 1)
        guard sliding == 0 else { return }
        let work = landingWork
        landingWork = []
        // After this frame's commit, so the landing frame is not held.
        DispatchQueue.main.async { work.forEach { $0() } }
    }
}

/// The wait between a library tap and the start of the slide.
///
/// Before: a library open (cover, row, search, recents, Open Tabs, a new document once made) opened the notebook first
/// and presented the editor once it was open, or after `LibraryStore.openAheadWait` (150 ms): every step of the open
/// came back to the main thread, and the editor was built only after it. Now the editor is presented at the tap and the
/// notebook's package opens off the main thread at the same time; the editor makes it its session before the cover's
/// first frame (`Prefetch.claim` from `EditorViewController.attachPreopened`), so the page is placed in that frame as
/// before. If the package is still opening then, the editor waits for it, at most `claimWait` (the wait now comes after
/// the cover's and the editor's build, which the open overlaps); past that the pages follow the first frame. Only for
/// notebooks in local storage: an iCloud notebook downloads and resolves its versions first and opens as before.
///
/// `-NibOpenBeforeSlideOld YES` (any build): the open before this change. `-NibClaimWaitMs <ms>` (any build): the
/// longest the editor's first frame waits for the package (`claimWait`).
@MainActor
enum OpenBeforeSlide {
    static let isOn = !UserDefaults.standard.bool(forKey: "NibOpenBeforeSlideOld")

    /// The longest the editor's first frame waits for a package still opening (`Prefetch.claim`), 400 ms. Before this
    /// change the library waited for the whole open, uncapped in practice (its 150 ms cap was a sleep on the busy main
    /// thread: on the loaded simulator every open presented when the notebook was open, after 240 to 300 ms). Past it
    /// the pages follow the first frame.
    static let claimWait: TimeInterval = {
        let v = UserDefaults.standard.object(forKey: "NibClaimWaitMs") as? Double
            ?? (UserDefaults.standard.string(forKey: "NibClaimWaitMs")).flatMap(Double.init)
        return (v ?? 400) / 1000
    }()
}
