import UIKit
import NibFormat
import NibEditing
import NibInkFile

// Presentation: Share > Present on a Display picks what an external display
// (AirPlay, HDMI, USB-C) shows:
// - Whole Screen: the system's own mirroring (the app hides its external window).
// - Your View: the page area as the presenter sees it, following zoom and scroll, without any
//   interface.
// - Full Page: the whole current page, fitted, without interface or zoom.
// The audience view is drawn with the editor's own `PageSlotView` (tiled paper, PencilKit
// ink, objects), and the editor's laser overlay is reused for the pointer. Nothing runs without a display.

/// Keeps the presentation mode, the editor windows that can present, and the external displays.
final class PresentationCenter {
    static let shared = PresentationCenter()

    private(set) var mode: PresentationMode
    private var editors: [WeakEditor] = []
    private weak var chosenSource: EditorViewController?
    private var audiences: [WeakAudience] = []
    private struct WeakEditor { weak var value: EditorViewController? }
    private struct WeakAudience { weak var value: AudienceViewController? }

    private init() {
        mode = PresentationMode(rawValue: UserDefaults.standard.string(forKey: "presentation.mode") ?? "") ?? .default
        #if DEBUG
        simulatesPresenting = ProcessInfo.processInfo.arguments.contains("-NibSimulateMirroring")
        #endif
    }

    func setMode(_ m: PresentationMode) {
        mode = m
        UserDefaults.standard.set(m.rawValue, forKey: "presentation.mode")
        refreshAudiences()
    }

    func register(_ editor: EditorViewController) {
        editors = editors.filter { $0.value != nil }
        editors.append(WeakEditor(value: editor))
        refreshAudiences()
    }

    /// The window that presents. Defaults to the editor opened last that is still open.
    var source: EditorViewController? {
        if let chosenSource, chosenSource.viewIfLoaded?.window != nil { return chosenSource }
        return editors.reversed().compactMap(\.value).first { $0.viewIfLoaded?.window != nil }
            ?? editors.reversed().compactMap(\.value).first
    }

    func presentFromThisWindow(_ editor: EditorViewController) {
        chosenSource = editor
        refreshAudiences()
    }

    var hasExternalDisplay: Bool { audiences.contains { $0.value != nil } }

    /// Posted on the main queue when `isPresenting` may have changed (a display connected or left).
    static let didChange = Notification.Name("NibPresentationDidChange")

    /// An external display is connected: HDMI or USB-C, AirPlay mirroring, or Nib's own presentation on it
    /// (every one of them opens the external display scene). The tool row shows the Laser Pointer meanwhile.
    var isPresenting: Bool { hasExternalDisplay || simulatesPresenting }

    /// DEBUG: `-NibSimulateMirroring` at launch, or `mirror on|off` in the editor's `debug.cmd`, stands in
    /// for a display (the simulator has no AirPlay or external display that a UI test can attach).
    var simulatesPresenting = false {
        didSet { if simulatesPresenting != oldValue { NotificationCenter.default.post(name: Self.didChange, object: self) } }
    }

    var liveEditorCount: Int { editors.compactMap(\.value).filter { $0.viewIfLoaded?.window != nil }.count }

    func attach(_ audience: AudienceViewController) {
        audiences = audiences.filter { $0.value != nil }
        audiences.append(WeakAudience(value: audience))
        audience.update(source: source, mode: mode)
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    func detach(_ audience: AudienceViewController) {
        audiences = audiences.filter { $0.value != nil && $0.value !== audience }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    func refreshAudiences() {
        audiences = audiences.filter { $0.value != nil }
        for a in audiences { a.value?.update(source: source, mode: mode) }
    }
}

// MARK: Share menu

extension EditorViewController {
    /// Share > Present on a Display: the three modes as one choice (the current one checked, its name
    /// as the row's subtitle), and Present from This Window when an external display and two editor
    /// windows are open.
    func presentationMenu() -> UIMenu {
        let center = PresentationCenter.shared
        let modes = PresentationMode.allCases.map { m in
            UIAction.nib("present.\(m.rawValue)", m.title, subtitle: m.subtitle, state: center.mode == m ? .on : .off) {
                center.setMode(m)
            }
        }
        var children: [UIMenuElement] = [UIMenu(options: [.displayInline, .singleSelection], children: modes)]
        if center.hasExternalDisplay, center.liveEditorCount > 1 {
            let isSource = center.source === self
            children.append(UIMenu(options: .displayInline, children: [
                UIAction.nib("present.fromThisWindow", "Present from This Window", image: NibIcon.image("macwindow"),
                             state: isSource ? .on : .off) { [weak self] in
                    if let self { center.presentFromThisWindow(self) }
                },
            ]))
        }
        return UIMenu.nib("share.present", "Present on a Display", subtitle: center.mode.title,
                          image: NibIcon.image("presenter"), children: children)
    }
}

// MARK: External display scene

/// The external display scene. `NibAppDelegate` (App/System/SystemRequests.swift, shared with the
/// quick actions) hands it this delegate class.
final class PresentationSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var audience: AudienceViewController?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        let audience = AudienceViewController()
        audience.onWantsWindow = { [weak window] shown in window?.isHidden = !shown }
        window.rootViewController = audience
        self.window = window
        self.audience = audience
        window.isHidden = !PresentationCenter.shared.mode.drawsOwnView
        PresentationCenter.shared.attach(audience)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        if let audience { PresentationCenter.shared.detach(audience) }
        audience?.stop()
        window = nil
        audience = nil
    }
}

// MARK: Audience view

/// What the audience sees: the source editor's pages, no interface. In `Whole Screen` the
/// window hides so the system mirrors the screen instead.
final class AudienceViewController: UIViewController {
    var onWantsWindow: ((Bool) -> Void)?
    let audienceView = AudienceView()

    override func loadView() {
        view = audienceView
    }

    func update(source: EditorViewController?, mode: PresentationMode) {
        onWantsWindow?(mode.drawsOwnView)
        audienceView.follow(source: mode.drawsOwnView ? source : nil, mode: mode)
    }

    func stop() {
        audienceView.follow(source: nil, mode: .mirrorEntireScreen)
    }
}

final class AudienceView: UIView {
    private weak var source: EditorViewController?
    private var mode = PresentationMode.default
    /// Holds the page slots at `bakedScale`; its transform covers zoom changes until the next bake.
    private let container = UIView()
    private var slots: [PageID: PageSlotView] = [:]
    private var revisions: [PageID: UInt64] = [:]
    private var bakedScale: CGFloat = 0
    private var observations: [NSKeyValueObservation] = []
    private var undoObservers: [NSObjectProtocol] = []
    private var bakeTask: Task<Void, Never>?
    private var openWait: Task<Void, Never>?
    private let laserOverlay = LaserOverlayView()
    private var laserObserver: TouchObserver?
    /// Audience points per layout point, and the offset, of the last layout.
    private var fit: (scale: CGFloat, offset: CGPoint) = (1, .zero)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        accessibilityIdentifier = "presentation.audience"
        container.layer.anchorPoint = .zero
        container.isUserInteractionEnabled = false
        addSubview(container)
        laserOverlay.isUserInteractionEnabled = false
        addSubview(laserOverlay)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func follow(source new: EditorViewController?, mode: PresentationMode) {
        let changed = new !== source
        self.mode = mode
        if changed {
            unobserve()
            source = new
            slots.values.forEach { $0.removeFromSuperview() }
            slots = [:]
            revisions = [:]
            bakedScale = 0
            if new != nil { observeWhenOpen() }
        }
        relayout(force: true)
    }

    /// An editor registers before its notebook has opened: wait for the session (at most 30 s).
    private func observeWhenOpen() {
        guard let source else { return }
        if source.session != nil { return observe() }
        openWait?.cancel()
        openWait = Task { [weak self, weak source] in
            for _ in 0..<150 {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self, let source, self.source === source else { return }
                if source.session != nil {
                    observe()
                    relayout(force: true)
                    return
                }
            }
        }
    }

    private func observe() {
        guard let source, let session = source.session else { return }
        let scroll = source.stack.scroll
        observations = [
            scroll.observe(\.contentOffset, options: []) { [weak self] _, _ in MainActor.assumeIsolated { self?.relayout(force: false) } },
            scroll.observe(\.zoomScale, options: []) { [weak self] _, _ in MainActor.assumeIsolated { self?.relayout(force: false) } },
            scroll.observe(\.contentSize, options: []) { [weak self] _, _ in MainActor.assumeIsolated { self?.relayout(force: false) } },
        ]
        for name in [Notification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            undoObservers.append(NotificationCenter.default.addObserver(forName: name, object: session.undoManager, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.refreshInk() }
            })
        }
        // The laser: a passive observer on the presenter's page stack (never recognises, never
        // delays the presenter's touches), forwarding to the laser overlay here.
        let observer = TouchObserver()
        observer.onTouches = { [weak self] phase, touches in self?.laserTouch(phase, touches) }
        source.stack.addGestureRecognizer(observer)
        laserObserver = observer
    }

    private func unobserve() {
        observations.forEach { $0.invalidate() }
        observations = []
        undoObservers.forEach(NotificationCenter.default.removeObserver)
        undoObservers = []
        if let laserObserver { laserObserver.view?.removeGestureRecognizer(laserObserver) }
        laserObserver = nil
        laserOverlay.clear()
        bakeTask?.cancel()
        openWait?.cancel()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        laserOverlay.frame = bounds
        relayout(force: true)
    }

    /// The pages to show, in layout points, and the rect to fit.
    private func target() -> (indices: [Int], visible: CGRect)? {
        guard let source, let session = source.session, !session.pages.isEmpty else { return nil }
        let stack = source.stack
        let rects = stack.layout.rects
        guard !rects.isEmpty, rects.count == session.pages.count else { return nil }
        switch mode {
        case .mirrorFullPage, .mirrorEntireScreen:
            let i = min(stack.currentIndex, rects.count - 1)
            return ([i], rects[i])
        case .mirrorPresenterPage:
            // The page area as the presenter sees it (the stack's visible rect, below the capsule).
            let s = stack.bakedScale
            let v = stack.scroll.convert(stack.scroll.bounds, to: stack.content)
            let visible = CGRect(x: v.minX / s, y: v.minY / s, width: v.width / s, height: v.height / s)
            let indices = rects.indices.filter { rects[$0].intersects(visible) }
            return (indices.isEmpty ? [min(stack.currentIndex, rects.count - 1)] : indices, visible)
        }
    }

    private func relayout(force: Bool) {
        guard bounds.width > 0, let source, let session = source.session, let t = target() else {
            container.isHidden = true
            return
        }
        container.isHidden = false
        let margin: CGFloat = mode == .mirrorFullPage ? 0.04 : 0
        let inset = CGSize(width: bounds.width * (1 - 2 * margin), height: bounds.height * (1 - 2 * margin))
        var f = presentationFit(visible: t.visible, into: inset)
        f.offset.x += bounds.width * margin
        f.offset.y += bounds.height * margin
        fit = f
        if bakedScale == 0 || force { bakedScale = f.scale }
        let rects = source.stack.layout.rects
        // Slots for the shown pages (others go), placed at the baked scale.
        let wanted = Set(t.indices.map { session.pages[$0].id })
        for (id, slot) in slots where !wanted.contains(id) {
            slot.removeFromSuperview()
            slots[id] = nil
            revisions[id] = nil
        }
        for i in t.indices {
            let page = session.pages[i]
            let r = rects[i]
            let frame = CGRect(x: r.minX * bakedScale, y: r.minY * bakedScale, width: r.width * bakedScale,
                               height: r.height * bakedScale)
            let slot: PageSlotView
            if let s = slots[page.id] { slot = s } else {
                slot = PageSlotView()
                slot.isUserInteractionEnabled = false
                slot.assetRoot = source.stack.assetRoot
                container.addSubview(slot)
                slots[page.id] = slot
            }
            if slot.frame.size != frame.size || force {
                slot.frame = frame
                slot.apply(scale: bakedScale, page: page)
            } else {
                slot.frame.origin = frame.origin
            }
            if revisions[page.id] != session.revision(of: page.id) || force { load(slot, page) }
        }
        // Zoom between bakes is a transform; the paper re-renders sharp once the zoom settles.
        let ratio = f.scale / bakedScale
        container.transform = CGAffineTransform(scaleX: ratio, y: ratio)
        container.layer.position = f.offset
        container.bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        for slot in slots.values {
            slot.updateViewport(visible: convert(bounds, to: slot))
        }
        if abs(ratio - 1) > 0.02 { scheduleBake() }
    }

    private func load(_ slot: PageSlotView, _ page: EditorPage) {
        slot.show(ink: page.ink ?? NibDrawing())
        slot.showObjects(page, scale: bakedScale)
        revisions[page.id] = source?.session?.revision(of: page.id)
    }

    private func scheduleBake() {
        bakeTask?.cancel()
        bakeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self else { return }
            bakedScale = 0
            relayout(force: true)
        }
    }

    /// A page changed (a stroke ended, undo, lasso): new ink on the shown slots.
    private func refreshInk() {
        guard let session = source?.session else { return }
        for (id, slot) in slots {
            guard let i = session.index(of: id), revisions[id] != session.revision(of: id) else { continue }
            load(slot, session.pages[i])
        }
    }

    // MARK: Laser

    private func laserTouch(_ phase: UITouch.Phase, _ touches: [UITouch]) {
        guard let source, source.laser.isActive, let touch = touches.last else { return }
        let stack = source.stack
        let s = stack.bakedScale
        let c = touch.location(in: stack.content)
        let p = CGPoint(x: c.x / s * fit.scale + fit.offset.x, y: c.y / s * fit.scale + fit.offset.y)
        switch phase {
        case .began: laserOverlay.begin(at: p, mode: source.tools.laserMode)
        case .moved: laserOverlay.move(to: p)
        default: laserOverlay.end()
        }
    }
}
