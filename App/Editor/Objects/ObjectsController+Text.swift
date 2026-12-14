import UIKit
import NibFormat
import NibEditing

/// Text boxes: creating and editing them, the format bar over a box being edited, the text bar of a
/// selected box, and the Text tool's sub-bar. Every format action
/// goes through `formatText`, which applies it to the box being edited, else to the selected text
/// boxes, else to the Text tool's defaults.
extension ObjectsController {
    /// A yellow highlight, stored as a run's `highlight`.
    static let textHighlight = RGBA(hex: "#FFE06699")!

    // MARK: Creating and editing

    func createTextBox(at p: CGPoint, page: EditorPage) {
        guard page.objectsWritable else { return host.showError("Text cannot be added to this page.") }
        let style = textDefaults.style
        let line = TextAttributes.font(family: style.font, size: style.size, bold: false, italic: false).lineHeight
        let h = ceil(line + 2 * style.padding)
        let w = ceil(style.size + 2 * style.padding)
        let x = min(max(p.x, 0), max(0, page.size.w - w))
        let y = min(max(p.y - h / 2, 0), max(0, page.size.h - h))
        let t = TextObject(header: ObjectHeader(z: "a0", frame: Rect(x: x, y: y, w: w, h: h)), text: "", style: style)
        // The unpinned Text tool places one box and gives way to the Lasso at once, so
        // only the box's floating bar shows while typing (no Text sub-bar). Pin Text Tool keeps the
        // Text tool and its sub-bar for the next box.
        if mode == .text && !textDefaults.pinned { textToolFinished() }
        beginEditing(t, pageID: page.id, isNew: true)
    }

    /// The unpinned Text tool was used once: back to the Lasso, without ending anything.
    func textToolFinished() {
        if let oneShotFinished { oneShotFinished() } else { host.selectTool(.lasso) }
        if mode != .lasso { setMode(.lasso) }
    }

    func beginEditing(_ t: TextObject, pageID: PageID, isNew: Bool, shapeID: String? = nil) {
        endEditing()
        guard !isBlocked, let slot = stack.objectsSlot(for: pageID), let session, let i = session.index(of: pageID),
              session.pages[i].objectsWritable else { return }
        let scale = stack.bakedScale
        let e = TextEdit(pageID: pageID, object: t, isNew: isNew, scale: scale, shapeID: shapeID)
        let tv = e.textView
        tv.backgroundColor = .clear
        tv.isScrollEnabled = false
        tv.allowsEditingTextAttributes = true
        tv.overrideUserInterfaceStyle = .light
        // The text stays light-styled for the paper, but the keyboard follows the app (dark in dark
        // mode).
        tv.keyboardAppearance = slot.window?.traitCollection.userInterfaceStyle == .dark ? .dark : .default
        tv.textContainer.lineFragmentPadding = 0
        let pad = t.style.padding * scale
        tv.textContainerInset = UIEdgeInsets(top: pad, left: pad, bottom: pad, right: pad)
        tv.attributedText = TextAttributes.attributed(t, scale: scale)
        let d = isNew ? textDefaults : TextToolDefaults(style: t.style)
        tv.typingAttributes = TextAttributes.typing(t.style, bold: d.bold, italic: d.italic, underline: d.underline,
                                                    strike: d.strike, scale: scale)
        tv.tintColor = .systemBlue
        // No B / I / U / Aa shortcut bar over the keyboard; the
        // floating bar is the one place for the box's format.
        tv.inputAssistantItem.leadingBarButtonGroups = []
        tv.inputAssistantItem.trailingBarButtonGroups = []
        tv.accessibilityIdentifier = "text.editor"
        tv.delegate = self
        tv.onEscape = { [weak self] in self?.endEditing() }
        tv.onTab = { [weak self] shift in self?.indentList(outdent: shift) ?? false }
        tv.frame = slot.overlay.view(CGRect(t.header.frame))
        prepareKeyboard(for: tv)
        slot.overlay.addSubview(tv)
        slot.overlay.editorView = tv
        let hiddenID = shapeID.map { "label:" + $0 } ?? t.header.id
        if !isNew { (slot.objectsBelow.view(for: shapeID ?? t.header.id) != nil ? slot.objectsBelow : slot.objectsAbove).hiddenIDs.insert(hiddenID) }
        applyBoxLook(e)
        editing = e
        tv.becomeFirstResponder()
        resizeEditingBox()
        updateFormatBar()
        updateSubBars()
    }

    /// The editor shows the box's fill and corners (Text Box Style) while typing, with the blue outline.
    func applyBoxLook(_ e: TextEdit) {
        let tv = e.textView
        let s = e.style
        tv.backgroundColor = s.background?.uiColor ?? .clear
        tv.layer.cornerRadius = s.cornerRadius * e.scale
        // A 1 pt light-blue outline while typing. A sticky note being typed in has a solid blue
        // 1.5 pt edge (the light outline vanished on yellow).
        tv.layer.borderColor = (e.object.isSticky ? SelectionOverlayView.blue : SelectionOverlayView.lightBlue).cgColor
        tv.layer.borderWidth = e.object.isSticky ? 1.5 : 1
    }

    /// Ends text editing: empty text deletes the box (no step for a box that was never saved);
    /// otherwise one "Add Text" or "Edit Text" step.
    func endEditing() {
        guard let e = editing else { return }
        editing = nil
        defer { updateSubBars() }
        formatBar.isHidden = true
        styleBar.isHidden = true
        dismissCoach(.highlight)
        let tv = e.textView
        let attributed = tv.attributedText ?? NSAttributedString()
        tv.delegate = nil
        tv.undoManager?.removeAllActions()
        tv.resignFirstResponder()
        tv.removeFromSuperview()
        stack.objectsSlot(for: e.pageID)?.overlay.editorView = nil
        let hiddenID = e.shapeID.map { "label:" + $0 } ?? e.object.header.id
        if let slot = stack.objectsSlot(for: e.pageID) {
            slot.objectsBelow.hiddenIDs.remove(hiddenID)
            slot.objectsAbove.hiddenIDs.remove(hiddenID)
        }
        var t = edited(e, attributed)
        t.header.modifiedAt = .nibNow()
        let empty = t.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if let shapeID = e.shapeID {
            if !applyShapeLabel(t, shapeID: shapeID, pageID: e.pageID) { textNotSaved(t, pageID: e.pageID, isNew: false) }
        } else if t.isSticky {
            // An empty sticky note stays (it is a note, not a text box); a changed one is saved.
            if let original = e.original, TextParagraphs.sameContent(t, original), t.style == original.style {
                if let i = session?.index(of: e.pageID) { stack.reloadPage(i) }
            } else if !applyText(t, pageID: e.pageID, isNew: false) {
                textNotSaved(t, pageID: e.pageID, isNew: false)
            }
        } else if empty {
            if !e.isNew, let session, let i = session.index(of: e.pageID), var objects = session.pages[i].objects {
                PageObjectEditing.remove([t.header.id], from: &objects)
                if !commit(e.pageID, ink: nil, objects: objects, actionName: "Delete") { stack.reloadPage(i) }
            }
        } else if let original = e.original, TextParagraphs.sameContent(t, original), t.style == original.style {
            if let i = session?.index(of: e.pageID) { stack.reloadPage(i) }
        } else if !applyText(t, pageID: e.pageID, isNew: e.isNew) {
            // Never drop what was typed.
            textNotSaved(t, pageID: e.pageID, isNew: e.isNew)
        }
        // Back to the lasso after a text box, unless the Text tool is pinned.
        if mode == .text && !textDefaults.pinned { host.selectTool(.lasso); setMode(.lasso) }
    }

    /// The box being edited with the text view's contents, in page points (no modification date).
    func edited(_ e: TextEdit, _ attributed: NSAttributedString) -> TextObject {
        var t = e.object
        t.text = attributed.string
        t.style = e.style
        t.runs = TextRuns.runs(from: TextAttributes.spans(of: attributed, scale: e.scale, style: e.style), style: e.style)
        // Paragraph runs follow their paragraphs through the edit.
        t.paragraphs = TextAttributes.paragraphs(of: attributed)
        return t
    }

    /// Puts an edited or new text box on its page as one step. False when the page cannot take it now
    /// (not loaded, reloaded after a conflict copy, read-only, closing, or no z-order key).
    func applyText(_ t: TextObject, pageID: PageID, isNew: Bool) -> Bool {
        guard let session, let i = session.index(of: pageID), var objects = session.pages[i].objects,
              session.pages[i].objectsWritable else { return false }
        do {
            try PageObjectEditing.upsert(.text(t), into: &objects)
        } catch {
            return false
        }
        return commit(pageID, ink: nil, objects: objects, actionName: isNew ? "Add Text" : "Edit Text")
    }

    /// The text could not be put on the page: say so and keep it (Try Again, or Copy Text). Without a
    /// window to ask in (the editor is going away), the text goes to the pasteboard.
    func textNotSaved(_ t: TextObject, pageID: PageID, isNew: Bool) {
        guard hostView.window != nil, !isBlocked else {
            UIPasteboard.general.string = t.text
            return
        }
        let alert = UIAlertController(
            title: isNew ? "Text Not Added" : "Text Not Saved",
            message: "Betternotes could not put this text on the page right now. Try again once the page has loaded, or copy the text to paste it somewhere else.",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Try Again", style: .default) { [weak self] _ in
            guard let self else { return }
            if !applyText(t, pageID: pageID, isNew: isNew) { textNotSaved(t, pageID: pageID, isNew: isNew) }
        })
        alert.addAction(UIAlertAction(title: "Copy Text", style: .cancel) { _ in
            UIPasteboard.general.string = t.text
        })
        host.present(alert)
    }

    func textViewDidChange(_ textView: UITextView) {
        resizeEditingBox()
        updateFormatBar()
        renumberLists()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        updateFormatBar()
        refreshStyleBar()
    }

    /// New boxes grow wide with the text up to the page's right margin, then wrap; every box grows
    /// in height with its lines.
    func resizeEditingBox() {
        guard let e = editing, let session, let i = session.index(of: e.pageID) else { return }
        let page = session.pages[i]
        let tv = e.textView
        let pad = e.style.padding
        var f = CGRect(e.object.header.frame)
        if e.fixedFrame {
            // Sticky notes and shapes keep their frame; text in a shape sits in its middle.
            if e.shapeID != nil {
                let h = TextAttributes.size(of: tv.attributedText ?? NSAttributedString(), maxWidth: (f.width - 2 * pad) * e.scale).height
                let line = TextAttributes.font(family: e.style.font, size: e.style.size * e.scale, bold: false, italic: false).lineHeight
                let top = max(pad * e.scale, (f.height * e.scale - max(h, line)) / 2)
                tv.textContainerInset = UIEdgeInsets(top: top, left: pad * e.scale, bottom: pad * e.scale, right: pad * e.scale)
            }
            tv.frame = CGRect(x: f.minX * e.scale, y: f.minY * e.scale, width: f.width * e.scale, height: f.height * e.scale)
            positionFormatBar()
            return keepEditingVisible(animated: false)
        }
        let maxWidth = max(40, page.size.w - f.minX - 12)
        let line = TextAttributes.font(family: e.style.font, size: e.style.size, bold: false, italic: false).lineHeight
        let attributed = tv.attributedText ?? NSAttributedString()
        // Measured in page points with the fonts the box is displayed with (`drawText` lays out at
        // scale 1), and at the editor's zoom, whichever needs more, so neither wraps a last word
        // that the box then clips. Glyph widths are not linear in the point size.
        let page1 = TextAttributes.attributed(edited(e, attributed), scale: 1)
        func size(_ width: CGFloat) -> CGSize {
            let a = TextAttributes.size(of: page1, maxWidth: width)
            let b = TextAttributes.size(of: attributed, maxWidth: width * e.scale)
            return CGSize(width: max(a.width, b.width / e.scale), height: max(a.height, b.height / e.scale))
        }
        if e.autoWidth {
            let used = size(maxWidth - 2 * pad).width
            f.size.width = min(maxWidth, max(e.style.size + 2 * pad, ceil(used + 2 * pad + 2)))
        }
        let text = size(f.width - 2 * pad).height
        f.size.height = ceil(max(line, text) + 2 * pad)
        e.object.header.frame = Rect(f)
        tv.frame = CGRect(x: f.minX * e.scale, y: f.minY * e.scale, width: f.width * e.scale, height: f.height * e.scale)
        positionFormatBar()
        keepEditingVisible(animated: false)
    }

    /// The height a text box needs at `width` (page points).
    func fittedHeight(_ t: TextObject, width: CGFloat) -> CGFloat {
        let a = TextAttributes.attributed(t, scale: 1)
        let line = TextAttributes.font(family: t.style.font, size: t.style.size, bold: false, italic: false).lineHeight
        let h = TextAttributes.size(of: a, maxWidth: max(1, width - 2 * t.style.padding)).height
        return ceil(max(line, h) + 2 * t.style.padding)
    }

    // MARK: Side handles (width)

    func previewTextWidth(_ t: CGAffineTransform) {
        guard let sel = selection, let slot = stack.objectsSlot(for: sel.pageID) else { return }
        slot.overlay.previewTransform = t
    }

    func finishTextWidth(_ t: CGAffineTransform, cancelled: Bool) {
        guard var sel = selection, let session, let i = session.index(of: sel.pageID), let id = sel.objectIDs.first,
              var objects = session.pages[i].objects, case .text(var text)? = PageObjectEditing.item(id, in: objects),
              !cancelled, !t.isIdentity else { return showSelection() }
        let f = CGRect(text.header.frame).applying(t).standardized
        text.header.frame = Rect(x: f.minX, y: text.header.frame.y, w: f.width, h: fittedHeight(text, width: f.width))
        text.header.modifiedAt = .nibNow()
        PageObjectEditing.replace([.text(text)], in: &objects)
        guard commit(sel.pageID, ink: nil, objects: objects, actionName: "Resize"),
              let j = session.index(of: sel.pageID) else { return clearSelection() }
        sel.bounds = selectionBounds(strokes: [], objectIDs: sel.objectIDs, page: session.pages[j])
        selection = sel
        showSelection()
    }

    // MARK: Format target and look

    /// With the Text tool pinned its sub-bar formats the box being typed in
    /// (the sub-bar changes the tool and the box), so the box gets no second, floating bar.
    var pinnedSubBarFormats: Bool {
        guard let e = editing, mode == .text, textDefaults.pinned, !textSubBar.isHidden else { return false }
        return !e.object.isSticky && !e.object.isFullPage && e.shapeID == nil
    }

    func positionFormatBar() {
        guard let e = editing, let slot = stack.objectsSlot(for: e.pageID), !pinnedSubBarFormats else {
            formatBar.isHidden = true
            if editing != nil { styleBar.isHidden = true }
            return
        }
        let r = slot.overlay.convert(e.textView.frame, to: hostView)
        let size = formatBar.fittedSize(in: hostView)
        var y = r.minY - size.height - 12
        if y < hostView.safeAreaInsets.top + 100 { y = r.maxY + 12 }
        var x = r.midX - size.width / 2
        x = min(max(x, 12), hostView.bounds.maxX - size.width - 12)
        formatBar.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
        formatBar.isHidden = false
        hostView.bringSubviewToFront(formatBar)
        positionStyleBar(over: formatBar)
        followCoaches()
    }

    /// The range format changes apply to: the selected text, or the whole box when nothing is selected.
    func formatRange(_ e: TextEdit) -> (NSRange, whole: Bool) {
        let sel = e.textView.selectedRange
        if sel.length > 0 { return (sel, false) }
        return (NSRange(location: 0, length: e.textView.textStorage.length), true)
    }

    /// What the text a format action works on looks like now (the bars show it).
    struct TextLook {
        var size: Double
        var family: String
        var color: UIColor
        var bold = false
        var italic = false
        var underline = false
        var strike = false
        var highlight = false
        var align: TextAlign
        var lineSpacing: LineSpacing
        var style: TextStyle
    }

    func look(of attrs: [NSAttributedString.Key: Any], scale: CGFloat, style: TextStyle) -> TextLook {
        let font = attrs[.font] as? UIFont
        let traits = font?.fontDescriptor.symbolicTraits ?? []
        let extras = (attrs[TextAttributes.runExtrasKey] as? TextAttributes.Carried<TextAttributes.RunExtras>)?.value
        return TextLook(size: font.map { (Double($0.pointSize / scale) * 2).rounded() / 2 } ?? style.size,
                        family: attrs[TextAttributes.familyKey] as? String ?? style.font,
                        color: attrs[.foregroundColor] as? UIColor ?? style.rgba.uiColor,
                        bold: traits.contains(.traitBold), italic: traits.contains(.traitItalic),
                        underline: (attrs[.underlineStyle] as? Int ?? 0) != 0,
                        strike: (attrs[.strikethroughStyle] as? Int ?? 0) != 0,
                        highlight: extras?.highlight != nil, align: style.align, lineSpacing: style.lineSpacing,
                        style: style)
    }

    /// The look of the box being edited, else of the first selected text box, else the Text tool's.
    func currentTextLook() -> TextLook {
        if let e = editing {
            let tv = e.textView
            let attrs = tv.selectedRange.length > 0 ? tv.textStorage.attributes(at: tv.selectedRange.location, effectiveRange: nil)
                : tv.typingAttributes
            return look(of: attrs, scale: e.scale, style: e.style)
        }
        if let t = selectedTexts().first {
            let a = TextAttributes.attributed(t, scale: 1)
            let attrs = a.length > 0 ? a.attributes(at: 0, effectiveRange: nil) : TextAttributes.typing(t.style, scale: 1)
            return look(of: attrs, scale: 1, style: t.style)
        }
        return defaultsLook()
    }

    func defaultsLook() -> TextLook {
        let d = textDefaults
        return TextLook(size: d.style.size, family: d.style.font, color: d.style.rgba.uiColor, bold: d.bold, italic: d.italic,
                        underline: d.underline, strike: d.strike, align: d.style.align, lineSpacing: d.style.lineSpacing,
                        style: d.style)
    }

    func selectedTexts() -> [TextObject] {
        selectedItems().compactMap { if case .text(let t) = $0 { t } else { nil } }
    }

    /// Applies a format change. `attrs` edits an attributed string over a range at a scale; `style`
    /// edits the box style when the change covers the whole box; `defaults` edits the Text tool's
    /// flags. With `toDefaults` (the sub-bar) it changes the Text tool, and the box being edited too.
    func formatText(_ actionName: String, toDefaults: Bool = false,
                    style: (inout TextStyle) -> Void = { _ in },
                    defaults: (inout TextToolDefaults) -> Void = { _ in },
                    attrs: (NSMutableAttributedString, NSRange, CGFloat) -> Void) {
        if toDefaults || (editing == nil && selectedTexts().isEmpty) {
            var d = textDefaults
            style(&d.style)
            defaults(&d)
            textDefaults = d
            updateSubBars()
            if editing == nil { return }
        }
        if let e = editing {
            let tv = e.textView
            let (r, whole) = formatRange(e)
            if r.length > 0 {
                tv.textStorage.beginEditing()
                attrs(tv.textStorage, r, e.scale)
                tv.textStorage.endEditing()
            }
            if whole {
                style(&e.style)
                applyBoxLook(e)
            }
            if whole || tv.selectedRange.length == 0 {
                let probe = NSMutableAttributedString(string: " ", attributes: tv.typingAttributes)
                attrs(probe, NSRange(location: 0, length: 1), e.scale)
                tv.typingAttributes = probe.attributes(at: 0, effectiveRange: nil)
            }
            textViewDidChange(tv)
            refreshStyleBar()
            return
        }
        guard let sel = selection, let session, let i = session.index(of: sel.pageID),
              var objects = session.pages[i].objects else { return }
        var changed: [PageItem] = []
        for var t in selectedTexts() {
            let a = NSMutableAttributedString(attributedString: TextAttributes.attributed(t, scale: 1))
            var st = t.style
            style(&st)
            if a.length > 0 { attrs(a, NSRange(location: 0, length: a.length), 1) }
            t.style = st
            t.runs = TextRuns.runs(from: TextAttributes.spans(of: a, scale: 1, style: st), style: st)
            t.paragraphs = TextAttributes.paragraphs(of: a)
            t.header.frame.h = Double(fittedHeight(t, width: CGFloat(t.header.frame.w)))
            t.header.modifiedAt = .nibNow()
            changed.append(.text(t))
        }
        guard !changed.isEmpty else { return }
        PageObjectEditing.replace(changed, in: &objects)
        guard commit(sel.pageID, ink: nil, objects: objects, actionName: actionName),
              let j = session.index(of: sel.pageID) else { return clearSelection() }
        var s = sel
        s.bounds = selectionBounds(strokes: [], objectIDs: s.objectIDs, page: session.pages[j])
        selection = s
        showSelection()
        refreshStyleBar()
    }

    /// Rewrites the fonts over a range.
    static func editFonts(_ a: NSMutableAttributedString, _ r: NSRange, style: TextStyle,
                          _ change: (UIFont, String) -> (UIFont, String)) {
        a.enumerateAttributes(in: r) { attrs, sub, _ in
            guard let f = attrs[.font] as? UIFont else { return }
            let family = attrs[TextAttributes.familyKey] as? String ?? style.font
            let (font, newFamily) = change(f, family)
            a.addAttribute(.font, value: font, range: sub)
            a.addAttribute(TextAttributes.familyKey, value: newFamily, range: sub)
        }
    }

    func setTextSize(_ size: Double, toDefaults: Bool = false) {
        let size = min(max(size, TextToolDefaults.sizeRange.lowerBound), TextToolDefaults.sizeRange.upperBound)
        let base = currentTextLook().style
        formatText("Font Size", toDefaults: toDefaults, style: { $0.size = size }) { a, r, scale in
            Self.editFonts(a, r, style: base) { f, fam in (f.withSize(CGFloat(size) * scale), fam) }
        }
    }

    func setTextFamily(_ family: String, toDefaults: Bool = false) {
        let base = currentTextLook().style
        formatText("Font", toDefaults: toDefaults, style: { $0.font = family }) { a, r, _ in
            Self.editFonts(a, r, style: base) { f, _ in
                let t = f.fontDescriptor.symbolicTraits
                return (TextAttributes.font(family: family, size: f.pointSize, bold: t.contains(.traitBold),
                                            italic: t.contains(.traitItalic)), family)
            }
        }
    }

    enum TextTrait { case bold, italic, underline, strike, highlight }

    func toggleTextTrait(_ trait: TextTrait, toDefaults: Bool = false) {
        let now = toDefaults ? defaultsLook() : currentTextLook()
        let base = now.style
        let on: Bool = switch trait {
        case .bold: !now.bold
        case .italic: !now.italic
        case .underline: !now.underline
        case .strike: !now.strike
        case .highlight: !now.highlight
        }
        let name: String = switch trait {
        case .bold: "Bold"
        case .italic: "Italic"
        case .underline: "Underline"
        case .strike: "Strikethrough"
        case .highlight: "Highlight"
        }
        formatText(name, toDefaults: toDefaults, defaults: { d in
            switch trait {
            case .bold: d.bold = on
            case .italic: d.italic = on
            case .underline: d.underline = on
            case .strike: d.strike = on
            case .highlight: break
            }
        }) { a, r, _ in
            switch trait {
            case .bold, .italic:
                Self.editFonts(a, r, style: base) { f, fam in
                    let t = f.fontDescriptor.symbolicTraits
                    let bold = trait == .bold ? on : t.contains(.traitBold)
                    let italic = trait == .italic ? on : t.contains(.traitItalic)
                    return (TextAttributes.font(family: fam, size: f.pointSize, bold: bold, italic: italic), fam)
                }
            case .underline:
                if on { a.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r) }
                else { a.removeAttribute(.underlineStyle, range: r) }
            case .strike:
                if on { a.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r) }
                else { a.removeAttribute(.strikethroughStyle, range: r) }
            case .highlight:
                a.enumerateAttribute(TextAttributes.runExtrasKey, in: r) { value, sub, _ in
                    var extras = (value as? TextAttributes.Carried<TextAttributes.RunExtras>)?.value
                        ?? TextAttributes.RunExtras(highlight: nil, link: nil, extra: [:])
                    extras.highlight = on ? Self.textHighlight : nil
                    if extras.isEmpty { a.removeAttribute(TextAttributes.runExtrasKey, range: sub) }
                    else { a.addAttribute(TextAttributes.runExtrasKey, value: TextAttributes.Carried(extras), range: sub) }
                }
                if on { a.addAttribute(.backgroundColor, value: Self.textHighlight.uiColor, range: r) }
                else { a.removeAttribute(.backgroundColor, range: r) }
            }
        }
    }

    func setTextColor(_ rgba: RGBA, toDefaults: Bool = false) {
        formatText("Color", toDefaults: toDefaults, style: { $0.rgba = rgba }) { a, r, _ in
            a.addAttribute(.foregroundColor, value: rgba.uiColor, range: r)
        }
    }

    func setTextAlign(_ align: TextAlign, toDefaults: Bool = false) {
        let spacing = (toDefaults ? defaultsLook() : currentTextLook()).lineSpacing
        formatText("Alignment", toDefaults: toDefaults, style: { $0.align = align }) { a, _, _ in
            // The box's alignment applies to every paragraph: drop stored per-paragraph overrides.
            let all = NSRange(location: 0, length: a.length)
            a.addAttribute(.paragraphStyle, value: TextAttributes.paragraph(align, lineSpacing: spacing), range: all)
            a.enumerateAttribute(TextAttributes.paragraphKey, in: all) { value, range, _ in
                guard var look = (value as? TextAttributes.Carried<ParagraphRun>)?.value, look.align != nil else { return }
                look.align = nil
                a.addAttribute(TextAttributes.paragraphKey, value: TextAttributes.Carried(look), range: range)
            }
        }
    }

    /// The alignment button cycles Left, Centre, Right.
    func cycleAlignment(toDefaults: Bool = false) {
        let next: TextAlign = switch (toDefaults ? defaultsLook() : currentTextLook()).align {
        case .left: .center
        case .center: .right
        default: .left
        }
        setTextAlign(next, toDefaults: toDefaults)
    }

    func setLineSpacing(_ spacing: LineSpacing, toDefaults: Bool = false) {
        let align = (toDefaults ? defaultsLook() : currentTextLook()).align
        formatText("Line Height", toDefaults: toDefaults, style: { $0.lineSpacing = spacing }) { a, _, _ in
            a.addAttribute(.paragraphStyle, value: TextAttributes.paragraph(align, lineSpacing: spacing),
                           range: NSRange(location: 0, length: a.length))
        }
    }

    func setBoxStyle(toDefaults: Bool = false, _ change: (inout TextStyle) -> Void) {
        formatText("Text Box Style", toDefaults: toDefaults, style: change) { _, _, _ in }
    }

    /// Undo and redo while a text box is being edited go to its typing undo.
    func handleUndo(redo: Bool) -> Bool {
        guard let e = editing, let um = e.textView.undoManager else { return false }
        if redo ? um.canRedo : um.canUndo {
            redo ? um.redo() : um.undo()
        }
        return true
    }

    // MARK: Bars

    /// The format bar over a box being edited: colour, size, font, style, alignment, list, divider,
    /// highlighter, more.
    func updateFormatBar() {
        guard editing != nil else { return }
        formatBar.setItems(textItems(currentTextLook(), selected: false))
        positionFormatBar()
        updateHighlightCoach()
    }

    func sizeTitle(_ size: Double) -> String {
        size == size.rounded() ? "\(Int(size))" : String(format: "%.1f", size)
    }

    static func alignSymbol(_ a: TextAlign) -> String {
        switch a {
        case .center: "text.aligncenter"
        case .right: "text.alignright"
        case .justified: "text.justify"
        default: "text.alignleft"
        }
    }

    /// Full-Page Typing's bar: the paragraph style (`H1`), divider, colour, Text Style, alignment,
    /// list, More.
    func fullPageItems(_ look: TextLook) -> [ObjectBar.Item] {
        let current = currentFullPageStyle()
        return [
            .titleMenu(id: "text.paragraphStyle", title: current.title, label: "Paragraph Style") { [weak self] in
                ParagraphPresets.fullPage.map { p in
                    UIAction(title: p.title, state: p.id == current.id ? .on : .off) { [weak self] _ in self?.applyPreset(p) }
                }
            },
            .divider,
            .color(id: "text.color", label: "Text Color", color: look.color, wheel: false) { [weak self] v in
                self?.pickColor(.text, from: v)
            },
            .button(id: "text.style", symbol: ObjectBar.textStyleGlyph, label: "Text Style",
                    style: secondBar == .style ? .selected : .normal) { [weak self] in self?.toggleStyleBar() },
            .button(id: "text.align", symbol: Self.alignSymbol(look.align), label: "Text Alignment") { [weak self] in
                self?.cycleAlignment()
            },
            .button(id: "text.list", symbol: "list.bullet", label: "List",
                    style: secondBar == .list ? .selected : .normal) { [weak self] in self?.toggleListBar() },
            .menu(id: "text.more", symbol: "ellipsis.circle", label: "More") { [weak self] in self?.textMoreMenu() ?? [] },
        ]
    }

    /// The full-page style of the paragraph at the cursor.
    func currentFullPageStyle() -> ParagraphPresets.Preset {
        guard let e = editing else { return ParagraphPresets.fullPage[0] }
        let t = edited(e, e.textView.attributedText ?? NSAttributedString())
        let cursor = e.textView.selectedRange.location
        let preset = TextParagraphs.looks(t.paragraphs, text: t.text)
            .first { $0.range.contains(cursor) || $0.range.upperBound == cursor }?.look?.preset
        let look = currentTextLook()
        return ParagraphPresets.fullPageStyle(preset: preset, size: look.size, bold: look.bold)
    }

    /// The second capsule over a text bar (Text Style, list), or none.
    var secondBar: SecondBar? { styleBar.isHidden ? nil : secondBarKind }

    /// The text bar's items: while editing or for a selected box.
    func textItems(_ look: TextLook, selected: Bool) -> [ObjectBar.Item] {
        if !selected, editing?.object.isFullPage == true { return fullPageItems(look) }
        let bar = selected ? actionBar : formatBar
        let locked = selected && selection.map(isSelectionLocked) == true
        var items: [ObjectBar.Item] = !selected && editing?.object.isSticky == true ? stickyTypingLead() : []
        items += [
            .color(id: "text.color", label: "Text Color", color: look.color, wheel: false) { [weak self] v in
                self?.pickColor(.text, from: v)
            },
            .pill(id: "text.size", title: sizeTitle(look.size), label: "Font Size") { [weak self] v in
                self?.showFontSize(from: v, toDefaults: false)
            },
            .button(id: "text.font", symbol: "textformat", label: "Font") { [weak self, weak bar] in
                guard let self, let v = bar?.button("text.font") else { return }
                showFontFamily(from: v, toDefaults: false)
            },
            .button(id: "text.style", symbol: ObjectBar.textStyleGlyph, label: "Text Style",
                    style: secondBar == .style ? .selected : .normal) { [weak self] in self?.toggleStyleBar() },
            .button(id: "text.align", symbol: Self.alignSymbol(look.align), label: "Text Alignment") { [weak self] in
                self?.cycleAlignment()
            },
            // The list button opens a two-button capsule (Bulleted, Numbered) over the bar.
            .button(id: "text.list", symbol: "list.bullet", label: "List",
                    style: secondBar == .list ? .selected : .normal) { [weak self] in self?.toggleListBar() },
            .divider,
        ]
        if locked {
            return lockedItems(colorItem: nil, look: Array(items.dropLast()))
        }
        if selected {
            items += [
                .button(id: "text.boxStyle", symbol: "square.slash", label: "Text Box Style") { [weak self] in
                    guard let self, let v = actionBar.button("text.boxStyle") else { return }
                    showBoxStyle(from: v, toDefaults: false)
                },
                .divider,
                .button(id: "selection.cut", symbol: "scissors", label: "Cut") { [weak self] in self?.cut() },
                .button(id: "selection.duplicate", symbol: "duplicate", label: "Duplicate") { [weak self] in self?.duplicate() },
                .button(id: "selection.delete", symbol: "trash", label: "Delete", style: .destructive) { [weak self] in self?.deleteSelection() },
                .menu(id: "selection.more", symbol: "ellipsis.circle", label: "More") { [weak self] in self?.textMoreMenu() ?? [] },
            ]
        } else {
            items += [
                .button(id: "text.highlight", symbol: "highlighter", label: "Highlight",
                        style: look.highlight ? .selected : .normal) { [weak self] in self?.toggleTextTrait(.highlight) },
                .menu(id: "text.more", symbol: "ellipsis.circle", label: "More") { [weak self] in self?.textMoreMenu() ?? [] },
            ]
        }
        return items
    }

    /// Text Style's second bar: Bold, Italic, Underline, Strikethrough, Highlighter.
    func toggleStyleBar() { toggleSecondBar(.style) }

    /// The list capsule: Bulleted, Numbered, over the list button.
    func toggleListBar() { toggleSecondBar(.list) }

    func toggleSecondBar(_ kind: SecondBar) {
        if secondBar == kind {
            styleBar.isHidden = true
        } else {
            secondBarKind = kind
            styleBar.isHidden = false
        }
        if editing != nil { updateFormatBar() } else { updateActionBar(); positionActionBar() }
        refreshStyleBar()
    }

    func refreshStyleBar() {
        guard !styleBar.isHidden else { return }
        let look = currentTextLook()
        func b(_ id: String, _ symbol: String, _ label: String, _ on: Bool, _ trait: TextTrait) -> ObjectBar.Item {
            .button(id: id, symbol: symbol, label: label, style: on ? .selected : .normal) { [weak self] in
                self?.toggleTextTrait(trait)
                self?.refreshStyleBar()
            }
        }
        switch secondBarKind {
        case .style:
            styleBar.setItems([
                b("text.bold", "bold", "Bold", look.bold, .bold),
                b("text.italic", "italic", "Italic", look.italic, .italic),
                b("text.underline", "underline", "Underline", look.underline, .underline),
                b("text.strike", "strikethrough", "Strikethrough", look.strike, .strike),
                b("text.highlightStyle", "highlighter", "Highlight", look.highlight, .highlight),
            ])
        case .list:
            let current = currentListKind()
            func l(_ id: String, _ symbol: String, _ label: String, _ kind: ListStyle) -> ObjectBar.Item {
                .button(id: id, symbol: symbol, label: label, style: current == kind ? .selected : .normal) { [weak self] in
                    guard let self else { return }
                    applyList(kind, on: currentListKind() != kind)
                    refreshStyleBar()
                }
            }
            styleBar.setItems([
                l("text.list.bullet", "list.bullet", "Bulleted", .bullet),
                l("text.list.number", "list.number", "Numbered", .number),
            ])
        }
        positionStyleBar(over: editing != nil ? formatBar : actionBar)
    }

    func positionStyleBar(over bar: ObjectBar) {
        let anchorID = secondBarKind == .style ? "text.style" : "text.list"
        guard !styleBar.isHidden else { return bar.dim(except: [], false) }
        guard !bar.isHidden, let anchor = bar.button(anchorID) else { styleBar.isHidden = true; bar.dim(except: [], false); return }
        // The bar may have just been rebuilt: lay it out before measuring where its button is.
        bar.layoutIfNeeded()
        let size = styleBar.fittedSize(in: hostView)
        let cx = anchor.convert(CGPoint(x: anchor.bounds.midX, y: 0), to: hostView).x
        let x = min(max(cx - size.width / 2, 12), hostView.bounds.maxX - size.width - 12)
        // The capsule sits directly over the bar, 6 pt clear of its top edge so both read.
        styleBar.frame = CGRect(x: x, y: bar.frame.minY - size.height - 6, width: size.width, height: size.height)
        hostView.bringSubviewToFront(styleBar)
        // The bar's clipboard buttons dim while the capsule is open.
        bar.dim(except: Set(bar.buttons.keys.filter { !$0.hasPrefix("selection.") || $0 == "selection.lock" }), true)
    }

    /// Text more menu: Cut, Front, Back; Copy, Duplicate, Paste, Paste and Match Style; Writing
    /// Tools (while typing); Format, Align and Spacing, Highlight, Edit Text. Lock Textbox and Link
    /// are in it as well.
    func textMoreMenu() -> [UIMenuElement] {
        let look = currentTextLook()
        func traitAction(_ title: String, _ symbol: String, _ on: Bool, _ t: TextTrait) -> UIAction {
            UIAction(title: title, image: NibIcon.image(symbol), state: on ? .on : .off) { [weak self] _ in
                self?.toggleTextTrait(t)
            }
        }
        let format = UIMenu(title: "Format", image: NibIcon.image("textformat"), children: [
            traitAction("Bold", "bold", look.bold, .bold),
            traitAction("Italic", "italic", look.italic, .italic),
            traitAction("Underline", "underline", look.underline, .underline),
            traitAction("Strikethrough", "strikethrough", look.strike, .strike),
        ])
        let aligns: [(String, TextAlign)] = [("Left", .left), ("Center", .center), ("Right", .right), ("Justified", .justified)]
        let alignSpacing = UIMenu(title: "Align and Spacing", image: NibIcon.image("text.alignleft"), children: [
            UIMenu(options: .displayInline, children: aligns.map { title, a in
                UIAction(title: title, image: NibIcon.image(Self.alignSymbol(a)), state: look.align == a ? .on : .off) { [weak self] _ in
                    self?.setTextAlign(a)
                }
            }),
            UIMenu(title: "Line Spacing", options: .displayInline, children: Self.lineSpacings.map { title, s in
                UIAction(title: title, state: look.lineSpacing == s ? .on : .off) { [weak self] _ in self?.setLineSpacing(s) }
            }),
        ])
        // The box menu has no Paragraph Style (only Full-Page Typing's bar has
        // H1, H2, Body); Edit Text closes the group.
        var edit: [UIMenuElement] = [format, alignSpacing,
                                     traitAction("Highlight", "highlighter", look.highlight, .highlight),
                                     UIAction(title: "Link", image: NibIcon.image("link")) { [weak self] _ in
                                         self?.askForLink(applyToShape: false)
                                     }]
        if editing == nil {
            edit.append(UIAction(title: "Edit Text", image: NibIcon.image("character.cursor.ibeam")) { [weak self] _ in
                self?.editSelectedText()
            })
        }
        // A Lasso tap selects a linked box; opening the link is an explicit choice.
        if editing == nil, let link = currentLink() {
            edit.insert(UIAction(title: "Open Link", image: NibIcon.image("arrow.up.forward.square")) { [weak self] _ in
                self?.open(link)
            }, at: 0)
        }
        var out: [UIMenuElement] = []
        if selection != nil { out.append(topRow()) }
        out += editingRows(lock: selection != nil && editing == nil ? lockAction("Lock Textbox") : nil)
        // Writing Tools (Apple's, on the device) for the box being typed in or the selected box.
        out.append(UIMenu(options: .displayInline, children: [
            UIAction(title: "Writing Tools", image: NibIcon.image("apple.writing.tools")) { [weak self] _ in
                guard let self else { return }
                if editing == nil { editSelectedText() }
                guard let tv = editing?.textView else { return }
                if tv.selectedRange.length == 0 { tv.selectedRange = NSRange(location: 0, length: tv.textStorage.length) }
                tv.showWritingTools(tv)
            },
        ] + (selection != nil ? imagePlaygroundRow() : [])))
        out.append(UIMenu(options: .displayInline, children: edit))
        return out
    }

    static let lineSpacings: [(String, LineSpacing)] = [("Single", .auto), ("1.15", .multiple(1.15)),
                                                        ("1.5", .multiple(1.5)), ("Double", .multiple(2))]

    /// Edit Text: the selected text box or sticky note opens for typing.
    func editSelectedText() {
        guard let sel = selection, let t = selectedTexts().first ?? selectedNotes().first else { return }
        clearSelection()
        beginEditing(t, pageID: sel.pageID, isNew: false)
    }

    // MARK: Popovers

    func showFontSize(from anchor: UIView, toDefaults: Bool) {
        let vc = FontSizePopover(size: toDefaults ? textDefaults.style.size : currentTextLook().size) { [weak self] size in
            self?.setTextSize(size, toDefaults: toDefaults)
        }
        barPopover(vc, from: anchor)
    }

    func showFontFamily(from anchor: UIView, toDefaults: Bool) {
        let current = toDefaults ? textDefaults.style.font : currentTextLook().family
        let vc = FontFamilyPopover(family: current) { [weak self] family in
            self?.setTextFamily(family, toDefaults: toDefaults)
        } more: { [weak self] in
            self?.showFontPicker(toDefaults: toDefaults)
        }
        // It opens over or under the bar with the arrow on the Aa
        // button; any direction let it open beside the button, over the bar. It opens on the
        // side away from the box (`placeBarPopover`).
        barPopover(vc, from: anchor)
    }

    func showFontPicker(toDefaults: Bool) {
        let config = UIFontPickerViewController.Configuration()
        config.includeFaces = false
        let picker = UIFontPickerViewController(configuration: config)
        fontPickerToDefaults = toDefaults
        picker.delegate = self
        host.present(picker)
    }

    func showBoxStyle(from anchor: UIView, toDefaults: Bool) {
        let style = toDefaults ? textDefaults.style : currentTextLook().style
        let vc = TextBoxStylePopover(style: style) { [weak self] change in
            self?.setBoxStyle(toDefaults: toDefaults, change)
        }
        barPopover(vc, from: anchor)
    }

    // MARK: Text tool sub-bar

    func textSubBarItems() -> [ObjectSubBar.Item] {
        let d = textDefaults
        return [
            .color(id: "textTool.color", label: "Color", color: d.style.rgba.uiColor) { [weak self] v in
                self?.pickColor(.textDefault, from: v)
            },
            .value(id: "textTool.size", title: sizeTitle(d.style.size), label: "Font Size", width: 50, font: nil) { [weak self] v in
                self?.showFontSize(from: v, toDefaults: true)
            },
            .value(id: "textTool.font", title: FontFamilyPopover.title(of: d.style.font), label: "Font Family", width: 86,
                   font: TextAttributes.font(family: d.style.font, size: 13, bold: false, italic: false)) { [weak self] v in
                self?.showFontFamily(from: v, toDefaults: true)
            },
            .menuTile(id: "textTool.style", symbol: ObjectBar.textStyleGlyph, label: "Text Style") { [weak self] in
                guard let self else { return [] }
                let d = textDefaults
                func t(_ title: String, _ symbol: String, _ on: Bool, _ trait: TextTrait) -> UIAction {
                    UIAction(title: title, image: NibIcon.image(symbol), state: on ? .on : .off) { [weak self] _ in
                        self?.toggleTextTrait(trait, toDefaults: true)
                    }
                }
                return [UIMenu(options: .displayInline, preferredElementSize: .small, children: [
                    t("Bold", "bold", d.bold, .bold), t("Italic", "italic", d.italic, .italic),
                    t("Underline", "underline", d.underline, .underline), t("Strikethrough", "strikethrough", d.strike, .strike),
                ])]
            },
            .tile(id: "textTool.align", symbol: Self.alignSymbol(d.style.align), label: "Text Alignment", selected: false) { [weak self] _ in
                self?.cycleAlignment(toDefaults: true)
            },
            .menuTile(id: "textTool.lineHeight", symbol: "arrow.up.and.down.text.horizontal", label: "Line Height") { [weak self] in
                guard let self else { return [] }
                return Self.lineSpacings.map { title, s in
                    UIAction(title: title, state: self.textDefaults.style.lineSpacing == s ? .on : .off) { [weak self] _ in
                        self?.setLineSpacing(s, toDefaults: true)
                    }
                }
            },
            .divider,
            .tile(id: "textTool.boxStyle", symbol: "square.slash", label: "Text Box Style", selected: false) { [weak self] v in
                self?.showBoxStyle(from: v, toDefaults: true)
            },
            .tile(id: "textTool.saveDefault", symbol: "heart.text.square", label: "Save text options as default", selected: false) { [weak self] _ in
                self?.textDefaults.save(key: TextToolDefaults.appKey)
            },
            // The label stays "Pin Text Tool"; the tint shows it is on.
            .labeled(id: "textTool.pin", symbol: "pin", title: "Pin Text Tool",
                     selected: d.pinned) { [weak self] _ in
                guard let self else { return }
                textDefaults.pinned.toggle()
                // Pinning is remembered at once; the other options only with Save as default.
                var saved = TextToolDefaults.load(key: TextToolDefaults.appKey)
                saved.pinned = textDefaults.pinned
                saved.save(key: TextToolDefaults.appKey)
                updateSubBars()
            },
        ]
    }

    /// Shows the sub-bar of the current object tool (Text, Shapes) where the pen options sit.
    func updateSubBars() {
        // The Text tool's sub-bar shows while the tool waits
        // for a tap. An unpinned tool hands over to the Lasso once a box is placed, so a box being
        // typed in has only its floating bar; a pinned tool keeps its sub-bar (and the box its bar).
        let showText = mode == .text && !isBlocked
        let showShape = (mode == .shape || shapeSelectionShowsTools) && !isBlocked
        let showSticky = mode == .sticky && !isBlocked
        let wasShown = [textSubBar, shapeSubBar, stickySubBar].map { !$0.isHidden }
        textSubBar.isHidden = !showText
        shapeSubBar.isHidden = !showShape
        stickySubBar.isHidden = !showSticky
        // The host lays out again when a sub-bar comes or goes, so the Time Keeper pill picks
        // its row against the bar now showing (it covered the Text sub-bar's end on a portrait board).
        if wasShown != [showText, showShape, showSticky] { hostView.setNeedsLayout() }
        if showText { textSubBar.setItems(textSubBarItems()) }
        if showShape { shapeSubBar.setItems(shapeSubBarItems()) }
        if showSticky { stickySubBar.setItems(stickySubBarItems()) }
        for bar in [textSubBar, shapeSubBar, stickySubBar] where !bar.isHidden { hostView.bringSubviewToFront(bar) }
        if editing != nil { positionFormatBar() }
        showTextCoach(showText && editing == nil)
        updateHighlightCoach()
    }
}

extension ObjectsController: UIFontPickerViewControllerDelegate {
    func fontPickerViewControllerDidPickFont(_ viewController: UIFontPickerViewController) {
        viewController.dismiss(animated: true)
        guard let family = viewController.selectedFontDescriptor?.object(forKey: .family) as? String else { return }
        setTextFamily(family, toDefaults: fontPickerToDefaults)
    }
}
