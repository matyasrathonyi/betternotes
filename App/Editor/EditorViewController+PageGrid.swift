import UIKit
import NibFormat
import NibEditing

/// The Mac notebook's page grid (`PageGridView`): View > Page Grid (Control-Command-G) opens it over the pages, Done
/// or Escape closes it, and opening a page closes it on that page. Its page operations are the session's undoable
/// ones, so the pages, the sidebar and the file follow.
extension EditorViewController: PageGridHost {
    var isPageGridShown: Bool { pageFeatures.pageGrid != nil }

    func togglePageGrid() {
        if isPageGridShown { gridClose() } else { showPageGrid() }
    }

    func showPageGrid() {
        guard pageFeatures.pageGrid == nil, session != nil, !pages.isEmpty else { return }
        objects.endEditing()
        // Nothing on the page stays selected behind the grid (Edit actions and keys go to the grid).
        objects.clearSelection()
        let grid = PageGridView(host: self)
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.overrideUserInterfaceStyle = chromeStyle
        // Over the pages and the sidebar, under the top bar.
        view.insertSubview(grid, belowSubview: topBar)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            grid.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            grid.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        pageFeatures.pageGrid = grid
        view.layoutIfNeeded()
        grid.showCurrent()
        grid.becomeFirstResponder()
    }

    func gridClose() {
        guard let grid = pageFeatures.pageGrid else { return }
        pageFeatures.pageGrid = nil
        grid.removeFromSuperview()
        becomeFirstResponder()
        refresh()
    }

    // MARK: PageGridHost

    var gridPages: [EditorPage] { pages }
    var gridCurrentPage: Int { stack.currentIndex }
    var gridCanEdit: Bool { canEditPages && !isClosing }
    var gridAssetRoot: URL? { assetRoot }
    var gridThumbnails: PageThumbnailCache { sidebar.thumbnails }
    var gridUndoManager: UndoManager? { session?.undoManager }
    func gridRevision(of page: PageID) -> UInt64 { thumbnailRevision(of: page) }
    func gridNeedsPage(_ index: Int) { session?.ensureLoaded(index) }

    func gridOpen(page index: Int) {
        guard pages.indices.contains(index) else { return }
        gridClose()
        show(page: index)
    }

    func gridReorder(_ order: [PageID], actionName: String) {
        guard gridCanEdit else { return }
        session?.reorderPages(order, actionName: actionName)
    }

    func gridDuplicate(_ ids: [PageID]) {
        guard gridCanEdit, let session else { return }
        Task { _ = await session.duplicatePages(ids) }
    }

    func gridDelete(_ ids: [PageID]) {
        guard gridCanEdit, let session else { return }
        Task { await session.deletePages(ids) }
    }
}

extension EditorViewController {
    /// MacProbe `pagegrid` (DEBUG): the page order (a PDF page's number, `+` for a copy seen before), the current page, the
    /// grid's selection and the undo state, for checks of the grid with real input.
    var pageGridProbeState: String {
        var seen: Set<Int> = []
        let order = pages.map { page -> String in
            guard let i = page.paper.pageIndex else { return "-" }
            defer { seen.insert(i) }
            return seen.contains(i) ? "\(i + 1)+" : "\(i + 1)"
        }
        let um = session?.undoManager
        let grid = pageFeatures.pageGrid.map { "open selected \($0.selection.ordered) focus \($0.selection.focus ?? -1) numbers \($0.shownNumbers.joined(separator: " "))" } ?? "closed"
        return "pagegrid order \(order.joined(separator: " ")) current \(stack.currentIndex) grid \(grid) "
            + "undo \(um?.canUndo ?? false) '\(um?.undoActionName ?? "")' redo \(um?.canRedo ?? false) '\(um?.redoActionName ?? "")'"
    }
}
