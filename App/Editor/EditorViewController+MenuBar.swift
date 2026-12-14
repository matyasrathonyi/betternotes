import UIKit
import NibEditing

/// The app menu's editor items (Jump to Page, Show Sidebar, Search) reach the live notebook editor through the
/// responder chain (like `EditorMenu.close()`). `EditorScreen` sends `runMenuBarCommand(_:)` with an
/// `EditorMenuBarSender`; the document commands are `MacMenu`'s (`MacMenuCommandHandling` below).
@MainActor
final class EditorMenuBarSender: NSObject {
    enum Request {
        case app(AppMenu.Action)
    }

    let request: Request
    init(_ request: Request) { self.request = request }

    /// True when a responder took it.
    @discardableResult
    static func send(_ request: Request) -> Bool {
        UIApplication.shared.sendAction(#selector(EditorViewController.runMenuBarCommand(_:)), to: nil,
                                        from: EditorMenuBarSender(request), for: nil)
    }
}

extension EditorViewController {
    @objc func runMenuBarCommand(_ sender: Any?) {
        guard let request = (sender as? EditorMenuBarSender)?.request else { return }
        switch request {
        case .app(.jumpToPage):
            askJumpToPage()
        case .app(.search):
            if topBar.searchButton.isEnabled { search.open() }
        case .app(.toggleSidebar):
            perform(.toggleSidebar)
        case .app:
            break
        }
    }
}

// MARK: Menu bar (MacMenu, Mac and iPad)

extension EditorViewController: MacMenuCommandHandling {
    override func validate(_ command: UICommand) {
        super.validate(command)
        MacMenu.validate(command, handler: self)
    }

    func canRunMenuCommand(_ command: MacMenuBar.Command) -> Bool {
        if isParked { return false }
        if let tab = MacMenu.canRunTab(command, host: host, tabID: tabID, enabled: !isClosing && topBar.tabBar.isEnabled) {
            return tab
        }
        let pageCount = session?.pages.count ?? 0
        let editable = !isViewOnly && !isClosing
        switch command {
        case .newPage: return editable && topBar.addPageButton.isEnabled
        case .duplicate:
            if let grid = pageFeatures.pageGrid { return grid.canDuplicate }
            return objects.hasSelection && session?.isReadOnly == false
        case .pageGrid: return InputStyleMode.isPointerFirst && pageCount > 0 && !isClosing
        case .link: return editable && objects.mode == .text
        case .zoomIn, .zoomOut, .actualSize, .zoomToFit: return !pages.isEmpty
        case .toggleSidebar: return topBar.sidebarButton.isEnabled
        case .jumpToPage, .firstPage, .previousPage, .nextPage, .lastPage: return pageCount > 0
        case .pen, .pencil, .highlighter, .tape, .drawShape, .writingTools, .eraser, .lasso:
            return editable && command.editorAction.map(InkInputMode.policy.offers) == true
        case .text: return editable && topBar.textButton?.isEnabled == true
        case .image: return editable && topBar.imageButton?.isEnabled == true
        case .stickyNote: return editable && topBar.button(for: .stickyNote)?.isEnabled == true
        case .shapes: return editable && topBar.button(for: .shapes)?.isEnabled == true
        default: return false
        }
    }

    func runMenuCommand(_ command: MacMenuBar.Command) {
        guard !isParked else { return }
        switch command {
        case .duplicate:
            if let grid = pageFeatures.pageGrid { grid.duplicateSelection() } else { objects.duplicate() }
        case .pageGrid: togglePageGrid()
        case .jumpToPage: askJumpToPage()
        case .closeTab, .closeAllTabs, .closeWindow:
            if let exit = MacMenu.tabExit(command, host: host, tabID: tabID) { requestExit(exit) }
        default:
            if let action = command.editorAction { perform(action) }
        }
    }

    func menuIsChecked(_ command: MacMenuBar.Command) -> Bool {
        MacMenu.isCurrentTab(command, host: host, tabID: tabID)
    }

    func menuTitle(for command: MacMenuBar.Command) -> String? {
        if command == .toggleSidebar { return isSidebarShown ? "Hide Sidebar" : "Show Sidebar" }
        if command == .pageGrid { return isPageGridShown ? "Hide Page Grid" : "Page Grid" }
        return MacMenu.closeTitle(command) ?? MacMenu.tabTitle(command, host: host)
    }

    // Edit > Undo and Redo: the notebook's own history (its Command-Z key command did the work while the items
    // stayed dimmed).
    @objc(undo:) func undoFromMenu(_ sender: Any?) { undo() }
    @objc(redo:) func redoFromMenu(_ sender: Any?) { redo() }

    /// For `canPerformAction`: the menu's commands and Undo and Redo; nil for anything else.
    func canPerformMenuAction(_ action: Selector, sender: Any?) -> Bool? {
        if let menu = MacMenu.canPerform(action, handler: self) { return menu }
        // The iPad keeps what it had: nothing here answered Undo and Redo there.
        let mac = InputStyleMode.isPointerFirst
        switch action {
        case #selector(undoFromMenu(_:)): return mac && undoCapsule.undoButton.isEnabled && !isViewOnly
        case #selector(redoFromMenu(_:)): return mac && undoCapsule.redoButton.isEnabled && !isViewOnly
        // Edit > Find, Find Next and Find Previous: the notebook's search, as Command-F and Command-G open it.
        case #selector(find(_:)), #selector(findNext(_:)), #selector(findPrevious(_:)):
            return mac && topBar.searchButton.isEnabled
        default: return nil
        }
    }
}
