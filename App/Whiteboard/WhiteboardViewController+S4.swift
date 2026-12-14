import UIKit
import NibFormat
import NibStore
import NibEditing
import NibInk
import NibInkFile

/// Whiteboard page actions: More > Delete Specific Items for the current board, and the
/// board menu's Move to... and Open in New Window.
extension WhiteboardViewController {
    // MARK: Delete Specific Items

    /// Removes the ink and objects of `categories` from the current board in one undo step, sorted
    /// the same way as a notebook page (pencil, highlighter, everything else as pen; shapes are pen).
    func deleteItems(_ categories: Set<PageItemCategory>) {
        guard isWritable, !isViewOnly, !categories.isEmpty else { return }
        // The whole board's ink, in one document step with the objects.
        let oldDrawing = doc.committedInk
        let kept = oldDrawing.filtered { _, s, _ in !categories.contains(NotebookSession.category(of: s)) }
        var objects = PageObjects(pageId: PageID("board"), layers: [Layer(id: PageObjects.defaultLayerID, items: boardView.items)])
        let removedObjects = PageItemCategory.remove(categories, from: &objects)
        guard kept.count != oldDrawing.count || removedObjects else { return }
        doc.apply(ink: kept.count != oldDrawing.count ? kept : nil,
                  items: objects.layers.flatMap(\.items), actionName: "Delete Page Items")
    }

    // MARK: Open in New Window

    /// The whiteboard moves to a new window that opens at board `id`.
    func openBoardInNewWindow(_ id: String) {
        guard WindowOpener.supportsMultipleWindows else { return }
        PageWindowHint.set(PageID(id), for: url)
        requestExit(.newWindow)
    }

    // MARK: Move to...

    /// The board menu's Move to...: the board goes to the end of another whiteboard (or a new one),
    /// written and read back there before it leaves this whiteboard. At least one board stays.
    func showBoardMoveSheet(_ id: String) {
        guard isWritable, let meta = boards.first(where: { $0.id == id }),
              let tabs = host as? EditorTabsController else { return }
        guard boards.count > 1 else { return showError("A whiteboard keeps at least one board.") }
        let store = tabs.store
        let sheet = PageMoveSheet(
            store: store, pageCount: 1, sourceTitle: tabs.seam.tabs.tab(tabID)?.title ?? meta.title, sourceURL: url,
            thumbnail: thumbnails[id], targetKind: .whiteboard, noun: ("board", "boards"),
            isOpenSomewhere: { [weak store] item in
                store?.liveSeams.contains { $0.tabs.tab(notebookID: item.notebookID, path: item.entry.relativePath) != nil } ?? false
            },
            onPick: { [weak self] destination in self?.moveBoard(meta, to: destination, store: store) })
        let host = PageMoveSheetPresenter.make(sheet)
        var top: UIViewController = self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(host, animated: true)
    }

    private func moveBoard(_ meta: BoardMeta, to destination: PageMoveDestination, store: LibraryStore) {
        guard let package else { return }
        let source = url
        spinner.startAnimating()
        Task {
            defer { spinner.stopAnimating() }
            do {
                try await saveNow()
                let content = try await package.loadBoard(meta.id)
                guard content.isWritable else { throw StoreError.readOnly(.recoveredManifest) }
                let seed = try Self.seed(from: content, title: meta.title, source: source)
                let target: URL
                switch destination {
                case .notebook(let other):
                    let wb = try await WhiteboardPackage.open(other, root: store.root)
                    let added = try await wb.addBoard(title: meta.title, background: meta.background)
                    for (path, data) in seed.assets {
                        guard try await wb.addAsset(data, ext: (path as NSString).pathExtension) == path else {
                            throw PageTransferError.assetMissing(path)
                        }
                    }
                    _ = try await wb.saveBoard(added.id, ink: seed.ink, objects: seed.objects)
                    // Read back before the board leaves this whiteboard.
                    let check = try await WhiteboardPackage.open(other, root: store.root)
                    let back = try await check.loadBoard(added.id, inkValidator: BoardInkStore.validator())
                    guard back.damaged.isEmpty, back.ink.count == seed.ink.count else { throw PageTransferError.verificationFailed }
                    target = other
                case .newNotebook(let title, let folder, let gather, let knownNames):
                    let made = try await WhiteboardPackage.create(in: folder, title: title, seeds: [seed], root: store.root,
                                                                 gather: gather, knownNames: knownNames,
                                                                 createdBy: LibraryStore.createdBy)
                    target = await made.url
                }
                if current?.id == meta.id, let other = boards.first(where: { $0.id != meta.id }) { await show(board: other) }
                try await package.deleteBoard(meta.id)
                await reloadBoardList()
                await store.reload()
                topBar.saveBadge.show(notice: "Moved 1 board",
                                      detail: "\u{201C}\(meta.title)\u{201D} is now in \u{201C}\(target.deletingPathExtension().lastPathComponent)\u{201D}.")
            } catch {
                showError("The board was not moved: \(error.localizedDescription)")
            }
        }
    }

    /// The board's content as a seed for another whiteboard: ink re-tiled for the new board, objects
    /// filed by tile, image assets read through the lock-aware reader.
    private static func seed(from content: BoardContent, title: String, source: URL) throws -> BoardSeed {
        let meta = BoardMeta(title: title, background: content.meta.background)
        let read = BoardInkStore.read(content.ink.map(\.data))
        // A tile that does not decode stops the move, as before (nothing is written).
        if !read.failed.isEmpty { throw CocoaError(.fileReadCorruptFile) }
        let ink = BoardInkStore.tiles(read.drawing, tileSize: meta.tileSize)
        var objects: [BoardTile: [PageItem]] = [:]
        var assets: [String: Data] = [:]
        for item in content.objects {
            if case .image(let im) = item, assets[im.asset] == nil {
                guard let data = try? PackageFiles.read(source.appending(path: im.asset)) else {
                    throw PageTransferError.assetMissing(im.asset)
                }
                assets[im.asset] = data
            }
            guard let f = BoardItems.frame(item) else { continue }
            objects[BoardTile(containing: Double(f.midX), Double(f.midY), tileSize: meta.tileSize), default: []].append(item)
        }
        return BoardSeed(meta: meta, ink: ink, objects: objects, assets: assets)
    }
}
