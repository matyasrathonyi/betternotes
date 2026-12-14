import CoreGraphics
import Foundation

/// Where a tip card (`NibTipView` in the app) goes, worked out without UIKit so it is tested with `swift test`.
///
/// A tip hangs from its control like Nib's popovers: under it with the arrow on the card's top edge, else over it,
/// else beside it. The card always stays inside the visible area (`bounds` less `margin`), sliding along an edge when
/// the control is near one, and the arrow keeps clear of the card's rounded corners. A tip with no control hangs from
/// the bottom of the bars (`barsBottom`) at the top centre, never at the bottom.
public struct TipPlacement: Equatable, Sendable {
    /// The card edge that carries the arrow (the side facing the control).
    public enum Edge: String, Equatable, Sendable {
        case top, bottom, left, right, none
    }

    /// The card, without the arrow.
    public var card: CGRect
    public var arrowEdge: Edge
    /// The arrow's centre along `arrowEdge`, from the card's left (top and bottom edges) or top (side edges).
    public var arrowOffset: CGFloat
    /// True when the arrow's centre is on the control's centre line (false only when the control sits so close to a
    /// corner of the area that no placement can reach it; the arrow then stops at the end of the straight edge).
    public var arrowOnAnchor: Bool

    public init(card: CGRect, arrowEdge: Edge, arrowOffset: CGFloat, arrowOnAnchor: Bool) {
        self.card = card
        self.arrowEdge = arrowEdge
        self.arrowOffset = arrowOffset
        self.arrowOnAnchor = arrowOnAnchor
    }

    /// The point of the arrow, in the same coordinates as `card`.
    public func arrowTip(length: CGFloat) -> CGPoint? {
        switch arrowEdge {
        case .top: CGPoint(x: card.minX + arrowOffset, y: card.minY - length)
        case .bottom: CGPoint(x: card.minX + arrowOffset, y: card.maxY + length)
        case .left: CGPoint(x: card.minX - length, y: card.minY + arrowOffset)
        case .right: CGPoint(x: card.maxX + length, y: card.minY + arrowOffset)
        case .none: nil
        }
    }

    /// The card plus its arrow.
    public func frame(arrowLength: CGFloat) -> CGRect {
        guard let tip = arrowTip(length: arrowLength) else { return card }
        return card.union(CGRect(origin: tip, size: .zero))
    }

    public struct Metrics: Equatable, Sendable {
        /// Distance kept from the visible area's edges.
        public var margin: CGFloat
        /// How far the arrow reaches out of the card.
        public var arrowLength: CGFloat
        /// The arrow's base, along the card's edge.
        public var arrowWidth: CGFloat
        /// The card's corner radius (the arrow never starts on a corner).
        public var cornerRadius: CGFloat
        /// A tip with no control: its distance under the bars.
        public var barGap: CGFloat
        /// The widest card.
        public var maxWidth: CGFloat

        public init(margin: CGFloat = 12, arrowLength: CGFloat = 12, arrowWidth: CGFloat = 30, cornerRadius: CGFloat = 24,
                    barGap: CGFloat = 8, maxWidth: CGFloat = 480) {
            self.margin = margin
            self.arrowLength = arrowLength
            self.arrowWidth = arrowWidth
            self.cornerRadius = cornerRadius
            self.barGap = barGap
            self.maxWidth = maxWidth
        }

        /// Nib's tips (look A): 24 pt corners, a 12 pt arrow 30 pt wide, 12 pt from the screen's edges.
        public static let nib = Metrics()

        /// The closest the arrow's centre comes to a card corner along an edge.
        var arrowInset: CGFloat { cornerRadius + arrowWidth / 2 }
    }

    /// The widest a card may be in `bounds`: `preferred`, at most `maxWidth`, and never wider than the area.
    public static func cardWidth(preferred: CGFloat, in bounds: CGRect, metrics: Metrics = .nib) -> CGFloat {
        max(0, min(preferred, metrics.maxWidth, bounds.width - 2 * metrics.margin))
    }

    /// Places a card of `size` for a control at `anchor` (nil: no control), inside `bounds` (the visible area, in the
    /// same coordinates). `barsBottom` is the bottom edge of the bars (a tip with no control hangs from it). A card
    /// keeps clear of `avoiding` (a docked keyboard, an editing bar) when some placement can; otherwise it ignores them.
    /// `preferAbove`: over the control first (a bar under the text being typed).
    public static func place(size: CGSize, anchor: CGRect?, in bounds: CGRect, barsBottom: CGFloat? = nil,
                             avoiding: [CGRect] = [], preferAbove: Bool = false, metrics m: Metrics = .nib) -> TipPlacement {
        let area = bounds.insetBy(dx: m.margin, dy: m.margin)
        let w = min(size.width, max(area.width, 0)), h = size.height
        guard let a = anchor, !a.isNull, !a.isInfinite else {
            let x = clamp(area.midX - w / 2, area.minX, area.maxX - w)
            let top = max(barsBottom.map { $0 + m.barGap } ?? area.minY, area.minY)
            let y = max(min(top, area.maxY - h), area.minY)
            return TipPlacement(card: CGRect(x: x, y: y, width: w, height: h), arrowEdge: .none, arrowOffset: 0,
                                arrowOnAnchor: false)
        }
        // `.top` is the arrow on the card's top edge: the card under the control.
        let candidates: [Edge] = preferAbove ? [.bottom, .top, .left, .right] : [.top, .bottom, .left, .right]
        let all = candidates.map { candidate($0, anchor: a, w: w, h: h, area: area, m: m) }
        let clear = { (c: Candidate) in !avoiding.contains { $0.intersects(c.placement.card) } }
        // Under or over the control first, with the arrow on it; then under or over with the arrow a little off it (a
        // control near a corner, the arrow still at the control's edge); then beside it; then anything on screen. Clear of `avoiding` before not.
        let vertical = { (c: Candidate) in c.placement.arrowEdge == .top || c.placement.arrowEdge == .bottom }
        let tiers: [(Candidate) -> Bool] = [
            { vertical($0) && $0.miss < 0.5 },
            { vertical($0) && $0.miss <= a.width / 2 + 8 },
            { $0.miss < 0.5 },
            { _ in true },
        ]
        let fitting = all.filter(\.fits)
        let ranked = tiers.flatMap { t in fitting.filter { t($0) && clear($0) } } + tiers.flatMap { t in fitting.filter(t) }
        if let best = ranked.first { return best.placement }
        // Nothing fits beside the control (a tall card at the largest text size in a short window): the card stays on
        // screen and covers the control rather than leaving the screen. Under the control while that leaves room.
        let x = clamp(a.midX - w / 2, area.minX, area.maxX - w)
        let y = max(min(a.maxY + m.arrowLength, area.maxY - h), area.minY)
        let card = CGRect(x: x, y: y, width: w, height: h)
        if card.minY >= a.maxY + m.arrowLength - 0.5 {
            let (offset, on) = arrow(a.midX - x, length: w, m: m)
            return TipPlacement(card: card, arrowEdge: .top, arrowOffset: offset, arrowOnAnchor: on)
        }
        return TipPlacement(card: card, arrowEdge: .none, arrowOffset: 0, arrowOnAnchor: false)
    }

    private struct Candidate {
        var placement: TipPlacement
        var fits: Bool
        /// How far the arrow's centre is from the control's centre line.
        var miss: CGFloat
    }

    /// The card with its arrow on `edge` (`.top`: the card hangs under the control).
    private static func candidate(_ edge: Edge, anchor a: CGRect, w: CGFloat, h: CGFloat, area: CGRect, m: Metrics) -> Candidate {
        let card: CGRect
        let along: CGFloat, length: CGFloat
        switch edge {
        case .top, .bottom:
            let x = clamp(a.midX - w / 2, area.minX, area.maxX - w)
            let y = edge == .top ? a.maxY + m.arrowLength : a.minY - m.arrowLength - h
            card = CGRect(x: x, y: y, width: w, height: h)
            along = a.midX - x
            length = w
        case .left, .right:
            let x = edge == .left ? a.maxX + m.arrowLength : a.minX - m.arrowLength - w
            let y = clamp(a.midY - h / 2, area.minY, area.maxY - h)
            card = CGRect(x: x, y: y, width: w, height: h)
            along = a.midY - y
            length = h
        case .none:
            return Candidate(placement: TipPlacement(card: .zero, arrowEdge: .none, arrowOffset: 0, arrowOnAnchor: false),
                             fits: false, miss: .infinity)
        }
        let (offset, on) = arrow(along, length: length, m: m)
        // A card too short for an arrow on its side (a one-line hint) never goes beside the control.
        let roomy = length >= 2 * m.arrowInset
        let inside = roomy && card.minX >= area.minX - 0.5 && card.maxX <= area.maxX + 0.5
            && card.minY >= area.minY - 0.5 && card.maxY <= area.maxY + 0.5
        return Candidate(placement: TipPlacement(card: card, arrowEdge: edge, arrowOffset: offset, arrowOnAnchor: on),
                         fits: inside, miss: abs(offset - along))
    }

    private static func arrow(_ along: CGFloat, length: CGFloat, m: Metrics) -> (CGFloat, Bool) {
        let lo = m.arrowInset, hi = length - m.arrowInset
        guard hi >= lo else { return (length / 2, abs(along - length / 2) < 0.5) }
        let offset = clamp(along, lo, hi)
        return (offset, abs(offset - along) < 0.5)
    }

    private static func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
        hi < lo ? lo : min(max(v, lo), hi)
    }
}
