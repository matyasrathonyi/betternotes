import UIKit
import NibFormat
import NibStore
import NibEditing
import NibRender
import NibShapes
import NibInk
import NibSearch
import UniformTypeIdentifiers

extension EditorViewController {
    // MARK: Install (one call from viewDidLoad)

    /// Wires the page features into the chrome: the More and Share menus, Pull to Add Page.
    /// Sidebar, search panel and find bar follow the editor's light or dark chrome.
    func applyPagesChromeStyle(_ style: UIUserInterfaceStyle) {
        sidebar.overrideUserInterfaceStyle = style
        installedSearch?.setChromeStyle(style)
    }

    func installPageFeatures() {
        applyPageWindowHint()
        installFinderPDFDrop()
        installSidebarLayout()
        // Settings > Document Editing > Pull to Add Page (EditorPreferences).
        stack.canPullToAddPage = { [weak self] in
            EditorPreferences.current.pullToAddPage && (self.map { $0.topBar.addPageButton.isEnabled && !$0.isClosing } ?? false)
        }
        stack.onPullToAddPage = { [weak self] in
            guard let self else { return }
            addPage(.end, style: nil, anchor: max(pages.count - 1, 0))
        }
        // A tap, long press or secondary click on Share opens its system menu (`shareMenuItems`, set by
        // the core file). More opens Nib's own panel (`showMorePanel`).
        topBar.shareButton.showsMenuAsPrimaryAction = true
        #if DEBUG
        if MorePanelSwitch.systemMenu {
            topBar.moreButton.showsMenuAsPrimaryAction = true
            (topBar.moreButton as? ChromeIconButton)?.menuHangsBelow = true
            topBar.moreButton.menu = UIMenu(children: [UIDeferredMenuElement.nibUncached { [weak self] done in
                done(self?.moreMenuItems() ?? [])
            }])
        }
        MoreOpenProbe.install(on: topBar.moreButton)
        #endif
        if !MorePanelSwitch.systemMenu {
            topBar.moreButton.addAction(UIAction { [weak self] _ in self?.showMorePanel() }, for: .primaryActionTriggered)
            // The narrow bar: Search, Share and Add Page may leave a 320 pt bar for rows at the top of the panel.
            topBar.foldsPageActions = true
        }
        // Background library indexing goes through the scheduler too.
        if LibrarySearchEngine.backgroundRunner == nil {
            LibrarySearchEngine.backgroundRunner = { work in _ = try? await WorkScheduler.shared.run(.indexing) { await work() } }
        }
        // Memory governance: far pages drop their ink as the reader moves on, and
        // a memory warning drops everything that can be read back.
        stack.onCurrentPageChanged = { [weak self] current in self?.evictFarPages(around: current, window: 12) }
        pageFeatures.memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let paperBytes = self.trimPaperCaches(pdf: true)
                    let dropped = self.evictFarPages(around: self.stack.currentIndex, window: 1)
                    PagePerfLog.event("memory", "warning: dropped \(dropped) pages, paper images \(paperBytes / 1_048_576) MB, \(PagePerfLog.memory())")
                }
            }
    }

    /// Drops the decoded image paper (and with `pdf`, the open PDF documents) of
    /// every page without a live slot; the live slots (on screen plus or minus one) keep theirs, so their
    /// tiles need no cold decode. Returns the bytes of image decodes dropped.
    @discardableResult
    func trimPaperCaches(pdf: Bool) -> Int {
        guard let root = assetRoot else {
            if pdf { PDFAssetCache.shared.removeAll() }
            return ImageAssetCache.shared.removeAll(keeping: [])
        }
        let live = stack.livePageIDs
        let keep = Set(pages.filter { live.contains($0.id) }.flatMap { PaperRenderer.cachedAssetURLs(for: $0.paper, assetRoot: root) })
        if pdf { PDFAssetCache.shared.removeAll(keeping: keep) }
        return ImageAssetCache.shared.removeAll(keeping: keep)
    }

    /// Drops the ink of clean pages far from `current` (never edited pages, never live slots or the
    /// selection's page). Their sidebar thumbnails stay cached.
    @discardableResult
    func evictFarPages(around current: Int, window: Int) -> Int {
        guard let session else { return 0 }
        var keep = stack.livePageIDs
        if let id = objects.selection?.pageID { keep.insert(id) }
        if let id = objects.editing?.pageID { keep.insert(id) }
        return session.evictDrawings(around: current, window: window, protected: keep)
    }

    #if DEBUG
    // MARK: The old More menu (a system pull-down menu), DEBUG `-NibSystemMoreMenu` only

    /// DEBUG `-NibSystemMoreMenu`: the More button's system menu as it was before the panel, for the
    /// failing runs of the panel's UI tests and the paired open-time runs from one binary. The menu (tap, long press and secondary click). Built fresh on every open by the
    /// deferred element `applyTools` sets. Sections: the current page, Add to Outline, erase and trash,
    /// Alignment Guides and Editor Settings, then the test builds' Ink Engine switch. Without an open
    /// notebook only Editor Settings shows.
    func moreMenuItems() -> [UIMenuElement] {
        guard !isClosing, let session, !session.pages.isEmpty else {
            return [UIMenu(options: .displayInline, children: [editorSettingsMenu()])]
        }
        let i = min(stack.currentIndex, session.pages.count - 1)
        let page = session.pages[i]
        let editable = session.isEditable
        let marksEditable = marks?.isEditable ?? false
        let off: UIMenuElement.Attributes = editable ? [] : .disabled

        // Section 1: the page. Bookmark shows Nib's ribbon icon (filled when bookmarked), no checkmark.
        let bookmarked = marks?.isBookmarked(page.id) ?? false
        let bookmark = UIAction.nib("more.bookmark", "Bookmark", image: Self.bookmarkMenuImage(bookmarked),
                                    attributes: marksEditable ? [] : .disabled) { [weak self] in
            self?.marks?.toggleBookmark(page.id)
        }
        #if DEBUG
        // UI tests read the icon's state here (XCUITest does not see menu images).
        bookmark.accessibilityValue = bookmarked ? "filled" : "outline"
        #endif
        var pageItems: [UIMenuElement] = [
            bookmark,
            UIAction.nib("more.copyPage", "Copy Page", image: NibIcon.image("doc.on.doc")) { [weak self] in self?.copyPage(i) },
        ]
        if !PageClipboard.pages.isEmpty {
            pageItems.append(UIAction.nib("more.pastePage", "Paste Page", image: NibIcon.image("doc.on.clipboard"),
                                          attributes: off) { [weak self] in self?.pastePage(after: i) })
        }
        let turns = [("Clockwise 90°", "rotate.right", 1), ("Counter Clockwise 90°", "rotate.left", 3),
                     ("180°", "arrow.trianglehead.2.clockwise", 2)]
        pageItems.append(UIMenu.nib("more.rotatePage", "Rotate Page", image: NibIcon.image("rotate.right"),
                                    children: turns.map { title, symbol, n in
            UIAction.nib("more.rotate.\(n)", title, image: NibIcon.image(symbol), attributes: off) { [weak self] in
                self?.rotatePage(i, turns: n)
            }
        }))
        pageItems.append(UIAction.nib("more.changeTemplate", "Change Template", image: NibIcon.image("template"),
                                      attributes: editable && page.paper.kind != .pdf ? [] : .disabled) { [weak self] in
            self?.showChangeTemplate(i)
        })
        pageItems.append(UIAction.nib("more.goToPage", "Go to Page...", image: NibIcon.image("arrow.right.square")) {
            [weak self] in self?.promptGoToPage()
        })

        // Section 2: the outline.
        let outline = UIAction.nib("more.addToOutline", "Add to Outline", image: NibIcon.image("list.bullet.indent"),
                                   attributes: marksEditable ? [] : .disabled) { [weak self] in
            self?.marks?.promptAddToOutline(page: page.id)
        }

        // Section 3: erase and trash. Erase by Type takes one kind of item off the page at once; it is
        // one undo step (`NotebookSession.deleteItems` commits through `commitPage`).
        let erase = UIMenu.nib("more.eraseByType", "Erase by Type", image: NibIcon.image("page.objects"),
                               children: PageItemCategory.allCases.map { category in
            UIAction.nib("more.erase.\(category.rawValue)", category.title,
                         image: NibIcon.image(Self.eraseSymbols[category] ?? "circle"), attributes: off) { [weak self] in
                self?.erase([category], onPage: i)
            }
        })
        let canDelete = editable && PagePlanning.canRemove(count: session.pages.count)
        let clear = UIAction.nib("more.clearPage", "Clear Page", image: NibIcon.image("xmark.rectangle.portrait"),
                                 attributes: editable ? .destructive : [.destructive, .disabled]) { [weak self] in
            self?.clearPage(i)
        }
        let trash = UIAction.nib("more.trashPage", "Move to Trash", image: NibIcon.image("trash"),
                                 attributes: canDelete ? .destructive : [.destructive, .disabled]) { [weak self] in
            self?.confirmMoveToTrash(i)
        }

        // Section 4: Alignment Guides (the object drag guides read `AlignObjectsSetting` on every drag) and
        // Editor Settings.
        let alignOn = AlignObjectsSetting.load()
        let align = UIAction.nib("more.alignGuides", "Alignment Guides", image: NibIcon.image("square.on.square.dashed"),
                                 state: alignOn ? .on : .off) { AlignObjectsSetting.save(!alignOn) }

        var menus: [UIMenuElement] = [
            UIMenu(title: "Page \(i + 1) of \(session.pages.count)", options: .displayInline, children: pageItems),
            UIMenu(options: .displayInline, children: [outline]),
            UIMenu(options: .displayInline, children: [erase, clear, trash]),
            UIMenu(options: .displayInline, children: [align, editorSettingsMenu()]),
        ]
        if let ink = inkEngineMenu() { menus.append(ink) }
        return menus
    }

    /// Nib's bookmark icon for the old More menu: the ribbon filled in the accent violet when the page
    /// is bookmarked (as in the pages list), the outline in the label colour when not.
    static func bookmarkMenuImage(_ bookmarked: Bool) -> UIImage? {
        bookmarked
            ? NibIcon.image("bookmark.fill")?.withTintColor(NibPalette.accent, renderingMode: .alwaysOriginal)
            : NibIcon.image("bookmark")
    }

    #endif

    /// The icons of the old Delete Specific Items rows, one per kind of item.
    static let eraseSymbols: [PageItemCategory: String] = [
        .pen: "fountainPen", .pencil: "pencil", .highlighter: "highlighter", .tape: "tape",
        .text: "textformat", .elements: "sticker", .images: "image", .stickyNotes: "stickyNote",
    ]

    /// Erase by Type: the strokes and objects of `categories` leave page `index` in one undo step.
    func erase(_ categories: Set<PageItemCategory>, onPage index: Int) {
        guard let session else { return }
        objects.clearSelection()
        Task {
            if await session.deleteItems(index, categories: categories) { refresh() }
        }
    }

    #if DEBUG
    /// Editor Settings: the settings that apply to every notebook (the old panel's Settings card).
    private func editorSettingsMenu() -> UIMenu {
        var top: [UIMenuElement] = []
        if let lock = OpenNotebookLock.row(self) {
            top.append(UIAction.nib("more.settings.\(lock.id)", lock.title, image: lock.image,
                                    attributes: lock.isEnabled ? [] : .disabled) { lock.action?() })
        }
        // One setting for notebooks and boards (`CommentMarks`); the marks redraw on `CommentMarks.changed`.
        let resolved = CommentMarks.showResolved
        top.append(UIAction.nib("more.settings.resolvedComments", "Show Resolved Comments", image: NibIcon.image("text.bubble"),
                                state: resolved ? .on : .off) { CommentMarks.showResolved = !resolved })
        let prefs = EditorPreferences.current
        top.append(UIMenu.nib("more.settings.scrollDirection", "Scrolling Direction", subtitle: prefs.scrollDirection.title,
                              image: NibIcon.image("arrow.up.and.down.text.horizontal"), options: .singleSelection,
                              children: EditorPreferences.ScrollDirection.allCases.reversed().map { d in
            UIAction.nib("more.settings.scroll.\(d)", d.title, state: prefs.scrollDirection == d ? .on : .off) {
                EditorPreferences.update { $0.scrollDirection = d }
            }
        }))
        top.append(UIMenu.nib("more.settings.sidebarSide", "Sidebar", subtitle: prefs.sidebarPosition.title,
                              image: NibIcon.image("sidebar"), options: .singleSelection,
                              children: EditorPreferences.SidebarPosition.allCases.map { side in
            UIAction.nib("more.settings.sidebar.\(side)", side.title, state: prefs.sidebarPosition == side ? .on : .off) {
                EditorPreferences.update { $0.sidebarPosition = side }
            }
        }))
        var pencil: [UIMenuElement] = []
        pencil.append(UIAction.nib("more.settings.pencilAndTouch", "Pencil and Touch", image: NibIcon.image("applepencil")) {
            [weak self] in if let self { EditorSettingsLinks.show(.handwriting, from: self) }
        })
        pencil.append(UIAction.nib("more.settings.editing", "Editing", image: NibIcon.image("documentEditing")) {
            [weak self] in if let self { EditorSettingsLinks.show(.editor, from: self) }
        })
        #if !targetEnvironment(macCatalyst)
        let pencilOnly = !tools.fingerDraws
        pencil.append(UIAction.nib("more.settings.pencilOnly", "Pencil Only", subtitle: "Fingers scroll, only Apple Pencil draws",
                                   image: NibIcon.image("pencil"), state: pencilOnly ? .on : .off) { [weak self] in
            guard let self else { return }
            var t = tools
            t.fingerDraws = pencilOnly
            apply(t)
        })
        #endif
        return UIMenu.nib("more.settings", "Editor Settings", image: NibIcon.image("sliders"), children: [
            UIMenu(options: .displayInline, children: top),
            UIMenu(options: .displayInline, children: pencil),
        ])
    }

    /// DEBUG and field builds only (NIB_INK): the ink log's Mark Ink Problem. The last section of the More panel.
    /// Its engine switch and the ball pen's look switch are gone: Nib Ink is the only engine, the ball pen always draws its fitted look.
    private func inkEngineMenu() -> UIMenu? {
        #if !NIB_INK
        return nil
        #else
        // Keeps the last 10 s of the field log, the ink frames and window pictures.
        let mark = UIAction.nib("more.ink.markProblem", "Mark Ink Problem", subtitle: "Keeps the last 10 seconds for the ink log",
                                image: NibIcon.image("exclamationmark.triangle")) { InkFieldMark.mark() }
        return UIMenu(title: "Ink Engine", options: .displayInline, children: [mark])
        #endif
    }
    #endif
}

/// DEBUG `-NibSystemMoreMenu` brings back the system menu (before and after runs from one
/// binary). Always off in release.
@MainActor
enum MorePanelSwitch {
    #if DEBUG
    static let systemMenu = ProcessInfo.processInfo.arguments.contains("-NibSystemMoreMenu")
    #else
    static let systemMenu = false
    #endif
}

extension UIAction {
    /// A menu item with a stable identifier: `UIAction.identifier` and the accessibility identifier
    /// UI tests find it by.
    static func nib(_ id: String, _ title: String, subtitle: String? = nil, image: UIImage? = nil,
                    attributes: UIMenuElement.Attributes = [], state: UIMenuElement.State = .off,
                    handler: @escaping () -> Void) -> UIAction {
        let action = UIAction(title: title, subtitle: subtitle, image: image, identifier: UIAction.Identifier(id),
                              attributes: attributes, state: state) { _ in handler() }
        action.accessibilityIdentifier = id
        return action
    }
}

extension UIMenu {
    /// A submenu with a stable identifier (see `UIAction.nib`).
    static func nib(_ id: String, _ title: String, subtitle: String? = nil, image: UIImage? = nil,
                    options: UIMenu.Options = [], children: [UIMenuElement]) -> UIMenu {
        let menu = UIMenu(title: title, subtitle: subtitle, image: image, identifier: UIMenu.Identifier(id),
                          options: options, children: children)
        menu.accessibilityIdentifier = id
        return menu
    }
}
