import UIKit
import NibFormat
import NibStore
import NibEditing
import NibRender
import NibShapes
import NibInk
import UniformTypeIdentifiers

extension EditorViewController {
    // MARK: Keyboard shortcuts

    /// The editor's shortcut list (`EditorShortcut.all`). Titles show in the
    /// iPad Cmd-hold overlay. Single-key tool shortcuts lose to a text field that has focus.
    override var keyCommands: [UIKeyCommand]? {
        // No ink input: the drawing tools' keys are not offered (`InkInputPolicy`).
        let own = searchKeyCommands + accessoryKeyCommands + selectionKeyCommands + shortcutKeyCommands
        // The Mac: Escape in a text box leaves the text for the bar (`MacTabRing.leaveTextKeys`); a second Escape ends
        // editing (`macEscapeAgain`).
        return own + MacTabRing.leaveTextKeys(after: own, in: self)
    }

    @objc func macEscapeAgain() { _ = objects.handleKey(.keyboardEscape) }

    private var shortcutKeyCommands: [UIKeyCommand] {
        EditorShortcut.all.filter { InkInputMode.policy.offers($0.action) }.map { s in
            var flags: UIKeyModifierFlags = []
            if s.modifiers.contains(.command) { flags.insert(.command) }
            if s.modifiers.contains(.shift) { flags.insert(.shift) }
            if s.modifiers.contains(.option) { flags.insert(.alternate) }
            if s.modifiers.contains(.control) { flags.insert(.control) }
            let input = switch s.input {
            case EditorShortcut.Key.home: UIKeyCommand.inputHome
            case EditorShortcut.Key.end: UIKeyCommand.inputEnd
            case EditorShortcut.Key.pageUp: UIKeyCommand.inputPageUp
            case EditorShortcut.Key.pageDown: UIKeyCommand.inputPageDown
            default: s.input
            }
            let command = UIKeyCommand(title: s.title, action: #selector(runShortcut(_:)), input: input,
                                       modifierFlags: flags, propertyList: s.action.rawValue)
            command.discoverabilityTitle = s.title
            // Keys the menu bar binds show there once, under their menu (`MacMenu.listOnce`).
            if s.isAlternate || MacMenu.bindsKey(input, flags) { command.attributes = .hidden }
            return command
        }
    }

    /// File > Close (Cmd-W) from the app menu, see `EditorMenu`.
    @objc func closeNotebookFromMenu(_ sender: Any?) {
        perform(.closeNotebook)
    }

    /// Cmd-F search, Cmd-G next match, Shift-Cmd-G previous match.
    private var searchKeyCommands: [UIKeyCommand] {
        [UIKeyCommand(title: "Find", action: #selector(findInNotebook), input: "f", modifierFlags: .command),
         UIKeyCommand(title: "Find Next", action: #selector(findNextMatch), input: "g", modifierFlags: .command),
         UIKeyCommand(title: "Find Previous", action: #selector(findPreviousMatch), input: "g", modifierFlags: [.command, .shift])]
    }

    /// Cmd-D duplicates the selection (Duplicate; copy, cut, paste and delete
    /// are the standard edit actions in EditorViewController+Selection.swift).
    private var selectionKeyCommands: [UIKeyCommand] {
        guard objects.hasSelection else { return [] }
        let d = UIKeyCommand(title: "Duplicate", action: #selector(duplicateSelection), input: "d", modifierFlags: .command)
        d.discoverabilityTitle = "Duplicate"
        d.attributes = .hidden // listed in the Edit menu with this key
        return [d]
    }

    @objc private func duplicateSelection() {
        guard session?.isReadOnly == false else { return }
        objects.duplicate()
    }

    // Edit > Find, Find Next, Find Previous (the Mac's menu bar; `canPerformMenuAction` enables them).
    override func find(_ sender: Any?) { findInNotebook() }
    override func findNext(_ sender: Any?) { findNextMatch() }
    override func findPrevious(_ sender: Any?) { findPreviousMatch() }

    @objc private func findInNotebook() { if topBar.searchButton.isEnabled { search.open() } }
    @objc private func findNextMatch() { if topBar.searchButton.isEnabled { search.findNext() } }
    @objc private func findPreviousMatch() { if topBar.searchButton.isEnabled { search.findPrevious() } }

    @objc private func runShortcut(_ command: UIKeyCommand) {
        guard let raw = command.propertyList as? String, let action = EditorShortcut.Action(rawValue: raw) else { return }
        perform(action)
    }

    /// Jump to Page: a page number, as in the `Go to Page` field.
    func askJumpToPage() {
        let count = session?.pages.count ?? 0
        guard count > 0 else { return }
        let alert = UIAlertController(title: "Jump to Page", message: "1 to \(count)", preferredStyle: .alert)
        alert.addTextField { f in
            f.keyboardType = .numberPad
            f.placeholder = "\(min(self.stack.currentIndex, count - 1) + 1)"
            f.accessibilityIdentifier = "jumpToPage.field"
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Go", style: .default) { [weak self, weak alert] _ in
            guard let self, let text = alert?.textFields?.first?.text, let n = Int(text) else { return }
            show(page: min(max(n, 1), count) - 1)
        })
        presentOnTop(alert)
    }

    func perform(_ action: EditorShortcut.Action) {
        // Read Only: no tools and no undo (zoom, sidebar and close still work).
        if isViewOnly, action.tool != nil || [.undo, .redo, .newPage, .text, .image, .writingTools, .stickyNote, .shapes,
                                              .underline, .link].contains(action) { return }
        // No ink input: the drawing tools' keys and Writing Tools do nothing (the Lasso's still works).
        if !InkInputMode.policy.offers(action) { return }
        if let tool = action.tool {
            select(tool)
            return
        }
        if let index = action.tabIndex {
            // Cmd-1 to Cmd-8: through the same safe close as tapping that tab.
            guard let tabs = host?.tabs.tabs, tabs.indices.contains(index), tabs[index].id != tabID,
                  topBar.tabBar.isEnabled else { return }
            requestExit(.switchTo(tabs[index].id))
            return
        }
        switch action {
        case .text:
            // The key switches to the tool (it does not toggle back).
            if topBar.textButton?.isEnabled == true, objects.mode != .text { objects.toggleTextMode() }
        case .image:
            if topBar.imageButton?.isEnabled == true { objects.pickPhoto() }
        // Like Text, these keys switch to the tool and do not toggle it back.
        case .stickyNote:
            if topBar.button(for: .stickyNote)?.isEnabled == true, objects.mode != .sticky {
                topBar.activeItem = nil
                objects.toggleStickyMode()
            }
        case .shapes:
            if topBar.button(for: .shapes)?.isEnabled == true, objects.mode != .shape {
                topBar.activeItem = nil
                objects.toggleShapeMode()
            }
        case .underline:
            if objects.mode == .text { objects.toggleTextTrait(.underline) }
        case .link:
            if objects.mode == .text { objects.askForLink(applyToShape: false) }
        case .undo: undo()
        case .redo: redo()
        case .newPage:
            if topBar.addPageButton.isEnabled, !isClosing { addPage(.after, style: nil) }
        case .zoomIn, .zoomOut, .actualSize, .zoomToFit:
            guard !pages.isEmpty else { return }
            let now = Double(stack.zoomFactor), most = Double(stack.maxZoomFactor)
            let factor: Double = switch action {
            case .zoomIn: EditorShortcut.zoomedIn(from: now, max: most)
            case .zoomOut: EditorShortcut.zoomedOut(from: now)
            case .actualSize: min(max(1 / Double(stack.fitScale), 1), most)
            default: 1
            }
            stack.zoom(factor: CGFloat(factor))
            refresh()
        case .writingTools: toolRowTapped(.writing)
        case .closeAllTabs:
            guard topBar.tabBar.isEnabled else { return }
            host?.editorCloseOtherTabs()
            requestExit(.closeTab)
        case .nextTab, .previousTab:
            guard let tabs = host?.tabs.tabs, tabs.count > 1, topBar.tabBar.isEnabled,
                  let i = tabs.firstIndex(where: { $0.id == tabID }) else { return }
            let j = (i + (action == .nextTab ? 1 : tabs.count - 1)) % tabs.count
            requestExit(.switchTo(tabs[j].id))
        case .firstPage, .lastPage, .nextPage, .previousPage:
            let count = session?.pages.count ?? 0
            guard count > 0 else { return }
            let now = min(stack.currentIndex, count - 1)
            let target = switch action {
            case .firstPage: 0
            case .lastPage: count - 1
            case .nextPage: min(now + 1, count - 1)
            default: max(now - 1, 0)
            }
            show(page: target)
        case .closeNotebook: requestExit(.closeTab)
        case .toggleSidebar:
            if topBar.sidebarButton.isEnabled { toggleSidebar() }
        case .lasso, .pen, .pencil, .highlighter, .eraser, .tape, .drawShape,
             .tab1, .tab2, .tab3, .tab4, .tab5, .tab6, .tab7, .tab8: break
        }
    }
}

// MARK: Gestures

extension EditorViewController: UIPencilInteractionDelegate {
    /// Two-finger double tap undoes, three-finger double tap redoes; Apple Pencil's
    /// double tap does what the system setting says (Settings > Apple Pencil).
    func installGestures() {
        let undoTap = UITapGestureRecognizer(target: self, action: #selector(twoFingerDoubleTap))
        undoTap.numberOfTouchesRequired = 2
        undoTap.numberOfTapsRequired = 2
        undoTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        let redoTap = UITapGestureRecognizer(target: self, action: #selector(threeFingerDoubleTap))
        redoTap.numberOfTouchesRequired = 3
        redoTap.numberOfTapsRequired = 2
        redoTap.allowedTouchTypes = undoTap.allowedTouchTypes
        undoTap.require(toFail: redoTap)
        for g in [undoTap, redoTap] {
            g.cancelsTouchesInView = false
            stack.addGestureRecognizer(g)
        }
        let pencil = UIPencilInteraction(delegate: self)
        view.addInteraction(pencil)
        squeezeAnchor.install(on: view)
    }

    @objc private func twoFingerDoubleTap() {
        guard canUseGestures else { return }
        undo()
    }

    @objc private func threeFingerDoubleTap() {
        guard canUseGestures else { return }
        redo()
    }

    private var canUseGestures: Bool { !isViewOnly && !isClosing && session != nil }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        // No ink input: every double tap action switches to or sets up a drawing tool.
        guard canUseGestures, InkInputMode.allowsInk else { return }
        AppTips.pencilDoubleTapped() // tip 1: the Pencil double taps, so it knows (onboarding L3)
        perform(pencilTap: UIPencilInteraction.preferredTapAction)
    }

    /// One Pencil double tap, as the system preference asks. `.showColorPalette` opens the colour
    /// picker of the selected slot, `.showInkAttributes` the thickness popover.
    func perform(pencilTap action: UIPencilPreferredAction) {
        switch action {
        case .switchEraser:
            select(tools.tool == .eraser ? tools.previousTool : .eraser)
        case .switchPrevious:
            select(tools.tool == .eraser ? tools.previousTool : (tools.tool == .lasso ? tools.lastWritingTool : tools.previousTool))
        case .showColorPalette:
            guard tools.tool.isInking, let i = tools.activePreset?.colorIndex,
                  let slot = options.control(id: "options.color.\(i)") else { return }
            showToolPopover(.color, from: slot)
        case .showInkAttributes:
            guard tools.tool.isInking, let i = tools.activePreset?.widthIndex,
                  let slot = options.control(id: "options.width.\(i)") else { return }
            showToolPopover(.thickness, from: slot)
        default:
            break
        }
    }
}

extension EditorViewController: MacTextEscapeAgain {}
