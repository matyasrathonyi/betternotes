import UIKit
import NibFormat
import NibEditing

/// Text extras: lists, paragraph styles, links and
/// Full-Page Typing. List work goes through `TextLists` (host tested):
/// the box being edited is read back into a `TextObject`, changed, and shown again.
extension ObjectsController {
    // MARK: Lists

    /// The list pill opens Bulleted and Numbered.
    func listMenu() -> [UIMenuElement] {
        let current = currentListKind()
        func item(_ title: String, _ symbol: String, _ kind: ListStyle) -> UIAction {
            UIAction(title: title, image: NibIcon.image(symbol), state: current == kind ? .on : .off) { [weak self] _ in
                self?.applyList(kind, on: current != kind)
            }
        }
        return [UIMenu(options: .displayInline, preferredElementSize: .small, children: [
            item("Bulleted", "list.bullet", .bullet),
            item("Numbered", "list.number", .number),
        ])]
    }

    /// The list kind of the paragraph at the cursor (editing) or of the first selected box.
    func currentListKind() -> ListStyle? {
        if let e = editing {
            let t = edited(e, e.textView.attributedText ?? NSAttributedString())
            let cursor = e.textView.selectedRange.location
            return TextParagraphs.looks(t.paragraphs, text: t.text).first { $0.range.contains(cursor) || $0.range.upperBound == cursor }?.look?.list
        }
        return selectedTexts().first?.paragraphs.first?.list
    }

    /// Turns the paragraphs of the selection (editing) or of the selected boxes into a list, or back.
    func applyList(_ kind: ListStyle, on: Bool) {
        if let e = editing {
            rewriteEditing(e) { t, sel in
                // Only the paragraphs the selection touches.
                let looks = TextParagraphs.looks(t.paragraphs, text: t.text)
                let touched = looks.filter { r in
                    r.range.overlaps(sel.location..<max(sel.location + sel.length, sel.location + 1)) || r.range.upperBound == sel.location
                }
                guard let first = touched.first?.range.lowerBound, let last = touched.last?.range.upperBound else { return (t, sel) }
                var part = TextLists.replacing(t, location: last, length: t.text.utf16.count - last, with: "")
                part = TextLists.replacing(part, location: 0, length: first, with: "")
                let changed = TextLists.toggledList(part, kind, on: on)
                // Put the changed paragraphs back between the untouched ones.
                let head = TextLists.replacing(t, location: first, length: t.text.utf16.count - first, with: "")
                let tail = TextLists.replacing(t, location: 0, length: last, with: "")
                let joined = Self.join([head, changed, tail], style: t.style, header: t.header)
                let delta = changed.text.utf16.count - (last - first)
                return (joined, NSRange(location: min(joined.text.utf16.count, sel.location + max(0, delta)), length: 0))
            }
            return
        }
        guard let sel = selection, let session, let i = session.index(of: sel.pageID), var o = session.pages[i].objects else { return }
        var changed: [PageItem] = []
        for t in selectedTexts() {
            var n = TextLists.toggledList(t, kind, on: on)
            n.header.frame.h = Double(fittedHeight(n, width: CGFloat(n.header.frame.w)))
            n.header.modifiedAt = .nibNow()
            if n != t { changed.append(.text(n)) }
        }
        guard !changed.isEmpty else { return }
        PageObjectEditing.replace(changed, in: &o)
        guard commit(sel.pageID, ink: nil, objects: o, actionName: "List") else { return clearSelection() }
        showSelection()
    }

    /// Text objects one after another (each keeps its runs and paragraph looks).
    static func join(_ parts: [TextObject], style: TextStyle, header: ObjectHeader) -> TextObject {
        var out = TextObject(header: header, text: "", style: style)
        for p in parts where !p.text.isEmpty {
            let at = out.text.utf16.count
            out.text += p.text
            out.runs += p.runs.map { r in var r = r; r.start += at; return r }
            out.paragraphs += p.paragraphs.map { r in var r = r; r.start += at; return r }
        }
        out.runs = TextRuns.merged(out.runs)
        return out
    }

    /// Reads the box being edited back, changes it, and shows the result with the new cursor.
    func rewriteEditing(_ e: TextEdit, _ change: (TextObject, NSRange) -> (TextObject, NSRange)) {
        let tv = e.textView
        let before = edited(e, tv.attributedText ?? NSAttributedString())
        let (after, cursor) = change(before, tv.selectedRange)
        guard after.text != before.text || after.paragraphs != before.paragraphs || after.runs != before.runs else { return }
        let typing = tv.typingAttributes
        tv.attributedText = TextAttributes.attributed(after, scale: e.scale)
        let n = tv.textStorage.length
        tv.selectedRange = NSRange(location: min(cursor.location, n), length: min(cursor.length, max(0, n - cursor.location)))
        tv.typingAttributes = typing
        textViewDidChange(tv)
    }

    /// Return in a list item continues the list (an empty item ends it); `- `, `* `, `1. ` start one;
    /// deleting into a marker removes the item's marker.
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard let e = editing, e.textView === textView else { return true }
        let current = edited(e, textView.attributedText ?? NSAttributedString())
        let looks = TextParagraphs.looks(current.paragraphs, text: current.text)
        let units = Array(current.text.utf16)
        func paragraph(at k: Int) -> (range: Range<Int>, look: ParagraphRun?)? {
            looks.first { $0.range.contains(k) } ?? looks.last.flatMap { $0.range.upperBound == k && !(units.last.map(Self.isBreak) ?? false) ? $0 : nil }
        }
        func content(_ r: Range<Int>) -> String {
            var end = r.upperBound
            if end > r.lowerBound, Self.isBreak(units[end - 1]) { end -= 1 }
            return String(decoding: units[r.lowerBound..<end], as: UTF16.self)
        }
        if text == "\n", range.length == 0, let p = paragraph(at: range.location), let look = p.look, let list = look.list {
            let para = content(p.range)
            let prefix = TextLists.prefixLength(para, list: list)
            if para.utf16.count <= prefix {
                // An empty item ends the list.
                rewriteEditing(e) { t, _ in
                    var n = TextLists.replacing(t, location: p.range.lowerBound, length: prefix, with: "")
                    var plain = look
                    plain.list = nil
                    plain.checked = nil
                    plain.indent = nil
                    n.paragraphs = TextLists.setLook(plain, atParagraphStarting: p.range.lowerBound, in: n)
                    return (n, NSRange(location: p.range.lowerBound, length: 0))
                }
                return false
            }
            rewriteEditing(e) { t, _ in
                let marker = TextLists.prefix(list, number: 1, indent: look.indent ?? 0)
                var n = TextLists.replacing(t, location: range.location, length: 0, with: "\n" + marker)
                var next = look
                next.checked = list == .check ? false : nil
                n.paragraphs = TextLists.setLook(next, atParagraphStarting: range.location + 1, in: n)
                let fixed = TextLists.fixups(text: n.text, looks: TextParagraphs.looks(n.paragraphs, text: n.text))
                for f in fixed { n = TextLists.replacing(n, location: f.location, length: f.length, with: f.replacement) }
                // The cursor goes after the new item's marker.
                let start = range.location + 1
                let newPara = TextParagraphs.ranges(of: n.text).first { $0.lowerBound == start }
                let len = newPara.map { TextLists.prefixLength(String(decoding: Array(n.text.utf16)[$0], as: UTF16.self), list: list) } ?? marker.utf16.count
                return (n, NSRange(location: start + len, length: 0))
            }
            return false
        }
        if text == " ", range.length == 0, let p = paragraph(at: max(0, range.location - (range.location > 0 && range.location == units.count ? 1 : 0))) ?? paragraph(at: range.location),
           p.look?.list == nil, range.location >= p.range.lowerBound {
            let typed = String(decoding: units[p.range.lowerBound..<range.location], as: UTF16.self) + " "
            if let auto = TextLists.autoList(typed) {
                rewriteEditing(e) { t, _ in
                    let marker = TextLists.prefix(auto.list, number: 1, indent: auto.indent)
                    var n = TextLists.replacing(t, location: p.range.lowerBound, length: auto.length - 1, with: marker)
                    var look = p.look ?? ParagraphRun(start: 0, length: 0)
                    look.list = auto.list
                    look.indent = auto.indent > 0 ? auto.indent : nil
                    n.paragraphs = TextLists.setLook(look, atParagraphStarting: p.range.lowerBound, in: n)
                    return (n, NSRange(location: p.range.lowerBound + marker.utf16.count, length: 0))
                }
                return false
            }
        }
        if text.isEmpty, range.length > 0, let p = paragraph(at: range.location), let look = p.look, let list = look.list {
            let prefix = TextLists.prefixLength(content(p.range), list: list)
            if range.location >= p.range.lowerBound, range.location < p.range.lowerBound + prefix {
                // Backspace into the marker: the paragraph stops being a list item.
                rewriteEditing(e) { t, _ in
                    var n = TextLists.replacing(t, location: p.range.lowerBound, length: prefix, with: "")
                    var plain = look
                    plain.list = nil
                    plain.indent = nil
                    plain.checked = nil
                    n.paragraphs = TextLists.setLook(plain, atParagraphStarting: p.range.lowerBound, in: n)
                    let fixed = TextLists.fixups(text: n.text, looks: TextParagraphs.looks(n.paragraphs, text: n.text))
                    for f in fixed { n = TextLists.replacing(n, location: f.location, length: f.length, with: f.replacement) }
                    return (n, NSRange(location: p.range.lowerBound, length: 0))
                }
                return false
            }
        }
        return true
    }

    static func isBreak(_ u: UInt16) -> Bool { u == 0x0A || u == 0x0D || u == 0x2028 || u == 0x2029 }

    /// After an edit that joined or split list paragraphs, the numbers count again.
    func renumberLists() {
        guard let e = editing else { return }
        let t = edited(e, e.textView.attributedText ?? NSAttributedString())
        guard t.paragraphs.contains(where: { $0.list == .number }) else { return }
        let fixes = TextLists.fixups(text: t.text, looks: TextParagraphs.looks(t.paragraphs, text: t.text))
        guard !fixes.isEmpty else { return }
        rewriteEditing(e) { t, sel in
            var n = t
            var cursor = sel.location
            for f in fixes {
                n = TextLists.replacing(n, location: f.location, length: f.length, with: f.replacement)
                if f.location < cursor { cursor += f.replacement.utf16.count - f.length }
            }
            return (n, NSRange(location: max(0, cursor), length: 0))
        }
    }

    /// Tab and Shift-Tab in a list item indent and outdent it. False when not in a list.
    func indentList(outdent: Bool) -> Bool {
        guard let e = editing else { return false }
        let t = edited(e, e.textView.attributedText ?? NSAttributedString())
        let cursor = e.textView.selectedRange.location
        guard let p = TextParagraphs.looks(t.paragraphs, text: t.text).first(where: { $0.range.contains(cursor) || $0.range.upperBound == cursor }),
              var look = p.look, look.list != nil else { return false }
        let level = look.indent ?? 0
        let next = outdent ? max(0, level - 1) : min(TextLists.maxIndent, level + 1)
        guard next != level else { return true }
        rewriteEditing(e) { t, sel in
            var n = outdent ? TextLists.replacing(t, location: p.range.lowerBound, length: 1, with: "")
                : TextLists.replacing(t, location: p.range.lowerBound, length: 0, with: "\t")
            look.indent = next > 0 ? next : nil
            n.paragraphs = TextLists.setLook(look, atParagraphStarting: p.range.lowerBound, in: n)
            let fixed = TextLists.fixups(text: n.text, looks: TextParagraphs.looks(n.paragraphs, text: n.text))
            for f in fixed { n = TextLists.replacing(n, location: f.location, length: f.length, with: f.replacement) }
            return (n, NSRange(location: max(0, sel.location + (outdent ? -1 : 1)), length: 0))
        }
        return true
    }

    // MARK: Paragraph styles

    func paragraphStyleMenu() -> UIMenu {
        UIMenu(title: "Paragraph Style", image: NibIcon.image("textformat.size"), children: ParagraphPresets.all.map { p in
            UIAction(title: p.title) { [weak self] _ in self?.applyPreset(p) }
        })
    }

    /// The paragraph style's size, weight and slant on the paragraphs being edited (or the whole box).
    func applyPreset(_ p: ParagraphPresets.Preset) {
        let base = currentTextLook().style
        formatText(p.title, style: { $0.size = p.size }) { a, r, scale in
            Self.editFonts(a, r, style: base) { f, fam in
                (TextAttributes.font(family: fam, size: CGFloat(p.size) * scale, bold: p.bold, italic: p.italic), fam)
            }
            a.enumerateAttribute(TextAttributes.paragraphKey, in: r) { value, sub, _ in
                var look = (value as? TextAttributes.Carried<ParagraphRun>)?.value ?? ParagraphRun(start: 0, length: 0)
                look.preset = p.id
                a.addAttribute(TextAttributes.paragraphKey, value: TextAttributes.Carried(look), range: sub)
            }
        }
    }

    // MARK: Links

    /// Link: a website, or a page of this notebook (First, Last, Next, Previous or a number).
    /// In `LinkPromptController`'s sheet, not an alert the keyboard crushed.
    func askForLink(applyToShape: Bool) {
        let pageIndex = currentPageIndex()
        let count = session?.pages.count ?? 0
        func pageLink(_ index: Int) -> TextLink? {
            guard let session, session.pages.indices.contains(index) else { return nil }
            return TextLink(kind: .page, pageId: session.pages[index].id)
        }
        let presets: [(String, Int)] = [("First Page", 0), ("Last Page", count - 1), ("Next Page", pageIndex + 1), ("Previous Page", pageIndex - 1)]
        let prompt = LinkPromptController(
            title: "Link", message: "Link the text to a website or to a page of this notebook.",
            pages: presets.filter { $0.1 >= 0 && $0.1 < count }.map { .init(title: $0.0, index: $0.1) },
            showsRemove: currentLink() != nil,
            onText: { [weak self] text in
                if let n = Int(text) { self?.setLink(pageLink(n - 1), toShape: applyToShape); return }
                let url = text.contains("://") ? text : "https://" + text
                self?.setLink(TextLink(kind: .url, url: url), toShape: applyToShape)
            },
            onPage: { [weak self] index in self?.setLink(pageLink(index), toShape: applyToShape) },
            onRemove: { [weak self] in self?.setLink(nil, toShape: applyToShape) })
        host.present(prompt.wrapped())
    }

    func currentPageIndex() -> Int {
        if let id = editing?.pageID ?? selection?.pageID, let i = session?.index(of: id) { return i }
        return stack.currentIndex
    }

    func currentLink() -> TextLink? {
        if let e = editing {
            let tv = e.textView
            guard tv.textStorage.length > 0 else { return nil }
            let at = min(tv.selectedRange.location, tv.textStorage.length - 1)
            return (tv.textStorage.attribute(TextAttributes.runExtrasKey, at: at, effectiveRange: nil) as? TextAttributes.Carried<TextAttributes.RunExtras>)?.value.link
        }
        return selectedTexts().first?.runs.first { $0.link != nil }?.link
    }

    /// Sets or removes the link on the selected text (editing) or the whole box or shape text.
    func setLink(_ link: TextLink?, toShape: Bool) {
        if toShape {
            restyleShapeLabel("Link") { t in
                let spans = TextRuns.spans(of: t).map { s -> TextSpan in var s = s; s.link = link; return s }
                t.runs = TextRuns.runs(from: spans, style: t.style)
            }
            return
        }
        formatText("Link") { a, r, _ in
            a.enumerateAttribute(TextAttributes.runExtrasKey, in: r) { value, sub, _ in
                var extras = (value as? TextAttributes.Carried<TextAttributes.RunExtras>)?.value
                    ?? TextAttributes.RunExtras(highlight: nil, link: nil, extra: [:])
                extras.link = link
                if extras.isEmpty { a.removeAttribute(TextAttributes.runExtrasKey, range: sub) }
                else { a.addAttribute(TextAttributes.runExtrasKey, value: TextAttributes.Carried(extras), range: sub) }
            }
            if link != nil {
                a.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r)
                a.addAttribute(.foregroundColor, value: TextAttributes.linkColor, range: r)
            } else {
                a.removeAttribute(.underlineStyle, range: r)
            }
        }
    }

    /// A tap (lasso) on linked text follows the link. True when it did.
    func followLink(at p: CGPoint, page: EditorPage) -> Bool {
        guard let objects = page.objects else { return false }
        for o in PageObjectEditing.lassoObjects(objects, includeLocked: true).reversed() where o.kind == .text || o.kind == .sticky {
            guard LassoGeometry.hitObject(at: p, in: [o]) != nil, case .text(let t)? = PageObjectEditing.item(o.id, in: objects),
                  t.runs.contains(where: { $0.link != nil }), let link = TextAttributes.link(in: t, at: p) else { continue }
            open(link)
            return true
        }
        return false
    }

    func open(_ link: TextLink) {
        switch link.kind {
        case .page:
            guard let id = link.pageId, let i = session?.index(of: id) else { return host.showError("The linked page is no longer in this notebook.") }
            goToPage?(i)
        case .url:
            // Web pages and mail only (import phase 4a): links come from imported files too.
            guard let url = link.webURL else {
                return host.showError("Betternotes opens links to web pages and email addresses only.")
            }
            UIApplication.shared.open(url)
        case .notebook:
            guard let id = link.notebookId, !id.isEmpty else { return }
            SystemRequests.shared.pending = .openID(id)
        default:
            break
        }
    }

    // MARK: Page long press: Add Link

    /// `Add Link` from the page's long-press menu: a text box at the point holding the link's name
    /// (the page or the address), linked, as one "Add Text" step.
    func addLinkBox(at p: CGPoint, on pageID: PageID) {
        guard let session, let i = session.index(of: pageID) else { return }
        let count = session.pages.count
        func place(_ link: TextLink, title: String) {
            guard let session = self.session, let j = session.index(of: pageID) else { return }
            createTextBox(at: p, page: session.pages[j])
            guard let tv = editing?.textView else { return }
            tv.insertText(title)
            setLink(link, toShape: false)
            endEditing()
        }
        func pageLink(_ index: Int) {
            guard index >= 0, index < count, let session = self.session, session.pages.indices.contains(index) else { return }
            place(TextLink(kind: .page, pageId: session.pages[index].id), title: "Page \(index + 1)")
        }
        let presets = [("First Page", 0), ("Last Page", count - 1), ("Next Page", i + 1), ("Previous Page", i - 1)]
        // A sheet with Cancel and Add in its bar, not an alert the keyboard crushed.
        let prompt = LinkPromptController(
            title: "Add Link", message: "Link to a website or to a page of this notebook.",
            pages: presets.filter { $0.1 >= 0 && $0.1 < count }.map { .init(title: $0.0, index: $0.1) },
            showsRemove: false,
            onText: { text in
                if let n = Int(text) { return pageLink(n - 1) }
                let url = text.contains("://") ? text : "https://" + text
                place(TextLink(kind: .url, url: url), title: text)
            },
            onPage: { index in pageLink(index) })
        host.present(prompt.wrapped())
    }

    // MARK: Full-Page Typing

    /// `Start Typing`: the page's full-page text opens for typing (made on first use), a
    /// line spanning the page between the margins at the top, in the heading style.
    func startTyping(on pageID: PageID, at p: CGPoint) {
        guard let session, let i = session.index(of: pageID) else { return }
        let page = session.pages[i]
        guard page.objectsWritable else { return host.showError("Text cannot be added to this page.") }
        // Full-page typing shows the Lasso selected and no Text sub-bar (unless pinned).
        if mode == .text && !textDefaults.pinned { textToolFinished() }
        if let o = page.objects {
            for case .text(let t) in PageObjectEditing.drawable(o).map(\.item) where t.isFullPage {
                return beginEditing(t, pageID: pageID, isNew: false)
            }
        }
        // As parts of the page width: the box 2% in from each
        // side and 4.7% down, 9.8% tall, the heading's capitals 3% (24 pt bold on a 595 pt page).
        let w = page.size.w
        var style = textDefaults.style
        style.size = 24
        style.padding = 14
        let line = TextAttributes.font(family: style.font, size: style.size, bold: true, italic: false).lineHeight
        let frame = Rect(x: (w * 0.0204).rounded(), y: (w * 0.0468).rounded(), w: max(80, w * 0.958),
                         h: max(ceil(w * 0.098), ceil(line + 2 * style.padding)))
        var t = TextObject(header: ObjectHeader(z: "a0", frame: frame), text: "", style: style, fullPage: true)
        t.header.frame = frame
        beginEditing(t, pageID: pageID, isNew: true)
        if let e = editing {
            e.textView.typingAttributes = TextAttributes.typing(style, bold: true, scale: e.scale)
        }
    }
}
