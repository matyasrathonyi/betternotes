import UIKit
import NibEditing
import NibFormat
import NibTextLayout

/// Text size for Documents and Hybrid Documents: the kind's level of
/// `TypedTextSize` (NibKit) over the system text size, as Markdown notes have (`MarkdownZoom`). A view preference of
/// this device, one level per kind, never stored in the document.
///
/// Display only: the text storage keeps the document's own fonts and sizes, which are what is saved; the content
/// storage hands TextKit a scaled copy of each paragraph (`TextDisplayScale`), as the page view hands it pushed ones.
/// Pageless text only: on sheets the page is the document's paper, which page zoom enlarges.
@MainActor
enum TextDocTextSize {
    static let changed = Notification.Name("nib.textdoc.textSizeChanged")

    static func kind(_ rich: TextDocumentViewController.RichKind) -> TypedTextSize.Kind {
        rich == .hybrid ? .hybrid : .document
    }

    /// Debug runs on a test library (`-NibStorageRoot`) keep their own level, so a UI test leaves nothing behind.
    private static func key(_ kind: TypedTextSize.Kind) -> String { TypedTextSize.defaultsKey(kind) + DebugIsolation.suffix }

    static func level(_ kind: TypedTextSize.Kind) -> Double {
        TypedTextSize.level(stored: UserDefaults.standard.double(forKey: key(kind)))
    }

    static func set(_ kind: TypedTextSize.Kind, level new: Double) {
        let clamped = TypedTextSize.level(stored: new)
        guard clamped != level(kind) else { return }
        UserDefaults.standard.set(clamped, forKey: key(kind))
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func apply(_ kind: TypedTextSize.Kind, _ change: TypedTextSize.Change) {
        if let next = TypedTextSize.level(after: change, from: level(kind)) { set(kind, level: next) }
    }

    /// What a pageless paragraph is drawn at: the system text size (the iPad and the iPhone) times the kind's level.
    static func scale(_ kind: TypedTextSize.Kind) -> CGFloat {
        CGFloat(TypedTextSize.scale(baseRatio: MarkdownZoom.baseRatio, level: level(kind)))
    }

    private static var observing = false

    /// The system text size changed while the app runs: open documents lay out again. Once per launch.
    static func observeSystemSize() {
        guard !observing, !InputStyleMode.isPointerFirst else { return }
        observing = true
        NotificationCenter.default.addObserver(forName: UIContentSizeCategory.didChangeNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated { NotificationCenter.default.post(name: changed, object: nil) }
        }
    }

    static func menu(_ kind: TypedTextSize.Kind) -> UIMenu {
        TypedTextSizeMenu.make(level: level(kind), id: "textdoc.textSize") { apply(kind, $0) }
    }
}

extension TextDocumentViewController {
    /// The scale pageless text is drawn at now; 1 on sheets.
    var wantedTextScale: CGFloat { pageView == nil ? TextDocTextSize.scale(TextDocTextSize.kind(richKind)) : 1 }

    /// Takes the scale for the current kind, page mode and system text size. When it changed, every paragraph is
    /// asked for again (and so scaled anew) without an edit: the storage reports attributes edited, which the editor
    /// ignores while `isApplyingPageView`, as a page view switch does. Nothing is written to the document.
    func applyTextScale() {
        textSizeButton?.isHidden = pageView != nil
        updateTextSizeMenu()
        let want = wantedTextScale
        guard abs(want - textScale) > TextDisplayScale.tolerance else { return }
        textScale = want
        guard !loading, textView.textStorage.length > 0 else { return }
        let caret = textView.selectedRange
        isApplyingPageView = true
        let storage = textView.textStorage
        storage.beginEditing()
        storage.edited(.editedAttributes, range: NSRange(location: 0, length: storage.length), changeInLength: 0)
        storage.endEditing()
        isApplyingPageView = false
        view.setNeedsLayout()
        view.layoutIfNeeded()
        relayout()
        updateKeyboardInset()
        if textView.isFirstResponder { textView.scrollRangeToVisible(caret) }
    }

    @objc func textSizeChanged() { applyTextScale() }

    /// The column changed width: the title and headings are asked for again, so they fit the new width
    /// (`displayParagraph`). Without an edit, as `applyTextScale` does it. Only pageless text at a text size other
    /// than 1 is fitted.
    func refitTitle() {
        guard !loading, pageView == nil, abs(textScale - 1) > TextDisplayScale.tolerance else { return }
        let storage = textView.textStorage
        let ns = storage.string as NSString
        var ranges: [NSRange] = []
        var loc = 0
        while loc < ns.length {
            let pr = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            if let type = storage.attribute(.nibBlockType, at: pr.location, effectiveRange: nil) as? String,
               Self.fittedTypes.contains(type) { ranges.append(pr) }
            loc = NSMaxRange(pr)
        }
        guard !ranges.isEmpty else { return }
        isApplyingPageView = true
        storage.beginEditing()
        for r in ranges { storage.edited(.editedAttributes, range: r, changeInLength: 0) }
        storage.endEditing()
        isApplyingPageView = false
    }

    func updateTextSizeMenu() {
        guard let button = textSizeButton else { return }
        let menu = TextDocTextSize.menu(TextDocTextSize.kind(richKind))
        button.contextMenuInteraction?.updateVisibleMenu { _ in menu }
        button.menu = menu
    }

    /// The text size button for the tool row (the iPad and the iPhone); hidden on sheets.
    func makeTextSizeButton() -> UIButton {
        let size = ChromeButton.make(symbol: "textformat.size", id: "textdoc.textSize", label: "Text Size", pointSize: 17)
        size.showsMenuAsPrimaryAction = true
        size.menu = TextDocTextSize.menu(TextDocTextSize.kind(richKind))
        ChromeButton.size(size, 36, 36)
        return size
    }

    /// A paragraph as drawn: pageless, at the text size (`TextDisplayScale`); nil (the storage's own) at scale 1.
    /// The title, subtitle and headings shrink from that size until their widest word fits the column
    /// (`TextDisplayScale.fitting`), as iOS shrinks a title, so at the largest text sizes they wrap between words
    /// instead of inside them.
    func displayParagraph(_ storage: NSTextStorage, range: NSRange) -> NSTextParagraph? {
        guard abs(textScale - 1) > TextDisplayScale.tolerance, range.length > 0, NSMaxRange(range) <= storage.length else { return nil }
        let text = storage.attributedSubstring(from: range)
        var scale = textScale
        if let type = storage.attribute(.nibBlockType, at: range.location, effectiveRange: nil) as? String,
           Self.fittedTypes.contains(type) {
            scale = TextDisplayScale.fitting(text, scale: scale, lineWidth: titleLineWidth(text))
        }
        return NSTextParagraph(attributedString: TextDisplayScale.scaled(text, by: scale))
    }

    /// Block types drawn large enough to break inside a word at the largest text sizes.
    static let fittedTypes = Set([TextBlockType.title, .subtitle, .heading1, .heading2, .heading3].map(\.rawValue))

    /// The width a title or heading line has in the pageless column: the text container less its padding and the paragraph's
    /// indents (at the text size, as they are drawn). 0 before the first layout.
    private func titleLineWidth(_ text: NSAttributedString) -> CGFloat {
        let container = textView.textContainer
        var width = container.size.width - 2 * container.lineFragmentPadding
        if text.length > 0, let p = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle {
            width -= max(p.firstLineHeadIndent, p.headIndent) * textScale
            if p.tailIndent < 0 { width += p.tailIndent * textScale }
        }
        return width.isFinite && width < 10_000 ? max(0, width) : 0
    }
}

/// The Text Size menu of typed kinds (Markdown notes, Documents): Smaller, the size now (tap for the default) and
/// Larger in one row, kept open so several taps step in a row.
@MainActor
enum TypedTextSizeMenu {
    static func make(level: Double, id: String, apply: @escaping (TypedTextSize.Change) -> Void) -> UIMenu {
        let percent = TypedTextSize.percent(level)
        func step(_ title: String, _ symbol: String, _ change: TypedTextSize.Change, _ suffix: String) -> UIAction {
            let identifier = "\(id).\(suffix)"
            let a = UIAction(title: title, image: NibIcon.image(symbol), identifier: UIAction.Identifier(identifier),
                             attributes: TypedTextSize.canChange(change, from: level) ? [.keepsMenuPresented]
                                 : [.keepsMenuPresented, .disabled]) { _ in apply(change) }
            a.accessibilityIdentifier = identifier
            return a
        }
        let reset = step("\(percent)%", "textformat.size", .actualSize, "actual")
        reset.accessibilityLabel = "Text Size \(percent) percent, Actual Size"
        let row = UIMenu(options: .displayInline, preferredElementSize: .medium, children: [
            step("Smaller", "textformat.size.smaller", .smaller, "smaller"),
            reset,
            step("Larger", "textformat.size.larger", .bigger, "larger"),
        ])
        return UIMenu(title: "Text Size", children: [row])
    }
}
