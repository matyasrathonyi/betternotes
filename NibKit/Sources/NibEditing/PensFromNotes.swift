import Foundation
import NibFormat
import NibInkFile
import NibStroke

/// "Pens you wrote with": an imported backup holds no pen settings, so Nib finds the pens a person wrote with in the
/// strokes of their imported notebooks and offers the most used ones as saved pen styles (`SavedPenStyle`).
///
/// The rule, in order:
/// 1. Only pen strokes count: ball, fountain and brush. Highlighter and pencil strokes are not pens a saved style
///    can hold. Strokes made by Draw Shape (`EngineStroke.shape`) follow the shape tool, not a pen, and are left out.
///    A pen stroke whose colour is mostly transparent (alpha under `Rule.minAlpha`) is a pen used as a highlighter
///    and is left out too, and so is a near-white pen (`Rule.paperLightness`, `Rule.paperChroma`): on white paper it
///    covers mistakes and is not a pen to write with (in the import fixture an off-white pen held a fifth of the ink).
/// 2. Each stroke weighs its ink length: the length of its centre line in page points, scaled to a 612 pt wide page
///    so a large page does not count more. A page of handwriting outweighs a hundred dots.
/// 3. A stroke's width becomes the pen width slot that draws it (`slotWidth`): the stored width on that
///    page is turned back into millimetres and then into Nib's width slot (`SlotWidths`).
/// 4. Near-identical pens merge: same pen type and line style, colours within `Rule.colorDistance` (CIE76 delta E)
///    and widths within `Rule.widthTolerance` (millimetres). Heaviest first; a pen joins the first heavier group it
///    is near, and the group keeps the exact colour and width of its heaviest member, so a style is always a pen
///    that was really used.
/// 5. A group is offered when it holds at least `Rule.minShare` of all counted ink and at least `Rule.minLength`
///    points of it (a few lines of writing), at most `Rule.maxPens`, heaviest first.
/// 6. Adding them (`ToolState.addingImportedPens`) never touches a style the user saved: pens near one of theirs
///    are skipped, and at most `Rule.maxPens` are added while `Rule.keepFree` places of the eight stay free.
public enum PensFromNotes {
    public struct Rule: Sendable, Equatable {
        /// Pens offered at most (the list holds `ToolState.maxSavedPenStyles`).
        public var maxPens = 4
        /// Saved style places left free for the user's own pens after adding.
        public var keepFree = 2
        /// Colours closer than this (CIE76 delta E, about 2.3 is a just visible difference) are one colour.
        public var colorDistance = 6.0
        /// Widths closer than this (millimetres) are one width (the width slider steps 0.01 mm; the ball pen
        /// slots are 0.30, 0.90 and 1.50).
        public var widthTolerance = 0.08
        /// Pen strokes more transparent than this are a pen used as a highlighter.
        public var minAlpha = 0.6
        /// Pen colours at least this light (CIELAB L*) and less colourful than `paperChroma` are paper coloured.
        public var paperLightness = 95.0
        public var paperChroma = 10.0
        /// A pen is offered when it holds at least this share of all counted ink ...
        public var minShare = 0.04
        /// ... and at least this much ink (points of centre line on a 612 pt wide page; a line of handwriting
        /// across a page is about 1,500).
        public var minLength = 1500.0
        public init() {}
        public static let standard = Rule()
    }

    /// One pen as it was used: what a saved style holds, plus the ink written with it.
    public struct Use: Sendable, Equatable {
        public var penType: ToolState.PenType
        public var color: RGBA
        /// The pen's width slot (page points, like `ToolState.pen.widths`).
        public var width: Double
        public var dash: ShapeDash
        /// Ink length, points on a 612 pt wide page.
        public var length: Double

        public init(penType: ToolState.PenType, color: RGBA, width: Double, dash: ShapeDash, length: Double) {
            self.penType = penType
            self.color = color
            self.width = width
            self.dash = dash
            self.length = length
        }

        public var style: SavedPenStyle { SavedPenStyle(penType: penType, color: color, width: width, dash: dash) }
    }

    /// A pen found in the notes: the style to save and its share of all counted ink (0...1).
    public struct Pen: Sendable, Equatable {
        public var style: SavedPenStyle
        public var share: Double
        public var length: Double
        public init(style: SavedPenStyle, share: Double, length: Double) {
            self.style = style
            self.share = share
            self.length = length
        }
    }

    /// Ink length per exact pen (pen type, colour, width slot to 0.01 pt, line style), summed over any number of
    /// strokes in a few hundred bytes, so a whole library can be read page by page.
    public struct Tally: Sendable, Equatable {
        struct Key: Hashable, Sendable {
            var penType: ToolState.PenType
            var color: RGBA
            var width: Int
            var dash: ShapeDash
        }
        private(set) var lengths: [Key: Double] = [:]
        /// Strokes read, and pen strokes counted.
        public private(set) var strokes = 0
        public private(set) var penStrokes = 0
        /// Pages read and pages that could not be read (missing, not downloaded, damaged).
        public var pages = 0
        public var unreadablePages = 0

        public init() {}

        public mutating func add(_ use: Use?) {
            strokes += 1
            guard let use, use.length > 0, use.length.isFinite else { return }
            penStrokes += 1
            let key = Key(penType: use.penType, color: use.color, width: Int((use.width * 100).rounded()), dash: use.dash)
            lengths[key, default: 0] += use.length
        }

        public mutating func add(_ other: Tally) {
            for (k, v) in other.lengths { lengths[k, default: 0] += v }
            strokes += other.strokes
            penStrokes += other.penStrokes
            pages += other.pages
            unreadablePages += other.unreadablePages
        }

        /// Every exact pen with its ink, heaviest first (ties in a fixed order, so the result never depends on
        /// dictionary order).
        public var uses: [Use] {
            lengths.map { k, v in Use(penType: k.penType, color: k.color, width: Double(k.width) / 100, dash: k.dash, length: v) }
                .sorted { a, b in
                    if a.length != b.length { return a.length > b.length }
                    if a.penType != b.penType { return a.penType.rawValue < b.penType.rawValue }
                    if a.color != b.color { return a.color.hex < b.color.hex }
                    if a.width != b.width { return a.width < b.width }
                    return a.dash.rawValue < b.dash.rawValue
                }
        }

        public var totalLength: Double { lengths.values.reduce(0, +) }
    }

    // MARK: One stroke

    /// The pen `stroke` was written with on a page `pageWidth` points wide, with its ink length; nil when it is not
    /// a pen stroke that counts (rule 1).
    public static func use(of stroke: EngineStroke, pageWidth: Double, rule: Rule = .standard) -> Use? {
        let penType: ToolState.PenType
        switch stroke.tool {
        case .ballPen: penType = .ball
        case .fountainPen: penType = .fountain
        case .brushPen: penType = .brush
        case .highlighter, .pencil: return nil
        }
        guard !stroke.shape else { return nil }
        let c = stroke.color
        guard c.a.isFinite, c.a >= rule.minAlpha else { return nil }
        let l = lab(c.r, c.g, c.b)
        if l.0 >= rule.paperLightness, (l.1 * l.1 + l.2 * l.2).squareRoot() < rule.paperChroma { return nil }
        let points = stroke.pagePoints
        guard points.count > 1 else { return nil }
        var length = 0.0
        for (a, b) in zip(points, points.dropFirst()) { length += hypot(b.x - a.x, b.y - a.y) }
        let w = pageWidth.isFinite && pageWidth > 0 ? pageWidth : 612
        length *= 612 / w
        guard length > 0, length.isFinite else { return nil }
        let dash: ShapeDash = switch stroke.dash?.kind {
        case .dashed: .dashed
        case .dotted: .dotted
        case .dashDotted: .dashDotted
        case nil: .solid
        }
        // Opaque: a saved style is a pen colour, and pen colours are opaque (alpha is rule 1's filter only).
        let color = RGBA(red: c.r, green: c.g, blue: c.b)
        return Use(penType: penType, color: color, width: slotWidth(stroke.width, penType: penType, pageWidth: w),
                   dash: dash, length: length)
    }

    /// The pen width slot (page points) that draws a stored stroke width `width` on a page `pageWidth` points wide:
    /// the inverse of `SlotWidths.ballPenWidth` and `pressurePenWidth`. A width within 0.03 mm of one of
    /// the three ball pen slots is that slot exactly (1.8, 2.7 or 4.5 pt), so the style lands on the
    /// pen's own width slots; any other width is rounded to 0.01 pt.
    public static func slotWidth(_ width: Double, penType: ToolState.PenType, pageWidth: Double) -> Double {
        var mm = millimetres(width, penType: penType, pageWidth: pageWidth)
        let range = SlotWidths.sliderRange
        mm = min(max(mm, range.lowerBound), range.upperBound)
        let knots = SlotWidths.slotKnots
        if let k = knots.first(where: { abs($0.millimetres - mm) <= 0.03 }) { return k.points }
        for (a, b) in zip(knots, knots.dropFirst()) where mm <= b.millimetres {
            let p = a.points + (mm - a.millimetres) / (b.millimetres - a.millimetres) * (b.points - a.points)
            return (p * 100).rounded() / 100
        }
        return knots[knots.count - 1].points
    }

    /// The millimetres of a stored stroke width.
    static func millimetres(_ width: Double, penType: ToolState.PenType, pageWidth: Double) -> Double {
        guard width.isFinite, width > 0 else { return 0.9 }
        let ball: Double = switch penType {
        case .ball: width
        case .fountain: width / SlotWidths.pressurePenScale(.fountain)
        case .brush: width / SlotWidths.pressurePenScale(.brush)
        }
        return ball / TunedPens.scale(pageWidth: pageWidth) * SlotWidths.millimetresPerUnit
    }

    /// The millimetres of a width slot (`SlotWidths.millimetres(slotPoints:)`).
    static func millimetres(slot: Double) -> Double { SlotWidths.millimetres(slotPoints: slot) }

    // MARK: Grouping

    /// The pens to offer from `tally` (rules 4 and 5), heaviest first.
    public static func pens(from tally: Tally, rule: Rule = .standard) -> [Pen] {
        let total = tally.totalLength
        guard total > 0 else { return [] }
        var groups: [(head: Use, length: Double, order: Int)] = []
        for use in tally.uses {
            if let i = groups.firstIndex(where: { near(use.style, $0.head.style, rule: rule) }) {
                groups[i].length += use.length
            } else {
                groups.append((use, use.length, groups.count))
            }
        }
        // Merging can reorder: a group that collected many near pens may outweigh one with a heavier head. Equal
        // groups keep the order of their heads.
        groups.sort { $0.length != $1.length ? $0.length > $1.length : $0.order < $1.order }
        return groups
            .filter { $0.length >= rule.minLength && $0.length / total >= rule.minShare }
            .prefix(rule.maxPens)
            .map { Pen(style: $0.head.style, share: $0.length / total, length: $0.length) }
    }

    /// Same pen type and line style, colours within `colorDistance`, widths within `widthTolerance` millimetres.
    public static func near(_ a: SavedPenStyle, _ b: SavedPenStyle, rule: Rule = .standard) -> Bool {
        guard a.penType == b.penType, a.dash == b.dash else { return false }
        guard abs(millimetres(slot: a.width) - millimetres(slot: b.width)) <= rule.widthTolerance + 1e-9 else { return false }
        return colorDistance(a.color, b.color) <= rule.colorDistance
    }

    /// CIE76 delta E between two sRGB colours (D65); infinity when either is not a valid colour.
    public static func colorDistance(_ a: RGBA, _ b: RGBA) -> Double {
        guard let p = a.components, let q = b.components else { return .infinity }
        let la = lab(p.red, p.green, p.blue), lb = lab(q.red, q.green, q.blue)
        return ((la.0 - lb.0) * (la.0 - lb.0) + (la.1 - lb.1) * (la.1 - lb.1) + (la.2 - lb.2) * (la.2 - lb.2)).squareRoot()
    }

    static func lab(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let R = linear(r), G = linear(g), B = linear(b)
        let x = (0.4124 * R + 0.3576 * G + 0.1805 * B) / 0.95047
        let y = 0.2126 * R + 0.7152 * G + 0.0722 * B
        let z = (0.0193 * R + 0.1192 * G + 0.9505 * B) / 1.08883
        func f(_ t: Double) -> Double { t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116 }
        let fx = f(x), fy = f(y), fz = f(z)
        return (116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))
    }

    // MARK: Reading stored notebooks (read only)

    /// Every page's ink of the notebook package at `package`, tallied. Reads the manifest and each page's `.nibink`
    /// file, nothing else, and writes nothing: a coordinated read with `.withoutChanges`, so an open editor is not
    /// asked to save. Pages that cannot be read are counted in `unreadablePages`. `pageLimit` reads at most that
    /// many pages, spread evenly over the notebook (nil: every page).
    public static func tally(notebook package: URL, rule: Rule = .standard, pageLimit: Int? = nil) -> Tally {
        var tally = Tally()
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: package, options: .withoutChanges,
                                                         error: &coordinationError) { url in
            tally = tallyUncoordinated(url, rule: rule, pageLimit: pageLimit)
        }
        return tally
    }

    static func tallyUncoordinated(_ package: URL, rule: Rule, pageLimit: Int?) -> Tally {
        var tally = Tally()
        guard let data = try? PackageFiles.read(package.appending(path: NibFormat.manifestFileName)),
              let manifest = try? NibJSON.decode(Manifest.self, from: data) else { return tally }
        let pages = manifest.pages.filter(\.inked)
        for page in spread(pages, limit: pageLimit) {
            if Task.isCancelled { break }
            tally.pages += 1
            guard let ink = try? PackageFiles.read(package.appending(path: page.ink)),
                  let strokes = try? NibInkFile.decode(ink) else {
                tally.unreadablePages += 1
                continue
            }
            for s in strokes { tally.add(use(of: s.stroke, pageWidth: page.size.w, rule: rule)) }
        }
        return tally
    }

    /// At most `limit` items of `items`, evenly spread, in order (all of them when `limit` is nil or not smaller).
    public static func spread<T>(_ items: [T], limit: Int?) -> [T] {
        guard let limit, limit < items.count else { return items }
        guard limit > 0 else { return [] }
        return (0..<limit).map { items[$0 * items.count / limit] }
    }
}

extension ToolState {
    /// The state with `pens` appended to the saved pen styles (rule 6): a pen near a style already saved (the user's
    /// own or one added before) is skipped, at most `rule.maxPens` are added, and the list stops `rule.keepFree`
    /// places short of `maxSavedPenStyles`. Styles already saved never change or move. Also returns the styles
    /// added, in order.
    public func addingImportedPens(_ pens: [SavedPenStyle],
                                   rule: PensFromNotes.Rule = .standard) -> (state: ToolState, added: [SavedPenStyle]) {
        var s = self
        var added: [SavedPenStyle] = []
        let room = max(0, Self.maxSavedPenStyles - rule.keepFree - savedPenStyles.count)
        for pen in pens where added.count < min(rule.maxPens, room) {
            guard pen.color.isValid, pen.width.isFinite else { continue }
            if s.savedPenStyles.contains(where: { $0.matches(pen) || PensFromNotes.near($0, pen, rule: rule) }) { continue }
            s.savedPenStyles.append(pen)
            added.append(pen)
        }
        return (s, added)
    }

    /// The state with `styles` (added elsewhere, for example by an import while this state was held in memory)
    /// in the saved pen styles: ids already present and styles equal to one present are skipped, and the list
    /// stops at `maxSavedPenStyles`. Styles already saved never change or move.
    public func mergingSavedPenStyles(_ styles: [SavedPenStyle]) -> ToolState {
        var s = self
        for style in styles where s.savedPenStyles.count < Self.maxSavedPenStyles {
            if s.savedPenStyles.contains(where: { $0.id == style.id || $0.matches(style) }) { continue }
            s.savedPenStyles.append(style)
        }
        return s
    }
}
