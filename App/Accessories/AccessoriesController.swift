import UIKit
import NibFormat
import NibEditing
import NibInk
import NibStroke
import NibInkFile

/// The editor's accessories: Zoom Window, Ruler and Time Keeper, plus
/// Presentation Mode. The tool row owns the `Accessories` menu and the accessory buttons; this
/// controller only gives them their actions (`setAccessoryAction(_:for:)`). Everything is built
/// the first time it is opened, so an editor that never uses an accessory pays nothing.
final class AccessoriesController {
    private weak var editor: EditorViewController?
    private(set) lazy var zoom = ZoomWindowController(editor: editor)
    private(set) lazy var ruler = RulerController(host: editor)
    private(set) lazy var timeKeeper = TimeKeeperController(host: editor)
    private var zoomBuilt = false, rulerBuilt = false, timeKeeperBuilt = false

    /// Accessories per editor view, for hooks that only know the view (the page long press menu).
    private static var byHost: [ObjectIdentifier: Weak] = [:]
    private struct Weak { weak var value: AccessoriesController? }

    init(editor: EditorViewController) {
        self.editor = editor
    }

    func install() {
        guard let editor else { return }
        let bar = editor.topBar
        bar.setAccessoryAction({ [weak self] in self?.toggleZoomWindow() }, for: .zoomWindow)
        bar.setAccessoryAction({ [weak self] in self?.toggleRuler() }, for: .ruler)
        bar.setAccessoryAction({ [weak self] in self?.toggleTimeKeeper() }, for: .timeKeeper)
        Self.byHost = Self.byHost.filter { $0.value.value != nil }
        Self.byHost[ObjectIdentifier(editor.view)] = Weak(value: self)
        PresentationCenter.shared.register(editor)
        AccessoriesDebug.apply(to: self)
    }

    var editorForDebug: EditorViewController? { editor }

    static func controller(for host: UIView) -> AccessoriesController? {
        byHost[ObjectIdentifier(host)]?.value
    }

    var isZoomWindowOpen: Bool { zoomBuilt && zoom.isOpen }
    var isRulerShown: Bool { rulerBuilt && ruler.isShown }
    var isTimeKeeperShown: Bool { timeKeeperBuilt && timeKeeper.isShown }

    // MARK: Actions

    func toggleZoomWindow() {
        if isZoomWindowOpen { zoom.close() } else { openZoomWindow(at: nil) }
    }

    /// Opening the zoom window picks the Writing tool and puts away the
    /// sidebar, the ruler and the time keeper.
    func openZoomWindow(at target: (PageID, CGPoint)?) {
        // No ink input: the zoom window is a pane to write in, so it never opens.
        guard let editor, editor.session?.isEditable == true, !editor.isViewOnly, InkInputMode.allowsInk else { return }
        if isRulerShown { ruler.hide() }
        if isTimeKeeperShown { timeKeeper.hide() }
        if editor.isSidebarShown {
            editor.setSidebar(shown: false)
            editor.topBar.sidebarButton.isSelected = false
        }
        if editor.topBar.activeItem != nil || ![.pen, .pencil, .highlighter].contains(editor.tools.tool) {
            editor.toolRowTapped(.writing)
        }
        zoomBuilt = true
        zoom.open(at: target)
    }

    func toggleRuler() {
        rulerBuilt = true
        if ruler.isShown { ruler.hide() } else {
            // No ink input: the ruler is a straight edge to draw along, so it never shows.
            guard InkInputMode.allowsInk else { return }
            if isZoomWindowOpen { zoom.close() }
            ruler.show()
        }
    }

    func toggleTimeKeeper() {
        timeKeeperBuilt = true
        if timeKeeper.isShown { timeKeeper.hide() } else { timeKeeper.show() }
        editor?.audio.refresh()
    }

    /// The editor is leaving (closing, another tab): nothing may keep running for it.
    func teardown() {
        if zoomBuilt { zoom.close() }
        if timeKeeperBuilt { timeKeeper.hide() }
    }
}

// MARK: Host

/// What the ruler and the time keeper need from the editor they sit on, so the same
/// controllers work in a notebook and on a whiteboard.
protocol AccessoryHost: AnyObject {
    /// The editor's root view: the ruler and the time keeper are its subviews.
    var accessoryRootView: UIView { get }
    /// The tool row; the time keeper sits 8 pt under it.
    var accessoryTopBar: UIView { get }
    var accessoryChromeStyle: UIUserInterfaceStyle { get }
    func accessoryPresent(_ controller: UIViewController)
    /// The view the ruler covers (the page stack, the board).
    var rulerSurface: UIView { get }
    /// Scrolls and zooms the surface; the ruler follows its zoom.
    var rulerScrollView: UIScrollView { get }
    /// Screen points per page point.
    var rulerScale: CGFloat { get }
    var rulerFingerDraws: Bool { get }
    func rulerInkStyle() -> RulerController.InkStyle?
    /// Commits a straight line from `a` to `b` (points in `view`) as one undoable stroke.
    func rulerCommitLine(from a: CGPoint, to b: CGPoint, in view: UIView, style: RulerController.InkStyle)
}

extension EditorViewController: AccessoryHost {
    var accessoryRootView: UIView { view }
    var accessoryTopBar: UIView { topBar }
    var accessoryChromeStyle: UIUserInterfaceStyle { chromeStyle }
    func accessoryPresent(_ controller: UIViewController) { presentOnTop(controller) }
    var rulerSurface: UIView { stack }
    var rulerScrollView: UIScrollView { stack.scroll }
    var rulerScale: CGFloat { stack.bakedScale * stack.scroll.zoomScale }
    var rulerFingerDraws: Bool { stack.fingerDraws }

    func rulerInkStyle() -> RulerController.InkStyle? {
        guard !isViewOnly, !laser.isActive else { return nil }
        guard !stack.isInkBlocked, stack.overlayMode == .off else { return nil }
        // Tape strokes become strips (TapeController), which a ruler line would skip: its line was invisible ink.
        guard tools.tool != .tape else { return nil }
        // A tool that draws with Nib Ink draws a Nib Ink line, sized for the page on screen as a stroke there is.
        let pageWidth = session.flatMap { s in s.pages.indices.contains(stack.currentIndex) ? s.pages[stack.currentIndex].size.w : nil }
        // Only an inking tool draws a line (not the eraser, lasso or Draw Shape).
        guard let engine = stack.engineStyle.map({ InkEngine.style($0, pageWidth: Double(pageWidth ?? 0)) }) else { return nil }
        return RulerController.InkStyle(engine: engine)
    }

    /// The line goes to the page under `a`.
    func rulerCommitLine(from a: CGPoint, to b: CGPoint, in view: UIView, style: RulerController.InkStyle) {
        guard let session else { return }
        for page in session.pages {
            guard let slot = stack.slot(for: page.id) else { continue }
            let pa = view.convert(a, to: slot.overlay)
            guard slot.overlay.bounds.contains(pa), page.isWritable, page.ink != nil else { continue }
            let pb = view.convert(b, to: slot.overlay)
            let line = RulerLine.engineStroke(from: slot.overlay.page(pa), to: slot.overlay.page(pb), style: style.engine)
            // A Nib Ink line: any pending pen lift lands first, and the slot's surface shows the new stroke.
            flushPendingEngineCommit()
            guard let now = session.pages.first(where: { $0.id == page.id })?.ink else { return }
            let next = now.appending(line)
            session.commit(page.id, to: next, actionName: "Ink")
            slot.adoptEngineStrokes(of: next)
            scheduleThumbnailRefresh(page.id)
            return
        }
    }
}

// MARK: Hooks from the editor

extension EditorViewController {
    /// Hook (EditorViewController.swift, viewDidLoad): gives the tool row's accessory buttons their actions.
    func installAccessories() {
        accessories.install()
    }

    /// Hook (EditorViewController+Keyboard.swift): R ruler, K time keeper,
    /// L laser pointer.
    var accessoryKeyCommands: [UIKeyCommand] {
        // No ink input: no Ruler key (the ruler is for drawing along).
        (InkInputMode.policy.shows(ChromeLayout.Accessory.ruler)
            ? [UIKeyCommand(title: "Ruler", action: #selector(accessoryKeyRuler), input: "r", modifierFlags: [])] : [])
        + [UIKeyCommand(title: "Time Keeper", action: #selector(accessoryKeyTimeKeeper), input: "k", modifierFlags: []),
           UIKeyCommand(title: "Laser Pointer", action: #selector(accessoryKeyLaser), input: "l", modifierFlags: [])]
    }

    @objc func accessoryKeyRuler() {
        guard !isViewOnly, session != nil else { return }
        accessories.toggleRuler()
    }

    @objc func accessoryKeyTimeKeeper() {
        guard session != nil else { return }
        accessories.toggleTimeKeeper()
    }

    @objc func accessoryKeyLaser() {
        guard !isViewOnly, session != nil, topBar.button(for: .laser)?.isEnabled == true else { return }
        if laser.isActive {
            topBar.activeItem = nil
        } else {
            laserTapped()
        }
    }
}

extension ObjectsController {
    /// Hook (ObjectsController+Clipboard.swift, page long press menu): `Zoom` opens the
    /// zoom window at the pressed point.
    func zoomMenuItem(on pageID: PageID, at point: CGPoint) -> UIMenuElement? {
        guard InkInputMode.allowsInk, let accessories = AccessoriesController.controller(for: hostView) else { return nil }
        return UIAction(title: "Zoom") { _ in accessories.openZoomWindow(at: (pageID, point)) }
    }
}
