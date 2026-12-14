import UIKit
import NibFormat
import NibEditing

/// Find and replace in the text document editor (the system find bar's look).
///
/// Route: the system find bar (`UIFindInteraction`) with Nib's own `UITextSearching` object. UITextView's built-in
/// searching covers only its own text storage, where a table or a set of columns is a single attachment character and
/// the cells are separate text fields; so the search runs over the block model (`TextFind`, NibKit) and this file maps
/// its matches to the text storage, the table cells and the column text views. The bar gives the match count, next
/// and previous, Replace, Replace All, and its options menu gives Match Case and whole words. Text inside a collapsed
/// toggle is not searched: it cannot be shown or checked before it is replaced.

/// A text position inside one found place (block text, cell or column line): what the find bar compares and passes back.
final class FoundPosition: UITextPosition {
    let place: TextFindPlace
    let offset: Int
    init(place: TextFindPlace, offset: Int) {
        self.place = place
        self.offset = offset
    }
}

final class FoundRange: UITextRange {
    nonisolated let match: TextFindMatch
    init(_ match: TextFindMatch) { self.match = match }
    override var start: UITextPosition { FoundPosition(place: match.place, offset: match.range.lowerBound) }
    override var end: UITextPosition { FoundPosition(place: match.place, offset: match.range.upperBound) }
    override var isEmpty: Bool { match.range.isEmpty }
    // A new search makes new ranges: the bar recognises the same match across searches by value.
    nonisolated override func isEqual(_ object: Any?) -> Bool { (object as? FoundRange)?.match == match }
    nonisolated override var hash: Int { match.hashValue }
}

/// One change made by Replace or Replace All, or its undo. Each carries the text it expects to find, and nothing is
/// changed unless every edit of the step still finds it: edits the undo stack does not know about (Return, an inserted
/// block, a cell typed in, a table row deleted) may have moved or changed the text since.
enum FindEdit {
    /// Replace a range of the text storage. The new text takes the paragraph attributes of where it lands.
    case text(NSRange, expected: String, with: NSAttributedString)
    /// Set a table cell's text.
    case cell(BlockAttachment, row: Int, column: Int, expected: String, text: String, runs: [TextRun])
    /// Set one column line's text and runs.
    case column(BlockAttachment, column: Int, item: Int, expected: String, text: String, runs: [TextRun])
}


@MainActor
final class TextDocFinder: NSObject, UITextSearching {
    /// One document: the find bar never names another.
    typealias DocumentIdentifier = AnyHashable?

    private weak var editor: TextDocumentViewController?
    /// The last search's query and options (a replace checks its match against them).
    private var query = ""
    private var options = TextFindOptions()
    /// The bar's own options object of the last search, to search again with exactly the same settings.
    private var searchOptions: UITextSearchOptions?
    /// The bar's aggregator of the current search; nil once the session ends.
    private var aggregator: UITextSearchAggregator<DocumentIdentifier>?
    /// Block starts in the storage, kept from the search until the next change (decorating every match reads them).
    private var cachedStarts: [Int]?
    private var overlays: [TextFindMatch: [UIView]] = [:]
    private var pendingInvalidate: DispatchWorkItem?

    init(editor: TextDocumentViewController) {
        self.editor = editor
    }

    #if DEBUG
    /// DEBUG: the last find bar calls, readable by UI tests as `textdoc.findTrace`'s label.
    private var traceLines: [String] = []
    private lazy var traceLabel: UILabel = {
        let l = UILabel(frame: CGRect(x: 0, y: 0, width: 4, height: 4))
        l.alpha = 0.02
        l.accessibilityIdentifier = "textdoc.findTrace"
        editor?.view.addSubview(l)
        return l
    }()
    #endif

    private func trace(_ line: @autoclosure () -> String) {
        #if DEBUG
        traceLines.append(line())
        if traceLines.count > 30 { traceLines.removeFirst(traceLines.count - 30) }
        traceLabel.accessibilityLabel = traceLines.joined(separator: " | ")
        #endif
    }

    static func options(_ o: UITextSearchOptions?) -> TextFindOptions {
        guard let o else { return TextFindOptions() }
        let word: TextFindOptions.WordMatch = switch o.wordMatchMethod {
        case .startsWith: .startsWith
        case .fullWord: .wholeWord
        default: .contains
        }
        return TextFindOptions(matchCase: !o.stringCompareOptions.contains(.caseInsensitive), wordMatch: word)
    }

    private var starts: [Int] {
        if let cachedStarts { return cachedStarts }
        let s = editor?.blockStarts() ?? []
        cachedStarts = s
        return s
    }

    /// The document changed: the found ranges are stale, so their highlights go now, and the bar searches again once
    /// typing pauses (a search reads the whole document).
    func documentChanged(after delay: TimeInterval = 0.25) {
        cachedStarts = nil
        trace("documentChanged session=\(editor?.findInteraction.activeFindSession != nil) aggregator=\(aggregator != nil)")
        // The live session decides, not the stored aggregator: opening the replace field starts a new session and
        // the old one's end arrives after it.
        guard editor?.findInteraction.activeFindSession != nil else { return }
        clearAllDecoratedFoundText()
        pendingInvalidate?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.searchAgain() }
        pendingInvalidate = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// The bar's own search with the text in its search field and its options: `invalidate()` alone left the count and
    /// highlights of the earlier search on screen. The field's text, not the last query: after Replace All the bar
    /// searches for the replacement itself (it shows what was replaced), and an undo after that must find the
    /// field's text again.
    private func searchAgain() {
        trace("searchAgain aggregator=\(aggregator != nil) session=\(editor?.findInteraction.activeFindSession != nil)")
        guard let interaction = editor?.findInteraction, let session = interaction.activeFindSession else { return }
        aggregator?.invalidate()
        session.performSearch(query: interaction.searchText ?? query, options: searchOptions)
    }

    /// A session ended. When it was replaced by a new one (the replace field opened), the new one keeps going.
    func sessionEnded(_ session: UIFindSession) {
        if let active = editor?.findInteraction.activeFindSession, active !== session {
            trace("sessionEnded: replaced")
            return
        }
        trace("sessionEnded")
        pendingInvalidate?.cancel()
        aggregator = nil
        clearAllDecoratedFoundText()
    }

    /// Matches the person can see: none inside a collapsed toggle.
    private func visibleMatches(_ query: String, in doc: TextDocument, options: TextFindOptions) -> [TextFindMatch] {
        guard let editor else { return [] }
        let starts = starts
        return TextFind.matches(of: query, in: doc, options: options).filter {
            $0.place.block < starts.count && !editor.isHiddenParagraph(at: starts[$0.place.block])
        }
    }

    // MARK: UITextSearching

    /// The caret as a found position, so Next starts from where the person is.
    var selectedTextRange: UITextRange? {
        guard let editor else { return nil }
        if let (place, range) = editor.focusedCellSelection() { return FoundRange(TextFindMatch(place: place, range: range)) }
        let sel = editor.textView.selectedRange
        let starts = starts
        guard let block = starts.lastIndex(where: { $0 <= sel.location }) else { return nil }
        let offset = sel.location - starts[block]
        return FoundRange(TextFindMatch(place: .text(block: block), range: offset..<(offset + sel.length)))
    }

    func compare(_ foundRange: UITextRange, toRange: UITextRange, document: DocumentIdentifier?) -> ComparisonResult {
        guard let a = (foundRange as? FoundRange)?.match, let b = (toRange as? FoundRange)?.match else { return .orderedSame }
        if a == b { return .orderedSame }
        return a < b ? .orderedAscending : .orderedDescending
    }

    func performTextSearch(queryString: String, options: UITextSearchOptions, resultAggregator: UITextSearchAggregator<DocumentIdentifier>) {
        query = queryString
        self.options = Self.options(options)
        searchOptions = options
        aggregator = resultAggregator
        pendingInvalidate?.cancel()
        cachedStarts = nil
        if let editor {
            let found = visibleMatches(queryString, in: editor.currentDocument(), options: self.options)
            trace("search '\(queryString)' found \(found.count)")
            for m in found {
                resultAggregator.foundRange(FoundRange(m), searchString: queryString, document: nil)
            }
        }
        resultAggregator.finishedSearching()
    }

    func decorate(foundTextRange: UITextRange, document: DocumentIdentifier?, usingStyle style: UITextSearchFoundTextStyle) {
        guard let editor, let m = (foundTextRange as? FoundRange)?.match else { return }
        trace("decorate \(m.place) \(m.range.lowerBound) style=\(style.rawValue)")
        let color: UIColor? = switch style {
        case .found: UIColor.systemYellow.withAlphaComponent(0.35)
        case .highlighted: UIColor.systemYellow
        default: nil
        }
        switch m.place {
        case .text(let block):
            let starts = starts
            guard block < starts.count else { return }
            let r = NSRange(location: starts[block] + m.range.lowerBound, length: m.range.count)
            editor.decorateText(r, color: color, highlighted: style == .highlighted)
        default:
            // One highlight per match: a new style replaces the old one.
            overlays.removeValue(forKey: m)?.forEach { $0.removeFromSuperview() }
            guard let color, let (host, rects) = editor.rects(for: m, starts: starts) else { return }
            // A cell's or column's highlight sits under its text (index 0 of the field or text view).
            overlays[m] = rects.map { rect in
                let v = UIView(frame: rect)
                v.backgroundColor = color
                v.isUserInteractionEnabled = false
                v.layer.cornerRadius = 2
                host.insertSubview(v, at: 0)
                return v
            }
        }
    }

    func clearAllDecoratedFoundText() {
        trace("clearAll")
        editor?.decorateText(nil, color: nil, highlighted: false)
        overlays.values.joined().forEach { $0.removeFromSuperview() }
        overlays.removeAll()
    }

    var supportsTextReplacement: Bool { editor?.canEditDirectly ?? false }

    func shouldReplace(foundTextRange: UITextRange, document: DocumentIdentifier?, withText replacementText: String) -> Bool {
        editor?.canEditDirectly ?? false
    }

    func replace(foundTextRange: UITextRange, document: DocumentIdentifier?, withText replacementText: String) {
        guard let editor, editor.canEditDirectly, let m = (foundTextRange as? FoundRange)?.match else { return }
        // Only if the text there is still a match: the document may have changed since the search.
        let doc = editor.currentDocument()
        cachedStarts = nil
        if visibleMatches(query, in: doc, options: options).contains(m) {
            editor.applyFind(editor.findEdits(for: [m], with: replacementText, in: doc), actionName: "Replace")
        }
        // After the bar's own call returns.
        documentChanged(after: 0)
    }

    func replaceAll(queryString: String, options: UITextSearchOptions, withText replacementText: String) {
        guard let editor, editor.canEditDirectly else { return }
        trace("replaceAll '\(queryString)'")
        let doc = editor.currentDocument()
        cachedStarts = nil
        let found = visibleMatches(queryString, in: doc, options: Self.options(options))
        if !found.isEmpty {
            editor.applyFind(editor.findEdits(for: found, with: replacementText, in: doc), actionName: "Replace All")
        }
        documentChanged(after: 0)
    }

    func scrollRangeToVisible(_ range: UITextRange, inDocument document: DocumentIdentifier?) {
        guard let editor, let m = (range as? FoundRange)?.match else { return }
        editor.scrollToFound(m, starts: starts)
    }
}

// MARK: The editor's side

extension TextDocumentViewController: UIFindInteractionDelegate {
    func findInteraction(_ interaction: UIFindInteraction, sessionFor view: UIView) -> UIFindSession? {
        let session = UITextSearchingFindSession(searchableObject: finder)
        session.searchResultDisplayStyle = .currentAndTotal
        return session
    }

    func findInteraction(_ interaction: UIFindInteraction, didEnd session: UIFindSession) {
        finder.sessionEnded(session)
    }

    /// Cmd-F find, Opt-Cmd-F find and replace, Cmd-G and Shift-Cmd-G next and previous.
    var findKeyCommands: [UIKeyCommand] {
        // Own selectors: the text view or a table cell is first responder and must not take the system's find: first.
        [UIKeyCommand(title: "Find", action: #selector(findKey), input: "f", modifierFlags: .command),
         UIKeyCommand(title: "Find and Replace", action: #selector(findReplaceKey), input: "f", modifierFlags: [.command, .alternate]),
         UIKeyCommand(title: "Find Next", action: #selector(findNextKey), input: "g", modifierFlags: .command),
         UIKeyCommand(title: "Find Previous", action: #selector(findPreviousKey), input: "g", modifierFlags: [.command, .shift])]
    }

    @objc func findKey() { find(nil) }
    @objc func findReplaceKey() { findAndReplace(nil) }
    @objc func findNextKey() { findNext(nil) }
    @objc func findPreviousKey() { findPrevious(nil) }

    override func find(_ sender: Any?) { presentFind(replace: false) }
    override func findAndReplace(_ sender: Any?) { presentFind(replace: canEditDirectly) }

    override func findNext(_ sender: Any?) {
        if findInteraction.isFindNavigatorVisible { findInteraction.findNext() } else { presentFind(replace: false) }
    }

    override func findPrevious(_ sender: Any?) {
        if findInteraction.isFindNavigatorVisible { findInteraction.findPrevious() } else { presentFind(replace: false) }
    }

    /// Edit > Find > Use Selection for Find: the selected words become the search, the find bar stays as it is.
    override func useSelectionForFind(_ sender: Any?) {
        if let s = selectionForFind() { findInteraction.searchText = s }
    }

    func presentFind(replace: Bool) {
        guard !loading else { return }
        // A selection on one line becomes the search (the system's Use Selection for Find).
        if let s = selectionForFind() { findInteraction.searchText = s }
        findInteraction.presentFindNavigator(showingReplace: replace)
    }

    /// The selected text when it is one short line, else nil.
    private func selectionForFind() -> String? {
        let sel = textView.selectedRange
        guard !loading, sel.length > 0, sel.length <= 200, NSMaxRange(sel) <= textView.textStorage.length else { return nil }
        let s = (textView.textStorage.string as NSString).substring(with: sel)
        return s.contains("\n") || s.contains("\u{FFFC}") ? nil : s
    }

    // MARK: Mapping the block model to the storage and the block views

    /// Where each block of `currentDocument()` starts in the text storage: one paragraph per block, and the empty
    /// paragraph after a final newline (TextStyles.document(from:)).
    func blockStarts() -> [Int] {
        let ns = textView.textStorage.string as NSString
        var out: [Int] = []
        var loc = 0
        repeat {
            let pr = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            out.append(pr.location)
            loc = NSMaxRange(pr)
        } while loc < ns.length
        if ns.length > 0, ns.character(at: ns.length - 1) == 10 { out.append(ns.length) }
        return out
    }

    /// The selection inside a table cell that is being edited, as a found place.
    func focusedCellSelection() -> (TextFindPlace, Range<Int>)? {
        for (location, view) in blockViewsByLocation() {
            guard let table = view as? TableBlockView, let (row, column, range) = table.focusedSelection() else { continue }
            guard let block = blockStarts().lastIndex(where: { $0 <= location }) else { return nil }
            return (.cell(block: block, row: row, column: column), range)
        }
        return nil
    }

    /// The edits that replace `matches` (all from `doc`, the current document) with `replacement`.
    func findEdits(for matches: [TextFindMatch], with replacement: String, in doc: TextDocument) -> [FindEdit] {
        let starts = blockStarts()
        let storage = textView.textStorage
        var edits: [FindEdit] = []
        var byPlace: [TextFindPlace: [TextFindMatch]] = [:]
        for m in matches { byPlace[m.place, default: []].append(m) }
        for (place, group) in byPlace {
            guard place.block < starts.count, place.block < doc.blocks.count else { continue }
            let start = starts[place.block]
            switch place {
            case .text:
                for m in group {
                    let r = NSRange(location: start + m.range.lowerBound, length: m.range.count)
                    guard NSMaxRange(r) <= storage.length else { continue }
                    let attrs = r.location < storage.length ? storage.attributes(at: r.location, effectiveRange: nil) : [:]
                    edits.append(.text(r, expected: storage.attributedSubstring(from: r).string,
                                       with: NSAttributedString(string: replacement, attributes: attrs)))
                }
            case .cell(_, let row, let column):
                guard let att = attachment(at: start), let rows = doc.blocks[place.block].rows,
                      row < rows.count, column < rows[row].count else { continue }
                var cell = (rows[row][column], doc.blocks[place.block].cellFormat(row: row, column: column).runs)
                for m in group.sorted(by: >) { cell = TextFind.replacing(m.range, in: cell.0, runs: cell.1, with: replacement) }
                edits.append(.cell(att, row: row, column: column, expected: rows[row][column], text: cell.0, runs: cell.1))
            case .column(_, let column, let item):
                guard let att = attachment(at: start), let columns = doc.blocks[place.block].columns,
                      column < columns.count, item < columns[column].count else { continue }
                let old = columns[column][item]
                var line = (old.text, old.runs)
                for m in group.sorted(by: >) { line = TextFind.replacing(m.range, in: line.0, runs: line.1, with: replacement) }
                edits.append(.column(att, column: column, item: item, expected: old.text, text: line.0, runs: line.1))
            }
        }
        return edits
    }

    /// Runs the edits as one undo step (Replace All is one step). An undo or redo whose text has
    /// changed since does nothing and says so; it never writes over other text.
    @discardableResult
    /// `undoing`: the edits Undo makes, when they are not the exact inverse (a typed character the edit took in).
    func applyFind(_ edits: [FindEdit], actionName: String, isUndo: Bool = false, undoing: [FindEdit]? = nil) -> Bool {
        guard canEdit, !edits.isEmpty else { return false }
        // The undo steps before this edit stay (`keepingUndo`): its own step goes on top right below.
        guard let computed = keepingUndo({ performFindEdits(edits) }) else {
            if isUndo { showError("The text changed since the \(actionName.lowercased()), so it was not undone.") }
            return false
        }
        let inverse = undoing ?? computed
        // Undo and Redo: the caret goes to the end of the first text they put back (it stayed where the edit had left
        // it, or went to the text's end: typing after an Undo of a suggested keystroke landed there).
        if isUndo, let first = computed.compactMap({ edit -> NSRange? in
            if case .text(let r, _, _) = edit { return r } else { return nil }
        }).min(by: { $0.location < $1.location }), NSMaxRange(first) <= textView.textStorage.length {
            textView.selectedRange = NSRange(location: NSMaxRange(first), length: 0)
        }
        let undo = activeUndo
        undo.registerUndo(withTarget: self) { $0.applyFind(inverse, actionName: actionName, isUndo: true) }
        undo.setActionName(actionName)
        updateUndo()
        return true
    }

    /// The paragraph-level attributes: inserted text takes these from the paragraph it lands in.
    private static let paragraphKeys: [NSAttributedString.Key] = [.nibBlockType, .nibBlockID, .nibIndent, .nibChecked, .nibCollapsed, .nibParagraphFormat,
                                                                  .nibBlockExtra, .paragraphStyle]

    /// Applies `edits` and returns the edits that undo them, or nil (and changes nothing) when any edit no longer finds
    /// the text it expects.
    private func performFindEdits(_ edits: [FindEdit]) -> [FindEdit]? {
        let storage = textView.textStorage
        let ns = storage.string as NSString
        var present = Set<ObjectIdentifier>()
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { v, _, _ in
            if let a = v as? BlockAttachment { present.insert(ObjectIdentifier(a)) }
        }
        // Check every edit first. Text edits must not overlap: each runs on text the others leave alone.
        var texts: [(NSRange, String, NSAttributedString)] = []
        for edit in edits {
            switch edit {
            case .text(let r, let expected, let with):
                guard NSMaxRange(r) <= ns.length, ns.substring(with: r) == expected else { return nil }
                texts.append((r, expected, with))
            case .cell(let att, let row, let column, let expected, _, _):
                guard present.contains(ObjectIdentifier(att)), let rows = att.block.rows, row < rows.count, column < rows[row].count,
                      rows[row][column] == expected else { return nil }
            case .column(let att, let column, let item, let expected, _, _):
                guard present.contains(ObjectIdentifier(att)), let columns = att.block.columns, column < columns.count,
                      item < columns[column].count, columns[column][item].text == expected else { return nil }
            }
        }
        // From the end backwards; insertions at one place end up in the order listed (`TextFind.applyOrder`).
        texts = TextFind.applyOrder(texts.map(\.0)).map { texts[$0] }
        for (a, b) in zip(texts, texts.dropFirst()) where b.0.location + b.0.length > a.0.location { return nil }

        // The last block's type lives on its characters; if a replace empties it, the empty trailing paragraph keeps it.
        let lastAttrs: [NSAttributedString.Key: Any]? = storage.length > 0 && ns.character(at: storage.length - 1) != 10
            ? storage.attributes(at: storage.length - 1, effectiveRange: nil) : nil

        var inverse: [FindEdit] = []
        var touched = Set<ObjectIdentifier>()
        storage.beginEditing()
        for edit in edits {
            switch edit {
            case .text: break
            case .cell(let att, let row, let column, let expected, let text, let runs):
                guard var rows = att.block.rows else { continue }
                let old = att.block.cellFormat(row: row, column: column)
                rows[row][column] = text
                att.block.rows = rows
                var format = old
                format.runs = runs
                att.block.setCellFormat(format, row: row, column: column)
                inverse.append(.cell(att, row: row, column: column, expected: text, text: expected, runs: old.runs))
                touched.insert(ObjectIdentifier(att))
            case .column(let att, let column, let item, let expected, let text, let runs):
                guard var columns = att.block.columns else { continue }
                let oldRuns = columns[column][item].runs
                columns[column][item].text = text
                columns[column][item].runs = runs
                att.block.columns = columns
                inverse.append(.column(att, column: column, item: item, expected: text, text: expected, runs: oldRuns))
                touched.insert(ObjectIdentifier(att))
            }
        }
        // Text edits from the end backwards, so each range is still right when it runs.
        var applied: [(location: Int, oldLength: Int, new: NSAttributedString, old: NSAttributedString)] = []
        for (r, _, with) in texts {
            let old = storage.attributedSubstring(from: r)
            let new = NSMutableAttributedString(attributedString: with)
            let full = NSRange(location: 0, length: new.length)
            let paragraph = blockAttributes(at: r.location)
            for key in Self.paragraphKeys {
                new.removeAttribute(key, range: full)
                if let v = paragraph[key] { new.addAttribute(key, value: v, range: full) }
            }
            storage.replaceCharacters(in: r, with: new)
            applied.append((r.location, r.length, new, old))
        }
        storage.endEditing()
        // The undo's ranges in the text as it is now: an edit lower down moved everything above it.
        var shift = 0
        var textInverse: [FindEdit] = []
        for a in applied.reversed() {
            textInverse.append(.text(NSRange(location: a.location + shift, length: a.new.length), expected: a.new.string, with: a.old))
            shift += a.new.length - a.oldLength
        }
        inverse += textInverse

        if let lastAttrs, storage.length == 0 || (storage.string as NSString).character(at: storage.length - 1) == 10 {
            trailingAttributes = lastAttrs
        }
        for id in touched { (blockView(for: id) as? FindRefreshable)?.refreshFromBlock() }
        let sel = textView.selectedRange
        if NSMaxRange(sel) > storage.length { textView.selectedRange = NSRange(location: storage.length, length: 0) }
        relayout()
        updateHint()
        docSidebar.setNeedsReload()
        markEdited()
        finder.documentChanged()
        liveCount.setNeedsUpdate()
        return inverse
    }

    private func attachment(at location: Int) -> BlockAttachment? {
        let s = textView.textStorage
        guard location < s.length else { return nil }
        return s.attribute(.attachment, at: location, effectiveRange: nil) as? BlockAttachment
    }

    // MARK: Decorations and scrolling

    /// Colours a found range of the main text without touching the storage (TextKit 2 rendering attributes); nil
    /// clears every decoration.
    func decorateText(_ range: NSRange?, color: UIColor?, highlighted: Bool) {
        guard let tlm = textView.textLayoutManager, let tcm = tlm.textContentManager else { return }
        guard let range else {
            tlm.removeRenderingAttribute(.backgroundColor, for: tlm.documentRange)
            tlm.removeRenderingAttribute(.foregroundColor, for: tlm.documentRange)
            return
        }
        guard NSMaxRange(range) <= textView.textStorage.length,
              let start = tcm.location(tcm.documentRange.location, offsetBy: range.location),
              let end = tcm.location(start, offsetBy: range.length),
              let tr = NSTextRange(location: start, end: end) else { return }
        tlm.removeRenderingAttribute(.foregroundColor, for: tr)
        if let color {
            tlm.addRenderingAttribute(.backgroundColor, value: color, for: tr)
            // The current match reads dark on yellow in dark mode too, as the system's find does.
            if highlighted { tlm.addRenderingAttribute(.foregroundColor, value: UIColor.black, for: tr) }
        } else {
            tlm.removeRenderingAttribute(.backgroundColor, for: tr)
        }
    }

    /// The view a cell or column match is drawn in and the match's rectangles in it.
    func rects(for m: TextFindMatch, starts: [Int]) -> (UIView, [CGRect])? {
        guard m.place.block < starts.count, let view = blockView(at: starts[m.place.block]) else { return nil }
        switch m.place {
        case .cell(_, let row, let column): return (view as? TableBlockView)?.rects(row: row, column: column, range: m.range)
        case .column(_, let column, let item): return (view as? ColumnsBlockView)?.rects(column: column, item: item, range: m.range)
        case .text: return nil
        }
    }

    func scrollToFound(_ m: TextFindMatch, starts: [Int]) {
        guard m.place.block < starts.count else { return }
        switch m.place {
        case .text:
            let r = NSRange(location: starts[m.place.block] + m.range.lowerBound, length: m.range.count)
            guard NSMaxRange(r) <= textView.textStorage.length else { return }
            textView.scrollRangeToVisible(r)
        default:
            guard let view = blockView(at: starts[m.place.block]) else { return }
            var rect = view.frame
            if let (host, rects) = rects(for: m, starts: starts), let first = rects.first { rect = host.convert(first, to: textView) }
            textView.scrollRectToVisible(rect.insetBy(dx: 0, dy: -60), animated: true)
        }
    }
}

/// Block views that show text a replace can change.
@MainActor protocol FindRefreshable: AnyObject {
    func refreshFromBlock()
}

extension TableBlockView: FindRefreshable {}
extension ColumnsBlockView: FindRefreshable {}
