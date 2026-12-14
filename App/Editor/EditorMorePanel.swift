import UIKit
import NibFormat
import NibStore
import NibEditing
import NibInk

/// The editor's More panel, built instead of the native menu for a clearer structure.
/// Nib's own panel (`PanelController`, `PanelLook.nib`) hanging from "...":
/// - `Page N of M`: four tiles, Bookmark / Bookmarked, Add to Outline, Copy Page, Paste Page;
/// - PAGE: Rotate with three inline turns, Change Template, Go to Page as a number field;
/// - CLEAN UP: Erase by Type (an inner page), Clear Page and Move Page to Trash in red;
/// - QUICK SETTINGS: Pencil Only and Alignment Guides as switches, Editor Settings (Settings on Editor, with this
///   notebook's Lock and Show Resolved Comments);
/// - TEST BUILDS (DEBUG and field builds): Mark Ink Problem.
/// Clear Page and the Erase by Type kinds present nothing, so they act in the tap's turn as the panel goes
/// (`PanelRow.actsAtOnce`). Rows never appear or disappear with state: Paste Page stays in place, dimmed until a page is copied. The ids
/// are the old menu's (`more.*`).
extension EditorViewController {
    /// "..." in the tool row: opens the panel, or closes it when it is up (a second tap).
    func showMorePanel() {
        guard !isClosing else { return }
        if PopoverToggle.closesInstead(from: topBar.moreButton) { return }
        MenuPerf.tap("more")
        objects.endEditing()
        // Tool Position Bottom: the panel stands on "..." at its fitted height (`PanelController.direction`).
        let nav = PanelController.present(morePanelPage(), from: topBar.moreButton, in: self, arrowless: true)
        (nav as? PanelNavigationController)?.onClosed = { [weak self] in
            if let self { MenuWarmup.prepareMoreSoon(self) }
        }
        #if DEBUG
        LibraryMenuDrift.watch(nav)  // `-NibPanelDrift`: the top edge's spread from 0.2 to 1.2 s (open-first-second)
        #else
        _ = nav
        #endif
    }

    /// The panel's root page, rebuilt in place after a change made with it open (Bookmark).
    func reloadMorePanel() {
        guard let nav = presentedViewController as? PanelNavigationController,
              let root = nav.viewControllers.first as? PanelController else { return }
        root.reload(morePanelPage())
    }

    func morePanelPage() -> PanelPage {
        var sections: [PanelSection] = []
        var label = "More"
        let bar = morePanelBarRows()
        if !bar.isEmpty { sections.append(PanelSection(rows: bar)) }
        if let session, !session.pages.isEmpty {
            let i = min(stack.currentIndex, session.pages.count - 1)
            let count = session.pages.count
            label = "More, page \(i + 1) of \(count)"
            sections.append(PanelSection(header: "Page \(i + 1) of \(count)", rows: [morePanelTiles(session: session, index: i)]))
            sections += morePanelPageSections(session: session, index: i)
        }
        sections.append(PanelSection(header: "Quick Settings", rows: morePanelSettingsRows()))
        #if NIB_INK
        // Keeps the last 10 s of the field log, the ink frames and window pictures.
        sections.append(PanelSection(header: "Test Builds", rows: [
            PanelRow(id: "markProblem", title: "Mark Ink Problem", image: NibIcon.image("exclamationmark.triangle"),
                     action: { InkFieldMark.mark() }, accessibilityID: "more.ink.markProblem",
                     accessibilityHint: "Keeps the last 10 seconds for the ink log"),
        ]))
        #endif
        var page = PanelPage.nib(title: "More", sections: sections)
        page.accessibilityLabel = label
        page.accessibilityID = "more.panel"
        return page
    }

    /// The narrow bar: Search, Add Page and Share when they left the top bar (`EditorTopBar.barFolds`).
    private func morePanelBarRows() -> [PanelRow] {
        let bar = topBar.barFolds
        var rows: [PanelRow] = []
        if bar.contains(.search) {
            rows.append(PanelRow(id: "search", title: "Search", image: NibIcon.image("search"),
                                 isEnabled: topBar.searchButton.isEnabled, action: { [weak self] in self?.search.toggle() },
                                 accessibilityID: "more.search"))
        }
        if bar.contains(.addPage) {
            rows.append(PanelRow(id: "addPage", title: "Add Page", image: NibIcon.image("addPage"),
                                 isEnabled: topBar.addPageButton.isEnabled && !topBar.isReadOnlyMode,
                                 action: { [weak self] in self?.showAddPagePanel() }, accessibilityID: "more.addPage"))
        }
        if bar.contains(.share) {
            rows.append(PanelRow(id: "share", title: "Share and Export", image: NibIcon.image("square.and.arrow.up"),
                                 isEnabled: topBar.shareButton.isEnabled,
                                 accessory: .push { [weak self] in self?.morePanelSharePage() ?? .nib(title: "Share", sections: []) },
                                 accessibilityID: "more.share"))
        }
        return rows
    }

    /// The Share button's menu as an inner page of the panel, for a bar too narrow for Share (the same lists:
    /// `shareSendItems`, `sharePrintItems`).
    private func morePanelSharePage() -> PanelPage {
        let row = { (item: ShareItem, symbol: String?) in
            PanelRow(id: item.id, title: item.title, image: (item.symbol ?? symbol).flatMap { NibIcon.image($0) },
                     action: item.run)
        }
        let send = shareSendItems().map { row($0, nil) }
        let print = sharePrintItems().map { row($0, "printer") }
        let present = PanelRow(id: "share.present", title: "Present on a Display", image: NibIcon.image("presenter"),
                               accessory: .popup(PresentationCenter.shared.mode.title, { [weak self] in
            self?.presentationMenu() ?? UIMenu(children: [])
        }))
        return .nib(title: "Share", sections: [PanelSection(header: "Send a Copy", rows: send),
                                               PanelSection(header: "Print", rows: print),
                                               PanelSection(rows: [present])])
    }

    private func morePanelTiles(session: NotebookSession, index i: Int) -> PanelRow {
        let page = session.pages[i]
        let editable = session.isEditable
        let marksEditable = marks?.isEditable ?? false
        let bookmarked = marks?.isBookmarked(page.id) ?? false
        let tiles = [
            PanelTile(id: "more.bookmark", title: "Bookmark", image: NibIcon.image(bookmarked ? "bookmark.fill" : "bookmark"),
                      isOn: bookmarked, onTitle: "Bookmarked", isEnabled: marksEditable, accessibilityLabel: "Bookmark",
                      action: { [weak self] in
                          self?.marks?.toggleBookmark(page.id)
                          self?.reloadMorePanel()
                      }, keepsOpen: true),
            PanelTile(id: "more.addToOutline", title: "Add to Outline", image: NibIcon.image("list.bullet.indent"),
                      isEnabled: marksEditable, action: { [weak self] in self?.marks?.promptAddToOutline(page: page.id) }),
            PanelTile(id: "more.copyPage", title: "Copy Page", image: NibIcon.image("doc.on.doc"),
                      action: { [weak self] in self?.copyPage(i) }),
            // Always here: dimmed until a page is copied (it never moves the rows under it).
            PanelTile(id: "more.pastePage", title: "Paste Page", image: NibIcon.image("doc.on.clipboard"),
                      isEnabled: editable && !PageClipboard.pages.isEmpty, action: { [weak self] in self?.pastePage(after: i) }),
        ]
        return PanelRow(id: "tiles", title: "", accessory: .tiles(tiles), accessibilityID: "more.tiles")
    }

    private func morePanelPageSections(session: NotebookSession, index i: Int) -> [PanelSection] {
        let page = session.pages[i]
        let count = session.pages.count
        let editable = session.isEditable
        // Plain circular arrows on the turn buttons, as the design draws them (the row's own icon is the page turning).
        let turns: [(String, String?, String, Int)] = [("more.rotate.3", "arrow.counterclockwise", "Rotate counterclockwise", 3),
                     ("more.rotate.2", nil, "Rotate 180 degrees", 2),
                     ("more.rotate.1", "arrow.clockwise", "Rotate clockwise", 1)]
        let rotate = PanelRow(id: "rotatePage", title: "Rotate", image: NibIcon.image("rotate.right"), isEnabled: editable,
                              accessory: .buttons(turns.map { id, symbol, label, n in
            PanelButton(id: id, title: symbol == nil ? "180°" : nil,
                        image: symbol.flatMap { NibIcon.native($0, configuration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)) },
                        accessibilityLabel: label, isEnabled: editable) { [weak self] in self?.rotatePage(i, turns: n) }
        }), accessibilityID: "more.rotatePage")
        let template = PanelRow(id: "changeTemplate", title: "Change Template", image: NibIcon.image("template"),
                                isEnabled: editable && page.paper.kind != .pdf, accessory: .glyph(nil),
                                action: { [weak self] in self?.showChangeTemplate(i) }, accessibilityID: "more.changeTemplate")
        // The inline field replaces the old alert: type a number, Return goes there and closes the panel.
        let goTo = PanelRow(id: "goToPage", title: "Go to Page", image: NibIcon.image("arrow.right.square"),
                            accessory: .field(placeholder: "1 to \(count)", onReturn: { [weak self] text in self?.goToPage(text) }),
                            accessibilityID: "more.goToPage")
        let erase = PanelRow(id: "eraseByType", title: "Erase by Type", image: NibIcon.image("page.objects"), isEnabled: editable,
                             accessory: .push({ [weak self] in
            self?.eraseByTypePage(index: i) ?? PanelPage.nib(title: "Erase by Type", sections: [], pushed: true)
        }), accessibilityID: "more.eraseByType")
        let clear = PanelRow(id: "clearPage", title: "Clear Page", image: NibIcon.image("xmark.rectangle.portrait"),
                             isDestructive: true, isEnabled: editable, action: { [weak self] in self?.clearPage(i) },
                             accessibilityID: "more.clearPage", actsAtOnce: true, accessibilityHint: "Can be undone")
        let trash = PanelRow(id: "trashPage", title: "Move Page to Trash", image: NibIcon.image("trash"), isDestructive: true,
                             isEnabled: editable && PagePlanning.canRemove(count: count),
                             action: { [weak self] in self?.confirmMoveToTrash(i) }, accessibilityID: "more.trashPage")
        return [
            PanelSection(header: "Page", rows: [rotate, template, goTo]),
            PanelSection(header: "Clean Up", rows: [erase, clear, trash]),
        ]
    }

    /// More > Erase by Type: the eight kinds; a tap takes that kind off the page in one undo step and closes the panel.
    func eraseByTypePage(index i: Int) -> PanelPage {
        let editable = session?.isEditable ?? false
        let rows = PageItemCategory.allCases.map { category in
            PanelRow(id: "erase.\(category.rawValue)", title: category.title,
                     image: NibIcon.image(Self.eraseSymbols[category] ?? "circle"), isEnabled: editable,
                     action: { [weak self] in self?.erase([category], onPage: i) },
                     accessibilityID: "more.erase.\(category.rawValue)", actsAtOnce: true, accessibilityHint: "Can be undone")
        }
        var page = PanelPage.nib(title: "Erase by Type", sections: [
            PanelSection(header: "Erase from page \(i + 1), one undo step", rows: rows),
        ], pushed: true)
        page.accessibilityID = "more.eraseByType.page"
        return page
    }

    private func morePanelSettingsRows() -> [PanelRow] {
        var rows: [PanelRow] = []
        // iPhone: Editing Mode is not in the bar (`PhoneChrome`); Read Only is this switch.
        if PhoneLayout.isOn {
            rows.append(PanelRow(id: "readOnly", title: "Read Only", image: NibIcon.image("editingMode"),
                                 isEnabled: topBar.editingModeButton.isEnabled,
                                 accessory: .toggle(PhoneCompanion.notebookReader ? isReadOnlyChoice : isViewOnly, { [weak self] on in
                guard let self else { return }
                // The phone companion's reader: the switch is the remembered choice, not whether the tools show.
                if PhoneCompanion.notebookReader { return setReadOnlyChoice(on) }
                guard on != isViewOnly else { return }
                toggleEditingMode()
            }), accessibilityID: "more.readOnly"))
        }
        #if !targetEnvironment(macCatalyst)
        // One setting with Settings > Pencil and Touch > Single Finger Panning (`tools.fingerDraws`). Not without ink
        // input (iPhone, Mac), where nothing draws.
        if InkInputMode.allowsInk {
        rows.append(PanelRow(id: "pencilOnly", title: "Pencil Only", image: NibIcon.image("pencil"),
                             accessory: .toggle(!tools.fingerDraws, { [weak self] on in
            guard let self else { return }
            var t = tools
            t.fingerDraws = !on
            apply(t)
        }), accessibilityID: "more.settings.pencilOnly", accessibilityHint: "Fingers scroll, only Apple Pencil draws"))
        }
        #endif
        // The object drag guides read `AlignObjectsSetting` on every drag.
        rows.append(PanelRow(id: "alignGuides", title: "Alignment Guides", image: NibIcon.image("square.on.square.dashed"),
                             accessory: .toggle(AlignObjectsSetting.load(), { on in AlignObjectsSetting.save(on) }),
                             accessibilityID: "more.alignGuides"))
        rows.append(PanelRow(id: "settings", title: "Editor Settings", image: NibIcon.image("sliders"),
                             accessory: .glyph(NibIcon.image("macwindow")),
                             action: { [weak self] in
                                 guard let self else { return }
                                 EditorSettingsLinks.show(.editor, from: self)
                             }, accessibilityID: "more.settings", accessibilityHint: "Opens a window"))
        return rows
    }
}
