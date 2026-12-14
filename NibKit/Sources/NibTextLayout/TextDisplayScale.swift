import CoreGraphics
import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Text size for Documents and Hybrid Documents: a paragraph as it is drawn, at
/// `scale` times its own sizes. The document's text storage keeps its own fonts and is never rewritten; the editor
/// hands TextKit this copy for display only (its content storage delegate), as the page view hands it pushed copies.
///
/// Scaled: every font, kern and baseline offset, and the paragraph's spacing, indents, line heights and tab stops, so
/// a line holds the same words at a larger size. Attachments (images, tables, dividers) keep their own sizes.
public enum TextDisplayScale {
    /// Smallest change that lays text out again; below it the copy is not made.
    public static let tolerance: CGFloat = 0.0005

    /// `text` with its sizes times `scale`; `text` itself when the scale is 1 (within `tolerance`) or not a real one.
    /// The characters and every other attribute stay as they are, so offsets in the copy are the storage's.
    public static func scaled(_ text: NSAttributedString, by scale: CGFloat) -> NSAttributedString {
        guard scale.isFinite, scale > 0, abs(scale - 1) > tolerance, text.length > 0 else { return text }
        let copy = NSMutableAttributedString(attributedString: text)
        let all = NSRange(location: 0, length: copy.length)
        copy.enumerateAttributes(in: all) { attrs, range, _ in
            #if canImport(UIKit)
            if let font = attrs[.font] as? UIFont {
                copy.addAttribute(.font, value: font.withSize(font.pointSize * scale), range: range)
            }
            #elseif canImport(AppKit)
            if let font = attrs[.font] as? NSFont, let f = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * scale) {
                copy.addAttribute(.font, value: f, range: range)
            }
            #endif
            if let kern = (attrs[.kern] as? NSNumber)?.doubleValue, kern != 0 {
                copy.addAttribute(.kern, value: kern * Double(scale), range: range)
            }
            if let offset = (attrs[.baselineOffset] as? NSNumber)?.doubleValue, offset != 0 {
                copy.addAttribute(.baselineOffset, value: offset * Double(scale), range: range)
            }
            if let p = attrs[.paragraphStyle] as? NSParagraphStyle {
                copy.addAttribute(.paragraphStyle, value: scaled(p, by: scale), range: range)
            }
        }
        return copy
    }

    /// The scale a title paragraph is drawn at: `scale`, lowered until its widest word fits in `lineWidth`, the way
    /// iOS shrinks a title to fit rather than break a word. Never below 1 (the document's own size): a word wider than
    /// the line even then breaks, as it does at the default size. A scale of 1 or less is returned as it is.
    public static func fitting(_ text: NSAttributedString, scale: CGFloat, lineWidth: CGFloat) -> CGFloat {
        guard scale.isFinite, scale > 1 + tolerance, lineWidth.isFinite, lineWidth > 0 else { return scale }
        let widest = widestWord(text)
        guard widest > 0 else { return scale }
        // A point of slack: TextKit's line can be a hair narrower than the sum of the glyph advances measured here.
        return max(1, min(scale, (lineWidth - 1) / widest))
    }

    /// The width of the widest word of `text` as it is set now (its own fonts and kern), 0 for no word.
    public static func widestWord(_ text: NSAttributedString) -> CGFloat {
        let ns = text.string as NSString
        var widest: CGFloat = 0
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byWords, .substringNotRequired]) { _, range, _, _ in
            let line = CTLineCreateWithAttributedString(text.attributedSubstring(from: range) as CFAttributedString)
            widest = max(widest, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        }
        return widest
    }

    /// A paragraph style's lengths times `scale`. Multiples (line height multiple) stay, as they already follow the font.
    public static func scaled(_ style: NSParagraphStyle, by scale: CGFloat) -> NSParagraphStyle {
        let p = (style.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        p.lineSpacing = style.lineSpacing * scale
        p.paragraphSpacing = style.paragraphSpacing * scale
        p.paragraphSpacingBefore = style.paragraphSpacingBefore * scale
        p.firstLineHeadIndent = style.firstLineHeadIndent * scale
        p.headIndent = style.headIndent * scale
        // A negative tail indent is from the trailing edge, a positive one from the leading edge: both are lengths.
        p.tailIndent = style.tailIndent * scale
        p.minimumLineHeight = style.minimumLineHeight * scale
        p.maximumLineHeight = style.maximumLineHeight * scale
        p.defaultTabInterval = style.defaultTabInterval * scale
        p.tabStops = style.tabStops.map { NSTextTab(textAlignment: $0.alignment, location: $0.location * scale, options: $0.options) }
        return p
    }
}
