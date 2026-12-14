import UIKit
import NibFormat
import NibTextLayout

/// The font of new Documents and Hybrid Documents (Settings > Editor > New Document Font).
/// The setting is read once, when a document is made, into its stored
/// `defaultFont` (TextDocument, NibKit). A document that exists keeps what it has: changing the setting never
/// touches it. System (no value) is the default, so nothing changes until a font is picked.
///
/// One of the format bar's families (`TextFonts.families`), so the text it makes is ordinary run fonts that pages and
/// export draw. 1.0.0 (build 5) drops run fonts when it saves; it opens documents 1.1.0 wrote read-only
/// (`TextDocument.writtenMinReader`). Serif and monospaced faces are among them (Georgia, Charter, Menlo, Courier New).
nonisolated enum TextDocFont {
    /// Debug runs on a test library (`-NibStorageRoot`) keep their own choice, so a UI test leaves nothing behind.
    static var key: String { "NibDocumentFont" + DebugIsolation.suffix }

    /// The chosen family, nil for the system font (a family this build does not offer reads as the system font).
    static var family: String? {
        UserDefaults.standard.string(forKey: key).flatMap { TextFonts.families.contains($0) ? $0 : nil }
    }

    static func set(family: String?) {
        if let family, TextFonts.families.contains(family) {
            UserDefaults.standard.set(family, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}

extension TextDocumentViewController {
    /// Text typed into an empty paragraph of a document with a default font (`TextDocument.defaultFont`) takes that
    /// family as its run font, as if it had been picked in the format bar. Only where nothing was picked: typing
    /// attributes with a family, inline code, an equation, a code block or an atomic block are left alone, and so is
    /// a font the person picked in the format bar for the caret's paragraph (`typingFontPickedIn`). Text in a paragraph
    /// that already has characters goes on in their font, as UIKit types it. In the empty last paragraph the font goes
    /// into its own attributes (`trailingAttributes`) too, which typing there starts from.
    func applyDefaultFontTyping(at location: Int) {
        guard let family = baseDocument.defaultFamily(in: TextFonts.families) else { return }
        if let picked = typingFontPickedIn {
            if picked == paragraphRange(at: location).location { return }
            typingFontPickedIn = nil
        }
        var typing = textView.typingAttributes
        guard typing[.nibFontFamily] == nil, typing[.nibInlineCode] == nil, typing[.nibInlineEquation] == nil else { return }
        let type = blockType(at: location)
        guard !type.isAtomic, type != .code else { return }
        let pr = paragraphRange(at: location)
        let ns = textView.textStorage.string as NSString
        var content = pr
        if content.length > 0, ns.character(at: NSMaxRange(content) - 1) == 10 { content.length -= 1 }
        guard content.length == 0 else { return }
        let blockFont = TextStyles.font(for: type)
        let current = (typing[.font] as? UIFont)?.fontDescriptor.symbolicTraits ?? []
        let base = blockFont.fontDescriptor.symbolicTraits
        let size = (typing[.nibFontSize] as? Double).flatMap { TextFonts.sizeRange.contains($0) ? CGFloat($0) : nil }
        typing[.font] = TextStyles.runFont(block: blockFont, bold: current.contains(.traitBold) && !base.contains(.traitBold),
                                           italic: current.contains(.traitItalic) && !base.contains(.traitItalic),
                                           family: family, size: size)
        typing[.nibFontFamily] = family
        textView.typingAttributes = typing
        if isTrailingEmpty(location), trailingAttributes[.nibFontFamily] == nil {
            trailingAttributes[.font] = typing[.font]
            trailingAttributes[.nibFontFamily] = family
        }
    }
}
