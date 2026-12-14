import CoreGraphics
import NibFormat

/// Where a new page goes relative to a page (Add Page: Before, After, Last Page).
public enum PagePlacement: String, Sendable, CaseIterable {
    case before, after, end

    public var title: String {
        switch self {
        case .before: "Before"
        case .after: "After"
        case .end: "At End"
        }
    }

    /// The wording in the Add Page panel's segmented control.
    public var menuTitle: String {
        switch self {
        case .before: "Before"
        case .after: "After"
        case .end: "Last Page"
        }
    }
}

/// One change to a notebook's page order. Every edit has an inverse, which is what undo registers.
public enum PageEdit: Sendable, Equatable {
    case insert(PageID, at: Int)
    case remove(PageID)
    case move(PageID, to: Int)
}

/// Pure planning for page operations: target indices, the resulting order and inverse edits.
/// The editor applies an edit to its own model at once and hands the same edit to the store.
public enum PagePlanning {
    /// The index a new page takes. `anchor` is the index of the page the user acted on; nil (or out
    /// of range) means the end.
    public static func insertionIndex(_ placement: PagePlacement, anchor: Int?, count: Int) -> Int {
        guard let anchor, anchor >= 0, anchor < count else { return count }
        switch placement {
        case .before: return anchor
        case .after: return anchor + 1
        case .end: return count
        }
    }

    /// Applies `edit` to `order` and returns the edit that undoes it, or nil when it does not apply
    /// (unknown id, id already present). Indices are clamped like `Array.insert`.
    @discardableResult
    public static func apply(_ edit: PageEdit, to order: inout [PageID]) -> PageEdit? {
        switch edit {
        case .insert(let id, let at):
            guard !order.contains(id) else { return nil }
            order.insert(id, at: clamp(at, order.count))
            return .remove(id)
        case .remove(let id):
            guard let i = order.firstIndex(of: id) else { return nil }
            order.remove(at: i)
            return .insert(id, at: i)
        case .move(let id, let to):
            guard let i = order.firstIndex(of: id) else { return nil }
            order.remove(at: i)
            order.insert(id, at: clamp(to, order.count))
            return .move(id, to: i)
        }
    }

    /// The page to show after page `removed` is deleted, given the page that was current.
    /// Stays on the same page when it was another one; otherwise the page that took its place,
    /// or the new last page.
    public static func currentAfterRemoving(_ removed: Int, current: Int, countBefore: Int) -> Int {
        let countAfter = countBefore - 1
        guard countAfter > 0 else { return 0 }
        if current > removed { return current - 1 }
        return min(current, countAfter - 1)
    }

    /// Whether a page may be deleted: a notebook always keeps at least one page.
    public static func canRemove(count: Int) -> Bool { count > 1 }

    private static func clamp(_ i: Int, _ count: Int) -> Int { min(max(i, 0), count) }
}

/// Cache key for a rendered page thumbnail. `revision` is bumped by the editor on every change
/// that shows in a thumbnail (ink, paper, size), so a stale image is never served.
public struct ThumbnailKey: Hashable, Sendable, CustomStringConvertible {
    public var page: PageID
    public var revision: UInt64
    public var pixelWidth: Int

    public init(page: PageID, revision: UInt64, pixelWidth: Int) {
        self.page = page
        self.revision = revision
        self.pixelWidth = pixelWidth
    }

    public var description: String { "\(page.rawValue)-r\(revision)-w\(pixelWidth)" }

    /// Pixel width for a thumbnail `pointWidth` wide on a `screenScale` screen, rounded up to a
    /// multiple of 32 so small layout changes reuse the same image.
    public static func pixelWidth(pointWidth: CGFloat, screenScale: CGFloat) -> Int {
        let px = max(1, Int((pointWidth * max(screenScale, 1)).rounded(.up)))
        return ((px + 31) / 32) * 32
    }
}

/// Thumbnail geometry.
public enum ThumbnailGeometry {
    /// The page aspect-fitted inside `box`, centred horizontally and bottom-aligned, so
    /// thumbnails of mixed sizes line up on their bottom edge.
    public static func frame(page: Size, in box: CGSize) -> CGRect {
        guard page.w > 0, page.h > 0, box.width > 0, box.height > 0 else { return .zero }
        let s = min(box.width / CGFloat(page.w), box.height / CGFloat(page.h))
        let w = CGFloat(page.w) * s, h = CGFloat(page.h) * s
        return CGRect(x: (box.width - w) / 2, y: box.height - h, width: w, height: h)
    }
}

/// Rotate Page geometry: how ink and objects move when a page turns by quarter turns clockwise.
/// Page points, origin top-left, y down (UIKit and PencilKit).
public enum PageTurn {
    /// Maps a point on the page of `pageSize` to the same point on the turned page.
    public static func transform(turns: Int, pageSize: Size) -> CGAffineTransform {
        PageRotation.transform(turns: turns, pageSize: pageSize)
    }

    /// The objects turned with the page: each box's centre follows the page and its rotation grows
    /// by the turn, so its unrotated size stays the same (text keeps its wrap width).
    public static func rotated(_ o: PageObjects, turns: Int, pageSize: Size) -> PageObjects {
        let k = PageRotation.normalized(turns)
        guard k != 0 else { return o }
        let t = transform(turns: k, pageSize: pageSize)
        let angle = Double(k) * .pi / 2
        func turn(_ h: inout ObjectHeader) {
            let f = h.frame
            let c = CGPoint(x: f.x + f.w / 2, y: f.y + f.h / 2).applying(t)
            h.frame = Rect(x: c.x - f.w / 2, y: c.y - f.h / 2, w: f.w, h: f.h)
            var r = (h.rotation + angle).truncatingRemainder(dividingBy: 2 * .pi)
            if abs(r) < 1e-9 || abs(abs(r) - 2 * .pi) < 1e-9 { r = 0 }
            h.rotation = r
        }
        var c = o
        for l in c.layers.indices {
            for i in c.layers[l].items.indices {
                switch c.layers[l].items[i] {
                case .text(var text): turn(&text.header); c.layers[l].items[i] = .text(text)
                case .image(var image): turn(&image.header); c.layers[l].items[i] = .image(image)
                // Connectors are kept unrotated with their frame spanning both ends (`Connectors.setEnds`),
                // so elbow and curved routes run along the page's axes and `Connectors.follow` does
                // not make them jump later: move the ends with the page instead of turning the box.
                case .shape(var shape) where shape.isConnector:
                    if let (a, b) = Connectors.ends(shape) {
                        Connectors.setEnds(&shape, a.applying(t), b.applying(t))
                    } else {
                        turn(&shape.header)
                    }
                    c.layers[l].items[i] = .shape(shape)
                // Shape points are relative to the frame, so turning the header turns the shape, and
                // its label (drawn in the frame) turns with it.
                case .shape(var shape): turn(&shape.header); c.layers[l].items[i] = .shape(shape)
                // Tape keeps no rotation: its centre line turns with the page.
                case .tape(let tape): c.layers[l].items[i] = .tape(TapeEditing.transformed(tape, by: t))
                // A link area stays an upright box (as a PDF link rect): its box turns with the page.
                case .link(var link):
                    link.header.frame = LinkEditing.box(CGRect(link.header.frame).applying(t))
                    c.layers[l].items[i] = .link(link)
                case .ink, .unknown: break
                }
            }
        }
        return c
    }
}

/// More > Delete Specific Items: the kinds of page content that can be
/// deleted together, in the panel's order. Ink strokes are sorted by their PencilKit ink in the app;
/// objects by their item type here.
public enum PageItemCategory: String, Sendable, CaseIterable, Hashable {
    case pen, pencil, highlighter, tape, text, elements, images, stickyNotes

    public var title: String {
        switch self {
        case .pen: "Pen"
        case .pencil: "Pencil"
        case .highlighter: "Highlighter"
        case .tape: "Tape"
        case .text: "Text"
        case .elements: "Elements"
        case .images: "Images"
        case .stickyNotes: "Sticky Notes"
        }
    }

    /// The category of a page object. Shapes count as Pen.
    /// Item types that later slices add (tape, elements, sticky notes) are matched by their type
    /// name; any other unknown item belongs to no category and is never deleted here.
    public static func of(_ item: PageItem) -> PageItemCategory? {
        switch item {
        case .ink: return nil
        case .text: return .text
        case .image: return .images
        case .shape: return .pen
        case .tape: return .tape
        // Not in the list: links go with Clear Page and the lasso, never with a category.
        case .link: return nil
        case .unknown(let u):
            switch u.type.lowercased() {
            case "tape": return .tape
            case "element", "sticker", "elements": return .elements
            case "sticky", "stickynote", "sticky-note", "stickynotes": return .stickyNotes
            default: return nil
            }
        }
    }

    /// Removes every object in `categories` from all layers. Returns true when anything went.
    @discardableResult
    /// `keeping`: ids that stay whatever their category (the fill of a filled ink shape whose outline stays).
    public static func remove(_ categories: Set<PageItemCategory>, from o: inout PageObjects,
                              keeping: Set<String> = []) -> Bool {
        var removed = false
        for l in o.layers.indices {
            let before = o.layers[l].items.count
            o.layers[l].items.removeAll { item in
                !keeping.contains(item.id) && (of(item).map(categories.contains) ?? false)
            }
            removed = removed || o.layers[l].items.count != before
        }
        return removed
    }
}
