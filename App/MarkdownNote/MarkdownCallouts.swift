import UIKit
import NibMarkdown

/// Callouts away from the caret: a tinted box with the type's icon and the title (`MDCalloutLine` from NibMarkdown).
/// The colours and icons are the system's; the text stays the file's, in place.
nonisolated enum MarkdownCallouts {
    /// The Mac's box: padding 12 / 12 / 12 / 24 px, 4 px corners, no border, a title row of
    /// 1.3 em with a 1 em icon and 0.25 em gaps, 1 em between the title and the body and 1 em plus the padding below
    /// the body, all at a 16 px body: here in em of our body size (`MarkdownAttributes` sets it; nil elsewhere).
    nonisolated(unsafe) static var calloutEm: CGFloat?
    /// Room inside the box above the header, and below the header when it is the box's only line.
    static var padding: CGFloat { calloutEm.map { $0 * 0.75 } ?? 8 }
    /// Room below the body's last line.
    static var bottomPadding: CGFloat { calloutEm.map { $0 * 1.75 } ?? 8 }
    /// Between the header and the body.
    static var titleGap: CGFloat { calloutEm ?? 0 }
    /// The text's inset from the box's left and right edges.
    static var leftInset: CGFloat { calloutEm.map { $0 * 1.5 } ?? MarkdownAttributes.quoteIndent }
    static var rightInset: CGFloat { calloutEm.map { $0 * 0.75 } ?? 0 }
    static var corner: CGFloat { calloutEm.map { $0 * 0.25 } ?? 6 }
    static var iconGap: CGFloat { calloutEm.map { $0 * 0.25 } ?? 6 }

    static func color(_ kind: MDCalloutKind) -> UIColor {
        switch kind {
        case .note, .info, .todo: .systemBlue
        case .abstract: .systemTeal
        case .tip: .systemCyan
        case .success: .systemGreen
        case .question, .warning: .systemOrange
        case .failure, .danger, .bug: .systemRed
        case .example: .systemPurple
        case .quote: .systemGray
        }
    }

    static func symbol(_ kind: MDCalloutKind) -> String {
        switch kind {
        case .note: "pencil"
        case .abstract: "list.bullet.clipboard"
        case .info: "info.circle"
        case .todo: "checkmark.circle"
        case .tip: "flame"
        case .success: "checkmark"
        case .question: "questionmark.circle"
        case .warning: "exclamationmark.triangle"
        case .failure: "xmark"
        case .danger: "bolt"
        case .bug: "ladybug"
        case .example: "list.bullet"
        case .quote: "quote.opening"
        }
    }

    /// The attribute value for a line: kind, first, last and the default title, joined by `|`.
    static func value(_ c: MDCalloutLine) -> String {
        [c.kind.rawValue, c.first ? "1" : "0", c.last ? "1" : "0", c.defaultTitle ?? ""].joined(separator: "|")
    }

    static func parse(_ v: Any?) -> MDCalloutLine? {
        guard let v = v as? String else { return nil }
        let p = v.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
        guard p.count == 4, let kind = MDCalloutKind(rawValue: String(p[0])) else { return nil }
        return MDCalloutLine(kind: kind, first: p[1] == "1", last: p[2] == "1", defaultTitle: p[3].isEmpty ? nil : String(p[3]))
    }

    /// The box's fill: the kind's colour at 10% over the note's page, opaque, so the lines' parts can overlap at
    /// their joins without a seam. The page colours are `MarkdownNoteViewController.pageColor`'s.
    static func fill(_ kind: MDCalloutKind) -> UIColor {
        let tint = color(kind)
        return UIColor { traits in
            let page = traits.userInterfaceStyle == .dark ? UIColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 1) : UIColor.white
            var r0: CGFloat = 0, g0: CGFloat = 0, b0: CGFloat = 0, a0: CGFloat = 0
            var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
            page.getRed(&r0, green: &g0, blue: &b0, alpha: &a0)
            tint.resolvedColor(with: traits).getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
            let k: CGFloat = traits.userInterfaceStyle == .dark ? 0.16 : 0.1
            return UIColor(red: r0 + (r1 - r0) * k, green: g0 + (g1 - g0) * k, blue: b0 + (b1 - b0) * k, alpha: 1)
        }
    }

    static func titleFont(_ size: CGFloat) -> UIFont { .systemFont(ofSize: size, weight: .semibold) }

    /// The width the header's `[!type]` takes: the icon, and the default title after it when there is one.
    static func iconWidth(_ c: MDCalloutLine?, body: CGFloat) -> CGFloat {
        var w = body + iconGap
        if let t = c?.defaultTitle, !t.isEmpty {
            w += (t as NSString).size(withAttributes: [.font: titleFont(body)]).width.rounded(.up)
        }
        return w
    }
}

extension MarkdownNoteViewController {
    /// Live Preview callouts away from the caret: the header's `[!type]` run gets the width of its icon and default
    /// title (a kern on its last unit). Attributes only.
    func layOutCallouts(_ s: NSMutableAttributedString, blocks: some Sequence<Int>) {
        guard mode == .livePreview else { return }
        for i in blocks where i < document.blocks.count {
            let block = document.blocks[i]
            guard block.kind == .callout, block.range.location + block.range.length <= s.length else { continue }
            s.enumerateAttribute(.mdDecoration, in: block.range) { value, r, _ in
                guard value as? String == MarkdownDecoration.calloutIcon.rawValue, r.length > 0 else { return }
                let line = MarkdownCallouts.parse(s.attribute(.mdCallout, at: r.location, effectiveRange: nil))
                s.addAttribute(.kern, value: MarkdownCallouts.iconWidth(line, body: styles.body),
                               range: NSRange(location: r.location + r.length - 1, length: 1))
            }
            layOutCalloutFold(s, block: block)
        }
    }
}
