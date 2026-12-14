import CoreGraphics
import Foundation
import NibFormat

/// Link areas (`LinkObject`): made from a lasso selection (Add Link), retargeted (Edit Link),
/// hit by a tap (follow). Pure value edits, host tested.
public enum LinkEditing {
    /// Smallest side of a link area in page points, so a link made around a dot or a thin line stays tappable.
    public static let minimumSide: CGFloat = 24
    /// Margin around the selection a new link area takes, page points.
    public static let margin: CGFloat = 4

    /// A frame as stored: finite, upright, at least `minimumSide` on each side (grown about its centre).
    public static func box(_ r: CGRect) -> Rect {
        var r = r.standardized
        guard r.minX.isFinite, r.minY.isFinite, r.width.isFinite, r.height.isFinite else { return Rect(x: 0, y: 0, w: minimumSide, h: minimumSide) }
        if r.width < minimumSide { r = r.insetBy(dx: (r.width - minimumSide) / 2, dy: 0) }
        if r.height < minimumSide { r = r.insetBy(dx: 0, dy: (r.height - minimumSide) / 2) }
        func q(_ v: CGFloat) -> Double { (Double(v) * 100).rounded() / 100 }
        return Rect(x: q(r.minX), y: q(r.minY), w: q(r.width), h: q(r.height))
    }

    /// A new link over `area` (a selection's bounds, page points), above everything on the page.
    public static func make(over area: CGRect, target: TextLink, now: Date = .nibNow()) -> LinkObject {
        LinkObject(header: ObjectHeader(z: "a0", frame: box(area.insetBy(dx: -margin, dy: -margin)), createdAt: now),
                   target: target)
    }

    /// Adds `link` on top of the page's objects (links are tapped, so nothing covers them).
    public static func insert(_ link: LinkObject, into o: inout PageObjects) throws {
        try PageObjectEditing.insert(.link(link), into: &o, placement: .aboveInk)
    }

    /// Points `ids`' links at `target`. Returns true when one changed.
    @discardableResult
    public static func retarget(_ ids: Set<String>, to target: TextLink, in o: inout PageObjects,
                                now: Date = .nibNow()) -> Bool {
        var changed = false
        for l in o.layers.indices {
            for i in o.layers[l].items.indices {
                guard case .link(var link) = o.layers[l].items[i], ids.contains(link.header.id), link.target != target else { continue }
                link.target = target
                link.header.modifiedAt = now
                o.layers[l].items[i] = .link(link)
                changed = true
            }
        }
        return changed
    }

    /// The links in `o`, back to front (visible layers).
    public static func links(in o: PageObjects) -> [LinkObject] {
        PageObjectEditing.drawable(o).compactMap { if case .link(let l) = $0.item { l } else { nil } }
    }

    /// The topmost link whose area holds `p` (page points), widened by `slop` for a finger.
    public static func hit(_ o: PageObjects, at p: CGPoint, slop: CGFloat = 0) -> LinkObject? {
        links(in: o).last { CGRect($0.header.frame).insetBy(dx: -slop, dy: -slop).contains(p) }
    }

    /// True when `item` is a link area (thumbnails and export do not draw them).
    public static func isLink(_ item: PageItem) -> Bool { if case .link = item { true } else { false } }

    /// The URL typed in the link sheet: as typed when it starts with a scheme, otherwise a website. Text such
    /// as `host:8080` or `localhost:3000/a` is a host and port, not a scheme: a
    /// scheme is letters, digits, `+`, `-` or `.` after a first letter, and the colon after it is not followed
    /// by a digit unless `//` follows it. Nil for blank text.
    public static func urlText(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if let colon = t.firstIndex(of: ":") {
            let scheme = t[..<colon]
            let rest = t[t.index(after: colon)...]
            let schemeLike = scheme.first?.isASCII == true && scheme.first?.isLetter == true
                && scheme.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }
            if schemeLike, rest.hasPrefix("//") || !(rest.first?.isNumber ?? false) { return t }
        }
        return "https://" + t
    }
}
