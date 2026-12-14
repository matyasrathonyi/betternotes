import UIKit
import NibFormat
import NibStore
import NibStroke
import NibInkFile

/// What `ObjectsController` edits: a list of pages with ink and objects, an undo stack, and a commit
/// path. A notebook's `NotebookSession` is one; a whiteboard's board is another (one page in the
/// canvas's own coordinates, `BoardObjectsDocument`). The object tools run on both.
///
/// The ink is Nib's own model (`NibDrawing`, `EditorPage.ink`), by stroke index. A board
/// still keeps its ink in the tagged PencilKit form; `ObjectsPencilKitBridge.swift` adapts it.
@MainActor
protocol ObjectsDocument: AnyObject {
    var pages: [EditorPage] { get }
    func index(of id: PageID) -> Int?
    /// Bumped on every change of the page; a selection made at another revision is stale.
    func revision(of id: PageID) -> UInt64
    /// One undo step that replaces the page's ink and/or objects. False when refused.
    func commitPage(_ id: PageID, ink: NibDrawing?, objects: PageObjects?, actionName: String) -> Bool
    var notebookID: String { get }
    var undoManager: UndoManager { get }
    /// Page `index`'s ink once read (its objects are read with it), nil when it cannot be.
    func loadedInk(_ index: Int) async -> NibDrawing?
    /// Copies image bytes into the package's assets (through the lock layer) and returns the path.
    func importAsset(_ data: Data, ext: String) async throws -> String
}

/// The view the pages are shown in: slots with an overlay and object layers per page.
@MainActor
protocol ObjectsSurface: UIView {
    func objectsSlot(for id: PageID) -> (any ObjectsSlot)?
    /// Screen points per page point (before a live pinch).
    var bakedScale: CGFloat { get }
    /// Puts the model of page `index` back on screen (after a preview or a refused edit).
    func reloadPage(_ index: Int)
    var currentIndex: Int { get }
    /// The part of page `index` on screen, in page points.
    func visiblePageRect(_ index: Int) -> CGRect?
    var overlayMode: SelectionOverlayView.Mode { get set }
    var assetRoot: URL? { get }
    /// Shows a page's ink without the strokes at `lifted` (a dragged selection lifts them off), without telling the
    /// model: `rest` is that ink (the page's ink with `lifted` removed). `reloadPage` puts the model back.
    func previewInk(_ rest: NibDrawing, without lifted: IndexSet, for id: PageID)
    /// A lasso drag shows a page's Nib Ink highlighter strokes as `strokes` (the lifted ones moved) in
    /// the page's own highlighter layer, which multiplies with the page as they do once placed.
    func previewHighlights(_ strokes: [EngineStroke], for id: PageID)
    var fingerDraws: Bool { get }
    var overlayDelegate: SelectionOverlayDelegate? { get set }
    var onSlotRecycle: ((PageID) -> Void)? { get set }
    /// The scroll view the keyboard avoidance moves, and its own bottom inset.
    var objectsScroll: UIScrollView { get }
    var bottomInset: CGFloat { get }
    /// Zooms in so `rect` (page points) fills about 45% of the width (Zoom without the accessories).
    func zoomIn(on rect: CGRect, pageID: PageID)
}

/// One page on screen: the selection overlay, the object layers on either side of the ink.
@MainActor
protocol ObjectsSlot: UIView {
    var overlay: SelectionOverlayView { get }
    var objectsBelow: ObjectsLayerView { get }
    var objectsAbove: ObjectsLayerView { get }
    /// The scale the object layers draw at (page points to layer points).
    var objectsScale: CGFloat { get }
    /// The frame ledger's page key when the slot draws Nib Ink (a page slot, a whiteboard): the lasso then lifts engine
    /// strokes onto an engine surface in the overlay. Nil: lifted ink goes in an image.
    var engineLiftLedgerPage: UInt64? { get }
}

extension NotebookSession: ObjectsDocument {
    func importAsset(_ data: Data, ext: String) async throws -> String {
        try await package.importAsset(data, ext: ext)
    }
}

extension PageSlotView: ObjectsSlot {
    var objectsScale: CGFloat { overlay.scale }
    var engineLiftLedgerPage: UInt64? { ledgerPage }
}

extension PageStackView: ObjectsSurface {
    func objectsSlot(for id: PageID) -> (any ObjectsSlot)? { slot(for: id) }
    func previewHighlights(_ strokes: [EngineStroke], for id: PageID) { slot(for: id)?.surface.previewHighlights(strokes) }
    var objectsScroll: UIScrollView { scroll }

    func zoomIn(on rect: CGRect, pageID: PageID) {
        guard let slot = slot(for: pageID) else { return }
        let viewRect = slot.overlay.view(rect)
        let center = slot.overlay.convert(CGPoint(x: viewRect.midX, y: viewRect.midY), to: content)
        let now = zoomFactor
        let target = now * (0.45 * bounds.width / max(viewRect.width, 1))
        let factor = min(maxZoomFactor, max(now, target))
        guard factor > now * 1.02 else { return }
        zoom(factor: factor, around: center, animated: true)
    }
}
