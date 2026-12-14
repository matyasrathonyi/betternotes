import UIKit
import ObjectiveC
import NibEditing
import NibFormat
import NibShapes
import NibInkFile
import NibTips

// The editor's part of the tips. The front editor is the
// `TipCenter`'s presenter; its hooks feed the counted triggers and the one-moment requests. Every hook returns at
// once when no tip it feeds can still show (`AppTips.wanted`).

/// Per-editor tip state (in an associated holder: extensions cannot add stored properties).
@MainActor final class TipEditorState {
    var installed = false
    /// The last stroke a shape tip hangs from: its page and bounds in page points.
    var stroke: (page: PageID, bounds: CGRect)?
    /// An invisible view over that stroke, the shape tip's anchor.
    lazy var strokeAnchor: UIView = {
        let v = UIView()
        // Clear, not hidden: the tip component takes a hidden anchor for a gone one.
        v.isUserInteractionEnabled = false
        v.backgroundColor = nil
        v.accessibilityIdentifier = "tip.anchor.stroke"
        return v
    }()
    /// Checks the overlay fact while a tip waits (nothing else says when a popover or sheet goes).
    var overlayWatch: Timer?
    /// Tries left for `-NibTip <id>` (`requestForcedTip`).
    var forcedTries = 0
}

private nonisolated(unsafe) var tipStateKey: UInt8 = 0

extension EditorViewController: TipPresenter {
    var tipState: TipEditorState {
        if let s = objc_getAssociatedObject(self, &tipStateKey) as? TipEditorState { return s }
        let s = TipEditorState()
        objc_setAssociatedObject(self, &tipStateKey, s, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return s
    }

    // MARK: Lifecycle (EditorViewController.viewDidAppear, viewDidDisappear)

    /// The editor is on screen: it presents tips, and its bars and page stack report to the center.
    func installTips() {
        let center = AppTips.center
        center.presenter = self
        AppTips.refreshWanted()
        let state = tipState
        if !state.installed {
            state.installed = true
            // Wrapped once, after the editor set them up (installPageFeatures, viewDidLoad).
            let onTool = topBar.onTool
            topBar.onTool = { [weak self] item in
                onTool?(item)
                self?.tipToolTapped(item)
            }
            let onPull = stack.onPullToAddPage
            stack.onPullToAddPage = {
                onPull?()
                AppTips.center.used(.pullToAdd)
            }
            let onPage = stack.onCurrentPageChanged
            stack.onCurrentPageChanged = { [weak self] index in
                onPage?(index)
                self?.tipPageShown(index)
            }
        }
        refreshTipOverlay()
        // After this layout pass, so the anchors are up: `-NibTip <id>` (shown once), and tip 6 when this editor's
        // notebook just opened as a second tab.
        let newTab = DocumentTabBar.newTabOpened
        DocumentTabBar.newTabOpened = false
        guard center.forced != nil || newTab else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, AppTips.center.presenter === self else { return }
            if AppTips.center.forced != nil { requestForcedTip(tries: 12) }
            if newTab { tipRequest(.tabs) }
        }
    }

    /// `-NibTip <id>` (screenshots, UI tests): asked for again every half second until its control is up (a sub-tool
    /// that shows once the tool row settles), for `tries` times.
    private func requestForcedTip(tries: Int) {
        guard let forced = AppTips.center.forced, AppTips.center.presenter === self, AppTips.center.current != forced,
              tries > 0 else { return }
        tipState.forcedTries = tries
        if case .show = AppTips.center.request(forced) { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.requestForcedTip(tries: tries - 1) }
    }

    /// The editor left the screen (closed, another tab in front): its tip goes and it presents no more.
    func tipsEditorDisappeared() {
        let center = AppTips.center
        guard center.presenter === self else { return }
        if center.current != nil { center.dismiss(.anchorGone) }
        center.presenter = nil
        tipState.overlayWatch?.invalidate()
        tipState.overlayWatch = nil
    }

    // MARK: Ink (EditorViewController.processInk, DrawShape.commitEraseWithFills)

    /// A stroke landed on the page. Returns at once unless it is a finished stroke and a tip it feeds can still
    /// show; then only bounds and counters (the shape check runs off the main thread).
    func noteTipInk(_ id: PageID, drawing: NibDrawing, finished: StrokeTracker.Finished?) {
        guard let finished, !AppTips.wanted.isEmpty else { return }
        let tool = tools.tool
        guard tool.drawsInk else { return }
        if AppTips.wants(TipID.strokeTips), let s = session, let i = s.index(of: id),
           let bounds = drawing.strokes.last?.bounds {
            let facts = TipInk.strokeFacts(bounds: bounds, pageHeight: CGFloat(s.pages[i].size.h), pageIndex: i,
                                           pageCount: s.pages.count, zoom: Double(stack.scroll.zoomScale))
            tipState.stroke = (id, bounds)
            tipHandle(.strokeEnded(facts))
        }
        // Tip 2: a stroke that would have snapped with a hold was lifted at once. Draw and Hold on (or Draw Shape
        // asking for a hold), the shape tip still to show.
        let holds = (tool != .drawShape && tools.drawAndHold) || (tool == .drawShape && tools.drawShapeRequiresHold)
        guard holds, AppTips.wanted.contains(.shapeHold), finished.samples.count >= 3,
              let bounds = drawing.strokes.last?.bounds else { return }
        let samples = finished.samples, lift = finished.liftTime
        let radius = Double(stack.slot(for: id)?.canvas.holdRadius ?? HoldDetector.defaultRadius)
        Task.detached(priority: .utility) { [weak self] in
            let shape = InkSnapping.snapShape(samples: samples, liftTime: lift, strokePoints: nil, requireHold: false,
                                              holdRadius: radius) != nil
            let held = shape && InkSnapping.snapShape(samples: samples, liftTime: lift, strokePoints: nil,
                                                      requireHold: true, holdRadius: radius) != nil
            guard shape else { return }
            await MainActor.run {
                if held {
                    AppTips.center.used(.shapeHold)
                } else {
                    self?.tipState.stroke = (id, bounds)
                    self?.tipHandle(.shapeLiftedWithoutHold)
                }
            }
        }
    }

    /// An erase landed (`commitEraseWithFills`, both the Nib Ink and the model path): tip 3 counts it.
    func noteTipErase(_ id: PageID, before: NibDrawing, after: NibDrawing) {
        guard AppTips.wants(TipID.eraseTips), let i = session?.index(of: id) else { return }
        func keys(_ d: NibDrawing) -> [TipInk.StrokeKey] {
            d.strokes.map { TipInk.StrokeKey(bounds: $0.bounds, points: $0.points.count, masked: $0.mask != nil) }
        }
        guard let erased = TipInk.erased(before: keys(before), after: keys(after)) else { return }
        tipHandle(.strokesErased(count: erased.count, bounds: erased.bounds, pageIndex: i))
    }

    // MARK: Bars and pages

    /// A tool picked by tapping the tool row (tip 1 counts these). Record and the laser are what tips 9 and 12 teach.
    private func tipToolTapped(_ item: EditorToolbar.Item) {
        if item == .record { AppTips.center.used(.record) }
        if item == .laser { AppTips.center.used(.presentLaser) }
        guard item == .lasso || item == .writing || item == .eraser,
              AppTips.wanted.contains(.pencilSqueeze) || AppTips.wanted.contains(.pencilDoubleTap) else { return }
        tipHandle(.toolTapped(pencil: AppTips.pencil))
    }

    /// A page came into view (tip 8: paging back and forth). Search reads a notebook's handwriting when it is
    /// asked (Settings > Index PDF and Handwritten Notes), so that setting is what "handwriting read" means here.
    private func tipPageShown(_ index: Int) {
        guard AppTips.wanted.contains(.searchInk) else { return }
        tipHandle(.pageShown(index: index, handwritingRead: EditorPreferences.current.indexHandwriting))
    }

    /// Feeds the center after refreshing the overlay fact, and watches it while a tip waits.
    func tipHandle(_ event: TipEvent) {
        refreshTipOverlay()
        AppTips.center.handle(event)
        watchOverlayWhilePending()
    }

    /// A one-moment tip (tabs, tape, the moved tips).
    @discardableResult func tipRequest(_ id: TipID) -> TipVerdict {
        guard AppTips.wanted.contains(id) || AppTips.center.forced == id else { return .never(.done) }
        refreshTipOverlay()
        let verdict = AppTips.center.request(id)
        watchOverlayWhilePending()
        return verdict
    }

    // MARK: Overlay fact

    /// A popover, sheet, menu or alert over the editor.
    private func refreshTipOverlay() {
        let up = presentedViewController.map { !$0.isBeingDismissed } ?? false
        if AppTips.center.conditions.overlayUp != up { AppTips.center.conditions.overlayUp = up }
    }

    private func watchOverlayWhilePending() {
        let state = tipState
        guard AppTips.center.pending != nil, state.overlayWatch == nil else { return }
        state.overlayWatch = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
            let goOn = MainActor.assumeIsolated { () -> Bool in
                EnergyRegistry.fired("tipOverlay")
                guard let self, AppTips.center.pending != nil, AppTips.center.presenter === self else {
                    self?.tipState.overlayWatch = nil
                    return false
                }
                self.refreshTipOverlay()
                return true
            }
            if !goOn { timer.invalidate() }
        }
    }

    // MARK: TipPresenter

    func showTip(_ id: TipID, forced: Bool) -> Bool {
        guard view.window != nil, !isClosing, session != nil else { return false }
        // A forced tip whose control is not in this toolbar (Draw Shape is off by default) still shows, at the top
        // centre, so every tip has its screenshot; it is asked for again first while the bars settle.
        guard let anchor = tipAnchor(for: id, forced: forced)
                ?? (forced && tipState.forcedTries <= 1 ? .topCentre : nil)
                ?? (followsWhatWasJustDone(id) ? .topCentre : nil)
        else { return false }
        return presentTip(id, anchor: anchor)
    }

    func hideTip(_ id: TipID, reason: TipDismissReason) {
        withdrawTip(id, reason: reason)
    }

    /// A one-moment tip that follows what the person just did, while that is still so: with its control hidden (in the
    /// overflow of a narrow window) it shows at the top centre under the bars (a tip with no
    /// control). The counted tips that teach a control wait until it is on screen instead.
    private func followsWhatWasJustDone(_ id: TipID) -> Bool {
        switch id {
        case .textTool: objects.textToolWaiting
        case .pinCoach: objects.textToolWaiting && !objects.textDefaults.pinned
        case .highlightCoach: objects.editing != nil && !objects.formatBar.isHidden
        case .drawShape: tools.tool == .drawShape
        case .tape: tools.tool == .tape
        case .presentLaser: AppTips.center.conditions.externalPresentation
        default: false
        }
    }

    /// Where a tip hangs: a control in the editor, the last stroke, or nil for top centre under the bars.
    enum TipAnchorSpot {
        case control(() -> UIView?)
        case topCentre
    }

    func tipAnchor(for id: TipID, forced: Bool) -> TipAnchorSpot? {
        func control(_ find: @escaping () -> UIView?) -> TipAnchorSpot? {
            guard let v = find(), v.window != nil, !v.isHidden, v.alpha > 0.01 else { return nil }
            return .control(find)
        }
        switch id {
        case .pencilSqueeze, .pencilDoubleTap:
            return control { [weak self] in self?.topBar.button(for: .writing) }
        case .lasso:
            return control { [weak self] in self?.topBar.button(for: .lasso) }
        case .shapeHold:
            if let anchor = strokeTipAnchor() { return .control { [weak anchor] in anchor } }
            return forced ? control { [weak self] in self?.topBar.button(for: .writing) } : nil
        case .zoomWindow:
            return control { [weak self] in self?.view.tipFind("accessory.zoomWindow") }
                ?? control { [weak self] in self?.topBar.button(for: .accessories) }
        case .searchInk:
            return control { [weak self] in self?.topBar.searchButton }
        case .record:
            return control { [weak self] in self?.topBar.button(for: .record) }
        case .tape:
            return control { [weak self] in self?.options.control(id: WritingTool.tape.identifier) }
        case .drawShape:
            return control { [weak self] in self?.options.control(id: WritingTool.drawShape.identifier) }
        case .presentLaser:
            return control { [weak self] in self?.topBar.button(for: .laser) }
        case .textTool:
            return control { [weak self] in self?.topBar.button(for: .text) }
        case .tabs:
            return control { [weak self] in self?.view.window?.tipFind(DocumentTabBar.newestTabID) }
        case .pullToAdd:
            return .topCentre
        case .pinCoach:
            // While the unpinned Text tool waits for a tap, under Pin Text Tool.
            let found = control { [weak self] in
                guard let o = self?.objects, o.textToolWaiting, !o.textDefaults.pinned, !o.textSubBar.isHidden else { return nil }
                return o.textSubBar.views["textTool.pin"]
            }
            return found ?? (forced ? control { [weak self] in self?.topBar.button(for: .text) } : nil)
        case .highlightCoach:
            let found = control { [weak self] in
                guard let o = self?.objects, !o.formatBar.isHidden else { return nil }
                return o.formatBar.button("text.highlight")
            }
            return found ?? (forced ? control { [weak self] in self?.topBar.button(for: .text) } : nil)
        case .studyCard, .convertText:
            // The selection menu is a system menu (no view to hang from): the lasso button, where the selection began.
            return control { [weak self] in self?.topBar.button(for: .lasso) }
        case .boardTemplates:
            return nil
        }
    }

    /// An invisible view over the last stroke, placed in the editor's view now.
    private func strokeTipAnchor() -> UIView? {
        let state = tipState
        guard let (page, bounds) = state.stroke, let slot = stack.slot(for: page) else { return nil }
        let canvas = slot.canvas
        let z = canvas.zoomScale > 0 ? canvas.zoomScale : 1
        let inCanvas = CGRect(x: bounds.minX * z, y: bounds.minY * z, width: bounds.width * z, height: bounds.height * z)
        let rect = canvas.convert(inCanvas, to: view)
        guard view.bounds.intersects(rect) else { return nil }
        let anchor = state.strokeAnchor
        if anchor.superview !== view { view.addSubview(anchor) }
        anchor.frame = rect.intersection(view.bounds)
        return anchor
    }

    // MARK: Showing (lot L1's NibTipView)

    /// Shows `id` with the tip component, hanging from `anchor`.
    private func presentTip(_ id: TipID, anchor: TipAnchorSpot) -> Bool {
        let content = id.content
        let tip = NibTip(id: AppTips.cardID(id), title: content.title, text: content.text, drawing: content.drawing)
        let tipAnchor: NibTipAnchor
        switch anchor {
        case .control(let find): tipAnchor = .find(find)
        case .topCentre: tipAnchor = .none
        }
        let coach = id == .pinCoach || id == .highlightCoach || id == .textTool
        if coach { view.layoutIfNeeded() } // a text bar that was just rebuilt has its frame
        let shown = NibTipView.show(tip, anchor: tipAnchor, in: view, above: id == .highlightCoach,
                        barsBottom: { [weak self] in self?.tipBarsBottom() ?? 0 },
                        avoiding: { [weak self] in
                            guard let self else { return [] }
                            return coach ? objects.coachAvoidRects() : tipAvoidRects()
                        },
                        onEvent: { event in Self.tipViewEvent(event, id: id) })
        // How it hangs, for the layout checks (UI tests read the card's value).
        if case .topCentre = anchor {
            shown.tipFind(tip.id)?.accessibilityValue = "top"
        } else {
            shown.tipFind(tip.id)?.accessibilityValue = "anchor"
        }
        return true
    }

    /// The tip view's own dismissals (Got it, a tap outside, a tap on the control) go to the center, which records
    /// them. Dismissals the center asked for (`hideTip`) come back here too and are ignored: the center already
    /// moved on (`current` is no longer `id`).
    static func tipViewEvent(_ event: NibTipEvent, id: TipID) {
        guard case .dismissed(_, let reason) = event, AppTips.center.current == id else { return }
        switch reason {
        case .gotIt: AppTips.center.dismiss(.gotIt)
        case .tapOutside: AppTips.center.dismiss(.tapOutside)
        case .controlUsed: AppTips.center.used(id)
        case .penDown: AppTips.center.dismiss(.penDown)
        case .replaced: AppTips.center.dismiss(.replaced)
        case .withdrawn: AppTips.center.dismiss(.anchorGone)
        }
    }

    private func withdrawTip(_ id: TipID, reason: TipDismissReason) {
        guard let up = NibTipView.current(in: view), up.tip.id == AppTips.cardID(id) else { return }
        let r: NibTipDismissal = switch reason {
        case .gotIt: .gotIt
        case .tapOutside: .tapOutside
        case .usedControl: .controlUsed
        case .penDown: .penDown
        case .replaced: .replaced
        case .anchorGone: .withdrawn
        }
        up.dismiss(r)
    }

    /// The tip on screen is `id`'s (shown by the center): the moved tips' call sites ask before asking again.
    func isTipUp(_ id: TipID) -> Bool {
        AppTips.center.current == id && NibTipView.current(in: view)?.tip.id == AppTips.cardID(id)
    }

    /// The center's tip `id` goes because its control went (another tool, the text box closed).
    func withdrawCenterTip(_ id: TipID) {
        if AppTips.center.current == id { AppTips.center.dismiss(.anchorGone) }
    }

    /// `-NibTip <id>` whose anchor was not up yet: tried again when the tools change (the writing sub-tools show).
    func retryForcedTip() {
        guard let forced = AppTips.center.forced, AppTips.center.current != forced, AppTips.center.presenter === self
        else { return }
        AppTips.center.request(forced)
    }
}

extension UIView {
    /// The first descendant (this view included) with accessibility identifier `id`.
    func tipFind(_ id: String) -> UIView? {
        if accessibilityIdentifier == id { return self }
        for v in subviews { if let hit = v.tipFind(id) { return hit } }
        return nil
    }
}
