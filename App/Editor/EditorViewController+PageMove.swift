import UIKit
import NibFormat
import NibStore

/// Page menu `Move to...` and `Open in New Window`, and Select Pages > More > Move.
extension EditorViewController {
    /// The window's library store (the tab container owns it).
    var libraryStore: LibraryStore? { (host as? EditorTabsController)?.store }

    /// Move to...: the Select a Location sheet for the pages at `indices`.
    func showMoveSheet(pages indices: [Int]) {
        guard let session, session.isEditable, let store = libraryStore, !indices.isEmpty else { return }
        guard indices.count < session.pages.count else {
            return showError("A notebook keeps at least one page, so not every page can be moved out of it.")
        }
        let first = indices.min() ?? 0
        let thumb = session.pages.indices.contains(first) ? sidebar.thumbnails.placeholder(for: session.pages[first].id) : nil
        let sheet = PageMoveSheet(
            store: store, pageCount: indices.count, sourceTitle: session.title, sourceURL: stack.assetRoot ?? notebookURL,
            thumbnail: thumb,
            isOpenSomewhere: { [weak store] item in
                store?.liveSeams.contains { $0.tabs.tab(notebookID: item.notebookID, path: item.entry.relativePath) != nil } ?? false
                    // Keep editors: also a notebook open without a tab (an orphan, a library job's package).
                    || (KeepEditors.isOn && OpenPackages.shared.count(inside: item.url) > 0)
            },
            onPick: { [weak self] destination in self?.movePages(indices, to: destination) })
        presentOnTop(PageMoveSheetPresenter.make(sheet))
    }

    private func movePages(_ indices: [Int], to destination: PageMoveDestination) {
        guard let session, let store = libraryStore else { return }
        let ids = indices.compactMap { session.pages.indices.contains($0) ? session.pages[$0].id : nil }
        let current = stack.currentIndex
        objects.clearSelection()
        spinner.startAnimating()
        Task {
            let target = await session.movePages(indices, to: destination, root: store.root)
            spinner.stopAnimating()
            guard let target else { return }
            if sidebar.isSelecting { sidebar.setSelecting(false) }
            let removedBefore = indices.filter { $0 < current }.count
            show(page: min(max(current - removedBefore, 0), max(session.pages.count - 1, 0)))
            await store.reload()
            let name = store.items.first { $0.url.standardizedFileURL == target.standardizedFileURL }?.title
                ?? target.deletingPathExtension().lastPathComponent
            let what = ids.count == 1 ? "Moved 1 page" : "Moved \(ids.count) pages"
            topBar.saveBadge.show(notice: what, detail: "\(what) to \u{201C}\(name)\u{201D}. Undo brings them back here.")
        }
    }

    /// Open in New Window: the notebook moves to a new window that opens at page `index` (one window
    /// per notebook, as the tab menu's Open in New Window).
    func openPageInNewWindow(_ index: Int) {
        guard let session, session.pages.indices.contains(index), WindowOpener.supportsMultipleWindows else { return }
        PageWindowHint.set(session.pages[index].id, for: stack.assetRoot ?? notebookURL)
        stack.scrollTo(page: index, animated: false)
        requestExit(.newWindow)
    }

    /// Called once the editor loads: a window made by a page's Open in New Window starts at that page.
    func applyPageWindowHint() {
        if initialPage == nil, let page = PageWindowHint.take(for: notebookURL) { initialPage = page }
    }
}

/// The page a new window should open at (same process: iPad and Mac windows share it).
@MainActor
enum PageWindowHint {
    private static var pages: [String: PageID] = [:]

    private static func key(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }

    static func set(_ page: PageID, for url: URL) { pages[key(url)] = page }

    static func take(for url: URL) -> PageID? { pages.removeValue(forKey: key(url)) }
}
