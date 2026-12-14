import UIKit
import SwiftUI
import NibFormat
import NibEditing
import NibStore
import NibSearch

/// Where an editor goes once its notebook is safely closed.
enum EditorExit: Equatable {
    /// Back to the library; the tabs stay.
    case home
    /// Its tab closes; the neighbour tab opens, or Home when it was the last.
    case closeTab
    /// Another tab of the window opens.
    case switchTo(String)
    /// The notebook could not be opened: its tab goes.
    case openFailed
    /// Open in New Window (tab menu, or the tab pulled out of the row): the tab closes here and the
    /// notebook opens in a new window (a notebook is open in one window at a time).
    case newWindow
    /// A Markdown note followed a link: this tab shows the note at `path` (library-relative) instead, so a link
    /// opens in the same tab. The note being left saved first, like every other exit.
    case replace(path: String, title: String, notebookID: String)
    /// The document switches kind in place (Document, Hybrid, Markdown: LibraryStore+KindSwitch.swift): once it saved
    /// and closed, the tabs container runs the switch job of this id and shows the result in the same tab.
    case switchKind(String)

    /// Home or another tab: a tab tapped while the notebook saves on its way out can still change where it goes.
    var canRetarget: Bool {
        switch self {
        case .home, .switchTo: true
        default: false
        }
    }
}

/// What an editor asks of the window's tab container.
@MainActor
protocol EditorTabsHost: AnyObject {
    var tabs: DocumentTabs { get }
    /// Where the window's tab row is scrolled, kept across the editors of its tabs.
    var tabRow: TabRowMemory { get }
    func editor(_ editor: any TabDocumentEditor, didExit exit: EditorExit, page: PageID?)
    func editor(_ editor: any TabDocumentEditor, opened title: String, notebookID: String)
    func editor(_ editor: any TabDocumentEditor, isOnPage page: PageID)
    /// A switch to tab `id` was asked for (nil: not to a notebook tab any more); the notebook may close a while yet.
    func editorWillLeave(_ editor: any TabDocumentEditor, to id: String?)
    /// A finger came down on tab `id`: its tap (the switch) may follow at the lift.
    func editorMayLeave(_ editor: any TabDocumentEditor, to id: String)
    /// That touch ended without a tap.
    func editorStays(_ editor: any TabDocumentEditor, from id: String)
    /// The X of a tab that is not active (no session to close).
    func editorCloseTab(_ id: String)
    func editorCloseOtherTabs()
    /// A tab was dragged to another place in the row.
    func editorMoveTab(from: Int, to: Int)
    /// The notebook's title was changed from the tab menu (the live package has the new title).
    func editorRenamed(_ editor: any TabDocumentEditor, to title: String) async -> String?
    /// `editorRenamed` for a name the app gave (a Markdown note named from its first line): links to the note are not
    /// offered for update, since the user renamed nothing.
    func editorAutoNamed(_ editor: any TabDocumentEditor, to title: String) async -> String?
    func editorMoveNotebook(_ editor: any TabDocumentEditor)
    /// Tags...: the document's tags (`TagSheet`, the library's sheet).
    func editorEditTags(_ editor: any TabDocumentEditor)
    /// A tab that is not active was pulled out of the row: it opens in a new window.
    func editorMoveTabToNewWindow(_ id: String)
    /// Keep editors: whether leaving through `exit` keeps this editor open (`KeptEditorPool`) after its save.
    func keepsEditor(_ editor: any TabDocumentEditor, on exit: EditorExit) -> Bool
}

/// One window's editor: the document tabs and one live `EditorViewController` (one open
/// `NotebookSession`) for the active tab. With Keep editors (`-NibKeepEditors YES`) the editors of recently left tabs
/// stay open too, hidden (`KeptEditorPool`); otherwise what follows holds. Switching tabs closes the current session through the
/// editor's safe close (it saves; on failure the editor stays with the Not Saved sheet and the tab
/// does not change), then opens the other notebook at the page its tab remembers.
///
/// Only one session is live at a time, except for the moment of a switch: the next notebook opens while the one
/// being left saves (about 20 ms each on the simulator), and a prefetched notebook the switch did not go to is
/// closed again unchanged. Keeping the others open would hold their packages (file presenters, autosave, closing on
/// window close and quit) for every tab; nothing is unsaved while a tab sleeps.
final class EditorTabsController: UIViewController, EditorTabsHost, KeptEditorHost {
    let seam: EditorSeam
    let store: LibraryStore
    private var editor: (any TabDocumentEditor)?
    /// Faster tab switch: the next tab's notebook, opening while the one being left saves (it used to open only
    /// after the save). Handed to the next editor; closed again when the switch goes elsewhere.
    private var prefetch: Prefetch?
    /// The editor being left has closed and the switch waits (`TabSwitchMotion.maxPrefetchWait` at most) for the
    /// prefetched notebook, so the next editor builds its pages in the same pass as itself.
    private var waitsForPrefetch = false
    /// Dropped prefetches still closing, by tab: the same notebook opens again only after its close (one package
    /// per notebook at a time).
    private var closingPrefetches: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    /// The container itself is changing the tab list: do not react to it as an outside change.
    private var isApplying = false
    let tabRow = TabRowMemory()
    /// Kind switches waiting for their editor to close (`EditorExit.switchKind`), by id.
    private var kindSwitches: [String: @MainActor (LibraryStore) async throws -> LibraryStore.KindSwitched] = [:]
    /// A switch is running: the tab shows nothing until its result opens.
    private(set) var switchingKind = false

    init(seam: EditorSeam, store: LibraryStore) {
        self.seam = seam
        self.store = store
        super.init(nibName: nil, bundle: nil)
        // Field log (open, create): SwiftUI made the cover's content.
        FieldPerf.mark("tabsInit")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var tabs: DocumentTabs { seam.tabs }

    /// The status bar sits on the editor's neutral bar, which follows the appearance (light
    /// material in light mode), so its text does too: dark on light, white on dark. It was always
    /// white for the old blue tab row.
    override var preferredStatusBarStyle: UIStatusBarStyle { .default }

    override func viewDidLoad() {
        FieldPerf.mark("tabsLoad")
        super.viewDidLoad()
        view.backgroundColor = EditorPalette.surround
        TabSwitchProbe.shared?.attach(to: view)
        KeptEditorProbe.attach(to: view) { [weak self] in
            guard let self, let last = seam.tabs.tabs.last else { return }
            seam.releaseItem(store.url(of: last))
        }
        // The field log's library touch witness never sees touches in the editor (finger ink).
        TapClock.exclude(view)
        seam.editorObserver = { [weak self] in self?.tabsChanged() }
        seam.keptEditors.host = self
        NotificationCenter.default.addObserver(self, selector: #selector(appWillTerminate),
                                               name: UIApplication.willTerminateNotification, object: nil)
        // A place for the tab already on screen (a search hit in an open item): its editor shows it now.
        NotificationCenter.default.addObserver(self, selector: #selector(placeSet(_:)), name: OpenPlaces.didSet, object: nil)
        // Apple Account changed with the library in iCloud (plan C1): save and go back to the library.
        NotificationCenter.default.addObserver(self, selector: #selector(closeForAccountChange),
                                               name: StorageSession.closeEditorsNotification, object: nil)
        // iPadOS ends apps in the background without willTerminate: the live tab's zoom and scroll are saved here.
        NotificationCenter.default.addObserver(self, selector: #selector(sceneDidEnterBackground(_:)),
                                               name: UIScene.didEnterBackgroundNotification, object: nil)
        // Opened from the library: the notebook started opening at the tap (`Prefetch.openAhead`), so the editor
        // places its pages before the cover's first frame instead of showing a spinner on bare paper.
        prefetch = seam.openAhead
        seam.openAhead = nil
        showActive()
    }

    /// `viewWillAppear` ran once (the presentation).
    private var hasAppeared = false

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Field perf (an open or create from the library): the editor's slide-up starts, with the tabs open by then.
        FieldPerf.mark("coverStart")
        FieldPerf.set("tabs", Double(seam.tabs.count))
        var top: UIViewController = self
        while let parent = top.parent { top = parent }
        // Each presentation makes a new controller, so its first appearance is the presentation; later ones come back
        // from a cover over it.
        let presents = !hasAppeared
        hasAppeared = true
        // The library's slide (`LibrarySlide.present` asked for it), the one way the editor comes up over the library.
        let requested = presents && LibrarySlide.take()
        #if DEBUG
        if presents, LibrarySlide.inUse == .slide, !requested {
            let age = LibrarySlide.requestAge.map { String(format: " (request %.1f s old)", $0) } ?? " (no request)"
            assertionFailure("The editor was presented without LibrarySlide.present (rule: library to editor is always the slide)\(age)")
        }
        #endif
        // SwiftUI forwards the appearance to this child with `animated` false; the coordinator knows.
        let coordinator = presents && top.isBeingPresented ? transitionCoordinator : nil
        let animated = coordinator?.isAnimated ?? false
        let sped = coordinator.map { LibrarySlide.retime($0) } ?? 1
        CoverPerf.willAppear(view, container: coordinator?.containerView.layer, animated: animated,
                             window: top.presentingViewController?.view.window?.layer, speed: sped, tabs: seam.tabs.count)
        CoverPerf.note("style", Double(top.modalPresentationStyle.rawValue))
        // Over full screen the presented editor still owns the status bar (its style and Settings > Status Bar).
        if presents, LibrarySlide.keepsLibrary(top) {
            top.modalPresentationCapturesStatusBarAppearance = true
            top.setNeedsStatusBarAppearanceUpdate()
        }
        if let coordinator, animated {
            CoverPerf.expectTransitionEnd()
            LibrarySlide.began()
            coordinator.animate(alongsideTransition: nil) { [weak self, weak top] _ in
                // Field log: whether the page showed paper and ink when the editor came to rest (it should).
                if let e = self?.editor as? EditorViewController, let r = e.fieldReadiness(page: nil) {
                    CoverPerf.note("readyAtRest", r.paperShown && r.ink ? 1 : 0)
                }
                CoverPerf.transitionEnded()
                if let top { LibrarySlide.hideLibrary(under: top) }
                LibrarySlide.landed()
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        var top: UIViewController = self
        while let parent = top.parent { top = parent }
        // The cover itself leaves (not a cover presented over it): whatever took the editor away, the library under it
        // shows again, and the editor slides down at the pace it came up (`LibrarySlide.retimeDown`).
        guard top.isBeingDismissed else { return }
        LibrarySlide.showLibrary()
        LibrarySlide.retimeDown(top, coordinator: transitionCoordinator ?? top.transitionCoordinator)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        LibrarySlide.showLibrary()
        LibrarySlide.downEnded()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        FieldPerf.mark("coverEnd")
        // The first editor of the process is up (a launch with restored tabs).
        LaunchTrace.mark("launch.editorShown")
        CoverPerf.didAppear()
        PaperTrail.note("coverShown")
    }

    /// Keep editors: the window's editors all close (Apple Account change); nothing is kept from now.
    private var keepsNothing = false
    /// The account change's message about pinned kept notebooks was shown.
    private var toldAccountPinned = false
    /// Keep editors: the live editor's next exit closes it for real (Add Lock and Remove Lock convert the files next).
    var closesNextExit = false

    @objc private func closeForAccountChange() {
        keepsNothing = true
        seam.keptEditors.releaseAll("account changed")
        // Pinned kept notebooks (work not saved) stay: the library waits for them (`StorageSetup.identityChanged`), and
        // the user is told once which to open.
        let pinned = seam.keptEditors.pinnedTitles
        if !pinned.isEmpty, !toldAccountPinned {
            toldAccountPinned = true
            KeptEditorPool.tell(title: "Notebook Not Saved", message: KeptNotebookBusy(unsaved: pinned).errorDescription ?? "")
        }
        rememberPlace()
        store.saveTabsNow(seam)
        if let editor { editor.requestExit(.home) } else if seam.showsEditor { leave() }
    }

    @objc private func appWillTerminate() {
        rememberPlace()
        store.saveTabsNow(seam)
    }

    @objc private func sceneDidEnterBackground(_ note: Notification) {
        guard let scene = note.object as? UIScene, scene === view.window?.windowScene else { return }
        rememberPlace()
        store.saveTabsNow(seam)
    }

    /// The cover went away (Home, or dismissed from outside): the live editor saves and closes.
    func teardown() {
        dropCover()
        waitsForPrefetch = false
        dropPrefetch()
        seam.editorObserver = nil
        rememberPlace()
        // Keep editors: the kept editors' hidden views leave with this container; Home parked the live editor after its
        // save, and it waits in the window's pool too, for the next presentation.
        for e in keptChildren { detach(e) }
        if let e = editor, e.isParked {
            detach(e)
            editor = nil
            if !keepsNothing, !closesNextExit, let tab = seam.tabs.tab(e.tabID) {
                seam.keptEditors.scene = view.window?.windowScene ?? seam.windowScene ?? seam.keptEditors.scene
                seam.keptEditors.keep(e, tab: tab)
            } else {
                e.evictKept(itemGone: !FileManager.default.fileExists(atPath: e.keptFile.path))
            }
        } else {
            editor?.teardown()
        }
        if seam.keptEditors.host === self { seam.keptEditors.host = nil }
        store.saveTabsNow(seam)
    }

    // MARK: Keep editors

    /// Kept editors whose hidden views are in this container (not the live one).
    private var keptChildren: [any TabDocumentEditor] {
        children.compactMap { $0 as? any TabDocumentEditor }.filter { $0 !== editor }
    }

    private func detach(_ e: any TabDocumentEditor) {
        guard e.parent === self else { return }
        e.willMove(toParent: nil)
        e.view.removeFromSuperview()
        e.removeFromParent()
    }

    /// A kept editor's view, hidden in place: no pointer, focus or accessibility (hidden views get none), no size
    /// following (laid out again only when shown), ink surfaces paused.
    private func hideKept(_ e: any TabDocumentEditor) {
        let v: UIView = e.view
        v.layer.removeAllAnimations()
        v.isHidden = true
        v.alpha = 1
        if v.tag == TabSwitchMotion.heldTag { v.tag = 0 }
        v.isUserInteractionEnabled = true
        v.accessibilityElementsHidden = true
        v.autoresizingMask = []
        e.setKeptHidden(true)
    }

    /// The kept editor whose view is `v` (a switch's cover may be one).
    private func keptChild(for v: UIView) -> (any TabDocumentEditor)? {
        keptChildren.first { $0.view === v }
    }

    /// A cover's view goes: a kept editor's is hidden, any other leaves the container.
    private func retire(_ v: UIView) {
        if let e = keptChild(for: v) { hideKept(e) } else { v.removeFromSuperview() }
    }

    func keptEditorLeaves(_ e: any TabDocumentEditor) {
        guard e.parent === self, e !== editor else { return }
        if cover === e.view || fading.contains(where: { $0 === e.view }) || retiring === e.view { dropCover() }
        detach(e)
    }

    /// The live tab's page, zoom and scroll, so a relaunch opens it as it was.
    private func rememberPlace() {
        guard let e = editor as? EditorViewController, let place = e.tabPlace else { return }
        apply { $0.setPlace(page: place.page, spot: place.spot, for: e.tabID) }
        rememberNotebookPlace(e)
    }

    /// The notebook's place on this device, for its next open from the library (also after its tab closed).
    private func rememberNotebookPlace(_ e: EditorViewController) {
        guard let (id, place) = e.notebookPlace else { return }
        store.rememberPlace(place, for: id)
    }

    private func apply(_ change: (inout DocumentTabs) -> Void) {
        isApplying = true
        defer { isApplying = false }
        var t = seam.tabs
        change(&t)
        seam.tabs = t
    }

    /// Back to the library (`change` first): the editor slides down (`LibrarySlide.dismiss`).
    private func leave(_ change: (inout DocumentTabs) -> Void = { _ in }) {
        isApplying = true
        defer { isApplying = false }
        LibrarySlide.dismiss(seam, change)
    }

    /// Closes a tab: the next one shows, or the library comes back when it was the last.
    private func close(_ id: String) {
        var t = seam.tabs
        t.close(id)
        guard t.active != nil else { return leave { $0.close(id) } }
        apply { $0.close(id) }
        showActive()
    }

    // MARK: Tab switch

    /// Tab switch without a flicker. The next tab's editor is new: for about
    /// 100 to 250 ms its page area showed the bare surround (near black in dark mode) and a spinner, then blank paper,
    /// then the paper's tiles and the ink one after the other. The old editor's own view now stays on top, as it is,
    /// until the new notebook is open, then fades out over `TabSwitchMotion.fade` while the new page draws. Nothing is
    /// drawn for it, so the switch costs no time. Not a snapshot view: once the old editor left the window, its mirrored
    /// paper tiles and Metal ink dropped out in patches (simulator frames). The bars under it are the same in both (the
    /// tapped tab is already active in the old row), so only the page changes.
    private var cover: UIView?
    /// Covers still fading out (a tab tapped during a fade): they finish over the next held view.
    private var fading: [UIView] = []
    /// The old page after a cut: hidden at the cut, removed (and its editor freed) once the frame after the cut is on
    /// screen. Removing it at the cut released the whole old editor (pages, ink surfaces, tiles) in the cut's own main
    /// thread turn, 37 to 67 ms on the simulator, and with the head start's earlier cut that work often came before the
    /// cut's frame (paired runs). With `headStartOff` it goes at the cut, as before.
    private var retiring: UIView?
    private var coverLink: CADisplayLink?
    private var coverStart: CFTimeInterval = 0

    private func hold(_ old: UIView) {
        retireNow()
        coverLink?.invalidate()
        cover = nil
        flush = .idle
        pagesPlacedAt = nil
        holdToken = FieldPerf.token
        TabSwitchMotion.holdsCut = true
        old.isUserInteractionEnabled = false
        old.accessibilityElementsHidden = true
        // Marks the held picture for the DEBUG scene runner (DebugScene skips it and waits for it to go).
        old.tag = TabSwitchMotion.heldTag
        // Below 1 (it cannot be seen) so the system keeps drawing the paper tiles of the new page under it.
        old.alpha = TabSwitchMotion.heldAlpha
        cover = old
        coverStart = CACurrentMediaTime()
        // Field log: the switch's final picture is the end of the fade.
        FieldPerf.set("held", 1)
        FieldPerf.expect(["faded"])
        let link = EnergyRegistry.displayLink("tabs", target: TabSwitchTicker(self), selector: #selector(TabSwitchTicker.tick(_:)))
        link.add(to: .main, forMode: .common)
        coverLink = link
    }

    /// Each frame while the old view is held: the fade starts as soon as the new notebook is open with its pages
    /// placed, so it overlaps the drawing of the paper tiles and the ink instead of waiting for them. While the notebook
    /// is still opening the editor has only a spinner to show; the old view stays up to `maxOpeningHold`.
    ///
    /// Sharp switch: the old view goes in one frame (no fade) once the new page's paper and ink are on
    /// screen, so the first frame of the new page is its final picture. Pages placed but paper or ink not shown within
    /// `maxContentHold`: the 80 ms fade, as before.
    fileprivate func coverTick() {
        if case .waiting(let since) = flush {
            // The frame after the cut is on screen: the switch's final picture.
            if CACurrentMediaTime() > since { flushDone() }
            return
        }
        let opening = editor?.isOpening ?? false
        let now = CACurrentMediaTime()
        if opening {
            if now - coverStart > TabSwitchMotion.maxOpeningHold { reveal() }
            return
        }
        // Decided once, when the pages are placed: fade now as before, or wait for the final picture and cut.
        if pagesPlacedAt == nil {
            if fadesNow() { return reveal() }
            pagesPlacedAt = now
        }
        if newPageReady() {
            reveal(cut: true)
        } else if let placed = pagesPlacedAt, now - placed > TabSwitchMotion.maxContentHold {
            reveal()
        }
    }

    /// When the held switch's new editor first had its pages placed (`maxContentHold` counts from it).
    private var pagesPlacedAt: CFTimeInterval?
    /// A cut waiting for its frame: `faded` is marked on the display tick after the cover left.
    private enum Flush { case idle, waiting(CFTimeInterval) }
    private var flush = Flush.idle
    /// The field action of the switch that held the current cover: a later switch's event takes none of its marks.
    private var holdToken = 0

    /// The new editor's current page shows its paper at final sharpness (tiles, or the picture at full pixel scale) and
    /// its ink (loaded and presented, pencil stamps built). Whiteboards and text documents never cut.
    private func newPageReady() -> Bool {
        guard let probe = editor as? FieldPageProbe else { return false }
        guard let r = probe.fieldReadiness(page: nil) else { return false }
        return r.paperSharp && r.inkFinal
    }

    /// The old fade from the moment the pages are placed: a whiteboard or text document (no page signal), or a page whose
    /// drawing is not loaded yet (waiting for it would be slower than the fade). Otherwise the switch waits for the final
    /// picture and cuts. (Pages drew no PencilKit strokes since stage 5b; the check for them went in stage 5e.)
    ///
    /// A page whose ink is still being read (measured on the iPad, the switch to the PDF tab ended at
    /// 277 ms instead of 221, an 80 ms fade from the moment the pages were placed; the page's ink was in 31 to 38 ms
    /// after the pages, on a later build 3 to 23 ms) waits for it within `maxContentHold` like any other page, and still
    /// fades if it is not there by then. `-NibTabSwitchFadeUnloaded YES` brings back the fade at once.
    private func fadesNow() -> Bool {
        guard !TabSwitchMotion.fadesAlways, let e = editor as? EditorViewController else { return true }
        let loaded = e.currentPageLoaded
        // Field log: the pages were placed before the page's ink was read.
        if !loaded { FieldPerf.set("inkLoading", 1) }
        if !loaded, TabSwitchMotion.fadesUnloaded { return true }
        return false
    }

    private func flushDone() {
        coverLink?.invalidate()
        coverLink = nil
        flush = .idle
        if FieldPerf.token == holdToken { TabSwitchClock.mark("faded") }
        TabSwitchMotion.cutDone()
        // The frame after the cut is being shown: the old page and its editor go on the next turn.
        if let r = retiring {
            retiring = nil
            DispatchQueue.main.async { r.removeFromSuperview() }
        }
    }

    private func retireNow() {
        retiring?.removeFromSuperview()
        retiring = nil
    }

    private func reveal(cut: Bool = false) {
        coverLink?.invalidate()
        coverLink = nil
        pagesPlacedAt = nil
        guard let c = cover else { return }
        cover = nil
        if cut, viewIfLoaded?.window != nil {
            TabSwitchProbe.shared?.revealed(ready: true, held: CACurrentMediaTime() - coverStart)
            if FieldPerf.token == holdToken {
                TabSwitchClock.mark("reveal")
                FieldPerf.set("cut", 1)
                // The main thread's next turn after the cut: work done in the cut's own turn (formerly the old
                // editor's release) shows as the gap from `reveal`.
                let token = holdToken
                DispatchQueue.main.async { if FieldPerf.token == token { FieldPerf.mark("cutNext") } }
            }
            #if DEBUG
            NSLog("[NibTabSwitch] cut after %.0f ms", (CACurrentMediaTime() - coverStart) * 1000)
            #endif
            c.layer.removeAllAnimations()
            if let kept = keptChild(for: c) {
                hideKept(kept)
            } else if TabSwitchMotion.headStartOff {
                c.removeFromSuperview()
            } else {
                retireNow()
                c.isHidden = true
                retiring = c
            }
            // `faded` on the next display tick: the frame without the old view is the one being shown then.
            flush = .waiting(CACurrentMediaTime())
            let link = EnergyRegistry.displayLink("tabs", target: TabSwitchTicker(self), selector: #selector(TabSwitchTicker.tick(_:)))
            link.add(to: .main, forMode: .common)
            coverLink = link
            return
        }
        TabSwitchProbe.shared?.revealed(ready: !(editor?.isOpening ?? false), held: CACurrentMediaTime() - coverStart)
        if FieldPerf.token == holdToken { TabSwitchClock.mark("reveal") }
        TabSwitchMotion.cutDone()
        if editor?.isOpening == true {
            FieldPerf.wait("tabOpeningHold", ms: (CACurrentMediaTime() - coverStart) * 1000, outcome: "timeout")
        }
        #if DEBUG
        NSLog("[NibTabSwitch] reveal after %.0f ms, open %d", (CACurrentMediaTime() - coverStart) * 1000,
              editor?.isOpening == true ? 0 : 1)
        #endif
        guard viewIfLoaded?.window != nil else {
            FieldPerf.drop(["faded"])
            return retire(c)
        }
        fading.append(c)
        let fieldToken = holdToken
        // Opacity only, no motion, so Reduce Motion keeps the same cross-fade (HIG: a dissolve in place of motion).
        // Ease in and out: the new page shows little in the first frames, while its tiles and ink are still landing.
        UIView.animate(withDuration: TabSwitchMotion.fade, delay: 0, options: [TabSwitchMotion.curve, .allowUserInteraction]) {
            c.alpha = 0
        } completion: { [weak self, weak c] _ in
            // Only the switch that started this fade (a quick next tap has its own).
            if FieldPerf.token == fieldToken { TabSwitchClock.mark("faded") }
            guard let c, let self else { return }
            // Still fading (a kept editor's view shown again meanwhile was taken out of `fading`).
            guard fading.contains(where: { $0 === c }) else { return }
            retire(c)
            fading.removeAll { $0 === c }
        }
    }

    private func dropCover() {
        retireNow()
        coverLink?.invalidate()
        coverLink = nil
        flush = .idle
        pagesPlacedAt = nil
        let covers = fading + [cover].compactMap({ $0 })
        fading = []
        cover = nil
        for c in covers {
            c.layer.removeAllAnimations()
            retire(c)
        }
        TabSwitchMotion.cutDone()
    }

    /// Opens the active tab's notebook in a new editor, replacing the old (already closed) one.
    private func showActive() {
        waitsForPrefetch = false
        prefetch?.onReady = nil
        prefetch?.onPage = nil
        // Keep editors: back to the parked editor's own tab (tapped again while it saved).
        if let e = editor, e.isParked, e.tabID == seam.tabs.active?.id {
            e.unpark()
            if let place = OpenPlaces.take(tab: e.tabID) { e.showPlace(place) }
            return
        }
        // Keep editors: the next tab's editor was kept; it shows at once, no hold.
        let kept: (any TabDocumentEditor)? = KeepEditors.isOn
            ? seam.tabs.active.flatMap { seam.keptEditors.take($0, url: store.url(of: $0)) } : nil
        if KeepEditors.isOn, kept == nil { evictStrayKeptChildren() }
        if let kept { return showKept(kept) }
        let switching = editor != nil && seam.tabs.active != nil
        if switching { TabSwitchProbe.shared?.began() }
        // Only a visible, active scene holds the old picture: in the background nothing draws, so a hold could end
        // up showing a page that never rendered.
        let holds = switching && view.window?.windowScene?.activationState == .foregroundActive
            && !TabSwitchProbe.oldLogic
        // A tab tapped while the last switch is still held (its notebook not open yet): the earlier picture stays up and
        // the unopened editor goes; otherwise the editor being left is held.
        var held: UIView? = holds ? cover : nil
        if let old = editor {
            editor = nil
            if keepParked(old) {
                // Kept: its view stays in the container, as the cover until the next page shows, else hidden now.
                if holds, held == nil, old.hasShownDocument { held = old.view } else { hideKept(old) }
            } else {
                old.willMove(toParent: nil)
                if holds, held == nil, old.hasShownDocument {
                    held = old.view
                } else {
                    old.view.removeFromSuperview()
                }
                old.removeFromParent()
            }
        }
        if !holds { dropCover() }
        if let held { hold(held) }
        guard let tab = seam.tabs.active else {
            dropCover()
            leave()
            return
        }
        // Hook: whiteboards and text documents get their own editors (DocumentEditors.swift).
        let next = DocumentEditors.make(url: store.url(of: tab), root: store.root, tabID: tab.id, host: self)
        next.initialPage = tab.page
        if let place = OpenPlaces.take(tab: tab.id) { next.showPlace(place) }
        let notebook = next as? EditorViewController
        // Field log: a whiteboard or text document has no notebook pages to wait for.
        if notebook == nil { FieldPerf.drop(FieldPerf.pageEnds) }
        if let notebook {
            // The old switch (DEBUG comparison) opened every tab fitted at the top of its page.
            notebook.initialSpot = TabSwitchProbe.oldLogic ? nil : tab.spot
            // Opened at the place it was left: a page deleted since falls back to the page now at its index.
            if let place = store.place(of: tab.notebookID), place.page == tab.page { notebook.initialPageIndex = place.index }
            if let p = prefetch, p.tabID == tab.id {
                if let ready = p.ready {
                    notebook.preopened = ready
                } else {
                    notebook.prefetchedOpen = p.task
                    if p.claimable { notebook.claimable = p }
                }
                prefetch = nil
            } else if closingPrefetches[tab.id] != nil {
                notebook.prefetchedOpen = openAhead(store.url(of: tab), tabID: tab.id)
            }
        }
        dropPrefetch()
        TabSwitchClock.mark("swap")
        addChild(next)
        next.view.frame = view.bounds
        next.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        if let held, held.superview === view { view.insertSubview(next.view, belowSubview: held) } else { view.addSubview(next.view) }
        next.didMove(toParent: self)
        editor = next
        notebook?.attachPreopened()
        // Pages built in this pass with paper and ink already showing: the old view goes in this frame. Otherwise the
        // display link waits for them (`coverTick`).
        if cover != nil, notebook != nil, next.isOpening == false {
            if fadesNow() {
                reveal()
            } else {
                pagesPlacedAt = CACurrentMediaTime()
                if newPageReady() { reveal(cut: true) }
            }
        }
        TabSwitchProbe.shared?.keepOnTop()
        setNeedsStatusBarAppearanceUpdate()
    }

    /// Keep editors: the editor being left was parked after its save; it goes to the window's pool and stays a child of
    /// this container (the caller hides its view or holds it as the cover). False: not kept (not parked, or the pool
    /// refused it); the caller removes it as before.
    private func keepParked(_ old: any TabDocumentEditor) -> Bool {
        guard old.isParked else { return false }
        if !keepsNothing, let tab = seam.tabs.tab(old.tabID) {
            seam.keptEditors.scene = view.window?.windowScene ?? seam.windowScene
            seam.keptEditors.keep(old, tab: tab)
            if seam.keptEditors.holds(old) { return true }
            // Refused: the pool closed it already.
            return false
        }
        old.evictKept(itemGone: !FileManager.default.fileExists(atPath: old.keptFile.path))
        return false
    }

    /// Kept views left in this container whose editor the pool let go meanwhile (closed tab, eviction): out.
    private func evictStrayKeptChildren() {
        for e in keptChildren where !seam.keptEditors.holds(e) && e.view !== cover { detach(e) }
    }

    /// Keep editors: shows a kept editor in place of the one being left (parked, or closed). Its view is a hidden child
    /// already (a switch in this container): shown again, no move in or out of the window. After Home it joins this
    /// container once, as a new editor would.
    private func showKept(_ next: any TabDocumentEditor) {
        TabSwitchClock.mark("kept")
        dropCover()
        dropPrefetch()
        if let old = editor {
            editor = nil
            if keepParked(old) {
                hideKept(old)
            } else {
                old.willMove(toParent: nil)
                old.view.removeFromSuperview()
                old.removeFromParent()
            }
        }
        let v: UIView = next.view
        v.layer.removeAllAnimations()
        v.alpha = 1
        if v.tag == TabSwitchMotion.heldTag { v.tag = 0 }
        v.isUserInteractionEnabled = true
        v.accessibilityElementsHidden = false
        next.host = self
        if next.parent !== self {
            if next.parent != nil {
                next.willMove(toParent: nil)
                v.removeFromSuperview()
                next.removeFromParent()
            }
            addChild(next)
            v.frame = view.bounds
            v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            v.isHidden = false
            view.addSubview(v)
            next.didMove(toParent: self)
        } else {
            v.frame = view.bounds
            v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.bringSubviewToFront(v)
            v.isHidden = false
        }
        editor = next
        next.setKeptHidden(false)
        next.unpark()
        if let place = OpenPlaces.take(tab: next.tabID) { next.showPlace(place) }
        KeptEditorProbe.keepOnTop()
        TabSwitchClock.mark("swap")
        TabSwitchProbe.shared?.keepOnTop()
        setNeedsStatusBarAppearanceUpdate()
    }

    /// `OpenPlaces`: a place for the tab whose editor is on screen goes to that editor; any other tab takes its place
    /// when its editor is made or comes back (`showActive`, `showKept`).
    @objc private func placeSet(_ note: Notification) {
        guard let tab = note.userInfo?["tab"] as? String, let editor, editor.tabID == tab, !editor.isParked,
              !waitsForPrefetch, let place = OpenPlaces.take(tab: tab) else { return }
        editor.showPlace(place)
    }

    /// The tab list changed elsewhere (library reload, a launch hook, another notebook opened).
    private func tabsChanged() {
        guard !isApplying, let editor else { return }
        // The editor being left has closed and the switch waits for its prefetch: whatever tab is active when the
        // wait ends opens (`endPrefetchWait`); pulling the active tab back to the closed editor would undo the switch.
        if waitsForPrefetch { return editor.reloadTabs() }
        let t = seam.tabs
        if let target = t.activeID, target != editor.tabID, t.tab(editor.tabID) != nil {
            // Activated from outside: stay on the live tab until its session closed safely.
            apply { $0.activate(editor.tabID) }
            editor.requestExit(.switchTo(target))
        } else {
            editor.reloadTabs()
        }
    }

    // MARK: EditorTabsHost

    func editor(_ editor: any TabDocumentEditor, didExit exit: EditorExit, page: PageID?) {
        guard editor === self.editor else { return }
        TabSwitchClock.mark("closed")
        let place = (editor as? EditorViewController)?.tabPlace
        if let e = editor as? EditorViewController { rememberNotebookPlace(e) }
        apply { tabs in
            if let place {
                tabs.setPlace(page: place.page, spot: place.spot, for: editor.tabID)
            } else if let page {
                tabs.setPage(page, for: editor.tabID)
            }
        }
        if case .switchTo = exit {} else { dropPrefetch() }
        switch exit {
        case .home:
            leave()
        case .closeTab, .openFailed:
            close(editor.tabID)
        case .newWindow:
            let path = seam.tabs.tab(editor.tabID)?.path
            close(editor.tabID)
            if let path { WindowOpener.openNotebook(relativePath: path) }
        case .replace(let path, let title, let notebookID):
            apply { $0.update(editor.tabID, notebookID: notebookID, path: path, title: title) }
            store.recordFollowed(notebookID)
            showActive()
        case .switchKind(let id):
            runKindSwitch(id, tabID: editor.tabID)
            return
        case .switchTo(let id):
            apply { $0.activate(id) }
            if let p = prefetch, p.tabID == id, !p.settled, !TabSwitchProbe.oldLogic {
                // The next notebook is still opening (about 20 ms after a quick save): wait for it with the main thread
                // free, so the next editor builds its pages at once, instead of building the editor first and the
                // pages a frame later. Sharp switch: also for the read of the tab's page (`maxPageWait` at most once the
                // notebook is open): its result lands on the main thread, which the editor build would hold up, and
                // the page shows its final picture in its first frame only with its drawing loaded.
                waitsForPrefetch = true
                p.onReady = { [weak self] in self?.prefetchProgressed() }
                p.onPage = { [weak self] in self?.prefetchProgressed() }
                if p.done { schedulePageWaitCap() }
                DispatchQueue.main.asyncAfter(deadline: .now() + TabSwitchMotion.maxPrefetchWait) { [weak self] in
                    if self?.waitsForPrefetch == true {
                        FieldPerf.wait("tabPrefetch", ms: TabSwitchMotion.maxPrefetchWait * 1000, outcome: "timeout")
                    }
                    self?.endPrefetchWait()
                }
            } else {
                showActive()
            }
        }
        store.saveTabsNow(seam)
    }

    /// Switches `editor`'s document to another kind: the editor saves and closes (as for any exit), then `job` runs and
    /// the tab shows the result with a new editor (a fresh undo history). When the job fails the document opens again
    /// as it was and the error is shown.
    func editorSwitchKind(_ editor: any TabDocumentEditor,
                          job: @escaping @MainActor (LibraryStore) async throws -> LibraryStore.KindSwitched) {
        guard editor === self.editor, !switchingKind else { return }
        let id = UUID().uuidString
        kindSwitches[id] = job
        editor.requestExit(.switchKind(id))
    }

    private func runKindSwitch(_ id: String, tabID: String) {
        guard let job = kindSwitches.removeValue(forKey: id) else { return showActive() }
        switchingKind = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let done = try await job(store)
                apply { $0.update(tabID, notebookID: done.notebookID, path: done.path, title: done.title) }
                store.recordFollowed(done.notebookID)
                switchingKind = false
                showActive()
                store.saveTabsNow(seam)
                if let message = done.message { present(message, title: nil) }
            } catch {
                switchingKind = false
                showActive()
                if case StoreError.notDownloaded(let what)? = error as? StoreError {
                    present(what == "pictures"
                            ? "Some of its pictures are still downloading from iCloud. Try again in a moment. Nothing was changed."
                            : what == "document"
                            ? "The document is still downloading from iCloud. Try again in a moment. Nothing was changed."
                            : "A document this note was switched from is still downloading from iCloud. Try again in a moment. Nothing was changed.",
                            title: "Not Switched Yet")
                } else {
                    present("Nothing was changed: \(SaveBadge.describe((error as? StoreError) ?? .coordinationFailed(String(describing: error))))",
                            title: "The document could not be switched")
                }
            }
        }
    }

    private func present(_ message: String, title: String?) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        var top: UIViewController = self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(alert, animated: true)
    }

    func editor(_ editor: any TabDocumentEditor, opened title: String, notebookID: String) {
        apply { $0.update(editor.tabID, notebookID: notebookID, title: title) }
        editor.reloadTabs()
    }

    func editorWillLeave(_ editor: any TabDocumentEditor, to id: String?) {
        guard editor === self.editor else { return }
        if let p = prefetch, p.tabID == id {
            // Started at the touch-down (head start): the switch takes it.
            if p.headStart { TabSwitchMotion.headStartsTaken += 1 }
            p.headStart = false
            return
        }
        dropPrefetch()
        guard !TabSwitchProbe.oldLogic, let id, id != editor.tabID else { return }
        startPrefetch(id)
    }

    /// Head start (measured on the iPad): a tab's tap fires at the lift, a
    /// tap's hold (about 80 ms on the bench, 80 to 120 ms for a finger) after the touch-down, and the switch then waited
    /// about 45 ms for the next notebook to open and read its page. Now that starts at the touch-down, so it is ready by
    /// the lift. Nothing on screen changes before the lift; a touch that ends without a tap closes it again unchanged.
    /// On by default; `-NibTabSwitchHeadStart NO` turns it off (`TabSwitchMotion.headStartOff`).
    func editorMayLeave(_ editor: any TabDocumentEditor, to id: String) {
        guard !TabSwitchMotion.headStartOff, !TabSwitchProbe.oldLogic, editor === self.editor, cover == nil,
              !waitsForPrefetch, !editor.isOpening, id != editor.tabID else { return }
        if let p = prefetch, p.tabID == id { return }
        dropPrefetch()
        TabSwitchClock.headStartBegan()
        guard let p = startPrefetch(id) else { return TabSwitchClock.headStartEnded() }
        p.headStart = true
        TabSwitchMotion.headStarts += 1
        // A touch that never ends in a tap or a cancel (should not happen): the notebook does not stay open.
        DispatchQueue.main.asyncAfter(deadline: .now() + TabSwitchMotion.headStartLimit) { [weak self, weak p] in
            guard let self, let p, prefetch === p, p.headStart else { return }
            dropHeadStart()
        }
    }

    func editorStays(_ editor: any TabDocumentEditor, from id: String) {
        guard editor === self.editor, let p = prefetch, p.tabID == id, p.headStart else { return }
        dropHeadStart()
    }

    private func dropHeadStart() {
        TabSwitchClock.headStartEnded()
        dropPrefetch()
    }

    /// Opens tab `id`'s notebook ahead and starts reading the page it shows (notebooks only).
    @discardableResult
    private func startPrefetch(_ id: String) -> Prefetch? {
        // Keep editors: a kept notebook is open already (a second session on its package must not open).
        guard let tab = seam.tabs.tab(id), !seam.keptEditors.contains(id) else { return nil }
        let url = store.url(of: tab)
        switch DocumentKind.of(package: url) {
        case .whiteboard, .textDocument, .studySet, .markdown: return nil
        default: break
        }
        TabSwitchClock.prefetchMark("prefetch")
        let p = Prefetch(tabID: id)
        let open = openAhead(url, tabID: id)
        let page = tab.page
        p.task = Task { [weak self] in
            do {
                let o = try await open.value
                // A dropped prefetch's steps belong to no switch.
                if self?.prefetch === p { TabSwitchClock.prefetchMark("prefetched") }
                // Sharp switch: the page the tab shows starts reading its ink now, during the old tab's save, so the new
                // editor has it when it attaches and the first frame of the page is its final picture. Not awaited: the
                // editor takes the notebook as soon as it is open, and the read lands through `onPageChanged`.
                // A tab with no page remembered opens at the first page.
                if let i = page.map({ o.session.index(of: $0) }) ?? 0 {
                    o.session.ensureLoaded(i)
                    let session = o.session
                    Task {
                        // The read's result lands on the main actor: awaited here, not polled.
                        _ = await session.loadedInk(i)
                        p.pageWasRead()
                    }
                } else {
                    p.pageWasRead()
                }
                p.ready = o
                p.finished()
                return o
            } catch {
                p.finished()
                throw error
            }
        }
        prefetch = p
        return p
    }

    /// The awaited prefetch opened or read its page: the switch goes on once both are done, or `maxPageWait` after the
    /// open.
    private func prefetchProgressed() {
        guard waitsForPrefetch else { return }
        guard let p = prefetch, !p.settled else { return endPrefetchWait() }
        schedulePageWaitCap()
    }

    private var pageWaitToken = 0

    private func schedulePageWaitCap() {
        pageWaitToken &+= 1
        let token = pageWaitToken
        DispatchQueue.main.asyncAfter(deadline: .now() + TabSwitchMotion.maxPageWait) { [weak self] in
            guard let self, pageWaitToken == token, waitsForPrefetch else { return }
            FieldPerf.wait("tabPageRead", ms: TabSwitchMotion.maxPageWait * 1000, outcome: "timeout")
            endPrefetchWait()
        }
    }

    private func endPrefetchWait() {
        guard waitsForPrefetch else { return }
        waitsForPrefetch = false
        pageWaitToken &+= 1
        prefetch?.onReady = nil
        prefetch?.onPage = nil
        guard editor != nil else { return }
        showActive()
    }

    /// The prefetched notebook is not needed (the switch went elsewhere, or did not happen): close it unchanged.
    /// A failed close keeps autosave retrying, as an editor's teardown does.
    private func dropPrefetch() {
        guard let p = prefetch else { return }
        prefetch = nil
        if p.headStart { TabSwitchMotion.headStartDrops += 1 }
        p.onReady = nil
        p.onPage = nil
        let earlier = closingPrefetches[p.tabID]?.task
        let id = p.tabID
        let token = UUID()
        // Its close registers itself when it starts (`NotebookSession.close`), not here: its open may still run, and an open
        // waits for the registered closes of its notebook (see `Prefetch.closeUnused`).
        let closing = Task { [weak self] in
            await earlier?.value
            if let o = try? await p.task.value, case .failed = await o.session.close() { await o.session.cancelClose() }
            if self?.closingPrefetches[id]?.token == token { self?.closingPrefetches[id] = nil }
        }
        closingPrefetches[id] = (token, closing)
    }

    /// Opens `url` ahead, after a dropped prefetch of the same tab has closed.
    private func openAhead(_ url: URL, tabID: String) -> Task<EditorViewController.OpenedNotebook, Error> {
        let root = store.root
        let earlier = closingPrefetches[tabID]?.task
        return Task {
            await earlier?.value
            return try await EditorViewController.openAhead(url: url, root: root)
        }
    }

    func editor(_ editor: any TabDocumentEditor, isOnPage page: PageID) {
        apply { $0.setPage(page, for: editor.tabID) }
    }

    func editorCloseTab(_ id: String) {
        apply { $0.close(id) }
        editor?.reloadTabs()
    }

    func editorMoveTabToNewWindow(_ id: String) {
        guard let path = seam.tabs.tab(id)?.path else { return }
        apply { $0.close(id) }
        editor?.reloadTabs()
        store.saveTabsNow(seam)
        WindowOpener.openNotebook(relativePath: path)
    }

    func editorCloseOtherTabs() {
        guard let editor else { return }
        apply { $0.closeOthers(keeping: editor.tabID) }
        editor.reloadTabs()
    }

    var shownHolders: Set<ObjectIdentifier> {
        guard let holder = (editor as? EditorViewController)?.shownHolder else { return [] }
        return [holder]
    }

    func keepsEditor(_ editor: any TabDocumentEditor, on exit: EditorExit) -> Bool {
        KeepEditors.isOn && !keepsNothing && !closesNextExit && exit.canRetarget && editor === self.editor
    }

    func editorMoveTab(from: Int, to: Int) {
        guard let editor else { return }
        apply { $0.move(from: from, to: to) }
        editor.reloadTabs()
        store.saveTabsNow(seam)
    }

    func editorAutoNamed(_ editor: any TabDocumentEditor, to title: String) async -> String? {
        store.automaticRename = true
        defer { store.automaticRename = false }
        return await editorRenamed(editor, to: title)
    }

    func editorRenamed(_ editor: any TabDocumentEditor, to title: String) async -> String? {
        apply { $0.update(editor.tabID, title: title) }
        editor.reloadTabs()
        guard let tab = seam.tabs.tab(editor.tabID), let item = store.item(for: tab) else { return nil }
        let message = await store.renameOpenNotebook(item, to: title)
        editor.reloadTabs()
        editor.packageMoved()
        store.saveTabsNow(seam)
        return message
    }

    /// Move to a Different Folder: the library's move sheet. The live package follows the move
    /// through its file presenter; the tab takes the new path on the library reload.
    func editorMoveNotebook(_ editor: any TabDocumentEditor) {
        guard let tab = seam.tabs.tab(editor.tabID), let item = store.item(for: tab) else { return }
        let sheet = UIHostingController(rootView: MoveSheet(store: store, items: [item]) { [weak editor] in
            editor?.packageMoved()
        })
        sheet.modalPresentationStyle = .formSheet
        var top: UIViewController = self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(sheet, animated: true)
    }

    /// The first editable text view under `view` (a Markdown note's or a Document's text), breadth first.
    static func editableText(in view: UIView) -> UITextView? {
        var queue = [view]
        while !queue.isEmpty {
            let v = queue.removeFirst()
            if let t = v as? UITextView, t.isEditable, !t.isHidden { return t }
            queue += v.subviews
        }
        return nil
    }

    /// Tags... from an editor's tab menu: the library's Tags sheet for the open document.
    /// A Markdown note's tag change lands in its file, which the open editor merges like any outside edit.
    func editorEditTags(_ editor: any TabDocumentEditor) {
        guard let tab = seam.tabs.tab(editor.tabID), let item = store.item(for: tab), store.canTag(item) else { return }
        // The keys go back to the document's text when the sheet closes (the menu left them on the editor's controller,
        // so typing on a real keyboard went nowhere): the text view that had them, else the editor's editable text.
        weak var previous: UIResponder? = FirstResponder.find()
        weak var editorView = (editor as? UIViewController)?.view
        let sheet = UIHostingController(rootView: TagSheet(store: store, item: item, onClose: {
            if let view = previous as? UIView, view is UITextInput, view.window != nil {
                _ = view.becomeFirstResponder()
            } else if let text = editorView.flatMap(Self.editableText(in:)) {
                _ = text.becomeFirstResponder()
            }
        }))
        sheet.modalPresentationStyle = .formSheet
        var top: UIViewController = self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(sheet, animated: true)
    }
}

/// The next tab's notebook, opening while the tab being left saves (EditorTabsController), or the notebook tapped
/// in the library, opening while the editor's cover is made (`openAhead`).
@MainActor
final class Prefetch {
    let tabID: String
    var task: Task<EditorViewController.OpenedNotebook, Error>!
    /// Opened at a touch-down on its tab, and no switch has taken it yet (`editorMayLeave`).
    var headStart = false
    /// The notebook it opens, when opened from the library (`openAhead`): a kind switch of it drops it unused
    /// (`EditorSeam.releaseItem`).
    var url: URL?
    /// Set once open; the next editor then takes it without waiting.
    var ready: EditorViewController.OpenedNotebook?
    var onReady: (() -> Void)?
    /// Open or failed.
    private(set) var done = false
    /// Sharp tab switch: the read of the tab's page finished (or there was none to read).
    private(set) var pageRead = false
    var onPage: (() -> Void)?

    /// Nothing more to wait for: failed, or open with its page read.
    var settled: Bool { done && (ready == nil || pageRead) }

    func pageWasRead() {
        pageRead = true
        let f = onPage
        onPage = nil
        f?()
    }

    init(tabID: String) { self.tabID = tabID }

    /// Not taken by any editor: closed unchanged once open. Its close registers itself when it starts
    /// (`NotebookSession.close`, `ClosingPackages`), not now: its open may still be running, and an open waits for the
    /// registered closes of its notebook, so registering now would make this open wait for its own close. A notebook
    /// opened ahead and never shown holds no edits of the user.
    func closeUnused() {
        onReady = nil
        onPage = nil
        let task = task
        Task { if let o = try? await task?.value, case .failed = await o.session.close() { await o.session.cancelClose() } }
    }

    /// Library open (`OpenBeforeSlide`): the package, opened off the main thread, until the main thread makes it the
    /// session (`claim`).
    private let parked = ParkedOpen()
    /// A library open whose package opens off the main thread: the editor may `claim` it before its first frame.
    private(set) var claimable = false

    /// The notebook as a session, made from the package opened off the main thread: the editor's cover calls it before
    /// its first frame (`EditorViewController.attachPreopened`), so the pages are placed in that frame although the
    /// open's own return to the main thread is still queued behind the cover's build. A package still opening is waited
    /// for, at most `OpenBeforeSlide.claimWait` (the open runs while the cover and the editor are built, so the wait is
    /// usually short or none). Waiting blocks the main thread on purpose: nothing of the cover is on screen yet, and the
    /// open does not need the main thread (`openOffMain`). Nil when it is still opening then, or failed. The one place
    /// the session is made: whichever comes first (this call from the editor or the open's own continuation) makes it,
    /// the other gets the same one. Never two sessions.
    func claim(waits: Bool = false) -> EditorViewController.OpenedNotebook? {
        if let ready { return ready }
        guard claimable, !done else { return nil }
        let waited = CACurrentMediaTime()
        let deadline = waits ? waited + OpenBeforeSlide.claimWait : 0
        guard let (result, at) = parked.take(until: deadline), case .success(let opened) = result else { return nil }
        let o = EditorViewController.OpenedNotebook(session: NotebookSession.adopt(opened), manifest: opened.manifest,
                                                    url: opened.url)
        // Field log (open, create): the package was open off the main thread (`parked`), the editor waited
        // `n.claimWaitMs` for it, and the session is made now (`opened`).
        FieldPerf.mark("parked", at: at)
        for (name, time) in parked.notes { FieldPerf.mark(name, at: time) }
        if waits { FieldPerf.set("claimWaitMs", max(0, (CACurrentMediaTime() - waited) * 1000)) }
        FieldPerf.mark("opened")
        ready = o
        finished()
        return o
    }

    /// A notebook tapped in the library starts opening at the tap; the window's new editor takes it
    /// (`EditorTabsController.viewDidLoad`), or closes it unchanged when it shows another tab.
    /// `OpenBeforeSlide`: in local storage the package opens off the main thread and the editor claims it before its
    /// first frame (`claim`); before (and for iCloud notebooks) every step of the open came back to the main thread.
    static func openAhead(tabID: String, url: URL, root: StorageRoot?) -> Prefetch {
        let p = Prefetch(tabID: tabID)
        p.url = url
        // A close of this notebook still running (`ClosingPackages`): the open below, through `NotebookSession.open`,
        // waits for it without holding the main thread. The off-main open is not used then: `claim` blocks the main
        // thread for up to `claimWait`, and the close it would wait behind needs the main thread.
        // Keep editors: a package still open on it elsewhere in the app (`OpenPackages`) sends the open down the path
        // below, which lets clean kept editors of it go, waits for closes, and refuses while one stays open
        // (`EditorViewController.openAhead`).
        if OpenBeforeSlide.isOn, root?.mode != .iCloud, !ClosingPackages.shared.isClosing(url),
           !(KeepEditors.isOn && OpenPackages.shared.count(inside: url) > 0) {
            p.claimable = true
            let parked = p.parked
            let autosave = NotebookSession.autosavePolicy
            // Read here, on the main actor: `InkValidator.nibInk` is the app target's (default isolation MainActor), so
            // reading it inside the open made the open wait for the main thread (simulator: the 26 ms open ended about
            // 80 ms after the main thread was free, 800 ms after the tap).
            let validator = InkValidator.nibInk
            // Keep editors: one writer per notebook (`OpenPackages`); an open beside another package of it refuses.
            let exclusive = KeepEditors.isOn
            PagePerfLog.openStarted(url.deletingPathExtension().lastPathComponent)
            // Started here, in the tap's turn: made inside the main-actor task below, it started only when that task ran,
            // after the main thread had built the cover (simulator: the 26 ms open began 810 ms after the tap).
            let opening = Task.detached(priority: .userInitiated) {
                await openOffMain(url: url, root: root, autosave: autosave, validator: validator, exclusive: exclusive,
                                  into: parked)
            }
            p.task = Task {
                let result = await opening.value
                if let o = p.claim() { return o }
                p.finished()
                if case .failure(let error) = result { throw error }
                throw CancellationError()
            }
            return p
        }
        p.task = Task {
            do {
                // Whiteboards, text documents and study sets have editors of their own (`DocumentEditors`).
                switch await Task.detached(priority: .userInitiated, operation: { DocumentKind.of(package: url) }).value {
                case .whiteboard, .textDocument, .studySet, .markdown: throw CancellationError()
                default: break
                }
                let o = try await EditorViewController.openAhead(url: url, root: root)
                // Field log (open, create): the notebook is open (its session made on the main thread).
                FieldPerf.mark("opened")
                p.ready = o
                p.finished()
                return o
            } catch {
                p.finished()
                throw error
            }
        }
        return p
    }

    /// The package part of a library open, on the concurrent pool (`@concurrent`: in this target, default isolation
    /// MainActor with approachable concurrency, a nonisolated async function otherwise runs on its caller's actor).
    @concurrent
    nonisolated private static func openOffMain(url: URL, root: StorageRoot?, autosave: AutosavePolicy,
                                                validator: InkValidator, exclusive: Bool, into parked: ParkedOpen) async
        -> Result<NotebookSession.OpenedPackage, any Error> {
        let result: Result<NotebookSession.OpenedPackage, any Error>
        parked.note("pkgStart")
        do {
            // Whiteboards, text documents and study sets have editors of their own (`DocumentEditors`).
            switch DocumentKind.of(package: url) {
            case .whiteboard, .textDocument, .studySet, .markdown: throw CancellationError()
            default: break
            }
            parked.note("pkgKind")
            result = .success(try await NotebookSession.openPackage(url: url, root: root, autosave: autosave,
                                                                    validator: validator, exclusive: exclusive,
                                                                    note: { parked.note($0) }))
        } catch {
            result = .failure(error)
        }
        parked.put(result)
        return result
    }

    func finished() {
        done = true
        let f = onReady
        onReady = nil
        f?()
    }
}

/// Tab switch timings (EditorTabsController).
enum TabSwitchMotion {
    /// The longest a switch waits, after the save, for the next notebook to finish opening before it builds the
    /// editor anyway (the editor then opens it itself, behind the held picture).
    static let maxPrefetchWait: TimeInterval = 0.3
    /// Sharp switch: the longest the switch waits, once the next notebook is open, for the read of the tab's page.
    static let maxPageWait: TimeInterval = 0.05
    /// Head start (`editorMayLeave`, `afterCut`, the old page retired after the cut's frame) is ON by default:
    /// on the iPad (10 launches alternating, 20 switches each to the 300-page PDF)
    /// the switch's final picture (`faded`) came 26 ms sooner (per pair 23 to 32), within 10 ms of the cut in 20 of 20
    /// switches (17 of 20 without), the next notebook open at 20 ms instead of 102.
    /// OFF switch, every build including the field install: `-NibTabSwitchHeadStart NO`. DEBUG: `probe tabhead old|new`.
    static var headStartOff = UserDefaults.standard.object(forKey: "NibTabSwitchHeadStart") != nil
        && !UserDefaults.standard.bool(forKey: "NibTabSwitchHeadStart")
    /// Counts for DEBUG `probe tabhead?`: notebooks opened at a touch-down, closed again without a switch, taken by one.
    static var headStarts = 0
    static var headStartDrops = 0
    static var headStartsTaken = 0
    /// The longest a notebook opened at a touch-down stays open without a tap or a cancel.
    static let headStartLimit: TimeInterval = 3

    /// A held switch has not cut yet (from `hold` to the frame after the cut, the start of a fade, or a dropped cover).
    static var holdsCut = false
    private static var cutWork: [() -> Void] = []

    /// Main thread work the next editor does once it appears (building search) waits while the old page is held, so it
    /// does not hold up the cut's frame: with the head start the cut came about 30 ms sooner and landed on that work
    /// (simulator paired runs: the frame after the cut 55 to 73 ms late in 7 of 10 switches). Runs at once
    /// otherwise, and with `headStartOff` (the switch as before).
    static func afterCut(_ work: @escaping () -> Void) {
        guard holdsCut, !headStartOff else { return work() }
        cutWork.append(work)
    }

    static func cutDone() {
        holdsCut = false
        let work = cutWork
        cutWork = []
        work.forEach { $0() }
    }
    /// The old page fading into the new one, starting in the frame the new pages land. 80 ms (it was 120): the old
    /// switch drew its paper tiles and ink for 30 to 90 ms after its pages landed, and the new pages land 15 to 20 ms
    /// sooner, so the fade ends about when the old switch's picture did (paired runs).
    static var fade: TimeInterval {
        #if DEBUG
        let ms = UserDefaults.standard.double(forKey: "NibTabSwitchFade")
        if ms > 0 { return ms / 1000 }
        #endif
        return 0.08
    }
    /// Ease in and out. DEBUG `-NibTabSwitchFade <ms>` and `-NibTabSwitchCurve in|out|linear` compare fades in one
    /// session (paired.sh).
    static var curve: UIView.AnimationOptions {
        #if DEBUG
        switch UserDefaults.standard.string(forKey: "NibTabSwitchCurve") {
        case "out": return .curveEaseOut
        case "linear": return .curveLinear
        case "in": return .curveEaseIn
        default: break
        }
        #endif
        return .curveEaseInOut
    }
    /// The longest the old page waits while the notebook is still opening (a slow open, iCloud): then the spinner shows.
    static let maxOpeningHold: CFTimeInterval = 1.5
    /// Sharp switch: the longest the old page stays, after the new pages are placed with their drawing loaded, waiting
    /// for sharp paper and presented ink (iPad field log: ink 20 to 45 ms after the pages); then the fade as before.
    static let maxContentHold: CFTimeInterval = 0.06
    /// DEBUG `-NibTabSwitchFadeAlways YES`: the 80 ms fade from the moment the pages are placed (the switch before the
    /// sharp cut), for paired runs in one build.
    static var fadesAlways: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "NibTabSwitchFadeAlways")
        #else
        false
        #endif
    }
    /// `-NibTabSwitchFadeUnloaded YES` (every build, the field install too): a page placed before its ink was read
    /// fades at once, as it used to, instead of waiting `maxContentHold` for it (paired runs on the iPad).
    static let fadesUnloaded = UserDefaults.standard.bool(forKey: "NibTabSwitchFadeUnloaded")
    /// The held view's opacity: below 1 so the page under it keeps drawing, too close to 1 to see.
    static let heldAlpha: CGFloat = 0.999
    /// The `tag` of a held or fading old view.
    static let heldTag = 0x7AB5_1D
}

/// The display link's target: holds its controller weakly (a display link retains its target) and stops the link
/// when the controller is gone.
private final class TabSwitchTicker: NSObject {
    weak var owner: EditorTabsController?
    init(_ owner: EditorTabsController) { self.owner = owner }
    @MainActor @objc func tick(_ link: CADisplayLink) {
        guard let owner else { return link.invalidate() }
        owner.coverTick()
    }
}

/// DEBUG timeline of a tab switch, `[NibTabSwitch] <step> +<ms after the tap>` in the log: tap, prefetch,
/// prefetched, closed, swap, load, loaded, appearing, styled, open, session, pages, reveal, faded. Release builds log
/// nothing. Every step is also a mark of the field log's `perf` event (FieldPerf: `tabSwitch`, or the open or close
/// in flight).
@MainActor
enum TabSwitchClock {
    private static var tap: CFTimeInterval?
    /// The touch-down time (`UITouch.timestamp`, the `CACurrentMediaTime` clock) of the last touch on the tab row
    /// (`TabRowTouchWitness`). The action fires on touch-up, a tap's hold later (60 ms in the iPad benchmark's injected
    /// taps, about 80 to 120 ms for a finger); the user's wait starts at the touch-down.
    private static var touchDown: CFTimeInterval?
    /// When that touch ended (nil while it is down).
    private static var touchUp: CFTimeInterval?

    /// When a tab row button's action fired (`DocumentTabBar`): only such an action takes the touch-down as its start.
    private static var buttonFired: CFTimeInterval?

    /// A tab row button (Home, a tab, a close X) fires its action now, from a touch on the row.
    static func rowButtonFired() { buttonFired = CACurrentMediaTime() }

    /// Head start: steps of the next tab's prefetch that came after its touch-down and before the switch's action began
    /// (no field action is in flight yet). The switch's event takes them when it begins; a touch that ends without a tap
    /// drops them.
    private static var early: [(step: String, time: CFTimeInterval)] = []
    private static var awaitsAction = false

    static func headStartBegan() {
        early = []
        awaitsAction = true
    }

    static func headStartEnded() {
        early = []
        awaitsAction = false
    }

    /// A step of the next tab's prefetch: kept for the switch while its tap has not fired yet.
    static func prefetchMark(_ step: String) {
        if awaitsAction { early.append((step, CACurrentMediaTime())) } else { mark(step) }
    }

    /// A touch began on the tab row (Home, a tab, a close button).
    static func touchBegan(at timestamp: TimeInterval) {
        touchDown = timestamp
        touchUp = nil
    }

    /// That touch ended or was cancelled (the button's action, if any, fires right after).
    static func touchEnded(at timestamp: TimeInterval) { touchUp = timestamp }

    /// The start of an action fired by a touch on the tab row: its touch-down when that touch fired it (the action comes
    /// within 0.3 s of its touch-up, and the touch was down under 1.5 s: a longer hold is a reorder), else now
    /// (keyboard, scripted taps, a touch on the row that did not switch).
    private static func start(now: CFTimeInterval) -> CFTimeInterval {
        // Fired by a row button in this same pass: not a keyboard shortcut, a menu item or an outside activation.
        guard let fired = buttonFired, now - fired < 0.05 else { return now }
        guard let down = touchDown, down <= now, now - down < 1.5 else { return now }
        if let up = touchUp, now - up > 0.3 { return now }
        return down
    }

    static func tapped(_ exit: EditorExit) {
        let now = CACurrentMediaTime()
        let start = start(now: now)
        touchDown = nil
        touchUp = nil
        buttonFired = nil
        tap = start
        switch exit {
        case .switchTo: FieldPerf.tabTapped("switch", start: start)
        case .home: FieldPerf.tabTapped("home", start: start)
        case .closeTab: FieldPerf.tabTapped("closeTab", start: start)
        case .newWindow: FieldPerf.tabTapped("newWindow", start: start)
        case .openFailed: FieldPerf.tabTapped("openFailed", start: start)
        case .replace: FieldPerf.tabTapped("replace", start: start)
        case .switchKind: FieldPerf.tabTapped("switchKind", start: start)
        }
        // `touchDown` is the start (0 ms); `tap` is when the action fired (touch-up, or the same moment without a touch).
        if start < now { markAt("touchDown", start) }
        mark("tap")
        // Head start: the prefetch began at this touch's touch-down (`prefetch`, maybe `prefetched`, before `tap`).
        if awaitsAction {
            if case .switchTo = exit, start < now {
                FieldPerf.set("headStart", 1)
                for e in early where e.time >= start { markAt(e.step, e.time) }
            }
            headStartEnded()
        }
    }

    private static func markAt(_ step: String, _ time: CFTimeInterval) {
        FieldPerf.mark(step, at: time)
        #if DEBUG
        guard let tap else { return }
        NSLog("[NibTabSwitch] %@ +%.0f", step, (time - tap) * 1000)
        #endif
    }

    static func mark(_ step: String) {
        FieldPerf.mark(step)
        #if DEBUG
        guard let tap else { return }
        NSLog("[NibTabSwitch] %@ +%.0f", step, (CACurrentMediaTime() - tap) * 1000)
        #endif
    }
}

/// A library open's package, opened off the main thread (`Prefetch.openAhead`), until the main thread takes it.
/// Written once; `take` may wait for it, bounded (the open never needs the main thread, so a wait cannot deadlock; it
/// only ends early or at its deadline).
nonisolated final class ParkedOpen: @unchecked Sendable {
    private let condition = NSCondition()
    private var result: Result<NotebookSession.OpenedPackage, any Error>?
    private var at: CFTimeInterval = 0
    private var noted: [(String, CFTimeInterval)] = []

    /// Field log: steps of the open off the main thread, marked on the open's timeline when it is claimed.
    func note(_ name: String) {
        condition.lock()
        noted.append((name, CACurrentMediaTime()))
        condition.unlock()
    }

    var notes: [(String, CFTimeInterval)] {
        condition.lock()
        defer { condition.unlock() }
        return noted
    }

    func put(_ r: Result<NotebookSession.OpenedPackage, any Error>) {
        condition.lock()
        result = r
        at = CACurrentMediaTime()
        condition.broadcast()
        condition.unlock()
    }

    /// The result and when it came, waiting until `deadline` (`CACurrentMediaTime` clock) at most; nil if not there.
    func take(until deadline: CFTimeInterval) -> (Result<NotebookSession.OpenedPackage, any Error>, CFTimeInterval)? {
        condition.lock()
        defer { condition.unlock() }
        while result == nil {
            let left = deadline - CACurrentMediaTime()
            guard left > 0, condition.wait(until: Date(timeIntervalSinceNow: left)) || result != nil else { break }
        }
        return result.map { ($0, at) }
    }
}
