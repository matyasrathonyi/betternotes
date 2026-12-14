import CoreGraphics
import Foundation
import NibFormat

/// Edits on a page's objects (`PageObjects`, default layer) as pure value changes, so the editor's
/// lasso actions, text boxes and images are host tested. New objects go below the ink by default;
/// Bring to Front and Send to Back move them across it.
public enum PageObjectEditing {
    /// The page has at least one object besides the ink.
    public static func hasObjects(_ o: PageObjects) -> Bool {
        o.layers.contains { $0.items.contains { !$0.isInk } }
    }

    /// Index of the layer v0 edits: the default layer, else the first.
    static func layerIndex(_ o: PageObjects) -> Int? {
        o.layers.firstIndex { $0.id == PageObjects.defaultLayerID } ?? (o.layers.isEmpty ? nil : 0)
    }

    /// Text and image objects back to front, with whether each renders above the ink.
    public static func drawable(_ o: PageObjects) -> [(item: PageItem, aboveInk: Bool)] {
        var out: [(PageItem, Bool)] = []
        for layer in o.layers where layer.visible {
            for item in layer.itemsBelowInk where isDrawable(item) { out.append((item, false)) }
            for item in layer.itemsAboveInk where isDrawable(item) { out.append((item, true)) }
        }
        return out
    }

    static func isDrawable(_ item: PageItem) -> Bool {
        switch item {
        case .text, .image, .shape, .tape, .link: true
        case .ink, .unknown: false
        }
    }

    public static func header(of item: PageItem) -> ObjectHeader? {
        switch item {
        case .text(let t): t.header
        case .image(let i): i.header
        case .shape(let s): s.header
        case .tape(let t): t.header
        case .link(let l): l.header
        case .ink, .unknown: nil
        }
    }

    static func withHeader(_ item: PageItem, _ change: (inout ObjectHeader) -> Void) -> PageItem {
        switch item {
        case .text(var t): change(&t.header); return .text(t)
        case .image(var i): change(&i.header); return .image(i)
        case .shape(var s): change(&s.header); return .shape(s)
        case .tape(var t): change(&t.header); return .tape(t)
        case .link(var l): change(&l.header); return .link(l)
        case .ink, .unknown: return item
        }
    }

    /// What the lasso hit tests, back to front. Locked objects are left out (ink can be
    /// written over them and the lasso does not pick them up); `includeLocked` is for a tap, which
    /// shows a locked object with its outline and lock.
    public static func lassoObjects(_ o: PageObjects, includeLocked: Bool = false) -> [LassoObject] {
        drawable(o).compactMap { entry in
            guard let h = header(of: entry.item), includeLocked || !h.locked else { return nil }
            return LassoObject(id: h.id, kind: kind(of: entry.item), frame: hitFrame(of: entry.item),
                               rotation: h.rotation)
        }
    }

    public static func kind(of item: PageItem) -> LassoObject.Kind {
        switch item {
        case .text(let t): t.isSticky ? .sticky : .text
        case .shape(let s): s.isArrow ? .arrow : .shape
        case .tape: .tape
        case .link: .link
        default: .image
        }
    }

    /// The area a tap or the lasso sees: the frame, or a collapsed sticky note's icon.
    public static func hitFrame(of item: PageItem) -> CGRect {
        guard let h = header(of: item) else { return .zero }
        if case .text(let t) = item, t.sticky?.collapsed == true {
            return CGRect(x: h.frame.x, y: h.frame.y, width: StickyNote.iconSide, height: StickyNote.iconSide)
        }
        return CGRect(h.frame)
    }

    /// Locks or unlocks objects (Lock Shape, Lock Textbox, Lock Image, Lock Sticky Note).
    public static func setLocked(_ ids: Set<String>, _ locked: Bool, in o: inout PageObjects, now: Date = .nibNow()) {
        let changed = items(ids, in: o).map { item in
            withHeader(item) { h in
                h.locked = locked
                h.modifiedAt = now
            }
        }
        replace(changed, in: &o)
        o.formatVersion = max(o.formatVersion, 2)
    }

    /// Resolve or reopen the objects' comments (`meta.commentResolved`); objects without one are left.
    public static func setCommentResolved(_ ids: Set<String>, _ resolved: Bool, in o: inout PageObjects, now: Date = .nibNow()) {
        let changed = items(ids, in: o).compactMap { item -> PageItem? in
            guard let h = header(of: item), h.comment != nil, h.commentResolved != resolved else { return nil }
            return withHeader(item) { h in
                h.commentResolved = resolved
                h.modifiedAt = now
            }
        }
        replace(changed, in: &o)
    }

    /// Add Comment: sets (or with nil or empty text removes) the objects' local comment.
    public static func setComment(_ ids: Set<String>, _ text: String?, in o: inout PageObjects, now: Date = .nibNow()) {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (trimmed?.isEmpty ?? true) ? nil : trimmed
        let changed = items(ids, in: o).compactMap { item -> PageItem? in
            guard header(of: item)?.comment != value else { return nil }
            return withHeader(item) { h in
                h.comment = value
                h.modifiedAt = now
            }
        }
        replace(changed, in: &o)
    }

    /// Moves objects under the ink (writing goes over them) or back over it, keeping their order on
    /// each side. Sticky notes use it for handwriting in the note.
    ///
    /// The objects' stacking never changes. Going under the ink, the objects above the
    /// ink that lie under a moving one (lower in z, overlapping it, directly or through another such
    /// object) go with it, so a shape under a note stays under it; coming back, the objects land
    /// directly over the ink, under whatever was above them before. Tape is drawn over everything by its
    /// own layer and never moves.
    public static func setPlacement(_ ids: Set<String>, _ placement: Layer.Placement, in o: inout PageObjects) throws {
        guard let l = layerIndex(o) else { return }
        let above = placement == .aboveInk
        let layer = o.layers[l]
        let order = layer.sortedItems.filter { !$0.isInk }
        let side = Set((above ? layer.itemsBelowInk : layer.itemsAboveInk).map(\.id))
        var moving = Set(order.filter { ids.contains($0.id) && side.contains($0.id) }.map(\.id))
        guard !moving.isEmpty else { return }
        if !above { moving.formUnion(coveredAboveInk(under: moving, order: order, aboveInk: side)) }
        let items = order.filter { moving.contains($0.id) }
        guard let ink = layer.inkItem else {
            for item in items { try setZ(of: item.id, to: o.layers[l].zForNewObject(placement), layer: l, in: &o) }
            return
        }
        // Back to front: under the ink on top of what is already there, or over the ink under what is.
        var lo: String? = above ? ink.z : layer.itemsBelowInk.filter { !moving.contains($0.id) }.last?.z
        let hi: String? = above ? layer.itemsAboveInk.first?.z : ink.z
        for item in items {
            let z = try FractionalIndex.keyBetween(lo, hi)
            try setZ(of: item.id, to: z, layer: l, in: &o)
            lo = z
        }
    }

    /// The objects above the ink that a moving group covers: lower in z than a moving object and
    /// overlapping it (the closure, so an object under one of those goes too). Tape is left alone.
    static func coveredAboveInk(under moving: Set<String>, order: [PageItem], aboveInk: Set<String>) -> Set<String> {
        func box(_ item: PageItem) -> CGRect? {
            guard let h = header(of: item) else { return nil }
            return LassoGeometry.bounds(of: CGRect(h.frame), rotation: h.rotation)
        }
        var group = moving
        var changed = true
        while changed {
            changed = false
            for (i, item) in order.enumerated() where !group.contains(item.id) && aboveInk.contains(item.id) {
                if case .tape = item { continue }
                guard let b = box(item) else { continue }
                let coveredBy = order[(i + 1)...].contains { other in
                    group.contains(other.id) && (box(other).map { $0.intersects(b) } ?? false)
                }
                if coveredBy {
                    group.insert(item.id)
                    changed = true
                }
            }
        }
        return group.subtracting(moving)
    }

    private static func setZ(of id: String, to z: String, layer l: Int, in o: inout PageObjects) throws {
        guard let k = o.layers[l].items.firstIndex(where: { $0.id == id }) else { return }
        o.layers[l].items[k] = withHeader(o.layers[l].items[k]) { $0.z = z }
    }

    public static func item(_ id: String, in o: PageObjects) -> PageItem? {
        for layer in o.layers { if let item = layer.items.first(where: { $0.id == id }) { return item } }
        return nil
    }

    public static func items(_ ids: some Sequence<String>, in o: PageObjects) -> [PageItem] {
        let set = Set(ids)
        return drawable(o).map(\.item).filter { set.contains($0.id) }
    }

    /// Adds `item` with a fresh `z` below the ink (or above everything).
    public static func insert(_ item: PageItem, into o: inout PageObjects,
                              placement: Layer.Placement = .belowInk) throws {
        if o.layers.isEmpty { o = .empty(pageId: o.pageId) }
        guard let l = layerIndex(o) else { return }
        let z = try o.layers[l].zForNewObject(placement)
        o.layers[l].items.append(withHeader(item) { $0.z = z })
        noteVersion(of: item, in: &o)
    }

    /// A file that now holds an item type of a later format version says so (shapes: version 1).
    /// Version 0 readers still open it: the change is additive (FORMAT.md section 4).
    static func noteVersion(of item: PageItem, in o: inout PageObjects) {
        o.formatVersion = max(o.formatVersion, version(of: item))
    }

    /// The lowest objects format version that knows everything `item` uses.
    public static func version(of item: PageItem) -> Int {
        switch item {
        case .shape(let s):
            if s.shape == .path || s.contours != nil || s.shadow != nil || s.stroke?.dashLengths != nil
                || (s.route == .curved && (s.points?.count ?? 0) > 2) { return 3 }
            return (s.label != nil || s.route != nil || s.start != nil || s.end != nil || s.arrowEnd != nil
                    || s.startHead != nil || s.endHead != nil || s.stroke?.rounded != nil || s.header.locked) ? 2 : 1
        case .text(let t):
            let v2 = t.sticky != nil || t.fullPage != nil || t.header.locked || t.paragraphs.contains { $0.preset != nil || $0.list != nil }
            return v2 ? 2 : 0
        case .image(let i):
            return i.page != nil ? 3 : i.header.locked ? 2 : 0
        case .tape(let t):
            return t.pattern != nil ? 3 : 2
        case .link:
            return 3
        default:
            return 0
        }
    }

    /// Puts `item` on the page: replaces the item with its id, or adds it when the page does not have
    /// it (any more), for example after the page reloaded from disk while a text box was being edited
    ///. Throws when no `z` can be made for a new item.
    public static func upsert(_ item: PageItem, into o: inout PageObjects) throws {
        if self.item(item.id, in: o) != nil {
            replace([item], in: &o)
        } else {
            try insert(item, into: &o)
        }
    }

    /// Replaces items with the same ids (moved, resized, recoloured, edited).
    public static func replace(_ items: [PageItem], in o: inout PageObjects) {
        var byID: [String: PageItem] = [:]
        for item in items { byID[item.id] = item }
        for l in o.layers.indices {
            for k in o.layers[l].items.indices {
                if let new = byID[o.layers[l].items[k].id] { o.layers[l].items[k] = new }
            }
        }
        for item in items { noteVersion(of: item, in: &o) }
    }

    public static func remove(_ ids: Set<String>, from o: inout PageObjects) {
        for l in o.layers.indices {
            o.layers[l].items.removeAll { !$0.isInk && ids.contains($0.id) }
        }
    }

    /// Copies of `ids` offset by `offset`, each with a new id and a `z` directly above its source.
    /// Returns the new ids in the sources' order.
    @discardableResult
    public static func duplicate(_ ids: [String], in o: inout PageObjects, offset: CGVector,
                                 now: Date = .nibNow()) throws -> [String] {
        guard let l = layerIndex(o) else { return [] }
        var newIDs: [String] = []
        var map: [String: String] = [:]
        defer { reattach(newIDs, map: map, in: &o) }
        for id in ids {
            let sorted = o.layers[l].sortedItems
            guard let k = sorted.firstIndex(where: { $0.id == id }), isDrawable(sorted[k]) else { continue }
            let next = k + 1 < sorted.count ? sorted[k + 1].z : nil
            let z = try FractionalIndex.keyBetween(sorted[k].z, next)
            let newID = UUID().uuidString
            let copy = withHeader(sorted[k]) { h in
                h.id = newID
                h.z = z
                h.frame.x += offset.dx
                h.frame.y += offset.dy
                h.createdAt = now
                h.modifiedAt = now
                h.groupId = nil
                h.locked = false
            }
            o.layers[l].items.append(copy)
            noteVersion(of: copy, in: &o)
            newIDs.append(newID)
            map[id] = newID
        }
        return newIDs
    }

    /// Pastes clipboard items (new ids, offset), keeping their relative order and their side of the
    /// ink. Returns the new ids.
    @discardableResult
    public static func paste(_ items: [(item: PageItem, aboveInk: Bool)], into o: inout PageObjects,
                             offset: CGVector, now: Date = .nibNow()) throws -> [String] {
        var ids: [String] = []
        var map: [String: String] = [:]
        defer { reattach(ids, map: map, in: &o) }
        for entry in items {
            let newID = UUID().uuidString
            let moved = withHeader(entry.item) { h in
                h.id = newID
                h.frame.x += offset.dx
                h.frame.y += offset.dy
                h.createdAt = now
                h.modifiedAt = now
                h.groupId = nil
                h.locked = false
            }
            try insert(moved, into: &o, placement: entry.aboveInk ? .aboveInk : .belowInk)
            ids.append(newID)
            map[entry.item.id] = newID
        }
        return ids
    }

    /// Copied connectors stay attached to the copies of their objects; an end whose object was not
    /// copied with them comes loose (the line stays where it is).
    static func reattach(_ ids: [String], map: [String: String], in o: inout PageObjects) {
        let changed: [PageItem] = items(ids, in: o).compactMap { item in
            guard case .shape(var s) = item, s.start != nil || s.end != nil else { return nil }
            if let a = s.start { s.start = map[a.objectId].map { ShapeAttachment(objectId: $0, at: a.at, extra: a.extra) } }
            if let a = s.end { s.end = map[a.objectId].map { ShapeAttachment(objectId: $0, at: a.at, extra: a.extra) } }
            return .shape(s)
        }
        if !changed.isEmpty { replace(changed, in: &o) }
    }

    /// The asset paths the items' images and tape patterns point at, in first-use order without repeats.
    public static func assets(of items: [(item: PageItem, aboveInk: Bool)]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for entry in items {
            if case .image(let i) = entry.item, seen.insert(i.asset).inserted { out.append(i.asset) }
            if case .tape(let t) = entry.item, let a = t.pattern?.asset, seen.insert(a).inserted { out.append(a) }
        }
        return out
    }

    /// The items with each image's asset rewritten through `map` (source path to path in the target
    /// notebook). Images whose asset is not in `map` are left out, so a paste never inserts a reference
    /// to a file the target notebook does not have. Returns how many were left out.
    public static func rehomingAssets(_ items: [(item: PageItem, aboveInk: Bool)],
                                      _ map: [String: String]) -> (items: [(item: PageItem, aboveInk: Bool)], dropped: Int) {
        var out: [(item: PageItem, aboveInk: Bool)] = []
        var dropped = 0
        for entry in items {
            if case .image(var i) = entry.item {
                guard let path = map[i.asset] else { dropped += 1; continue }
                i.asset = path
                out.append((.image(i), entry.aboveInk))
            } else if case .tape(var t) = entry.item, let a = t.pattern?.asset {
                // A strip whose pattern did not come along keeps its colour.
                if let path = map[a] { t.pattern?.asset = path } else { t.pattern = nil }
                out.append((.tape(t), entry.aboveInk))
            } else {
                out.append(entry)
            }
        }
        return (out, dropped)
    }

    /// Moves `ids` on top of everything (over the ink), keeping their order among themselves.
    /// `belowInk`: ids among `ids` that go to the top of the objects under the ink instead (the fill of a filled
    /// ink shape: over the ink it covered its own outline and every stroke).
    public static func bringToFront(_ ids: Set<String>, in o: inout PageObjects, belowInk: Set<String> = []) throws {
        guard let l = layerIndex(o) else { return }
        for item in o.layers[l].sortedItems where ids.contains(item.id) && belowInk.contains(item.id) && isDrawable(item) {
            let z = try o.layers[l].zForNewObject(.belowInk)
            replace([withHeader(item) { $0.z = z }], in: &o)
        }
        let moving = o.layers[l].sortedItems.filter { ids.contains($0.id) && !belowInk.contains($0.id) && isDrawable($0) }
        var last = o.layers[l].sortedItems.filter { !ids.contains($0.id) }.last?.z
        var updated: [PageItem] = []
        for item in moving {
            let z = try FractionalIndex.keyBetween(last, nil)
            updated.append(withHeader(item) { $0.z = z })
            last = z
        }
        replace(updated, in: &o)
    }

    /// Moves `ids` under everything (under the ink and the other objects), keeping their order.
    public static func sendToBack(_ ids: Set<String>, in o: inout PageObjects) throws {
        guard let l = layerIndex(o) else { return }
        let moving = o.layers[l].sortedItems.filter { ids.contains($0.id) && isDrawable($0) }
        var first = o.layers[l].sortedItems.filter { !ids.contains($0.id) }.first?.z
        var updated: [PageItem] = []
        for item in moving.reversed() {
            let z = try FractionalIndex.keyBetween(nil, first)
            updated.append(withHeader(item) { $0.z = z })
            first = z
        }
        replace(updated, in: &o)
    }

    /// Recolours text (box colour, run colours dropped) and shapes (outline in the colour, fill in the
    /// colour at the fill's own alpha). Images have no colour.
    public static func recolor(_ ids: Set<String>, to rgba: RGBA, in o: inout PageObjects, now: Date = .nibNow()) {
        let changed: [PageItem] = items(ids, in: o).compactMap { item in
            switch item {
            case .text(var t):
                // A sticky note's text recolours like a text box; its paper colour has its own button.
                t.style.rgba = rgba
                for i in t.runs.indices { t.runs[i].rgba = nil }
                t.runs = TextRuns.merged(t.runs.filter { $0.hasAttributes })
                t.header.modifiedAt = now
                return .text(t)
            case .shape(var s):
                s = ShapeStyling.recolored(s, to: rgba)
                s.header.modifiedAt = now
                return .shape(s)
            case .tape(var t):
                // Tape stays opaque (it hides what is under it).
                if let c = rgba.components { t.rgba = RGBA(red: c.red, green: c.green, blue: c.blue) } else { t.rgba = rgba }
                t.header.modifiedAt = now
                return .tape(t)
            default:
                return nil
            }
        }
        replace(changed, in: &o)
    }

    /// Applies `change` to each shape in `ids` (stroke, fill, dash), one modification date.
    public static func restyleShapes(_ ids: Set<String>, in o: inout PageObjects, now: Date = .nibNow(),
                                     _ change: (inout ShapeObject) -> Void) {
        let changed: [PageItem] = items(ids, in: o).compactMap { item in
            guard case .shape(var s) = item else { return nil }
            let before = s
            change(&s)
            guard s != before else { return nil }
            s.header.modifiedAt = now
            return .shape(s)
        }
        replace(changed, in: &o)
    }

    /// Whether an ink item's `src` names the page ink `pageInk`, also in its pre-version 3 `.pkdrawing` form (an
    /// objects file written before Nib's own ink file; FORMAT.md section 2).
    static func isPageInk(_ src: String, _ pageInk: String) -> Bool {
        src == pageInk || Page.nibInkPath(forLegacy: src) == pageInk
    }

    /// `o` for page `pageID` with every object under a new id (Duplicate Page).
    /// The same objects under another page id (Undo of Delete Page brings a page back under a new
    /// id): `pageId` and the default layer's ink `src` follow the page; object ids stay, it is the
    /// same page.
    public static func moved(_ o: PageObjects, to pageID: PageID) -> PageObjects {
        var c = o
        c.pageId = pageID
        let oldInk = Page.inkPath(for: o.pageId)
        for l in c.layers.indices {
            for k in c.layers[l].items.indices {
                if case .ink(var ink) = c.layers[l].items[k], isPageInk(ink.src, oldInk) {
                    ink.src = Page.inkPath(for: pageID)
                    c.layers[l].items[k] = .ink(ink)
                }
            }
        }
        return c
    }

    public static func copy(_ o: PageObjects, to pageID: PageID, now: Date = .nibNow()) -> PageObjects {
        var c = o
        c.pageId = pageID
        let oldInk = Page.inkPath(for: o.pageId)
        for l in c.layers.indices {
            for k in c.layers[l].items.indices {
                switch c.layers[l].items[k] {
                case .ink(var ink):
                    if isPageInk(ink.src, oldInk) { ink.src = Page.inkPath(for: pageID) }
                    c.layers[l].items[k] = .ink(ink)
                case .text, .image, .shape, .tape, .link:
                    c.layers[l].items[k] = withHeader(c.layers[l].items[k]) { h in
                        h.id = UUID().uuidString
                        h.createdAt = now
                        h.modifiedAt = now
                    }
                case .unknown:
                    break
                }
            }
        }
        return c
    }
}

// MARK: Text

/// One stretch of text with every attribute resolved (box style plus run). The app converts these
/// to and from `NSAttributedString`; `TextRuns` converts them to and from stored runs.
public struct TextSpan: Sendable, Equatable {
    /// UTF-16 offsets, like `NSRange`.
    public var start: Int
    public var length: Int
    public var bold: Bool
    public var italic: Bool
    public var underline: Bool
    public var strike: Bool
    public var size: Double
    public var rgba: RGBA
    public var font: String
    /// Run keys v0 does not edit, carried through an edit unchanged: a highlight,
    /// a link, and keys this build does not know.
    public var highlight: RGBA?
    public var link: TextLink?
    public var extra: JSONObject

    public init(start: Int, length: Int, bold: Bool = false, italic: Bool = false, underline: Bool = false,
                strike: Bool = false, size: Double, rgba: RGBA, font: String, highlight: RGBA? = nil,
                link: TextLink? = nil, extra: JSONObject = [:]) {
        self.start = start
        self.length = length
        self.bold = bold
        self.italic = italic
        self.underline = underline
        self.strike = strike
        self.size = size
        self.rgba = rgba
        self.font = font
        self.highlight = highlight
        self.link = link
        self.extra = extra
    }

    func sameLook(_ o: TextSpan) -> Bool {
        bold == o.bold && italic == o.italic && underline == o.underline && strike == o.strike
            && size == o.size && rgba == o.rgba && font == o.font && highlight == o.highlight && link == o.link
            && extra == o.extra
    }
}

/// Stored runs (only what differs from the box style, merged) to resolved spans and back.
public enum TextRuns {
    /// The text tool defaults: 22 pt, "Modern" sans, near-black, left aligned.
    public static let defaultStyle = TextStyle(font: "modern", size: 22, rgba: RGBA(hex: "#1E1B1BFF")!,
                                               align: .left, autoHeight: true, padding: 6)

    /// Font families v0 offers. Unknown stored names fall back to the system font.
    public static let families = ["modern", "classic", "technical"]

    /// Spans covering the whole text: the box style, overridden by each run.
    public static func spans(of t: TextObject) -> [TextSpan] {
        let total = t.text.utf16.count
        let base = TextSpan(start: 0, length: total, size: t.style.size, rgba: t.style.rgba, font: t.style.font)
        guard total > 0 else { return [] }
        var out: [TextSpan] = []
        var cursor = 0
        func plain(to end: Int) {
            guard end > cursor else { return }
            var s = base
            s.start = cursor
            s.length = end - cursor
            out.append(s)
            cursor = end
        }
        for run in t.runs.sorted(by: { $0.start < $1.start }) {
            let start = min(max(run.start, cursor), total)
            let end = min(max(run.start + run.length, start), total)
            guard end > start else { continue }
            plain(to: start)
            var s = base
            s.start = start
            s.length = end - start
            s.bold = run.bold ?? false
            s.italic = run.italic ?? false
            s.underline = run.underline ?? false
            s.strike = run.strike ?? false
            s.size = run.size ?? base.size
            s.rgba = run.rgba ?? base.rgba
            s.font = run.font ?? base.font
            s.highlight = run.highlight
            s.link = run.link
            s.extra = run.extra
            out.append(s)
            cursor = end
        }
        plain(to: total)
        return merge(out)
    }

    /// Runs with only the keys that differ from `style`, adjacent equal runs merged, plain text left out.
    public static func runs(from spans: [TextSpan], style: TextStyle) -> [TextRun] {
        var out: [TextRun] = []
        for s in merge(spans.sorted { $0.start < $1.start }) where s.length > 0 {
            var r = TextRun(start: s.start, length: s.length)
            if s.bold { r.bold = true }
            if s.italic { r.italic = true }
            if s.underline { r.underline = true }
            if s.strike { r.strike = true }
            if s.size != style.size { r.size = s.size }
            if s.rgba != style.rgba { r.rgba = s.rgba }
            if s.font != style.font { r.font = s.font }
            r.highlight = s.highlight
            r.link = s.link
            r.extra = s.extra
            if r.hasAttributes { out.append(r) }
        }
        return merged(out)
    }

    static func merge(_ spans: [TextSpan]) -> [TextSpan] {
        var out: [TextSpan] = []
        for s in spans {
            if var last = out.last, last.start + last.length == s.start, last.sameLook(s) {
                last.length += s.length
                out[out.count - 1] = last
            } else {
                out.append(s)
            }
        }
        return out
    }

    /// Adjacent runs with the same keys become one.
    public static func merged(_ runs: [TextRun]) -> [TextRun] {
        var out: [TextRun] = []
        for r in runs.sorted(by: { $0.start < $1.start }) {
            if var last = out.last, last.start + last.length == r.start, last.sameKeys(r) {
                last.length += r.length
                out[out.count - 1] = last
            } else {
                out.append(r)
            }
        }
        return out
    }
}

/// Paragraph runs carried through a text edit. The editor keeps each paragraph's
/// attributes on its characters; after the edit they are read back per paragraph of the new text,
/// so list and check items stay on their lines when text is typed above them.
public enum TextParagraphs {
    /// UTF-16 ranges of the paragraphs of `text`, each including its line break. A final empty
    /// paragraph (text ending in a line break) is not listed.
    public static func ranges(of text: String) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start = 0
        var i = 0
        for unit in text.utf16 {
            i += 1
            if unit == 0x0A || unit == 0x0D || unit == 0x2029 || unit == 0x2028 {
                out.append(start..<i)
                start = i
            }
        }
        if i > start { out.append(start..<i) }
        return out
    }

    /// The paragraph attributes (start and length zero) that apply to each paragraph of `text`:
    /// the run that covers the paragraph's first unit, or nil.
    public static func looks(_ runs: [ParagraphRun], text: String) -> [(range: Range<Int>, look: ParagraphRun?)] {
        ranges(of: text).map { r in
            let run = runs.first { $0.length > 0 && $0.start <= r.lowerBound && r.lowerBound < $0.start + $0.length }
            return (r, run.map(look))
        }
    }

    /// Paragraph runs for `text`, from the look found at each paragraph's first unit; adjacent
    /// paragraphs with the same look become one run, paragraphs without one are left out.
    public static func runs(text: String, lookAt: (Int) -> ParagraphRun?) -> [ParagraphRun] {
        var out: [ParagraphRun] = []
        for r in ranges(of: text) {
            guard var p = lookAt(r.lowerBound).map(look), p != look(ParagraphRun(start: 0, length: 0)) else { continue }
            if let last = out.last, last.start + last.length == r.lowerBound, look(last) == p {
                out[out.count - 1].length += r.count
            } else {
                p.start = r.lowerBound
                p.length = r.count
                out.append(p)
            }
        }
        return out
    }

    static func look(_ p: ParagraphRun) -> ParagraphRun {
        var l = p
        l.start = 0
        l.length = 0
        return l
    }

    /// Whether two text boxes look the same to the user: same text, style, resolved character
    /// attributes and paragraph attributes. Frames are not compared: an untouched box whose stored
    /// height differs from Nib's layout must not be rewritten.
    public static func sameContent(_ a: TextObject, _ b: TextObject) -> Bool {
        a.text == b.text && a.style == b.style && TextRuns.spans(of: a) == TextRuns.spans(of: b)
            && looks(a.paragraphs, text: a.text).map(\.look) == looks(b.paragraphs, text: b.text).map(\.look)
    }
}

extension TextRun {
    /// Carries at least one attribute (a run with none is plain text and is not stored).
    public var hasAttributes: Bool {
        bold != nil || italic != nil || underline != nil || strike != nil || rgba != nil || size != nil
            || font != nil || highlight != nil || link != nil || !extra.isEmpty
    }

    func sameKeys(_ o: TextRun) -> Bool {
        var a = self, b = o
        a.start = 0; a.length = 0; b.start = 0; b.length = 0
        return a == b
    }
}

// MARK: Images

/// Placement and import rules for images.
public enum ImagePlacement {
    /// Images larger than this on the long side, or than `maxBytes`, are re-encoded once.
    public static let maxPixels = 4096
    public static let maxBytes = 12 * 1024 * 1024

    public static func needsDownscale(pixelSize: CGSize, bytes: Int) -> Bool {
        max(pixelSize.width, pixelSize.height) > CGFloat(maxPixels) || bytes > maxBytes
    }

    /// Aspect kept; width is the natural width in points (pixels / 2) but at most 60% of the page
    /// width; then the height is capped at 60% of the page height. Centred on the centre of the
    /// visible part of the page (`visible` in page points; nil means the whole page).
    public static func frame(pixelSize: CGSize, pageSize: CGSize, visible: CGRect?) -> CGRect {
        guard pixelSize.width > 0, pixelSize.height > 0 else { return .zero }
        let aspect = pixelSize.height / pixelSize.width
        var w = min(pixelSize.width / 2, pageSize.width * 0.6)
        var h = w * aspect
        if h > pageSize.height * 0.6 {
            h = pageSize.height * 0.6
            w = h / aspect
        }
        let page = CGRect(origin: .zero, size: pageSize)
        let area = visible.map { $0.intersection(page) }.flatMap { $0.isNull || $0.isEmpty ? nil : $0 } ?? page
        var x = area.midX - w / 2, y = area.midY - h / 2
        x = min(max(x, 0), max(0, pageSize.width - w))
        y = min(max(y, 0), max(0, pageSize.height - h))
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

// MARK: Lasso options

/// Lasso type and "Included in Selection" switches, per user like the tool state.
public struct LassoOptions: Codable, Sendable, Equatable {
    public enum Mode: String, Codable, Sendable, CaseIterable {
        case freehand, rectangular
        public var title: String { self == .freehand ? "Freehand" : "Rectangular" }
    }

    public var mode: Mode
    public var filter: LassoFilter

    public init(mode: Mode = .freehand, filter: LassoFilter = .all) {
        self.mode = mode
        self.filter = filter
    }

    public static func load(from defaults: some ToolStateStorage = UserDefaults.standard,
                            key: String = "editorLassoOptions") -> LassoOptions {
        guard let data = defaults.data(forKey: key),
              let o = try? JSONDecoder().decode(LassoOptions.self, from: data) else { return LassoOptions() }
        return o
    }

    public func save(to defaults: some ToolStateStorage = UserDefaults.standard, key: String = "editorLassoOptions") {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: key)
    }
}
