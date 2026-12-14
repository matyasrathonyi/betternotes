import SwiftUI
import UIKit
import NibFormat
import NibStore
import NibEditing
import NibInk
#if canImport(VisionKit)
import VisionKit
#endif

// MARK: Presenting the panels

extension WhiteboardViewController {
    /// `+`: the Add popover, in the same dark panel as the notebook's More panel
    /// (`PanelController`), not a SwiftUI list, which took the light glass over the white board.
    ///
    /// Field log: the open is the `menu` event of kind `boardAdd` (it read `PanelController`,
    /// the same as More's), a tap that opens nothing is a `boardAdd` event with its reason, and each row's action is a
    /// `panelRow` event (`PanelController.noteRow`).
    func showAddMenu() {
        dismissTemplatesTip()
        guard isWritable, !isViewOnly else {
            return FieldPerf.emit("boardAdd", ["outcome": isViewOnly ? "readOnly" : "notWritable"])
        }
        // `+` may have left a narrow bar for the More panel (`foldsPageActions`): the panel hangs from More then.
        let anchor = topBar.anchor(for: topBar.addPageButton)
        if PopoverToggle.closesInstead(from: anchor) { return FieldPerf.emit("boardAdd", ["outcome": "closed"]) }
        MenuPerf.tap("boardAdd")
        PanelController.present(BoardPanelPages.add(for: self), from: anchor, in: self, style: chromeStyle,
                                compactPopover: true)
    }

    func showTemplatesGallery() {
        let gallery = TemplatesGallery(cancel: { [weak self] in self?.dismiss(animated: true) },
                                       add: { [weak self] id in self?.dismissThen { self?.addBlueprint(id) } })
        let host = UIHostingController(rootView: gallery)
        // A 710 x 770 pt sheet centred over the board (x 250 to 960, y 32 to 802).
        host.modalPresentationStyle = .formSheet
        host.preferredContentSize = CGSize(width: 710, height: 770)
        host.overrideUserInterfaceStyle = chromeStyle
        presentOnTop(host)
    }

    /// Drops a template at the middle of the screen, selected as one group, zoomed so it fits.
    func addBlueprint(_ id: String) {
        guard let b = Blueprint.named(id), isWritable else { return }
        let size = b.size
        let c = screenCenter
        let items = b.place(at: CGPoint(x: c.x - size.width / 2, y: c.y - size.height / 2), after: topZ)
        setItems(boardView.items + items, actionName: "Add Template")
        select(.lasso)
        // Zoomed out so the whole template shows with room around it.
        boardView.fit(CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height)
            .insetBy(dx: -size.width * 0.2, dy: -size.height * 0.2), animated: false)
        selectItems(items.map(\.id))
    }

    /// `...`: the board's More panel, the notebook More panel's dark style.
    func showMorePanel() {
        guard current != nil else { return }
        if PopoverToggle.closesInstead(from: topBar.moreButton) { return }
        MenuPerf.tap("boardMore")
        PanelController.present(BoardPanelPages.more(for: self), from: topBar.moreButton, in: self, style: chromeStyle,
                                arrowless: true, compactPopover: true)
    }

    /// Scan Documents: VisionKit's camera; each scanned sheet is placed as an image.
    func scanDocuments() {
        #if canImport(VisionKit) && !targetEnvironment(macCatalyst)
        guard isWritable, VNDocumentCameraViewController.isSupported else {
            return showError("Scanning documents is not available on this device.")
        }
        let scanner = VNDocumentCameraViewController()
        let delegate = ScanDelegate { [weak self] images in
            let items = images.compactMap { img in img.jpegData(compressionQuality: 0.85).map { (data: $0, ext: "jpg", size: img.size) } }
            self?.place(images: items)
            BoardPanelPages.scanDelegate = nil
        }
        BoardPanelPages.scanDelegate = delegate
        scanner.delegate = delegate
        presentOnTop(scanner)
        #else
        showError("Scanning documents is not available on this device.")
        #endif
    }

    func shareMenuItems() -> [UIMenuElement] {
        [UIAction(title: "Export", image: NibIcon.image("square.and.arrow.up")) { [weak self] _ in
            self?.presentExport(selected: self?.current?.id)
        }, PrintSheet.menuSection { [weak self] in self?.printBoards() }]
    }

    /// File > Export on the Mac: the export sheet for the board shown.
    @objc override func exportFromMenu() { presentExport(selected: current?.id) }

    /// File > Print on the Mac: every board, as Share > Print.
    @objc override func printFromMenu() { printBoards() }

    /// Share > Print: every board as one PDF page each, with its background pattern (Export's defaults), in the
    /// system print UI.
    func printBoards() {
        Task {
            try? await saveNow()
            let title = host?.tabs.tab(tabID)?.title ?? "Whiteboard"
            guard let data = await allBoardsPDF(pattern: true), let folder = try? PrintSheet.scratchFolder() else {
                return showError("The board could not be printed.")
            }
            let file = folder.appending(path: "\(NameRules.sanitize(title)).pdf")
            do { try data.write(to: file, options: .atomic) } catch { return showError("The board could not be printed.") }
            PrintSheet.present(file, jobName: title, from: topBar.anchor(for: topBar.shareButton))
        }
    }

    /// Every board, one PDF page each (page size follows the board); the board shown as it is on screen.
    private func allBoardsPDF(pattern: Bool) async -> Data? {
        var pages: [UIImage] = []
        for b in boards { if let img = await renderBoard(b.id, pattern: pattern) { pages.append(img) } }
        guard let first = pages.first?.size else { return nil }
        return UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: first)).pdfData { ctx in
            for img in pages {
                ctx.beginPage(withBounds: CGRect(origin: .zero, size: img.size), pageInfo: [:])
                img.draw(at: .zero)
            }
        }
    }

    func presentExport(selected id: String?) {
        let sheet = BoardExportSheet(boardTitle: boards.first { $0.id == id }?.title ?? current?.title ?? "Board",
                                     count: boards.count) { [weak self] all, pattern in
            self?.dismiss(animated: true) { self?.export(all: all, boardID: id, pattern: pattern) }
        } cancel: { [weak self] in self?.dismiss(animated: true) }
        let host = UIHostingController(rootView: sheet)
        host.modalPresentationStyle = .formSheet
        // Sized to the form, about 20 pt under the note (320 left 60 pt of empty panel).
        // Two rows and the footnote under the card, 20 pt below it.
        // The Mac's sheet bar is taller: the footnote needs 30 pt more there or its line is cut off.
        host.preferredContentSize = CGSize(width: 420, height: InputStyleMode.isPointerFirst ? 235 : 205)
        presentOnTop(host)
    }

    /// One board as a PNG, or every board as one PDF page each.
    private func export(all: Bool, boardID: String?, pattern: Bool) {
        Task {
            try? await saveNow()
            // Titles are read from the package and become file names: one plain name each.
            let title = NameRules.sanitize(host?.tabs.tab(tabID)?.title ?? "Whiteboard")
            let folder = FileManager.default.temporaryDirectory.appending(path: "board-export-\(UUID().uuidString)", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var file: URL?
            if all {
                let url = folder.appending(path: "\(title).pdf")
                let data = await allBoardsPDF(pattern: pattern)
                    ?? UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 1024, height: 768)).pdfData { _ in }
                try? data.write(to: url)
                file = url
            } else if let id = boardID ?? current?.id, let img = await renderBoard(id, pattern: pattern), let png = img.pngData() {
                let name = NameRules.sanitize(boards.first { $0.id == id }?.title ?? "Board")
                let url = folder.appending(path: "\(title) - \(name).png")
                try? png.write(to: url)
                file = url
            }
            guard let file else { return showError("The board could not be exported.") }
            let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            share.popoverPresentationController?.sourceView = topBar.anchor(for: topBar.shareButton)
            presentOnTop(share)
        }
    }

    /// A board's content at 1x (at most 4096 pt on the long side).
    private func renderBoard(_ id: String, pattern: Bool) async -> UIImage? {
        let view: BoardCanvasView
        if id == current?.id {
            view = boardView
        } else {
            guard let package, let content = try? await package.loadBoard(id) else { return nil }
            return DocumentKindExport.image(content, assetRoot: url, pattern: pattern)
        }
        return DocumentKindExport.image(of: view, pattern: pattern)
    }

    func dismissThen(_ then: @escaping () -> Void) {
        if presentedViewController != nil { PopoverMotion.dismiss(self, completion: then) } else { then() }
    }

    func presentPopover(_ vc: UIViewController, from anchor: UIView, size: CGSize) {
        vc.preferredContentSize = size
        vc.overrideUserInterfaceStyle = chromeStyle
        // The Mac (pointer first): an arrowless panel under its button.
        if PointerPanel.adopt(vc, source: anchor, arrows: .up, delegate: PopoverAdaptivity.shared) { return presentOnTop(vc) }
        vc.modalPresentationStyle = .popover
        vc.popoverPresentationController?.sourceView = anchor
        vc.popoverPresentationController?.permittedArrowDirections = .up
        vc.popoverPresentationController?.delegate = PopoverAdaptivity.shared
        presentOnTop(vc)
    }
}

// MARK: Add and More

/// The board's Add and More panels as `PanelPage`s (`PanelController`): the notebook More
/// panel's dark background and rows. Sizes and row heights at 11 inch, in points.
@MainActor
enum BoardPanelPages {
    #if canImport(VisionKit) && !targetEnvironment(macCatalyst)
    static var scanDelegate: ScanDelegate?
    #endif

    /// 340 x 621; `Templates` over five suggestions and the blue `View all templates`
    /// (rows 50 pt), the two-line `Speed up your workflow with Templates` (58 pt), then Scan Documents
    /// and Import a Document.
    static func add(for vc: WhiteboardViewController) -> PanelPage {
        let then: (@escaping (WhiteboardViewController) -> Void) -> () -> Void = { work in
            { [weak vc] in if let vc { work(vc) } }
        }
        var templates: [PanelRow] = Blueprint.suggested.compactMap { id in
            guard let b = Blueprint.named(id) else { return nil }
            return PanelRow(id: "blueprint.\(id)", title: b.name, image: NibIcon.image(b.symbol),
                            action: then { $0.addBlueprint(id) }, accessibilityID: "import-menu-suggestedBlueprint.\(id)",
                            actsAtOnce: true)
        }
        templates.append(PanelRow(id: "viewMore", title: "All Templates\u{2026}", action: then { $0.showTemplatesGallery() },
                                  textColor: NibPalette.accentText, accessibilityID: "import-menu-viewMore"))
        // The Mac has no camera: Scan Document is left out there (as in the library's New menu).
        let sources = [
            PanelRow(id: "scan", title: "Scan Document", image: NibIcon.image("doc.viewfinder"),
                     action: then { $0.scanDocuments() }, accessibilityID: "import-menu-scanDocuments"),
            PanelRow(id: "import", title: "Import from Files", image: NibIcon.image("square.and.arrow.down"),
                     action: then { $0.importDocument() }, accessibilityID: "import-menu-importDocument"),
        ].filter { !InputStyleMode.isPointerFirst || $0.id != "scan" }
        // At 11 inch the panel ends 16 pt under Import a Document. No
        // height cap: a fitted height equal to the page's size made the navigation popover add its
        // bar again (64 pt too tall). The caption's first baseline 24.5 pt under the
        // Templates card and 49.5 over Scan Documents' card, its lines 20 pt apart; the
        // Templates header is PanelPage's first header (54 pt from the bar to the card).
        var page = PanelPage(title: "Add", sections: [
            PanelSection(header: "Templates", rows: templates),
            PanelSection(header: "Bring In", rows: sources, headerHeight: 74 - PanelSectionHeader.tableGap,
                         headerBaseline: PanelSectionHeader.baselineToCard), // one line now: sits on its card like Templates
        ], size: CGSize(width: 340, height: 760), fitsContent: true)
        page.bottomGap = 16
        return fitted(page, in: vc)
    }

    /// A narrow window (320 pt Split View): the panel is never wider than the window less 10 pt each side.
    static func fitted(_ page: PanelPage, in vc: UIViewController) -> PanelPage {
        guard let w = vc.view.window?.bounds.width, w > 0 else { return page }
        var page = page
        page.size.width = min(page.size.width, w - 20)
        return page
    }

    /// 390 x 675; the board card (60 pt), Background Pattern and Color (44 pt, values with
    /// up-down chevrons), Delete Specific Items; Object Alignment; Settings.
    static func more(for vc: WhiteboardViewController) -> PanelPage {
        guard let meta = vc.current else { return PanelPage(title: "More", sections: [], size: CGSize(width: 390, height: 300)) }
        let writable = vc.isWritable && !vc.isViewOnly
        let bg = meta.background
        let thumb = vc.renderThumbnail(size: CGSize(width: 112, height: 72))
        let pattern = PanelRow(id: "pattern", title: "Background Pattern", image: NibIcon.image("circle.grid.3x3"),
                               isEnabled: writable, accessory: .popup(bg.pattern.title, { [weak vc] in
            UIMenu(options: .singleSelection, children: BoardBackground.Pattern.menuOrder.map { p in
                UIAction(title: p.title, state: vc?.current?.background.pattern == p ? .on : .off) { _ in
                    guard let vc, var b = vc.current?.background else { return }
                    b.pattern = p
                    vc.setBackground(b)
                    vc.reloadMorePanel()
                }
            })
        }), height: 44, accessibilityID: "board.backgroundPattern")
        let color = PanelRow(id: "color", title: "Background Color", image: NibIcon.image("paintpalette"),
                             isEnabled: writable, accessory: .popup(bg.color.title, { [weak vc] in
            UIMenu(options: .singleSelection, children: BoardBackground.Color.menuOrder.map { c in
                UIAction(title: c.title, state: vc?.current?.background.color == c ? .on : .off) { _ in
                    guard let vc, var b = vc.current?.background else { return }
                    b.color = c
                    vc.setBackground(b)
                    vc.reloadMorePanel()
                }
            })
        }), height: 44, accessibilityID: "board.backgroundColor")
        let state = DeleteState()
        let delete = PanelRow(id: "deleteItems", title: "Delete Specific Items", image: NibIcon.image("page.objects"),
                              isEnabled: writable, accessory: .push({ [weak vc] in
            guard let vc else { return PanelPage(title: "Delete Specific Items", sections: [], size: CGSize(width: 390, height: 598)) }
            return deleteItems(for: vc, state: state)
        }), accessibilityID: "board.deleteSpecificItems")
        let defaults = UserDefaults.standard
        let align = PanelSection(header: "Object Alignment", rows: [
            PanelRow(id: "alignObjects", title: "Align Objects", image: NibIcon.image("square.on.square.dashed"),
                     accessory: .toggle(defaults.object(forKey: BoardSettings.alignObjects) as? Bool ?? BoardSettings.alignObjectsDefault, { on in
                defaults.set(on, forKey: BoardSettings.alignObjects)
            }), accessibilityID: "snap_to_objects"),
            PanelRow(id: "alignToGrid", title: "Align to Grid", image: NibIcon.image("squareshape.split.3x3"),
                     accessory: .toggle(defaults.object(forKey: BoardSettings.alignToGrid) as? Bool ?? true, { on in
                defaults.set(on, forKey: BoardSettings.alignToGrid)
            }), accessibilityID: "snap_to_grid"),
        ])
        let prefs = EditorPreferences.current
        var settings: [PanelRow] = [
            PanelRow(id: "resolvedComments", title: "Show Resolved Comments", image: NibIcon.image("text.bubble"),
                     accessory: .toggle(defaults.bool(forKey: CommentMarks.showResolvedKey), { on in
                defaults.set(on, forKey: CommentMarks.showResolvedKey)
                NotificationCenter.default.post(name: CommentMarks.changed, object: nil)
            }), accessibilityID: "view_resolved_comment_threads"),
            PanelRow(id: "sidebarSide", title: "Sidebar", image: NibIcon.image("sidebar"),
                     accessory: .popup(prefs.sidebarPosition.title, {
                UIMenu(options: .singleSelection, children: EditorPreferences.SidebarPosition.allCases.map { side in
                    UIAction(title: side.title, state: EditorPreferences.current.sidebarPosition == side ? .on : .off) { _ in
                        EditorPreferences.update { $0.sidebarPosition = side }
                    }
                })
            }), height: 44),
        ]
        if PhoneLayout.isOn {
            // iPhone: the list is always a cover from the leading edge, so its side has nothing to choose; Editing
            // Mode is not in the bar (`PhoneChrome`), so Read Only is this switch (as in the notebook viewer's More).
            settings.removeAll { $0.id == "sidebarSide" }
            settings.insert(PanelRow(id: "readOnly", title: "Read Only", image: NibIcon.image("editingMode"),
                                     isEnabled: vc.isWritable, accessory: .toggle(vc.isViewOnly, { [weak vc] on in
                guard let vc, on != vc.isViewOnly else { return }
                vc.toggleReadOnly()
            }), accessibilityID: "more.readOnly"), at: 0)
        }
        // The last two rows open Settings pages inside the panel (no chevron). Pencil and Touch
        // only where there is ink input (not on iPhone).
        if InkInputMode.allowsInk {
            settings.append(PanelRow(id: "stylusSettings", title: "Pencil and Touch", image: NibIcon.image("applepencil"),
                                     action: { [weak vc] in vc?.pushPanelPage(StylusSettingsView(), title: "Pencil and Touch") },
                                     keepsOpen: true))
        }
        settings.append(PanelRow(id: "documentEditing", title: "Editor",
                                 image: NibIcon.image("documentEditing"),
                                 action: { [weak vc] in vc?.pushPanelPage(DocumentEditingSettingsView(), title: "Editor") },
                                 keepsOpen: true))
        let bar = barRows(for: vc)
        return fitted(PanelPage(title: "More", sections: (bar.isEmpty ? [] : [PanelSection(rows: bar)]) + [
            PanelSection(rows: [
                PanelRow(id: "boardCard", title: meta.title, accessory: .thumbnail(thumb, CGSize(width: 48, height: 31)),
                         isCard: true, height: 60),
                pattern, color, delete,
            ]),
            align,
            PanelSection(header: "Settings", rows: settings),
        // At 11 inch, a 675 pt frame includes the 13 pt arrow, and the list scrolls under
        // Document Editing. A fixed page size here is read back with the bar added (64 pt), so
        // 598 gives the 662 pt panel; 675 ran to the screen's bottom edge.
        ], size: CGSize(width: 390, height: 598)), in: vc)
    }

    /// The narrow bar (as the notebook's More): Search, `+` and Share when they left the board's top bar
    /// (`EditorTopBar.barFolds`). Share on a board is one action, Export.
    static func barRows(for vc: WhiteboardViewController) -> [PanelRow] {
        let bar = vc.topBar.barFolds
        var rows: [PanelRow] = []
        if bar.contains(.search) {
            rows.append(PanelRow(id: "search", title: "Search", image: NibIcon.image("search"),
                                 isEnabled: vc.topBar.searchButton.isEnabled, action: { [weak vc] in vc?.search.toggle() },
                                 accessibilityID: "more.search"))
        }
        if bar.contains(.addPage) {
            rows.append(PanelRow(id: "add", title: "Add", image: NibIcon.image("plus.circle"),
                                 isEnabled: vc.topBar.addPageButton.isEnabled, action: { [weak vc] in vc?.showAddMenu() },
                                 accessibilityID: "more.addPage"))
        }
        if bar.contains(.share) {
            rows.append(PanelRow(id: "share", title: "Export", image: NibIcon.image("square.and.arrow.up"),
                                 isEnabled: vc.topBar.shareButton.isEnabled,
                                 action: { [weak vc] in vc?.presentExport(selected: vc?.current?.id) },
                                 accessibilityID: "more.share"))
            // Share's Print, beside Export (`printBoards`).
            rows.append(PanelRow(id: "print", title: "Print", image: NibIcon.image("printer"),
                                 isEnabled: vc.topBar.shareButton.isEnabled,
                                 action: { [weak vc] in vc?.printBoards() },
                                 accessibilityID: "more.print"))
        }
        return rows
    }

    final class DeleteState {
        var chosen = Set<PageItemCategory>()
    }

    /// More > Delete Specific Items, as in the notebook: a `Tool` card with a switch per
    /// kind, `Select all` in the bar, `Delete Page Items` dimmed until a switch is on.
    static func deleteItems(for vc: WhiteboardViewController, state: DeleteState) -> PanelPage {
        let symbols: [PageItemCategory: String] = [
            .pen: "fountainPen", .pencil: "pencil", .highlighter: "highlighter", .tape: "tape",
            .text: "textformat", .elements: "sticker", .images: "image", .stickyNotes: "stickyNote",
        ]
        let reload: () -> Void = { [weak vc] in
            guard let vc, let panel = vc.topPanel() else { return }
            panel.reload(deleteItems(for: vc, state: state))
        }
        let rows = PageItemCategory.allCases.map { c in
            PanelRow(id: "delete.\(c.rawValue)", title: c.title, image: NibIcon.image(symbols[c] ?? "circle"),
                     accessory: .toggle(state.chosen.contains(c), { on in
                if on { state.chosen.insert(c) } else { state.chosen.remove(c) }
                reload()
            }), accessibilityID: "board.deleteItems.\(c.rawValue)")
        }
        let delete = PanelRow(id: "deletePageItems", title: "Delete Page Items", isDestructive: !state.chosen.isEmpty,
                              isEnabled: !state.chosen.isEmpty, action: { [weak vc] in vc?.deleteItems(state.chosen) },
                              isButton: true, accessibilityID: "board.deleteItems.delete")
        let allOn = state.chosen.count == PageItemCategory.allCases.count
        var page = PanelPage(title: "Delete Specific Items", sections: [
            PanelSection(header: "Tool", rows: rows), PanelSection(rows: [delete]),
        ], size: CGSize(width: 390, height: 598), trailingButton: (allOn ? "Deselect all" : "Select all", {
            state.chosen = allOn ? [] : Set(PageItemCategory.allCases)
            reload()
        }))
        page.firstHeaderHeight = 38  // a pushed page's first card is 38 pt under the bar
        return fitted(page, in: vc)
    }
}

extension WhiteboardViewController {
    /// The open panel's page on top (More or a page pushed from it).
    func topPanel() -> PanelController? {
        var top: UIViewController? = presentedViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return (top as? UINavigationController)?.topViewController as? PanelController
    }

    /// Pushes a SwiftUI settings page inside the open panel.
    func pushPanelPage(_ page: some View, title: String) {
        guard let nav = topPanel()?.navigationController else { return }
        let host = UIHostingController(rootView: page)
        host.title = title
        host.preferredContentSize = nav.preferredContentSize
        nav.pushViewController(host, animated: true)
    }

    /// Rebuilds the More panel after a background change (the values on its rows).
    func reloadMorePanel() {
        guard let panel = topPanel(), panel.title == "More" else { return }
        panel.reload(BoardPanelPages.more(for: self))
    }
}

// MARK: Templates gallery

struct TemplatesGallery: View {
    let cancel: () -> Void
    let add: (String) -> Void
    @State private var chosen: String?
    /// The Mac: the card under the pointer.
    @State private var hovered: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                // In points: text 19 pt in from the sheet, `Start with a Template` 20 pt
                // semibold at y 120, category names 16 pt semibold 28 pt above their cards, cards
                // 204 x 153 with 17 pt between them, names 12 pt 14 pt under the cards, and 27 pt
                // from a name to the next category.
                VStack(alignment: .leading, spacing: 0) {
                    Text("Choose a Template")
                        .font(.system(size: 20, weight: .semibold))
                        // At 11 inch everything sat 13.5 pt too high (the title at 118, now 132).
                        .padding(.top, 13.5)
                        .padding(.bottom, 28)
                    ForEach(Blueprint.Category.allCases, id: \.self) { category in
                        let items = Blueprint.all.filter { $0.category == category }
                        if !items.isEmpty {
                            Text(category.rawValue).font(.system(size: 16, weight: .semibold))
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(alignment: .top, spacing: 17) {
                                    ForEach(items) { b in card(b) }
                                }
                                .padding(.horizontal, 19)
                                .padding(.top, 28)
                                .padding(.bottom, 27)
                            }
                            .padding(.horizontal, -19)
                        }
                    }
                }
                .padding(.horizontal, 19)
                .padding(.top, 10)
                .padding(.bottom, 16)
            }
            .navigationTitle("Templates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel).macHelp("Cancel (Esc)") }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add to Board") { if let chosen { add(chosen) } }
                        .tint(Color.nibAccent)
                        .disabled(chosen == nil)
                        .accessibilityIdentifier("templates.addToBoard")
                        .macHelp("Add to Board (Return)")
                }
            }
        }
        // The Mac: the sheet takes the keyboard (the board under it kept it): Escape cancels, Return adds the chosen
        // template.
        .background {
            if SettingsMac.isOn {
                MacKeyCatcher(keys: [.return, .escape]) { key in
                    if key == .escape { cancel() } else if let chosen { add(chosen) }
                }
                .accessibilityHidden(true)
            }
        }
    }

    private func card(_ b: Blueprint) -> some View {
        Button { chosen = b.id } label: {
            VStack(spacing: 14) {
                Image(uiImage: BlueprintThumbnails.image(for: b, size: CGSize(width: 408, height: 306)))
                    .resizable()
                    .frame(width: 204, height: 153)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.14), radius: 4, y: 1)
                    .overlay(alignment: .bottom) {
                        if chosen == b.id {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 26))
                                .foregroundStyle(.white, Color.nibAccent)
                                .offset(y: 13)
                        }
                    }
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(chosen == b.id ? Color.nibAccent : .clear, lineWidth: 3))
                Text(b.name).font(.system(size: PopoverMetrics.captionFont)).foregroundStyle(.primary).padding(.top, chosen == b.id ? 8 : 0)
            }
        }
        .buttonStyle(.plain)
        // The Mac: a tint around the card and its name under the pointer (behind the white thumbnail it would not show).
        .background {
            if SettingsMac.isOn {
                // The thumbnail's 12 pt corner plus the 8 pt the tint reaches past it.
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(hovered == b.id ? Color(uiColor: PointerChrome.hoverFill) : .clear)
                    .padding(-8)
            }
        }
        .onHover { inside in
            guard SettingsMac.isOn else { return }
            if inside { hovered = b.id } else if hovered == b.id { hovered = nil }
        }
        .accessibilityIdentifier("template.\(b.id)")
        .accessibilityAddTraits(chosen == b.id ? .isSelected : [])
    }
}

// MARK: Export

struct BoardExportSheet: View {
    let boardTitle: String
    let count: Int
    let export: (_ all: Bool, _ pattern: Bool) -> Void
    let cancel: () -> Void
    @State private var all = false
    @State private var pattern = true

    var body: some View {
        NavigationStack {
            // The explanation is the card's footnote (as a grey row it read as a
            // disabled control), the card starts under the title bar without the form's 35 pt band, and
            // the segments say which boards they mean ("Selected" read as the selected objects).
            Form {
                Section {
                    Picker("Boards", selection: $all) {
                        Text("This Board").tag(false)
                        Text("All Boards").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("export.boards")
                    Toggle("Background Pattern", isOn: $pattern)
                        .accessibilityIdentifier("export.includePattern")
                } footer: {
                    Text(all ? "\(count) boards as one PDF" : "\u{201C}\(boardTitle)\u{201D} as an image")
                        .accessibilityIdentifier("export.note")
                }
            }
            .contentMargins(.top, 6, for: .scrollContent)
            .navigationTitle("Export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel).macHelp("Cancel (Esc)") }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Export") { export(all, pattern) }.tint(Color.nibAccent).accessibilityIdentifier("export.confirm")
                        .macHelp("Export (Return)")
                }
            }
        }
        // The Mac: the sheet takes the keyboard (the board under it kept it), so Return exports and Escape cancels.
        .background {
            if SettingsMac.isOn {
                MacKeyCatcher(keys: [.return, .escape]) { key in
                    if key == .escape { cancel() } else { export(all, pattern) }
                }
                .accessibilityHidden(true)
            }
        }
    }
}

