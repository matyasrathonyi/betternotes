import UIKit
import NibFormat
import NibStore
import NibEditing
import NibRender
import NibShapes
import NibInk
import UniformTypeIdentifiers

extension EditorViewController {
    // MARK: Tabs

    /// Redraws the tab row from the host's tab list.
    func reloadTabs() {
        guard let host else { return }
        let tabs = host.tabs
        topBar.tabBar.memory = host.tabRow
        topBar.tabBar.update(tabs: tabs.tabs, activeID: tabID)
    }

    /// The active tab's menu in this order: Location, Last Edit, Pages,
    /// Recognition Language (disabled for now), then Convert to Whiteboard and Open in New
    /// Window (disabled until they exist), Move to a Different Folder and Close Other Tabs.
    func tabMenuItems() -> [UIMenuElement] {
        let tab = host?.tabs.tab(tabID)
        let location = TabInfo.location(folderPath: tab?.folderPath ?? "")
        let count = session?.pages.count ?? 0
        let pages = TabInfo.pages(current: stack.currentIndex, count: count)
        var lastEdit = "Unknown"
        // The package's current place (it follows moves); the tab's URL before it opened.
        if let date = NotebookInfoReader.newestDate(in: stack.assetRoot ?? notebookURL) {
            lastEdit = date.formatted(.relative(presentation: .named))
        }
        func info(_ title: String, _ value: String, _ id: String) -> UIAction {
            let action = UIAction(title: title, subtitle: value, attributes: .disabled) { _ in }
            action.accessibilityIdentifier = id
            return action
        }
        let infos = UIMenu(options: .displayInline, children: [
            info("Location", location, "tabMenu.location"),
            info("Last Edit", lastEdit, "tabMenu.lastEdit"),
            info("Pages", pages, "tabMenu.pages"),
            info("Recognition Language", "Auto Detect", "tabMenu.recognitionLanguage"),
        ])
        let move = UIAction(title: "Move to a Different Folder", image: NibIcon.image("move"),
                            attributes: session == nil || isClosing ? .disabled : []) { [weak self] _ in
            guard let self else { return }
            host?.editorMoveNotebook(self)
        }
        move.accessibilityIdentifier = "tabMenu.move"
        // A menu cannot hold a text field for the title, so Rename opens one.
        let canRename = session.map { !$0.isReadOnly } == true && !isClosing
        let rename = UIAction(title: "Rename", image: NibIcon.image("character.cursor.ibeam"),
                              attributes: canRename ? [] : .disabled) { [weak self] _ in self?.promptRename() }
        rename.accessibilityIdentifier = "tabMenu.rename"
        let others = (host?.tabs.count ?? 1) > 1
        let closeOthers = UIAction(title: "Close Other Tabs", image: NibIcon.image("xmark.square"),
                                   attributes: others ? .destructive : [.destructive, .disabled]) { [weak self] _ in
            self?.host?.editorCloseOtherTabs()
        }
        closeOthers.accessibilityIdentifier = "tabMenu.closeOthers"
        // WhiteboardConvert.swift.
        let whiteboard = UIAction(title: "Convert to Whiteboard", image: NibIcon.image("rectangle.on.rectangle.angled"),
                                  attributes: session == nil || isClosing ? .disabled : []) { [weak self] _ in self?.convertToWhiteboard() }
        whiteboard.accessibilityIdentifier = "tabMenu.convertToWhiteboard"
        let newWindow = UIAction(title: "Open in New Window", image: NibIcon.image("macwindow.badge.plus"),
                                 attributes: WindowOpener.supportsMultipleWindows && !isClosing ? [] : .disabled) { [weak self] _ in
            self?.requestExit(.newWindow)
        }
        newWindow.accessibilityIdentifier = "tabMenu.newWindow"
        let tags = UIAction(title: "Tags\u{2026}", image: NibIcon.image("number"),
                            attributes: session == nil || isClosing ? .disabled : []) { [weak self] _ in
            guard let self else { return }
            host?.editorEditTags(self)
        }
        tags.accessibilityIdentifier = "tabMenu.tags"
        return [UIMenu(title: tab?.title ?? "", options: .displayInline, children: [infos]),
                UIMenu(options: .displayInline, children: [rename, whiteboard, move, tags, newWindow, closeOthers])]
    }

    /// The tab popover, anchored under the active tab's title and chevron.
    func showTabMenu(from anchor: UIView) {
        if PopoverToggle.closesInstead(from: anchor) { return }
        MenuPerf.tap("tabMenu")
        let panel = tabMenuPanel()
        let nav = PopoverPage.popover(panel, from: anchor, style: chromeStyle, arrows: .up)
        // The arrow starts at the chevron, 9 pt above the tab's bottom edge (the
        // popover's body begins 4 pt under the tab row).
        nav.popoverPresentationController?.sourceRect = CGRect(x: 0, y: 0, width: anchor.bounds.width,
                                                              height: max(1, anchor.bounds.height - 9))
        nav.setNavigationBarHidden(true, animated: false)
        presentOnTop(nav)
        // The date shown is the one read at idle (or at the last menu); a newer one replaces it in place.
        refreshTabMenuDate { [weak panel] text in panel?.setLastEdit(text) }
    }

    /// The Last Edit text of the tab menu, from the date read off the main thread (`refreshTabMenuDate`).
    private var tabMenuLastEditText: String {
        tabMenuLastEdit.map { $0.formatted(.relative(presentation: .named)) } ?? "Unknown"
    }

    /// Reads the notebook's newest date off the main thread (a few file system reads); `changed` gets the new
    /// Last Edit text when it differs from what was shown.
    func refreshTabMenuDate(_ changed: ((String) -> Void)? = nil) {
        let url = stack.assetRoot ?? notebookURL
        let before = tabMenuLastEditText
        Task { [weak self] in
            let date = await Task.detached(priority: .userInitiated) { NotebookInfoReader.newestDate(in: url) }.value
            guard let self, let date else { return }
            tabMenuLastEdit = date
            let text = tabMenuLastEditText
            if text != before { changed?(text) }
        }
    }

    /// The tab menu's page for this editor's notebook, with its actions wired.
    func tabMenuPanel() -> TabMenuPanel {
        let tab = host?.tabs.tab(tabID)
        let lastEdit = tabMenuLastEditText
        let ready = session != nil && !isClosing
        let info = TabMenuPanel.Info(
            title: tab?.title ?? session?.title ?? "",
            location: TabInfo.location(folderPath: tab?.folderPath ?? ""),
            lastEdit: lastEdit,
            pages: TabInfo.pages(current: stack.currentIndex, count: session?.pages.count ?? 0),
            canRename: ready && session?.isReadOnly == false,
            canMove: ready,
            canOpenInNewWindow: WindowOpener.supportsMultipleWindows && !isClosing,
            canConvert: ready && session?.isReadOnly == false,
            hasOtherTabs: (host?.tabs.count ?? 1) > 1)
        let panel = TabMenuPanel(info: info)
        panel.onRename = { [weak self] name in self?.rename(to: name) }
        panel.onMove = { [weak self] in
            guard let self else { return }
            host?.editorMoveNotebook(self)
        }
        panel.onTags = { [weak self] in
            guard let self else { return }
            host?.editorEditTags(self)
        }
        panel.onOpenInNewWindow = { [weak self] in self?.requestExit(.newWindow) }
        panel.onCloseOtherTabs = { [weak self] in self?.host?.editorCloseOtherTabs() }
        // WhiteboardConvert.swift saves the notebook, then asks.
        panel.onConvertToWhiteboard = { [weak self] in self?.convertToWhiteboard() }
        return panel
    }

    private func promptRename() {
        guard let session else { return }
        let alert = UIAlertController(title: "Rename Notebook", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = self.host?.tabs.tab(self.tabID)?.title ?? session.title
            field.clearButtonMode = .whileEditing
            field.autocapitalizationType = .sentences
            field.returnKeyType = .done
            field.accessibilityIdentifier = "rename.field"
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        let save = UIAlertAction(title: "Rename", style: .default) { [weak self, weak alert] _ in
            let name = alert?.textFields?.first?.text ?? ""
            self?.rename(to: name)
        }
        alert.addAction(save)
        alert.preferredAction = save
        presentOnTop(alert)
    }

    func rename(to raw: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let session, !session.isReadOnly, !isClosing, !name.isEmpty,
              name != host?.tabs.tab(tabID)?.title else { return }
        session.enqueue("rename the notebook") { try await $0.setTitle(name) }
        Task {
            // The title is saved first, so the library reload that follows the file rename reads it.
            await session.flush()
            if let message = await host?.editorRenamed(self, to: name) { showError(message) }
        }
    }

    /// The notebook was moved (tab menu): the package follows it through its presenter; page
    /// backgrounds (PDF assets) and thumbnails read from the new place.
    func packageMoved() {
        guard let session else { return }
        Task {
            stack.assetRoot = await session.package.url
            stack.reloadAllPages()
        }
    }
}
