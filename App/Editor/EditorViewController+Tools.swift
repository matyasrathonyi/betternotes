import UIKit
import NibFormat
import NibStore
import NibEditing
import NibRender
import NibShapes
import NibInk
import UniformTypeIdentifiers
import NibInkFile

extension EditorViewController {
    // MARK: Tools

    /// Lasso, Writing and Eraser in the tool row. A second tap on the selected Lasso opens its
    /// options; Writing goes back to the Writing sub-tool used last.
    /// A finger on a tool row button. A second tap on the selected Writing or Eraser
    /// button hides or shows its sub-bar (other callers of `toolRowTapped` only select).
    func toolButtonTapped(_ item: EditorToolbar.Item) {
        if options.toggleIfReselected(item, tool: tools.tool,
                                      objectToolActive: topBar.activeItem != nil || objects.mode == .text) { return }
        toolRowTapped(item)
    }

    func toolRowTapped(_ item: EditorToolbar.Item) {
        switch item {
        case .lasso where PhoneLayout.isOn:
            // iPhone: fingers scroll until the Lasso is tapped; then one finger draws a lasso, until the next tap
            // (which also puts a selection down). Lasso Options are in More Tools.
            let armed = tools.tool == .lasso && objects.mode == .lasso && topBar.activeItem == nil && tools.fingerDraws
            if armed { objects.clearSelection() } else { select(.lasso) }
            var t = tools
            t.fingerDraws = !armed
            apply(t)
        case .lasso:
            // After a shape or connector is placed the Lasso lights with the
            // selection's Shapes or Sticky Note sub-bar. A tap on the Lasso then
            // puts that selection down, so the Lasso shows as itself; the next tap opens its options.
            if tools.tool == .lasso, objects.mode == .lasso, topBar.activeItem == nil, objects.selection != nil,
               !objects.shapeSubBar.isHidden || !objects.stickySubBar.isHidden {
                objects.clearSelection()
            } else if tools.tool == .lasso, objects.mode == .lasso, topBar.activeItem == nil,
               let anchor = topBar.button(for: .lasso) {
                objects.showLassoOptions(from: anchor)
            } else {
                select(.lasso)
            }
        case .writing:
            topBar.activeItem = nil
            objects.leaveTextMode()
            var t = tools
            t.selectWriting()
            apply(t)
        case .eraser:
            select(.eraser)
        default:
            break
        }
    }

    /// A one-shot tool (Text, Element, Image, Shapes, Sticky Note) was used once; back to
    /// Lasso. Other features call this after placing their object.
    func oneShotToolFinished() {
        topBar.activeItem = nil
        select(.lasso)
    }

    func select(_ tool: ToolState.Tool) {
        topBar.activeItem = nil
        // A tool button or key always leaves Text mode, also for the tool that is already current
        // (its state does not change, so `toolDidChange` alone would keep Text on).
        objects.leaveTextMode()
        var t = tools
        t.select(tool)
        apply(t)
    }

    func apply(_ state: ToolState) {
        PerfLog.measure("toolApply") { applyNow(state) }
    }

    private func applyNow(_ state: ToolState) {
        // A pen lift's model commit waiting for the next run loop turn lands with the tool it was drawn with: under a
        // tool switched to in between (Tape) it would take that tool's path and the stroke would be lost.
        flushPendingEngineCommit()
        // No ink input: a drawing tool asked for becomes the Lasso, and the saved tools stay as stored
        // (`InkInputPolicy.toSave`), so trying the mode on an iPad leaves them as they were.
        let permitted = InkInputMode.policy.permitted(state.normalized())
        let toolChanged = permitted.tool != tools.tool
        // iPhone: the armed lasso is not Settings' Single Finger Panning.
        if state.fingerDraws != tools.fingerDraws, !PhoneLayout.isOn { syncFingerPanning(fingerDraws: state.fingerDraws) }
        tools = permitted
        laser.mode = tools.laserMode
        laser.fingerPoints = tools.fingerDraws
        PerfLog.measure("apply.save") {
            toolStore.save(InkInputMode.allowsInk ? tools : InkInputMode.policy.toSave(tools, stored: toolStore.load()))
        }
        applyTools()
        if toolChanged { showToolHint() }
        if let popover = toolPopover, popover.isShowing {
            if toolChanged {
                popover.dismiss(animated: false)
            } else {
                (popover as? any ToolStatePage)?.update(tools)
                // The options bar rebuilt its buttons: keep the popover pointing at the new one,
                // laid out first so the popover does not anchor at a zero-size frame.
                options.layoutIfNeeded()
                let presentation = popover.navigationController?.popoverPresentationController
                if let id = presentation?.sourceView?.accessibilityIdentifier, let anchor = options.control(id: id),
                   anchor !== presentation?.sourceView {
                    #if DEBUG
                    Self.popoverAnchorSwaps += 1
                    #endif
                    presentation?.sourceView = anchor
                    options.popoverAnchorID = id
                }
            }
        }
    }

    func showToolPopover(_ kind: ToolPopoverController.Kind, from anchor: UIView) {
        if PopoverToggle.closesInstead(from: anchor) {
            toolPopover = nil
            options.popoverAnchorID = nil
            return
        }
        if let open = toolPopover, open.isShowing {
            toolPopover = nil
            open.dismiss(animated: false) { [weak self, weak anchor] in
                guard let self, let anchor, anchor.window != nil else { return }
                showToolPopover(kind, from: anchor)
            }
            return
        }
        let start = CACurrentMediaTime()
        MenuPerf.tap("\(kind)")
        let page: PopoverPage
        if kind == .color {
            let colors = ToolColorPage(state: tools)
            colors.onChange = { [weak self] state in self?.apply(state) }
            colors.onDropper = { [weak self] in self?.startEyedropper() }
            page = colors
        } else {
            let popover = ToolPopoverController(kind: kind, state: tools)
            popover.onChange = { [weak self] state in self?.apply(state) }
            popover.onClearPage = { [weak self] in self?.clearCurrentPage() }
            if !isViewOnly {
                popover.onRemoveAllTape = { [weak self] in
                    guard let self else { return }
                    tape.removeAll(onPage: stack.currentIndex)
                }
            }
            page = popover
        }
        // The slot a popover belongs to stays highlighted while it is open.
        options.popoverAnchorID = anchor.accessibilityIdentifier
        page.onClose = { [weak self] in self?.options.popoverAnchorID = nil }
        toolPopover = page
        let nav = PopoverPage.popover(page, from: anchor, style: chromeStyle)
        // Before the present: Nib's popovers are presented without UIKit's animation, so the first layout can come
        // inside the present call (`PopoverMotion`).
        PopoverTiming.record(kind, since: start, controller: nav)
        presentOnTop(nav)
        #if DEBUG
        Self.popoverPresents += 1
        #endif
    }

    #if DEBUG
    /// Tool popovers presented, and open popovers moved to a rebuilt anchor, since launch (a popover
    /// that reopens on every pick shows here). The `popovers` debug verb reads them.
    static var popoverPresents = 0
    static var popoverAnchorSwaps = 0
    #endif

    /// The options capsule shows the current inking tool's slots: not for Lasso (it has none), not
    /// in Text mode (the pen's sizes and colours do not apply to text) and not in Read Only.
    func updateOptionsVisibility() {
        options.isHidden = tools.tool == .lasso || objects.mode == .text || isViewOnly || laser.isActive
    }

    /// Text mode turned on or off: the Text button shows selected, the pen's capsule and any of its
    /// popovers go away while it is on.
    func textModeChanged(_ on: Bool) {
        topBar.isTextSelected = on
        if on, topBar.activeItem == .laser { topBar.activeItem = nil }
        // The Text tool's own tip is the objects' text coach (`ObjectsController+Coach.swift`); a tool hint goes.
        if on {
            withdrawCenterTip(.tape)
            withdrawCenterTip(.drawShape)
        }
        if on, let popover = toolPopover, popover.isShowing { popover.dismiss(animated: false) }
        updateOptionsVisibility()
    }

    /// The Draw Shape tool says how it works the first time it is picked (a tip hanging from its button,
    /// through the tip rules: `EditorViewController+Tips.swift`). The tape tip waits for the first strip (TapeController).
    func showToolHint() {
        retryForcedTip()
        switch tools.tool {
        case .drawShape: tipRequest(.drawShape)
        default: withdrawToolHint()
        }
    }

    /// A tool tip that is up goes (another tool was picked).
    func withdrawToolHint() {
        if tools.tool != .tape { withdrawCenterTip(.tape) }
        if tools.tool != .drawShape { withdrawCenterTip(.drawShape) }
    }

    /// Where a tip with no control hangs from: the bottom of the bars, the options capsule included when it floats at
    /// the top (host coordinates).
    func tipBarsBottom() -> CGFloat {
        var y = objects.chromeBottom()
        if !options.isHidden, options.superview != nil {
            let r = options.convert(options.bounds, to: view)
            if r.midY < view.bounds.midY { y = max(y, r.maxY) }
        }
        return y
    }

    /// What a tip keeps clear of: a docked keyboard.
    func tipAvoidRects() -> [CGRect] {
        let keyboard = view.keyboardLayoutGuide.layoutFrame
        return keyboard.height > 1 && keyboard.minY < view.bounds.maxY ? [keyboard] : []
    }

    func applyTools() {
        PerfLog.measure("apply.topBar") {
            topBar.phoneLassoArmed = tools.fingerDraws
            topBar.update(tool: tools.tool)
            topBar.update(writing: tools.tool.isInking ? tools.tool : tools.lastWritingTool, penType: tools.penType)
        }
        PerfLog.measure("apply.objects") { objects.toolDidChange(tools.tool) }
        PerfLog.measure("apply.options") { options.update(tools) }
        updateOptionsVisibility()
        PerfLog.measure("apply.canvasTool") {
            stack.nibErases = tools.tool == .eraser // every eraser mode is Nib's
            stack.fingerDraws = tools.fingerDraws
            applyInkEngineTool() // the ball pen draws through Nib's engine when it is on
        }
        #if NIB_INK
        if let f = InkFieldRecorder.shared {
            let preset = tools.activePreset ?? ToolState.defaultPen
            let c = preset.color.components ?? (0, 0, 0, 1)
            // The pen type belongs to the pen only.
            f.tool(name: "\(tools.tool)", penType: tools.tool == .pen ? "\(tools.penType)" : "", rgba: [c.red, c.green, c.blue, c.alpha],
                   width: Double(preset.width), stabilization: tools.feel(for: .ball).stabilization, engine: stack.engineStyle,
                   fingerDraws: tools.fingerDraws)
        }
        #endif
        #if DEBUG
        if let recorder = InkRecorder.shared, let inkType = InkRecorder.inkTypeName(tools) {
            let preset = tools.activePreset ?? ToolState.defaultPen
            let c = preset.color.components ?? (0, 0, 0, 1)
            recorder.currentTool = .init(name: "\(tools.tool)", inkType: inkType,
                                         rgba: [c.red, c.green, c.blue, c.alpha], width: preset.width)
        }
        #endif
        PerfLog.measure("apply.refresh") { refresh() }
    }


}

extension EditorViewController {
    /// Eraser > Advanced Settings > `Clear Page`: the ink and objects of the page on screen
    /// go in one undo step (the paper and an imported PDF page stay). The page menu's `Clear Page`
    /// can call this too, or replace it with its own session API.
    func clearCurrentPage() {
        guard let s = session, !s.pages.isEmpty, !isViewOnly else { return }
        let page = s.pages[min(stack.currentIndex, s.pages.count - 1)]
        objects.endEditing()
        objects.clearSelection()
        let clearObjects = page.objectsWritable && (page.objects.map(PageObjectEditing.hasObjects) ?? false)
        let hasInk = page.isWritable && !(page.ink?.isEmpty ?? true)
        guard hasInk || clearObjects else { return }
        s.commitPage(page.id, ink: hasInk ? NibDrawing() : nil,
                     objects: clearObjects ? .empty(pageId: page.id) : nil, actionName: "Clear Page")
        refresh()
    }
}

extension EditorViewController {
    /// The `Change Color` popover for a lasso
    /// selection or a text box: the same picker as the pens, with the shared presets and history,
    /// no eyedropper. `onPick` gets `final == false` while the wheel is dragged.
    @discardableResult
    func presentChangeColor(current: RGBA, from anchor: UIView, title: String = "Change Color",
                            arrows: UIPopoverArrowDirection = [.up, .down],
                            onPick: @escaping (_ color: RGBA, _ final: Bool) -> Void) -> UIViewController {
        let page = ColorPickerPage(title: title, model: .init(current: current, presets: tools.presets,
                                                              recents: tools.recentColors), showsDropper: false)
        page.onPick = { [weak self, weak page] color, final in
            onPick(color, final)
            guard let self, let page else { return }
            if final {
                var t = tools
                t.recordRecent(color)
                apply(t)
            }
            page.update(.init(current: color, presets: tools.presets, recents: tools.recentColors))
        }
        page.onAddPreset = { [weak self, weak page] color in
            guard let self else { return }
            var t = tools
            guard t.addPreset(color) else { return }
            apply(t)
            page?.update(.init(current: color, presets: tools.presets, recents: tools.recentColors))
        }
        let nav = PopoverPage.popover(page, from: anchor, style: chromeStyle, arrows: arrows)
        presentOnTop(nav)
        return nav
    }
}
