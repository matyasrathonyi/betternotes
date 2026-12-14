import UIKit
import NibFormat
import NibEditing

/// Word count in the text document editor: pages (page view only), words,
/// characters and characters without spaces, for the selection when there is one ("12 of 340"), and an optional live
/// count while typing, off by default. The counting is `TextCount` (NibKit).
struct WordCountSnapshot {
    var document: TextCounts
    var selection: TextCounts?
    /// The paginator's page count when the page view is on.
    var pages: Int?
}

extension TextDocumentViewController {
    func wordCounts() -> WordCountSnapshot {
        let doc = currentDocument()
        var selection: TextCounts?
        let sel = textView.selectedRange
        // A cell being edited has the selection, not the main text behind it.
        let cellFocused = blockViewsByLocation().contains { ($0.1 as? TableBlockView)?.focusedSelection() != nil }
        if cellFocused {
            if let text = blockViewsByLocation().lazy.compactMap({ ($0.1 as? TableBlockView)?.selectedText }).first {
                selection = TextCount.count(text)
            }
        } else if sel.length > 0, NSMaxRange(sel) <= textView.textStorage.length {
            // Through the block reader, so a selected table or set of columns counts its cells.
            let piece = TextStyles.document(from: textView.textStorage.attributedSubstring(from: sel), base: TextDocument(blocks: []))
            selection = TextCount.count(piece)
        }
        return WordCountSnapshot(document: TextCount.count(doc), selection: selection, pages: pageView?.result?.pages.count)
    }

    func showWordCount(from source: UIView) {
        if PopoverToggle.closesInstead(from: source) { return }
        if InputStyleMode.isPointerFirst {
            // The Mac: a compact panel under the button, no arrow, no navigation bar (TextDocPointerMenus.swift).
            let panel = PointerWordCountController(counts: wordCounts())
            // Under More; over the live count pill, which sits at the bottom of the window.
            let fromMore = source === moreButton
            PointerPanel.configure(panel, from: source, edge: fromMore ? .trailing : .leading, above: !fromMore)
            return presentOnTop(panel)
        }
        let vc = UINavigationController(rootViewController: WordCountController(editor: self))
        vc.modalPresentationStyle = .popover
        vc.preferredContentSize = CGSize(width: 326, height: WordCountController.height(pages: pageView != nil))
        vc.navigationBar.titleTextAttributes = [.font: UIFont.systemFont(ofSize: 15, weight: .semibold)]
        vc.popoverPresentationController?.backgroundColor = EditorPalette.panel
        vc.popoverPresentationController?.sourceView = source
        vc.popoverPresentationController?.permittedArrowDirections = [.down, .up]
        vc.popoverPresentationController?.delegate = PopoverAdaptivity.shared
        presentOnTop(vc)
    }
}

final class WordCountController: UITableViewController {
    private weak var editor: TextDocumentViewController?
    private var counts = WordCountSnapshot(document: .zero)
    private var rows: [(String, KeyPath<TextCounts, Int>?)] = []

    /// The setting "Display word count while typing".
    static let liveKey = "NibTextLiveWordCount"
    static let liveChanged = Notification.Name("NibTextLiveWordCountChanged")

    static func height(pages: Bool) -> CGFloat {
        CGFloat(pages ? 4 : 3) * PopoverMetrics.rowHeight + PopoverMetrics.rowHeight + 36.5 + PopoverMetrics.cardToSection + 11
    }

    init(editor: TextDocumentViewController) {
        self.editor = editor
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Word Count"
        navigationItem.largeTitleDisplayMode = .never
        tableView.isScrollEnabled = false
        tableView.backgroundColor = EditorPalette.panel
        tableView.rowHeight = PopoverMetrics.rowHeight
        tableView.sectionHeaderTopPadding = 0
        tableView.tableHeaderView = UIView(frame: CGRect(x: 0, y: 0, width: 326, height: 11))
        tableView.accessibilityIdentifier = "textdoc.wordCount"
        reload()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        let size = CGSize(width: 326, height: Self.height(pages: counts.pages != nil))
        preferredContentSize = size
        navigationController?.preferredContentSize = size
    }

    private func reload() {
        guard let editor else { return }
        counts = editor.wordCounts()
        rows = (counts.pages != nil ? [("Pages", nil)] : []) + [("Words", \TextCounts.words), ("Characters", \TextCounts.characters),
                                                                 ("Characters excluding spaces", \TextCounts.charactersWithoutSpaces)]
        tableView.reloadData()
    }

    private func value(_ key: KeyPath<TextCounts, Int>?) -> String {
        guard let key else { return (counts.pages ?? 0).formatted() }
        let total = counts.document[keyPath: key].formatted()
        guard let sel = counts.selection else { return total }
        return "\(sel[keyPath: key].formatted()) of \(total)"
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { section == 0 ? rows.count : 1 }

    override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        section == 0 ? 36.5 : PopoverMetrics.cardToSection
    }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard section == 0 else { return nil }
        let header = UITableViewHeaderFooterView()
        var c = header.defaultContentConfiguration()
        c.text = counts.selection == nil ? "Document" : "Selection"
        c.textProperties.font = PopoverMetrics.sectionFont
        c.textProperties.color = .secondaryLabel
        c.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0)
        header.contentConfiguration = c
        return header
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell()
        cell.backgroundColor = EditorPalette.panelRow
        cell.selectionStyle = .none
        if indexPath.section == 0 {
            let row = rows[indexPath.row]
            var c = UIListContentConfiguration.valueCell()
            c.text = row.0
            c.secondaryText = value(row.1)
            c.textProperties.font = .systemFont(ofSize: PopoverMetrics.rowFont)
            c.secondaryTextProperties.font = .monospacedDigitSystemFont(ofSize: PopoverMetrics.rowFont, weight: .regular)
            c.secondaryTextProperties.color = .secondaryLabel
            cell.contentConfiguration = c
            cell.accessibilityIdentifier = "textdoc.wordCount.\(row.0)"
            return cell
        }
        var c = cell.defaultContentConfiguration()
        c.text = "Display word count while typing"
        c.textProperties.font = .systemFont(ofSize: PopoverMetrics.rowFont)
        c.textProperties.numberOfLines = 1
        c.textProperties.adjustsFontSizeToFitWidth = true
        cell.contentConfiguration = c
        let s = UISwitch()
        s.isOn = UserDefaults.standard.bool(forKey: Self.liveKey)
        s.accessibilityIdentifier = "textdoc.wordCount.live"
        s.addAction(UIAction { [weak s] _ in
            UserDefaults.standard.set(s?.isOn ?? false, forKey: Self.liveKey)
            NotificationCenter.default.post(name: Self.liveChanged, object: nil)
        }, for: .valueChanged)
        cell.accessoryView = s
        return cell
    }
}

/// The floating word count while typing: "340 words", or "12 of 340 words" with a selection. Tapping it opens
/// Word Count.
@MainActor final class LiveWordCount: NSObject {
    private weak var editor: TextDocumentViewController?
    private let pill = UIButton(type: .system)
    private var pending: DispatchWorkItem?

    init(editor: TextDocumentViewController) {
        self.editor = editor
        super.init()
    }

    private var isOn: Bool { UserDefaults.standard.bool(forKey: WordCountController.liveKey) }

    func install() {
        guard let editor else { return }
        var c = UIButton.Configuration.filled()
        c.baseBackgroundColor = EditorPalette.panelRow
        c.baseForegroundColor = .label
        c.cornerStyle = .capsule
        c.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { a in
            var a = a
            a.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            return a
        }
        pill.configuration = c
        pill.accessibilityIdentifier = "textdoc.liveWordCount"
        pill.layer.shadowColor = UIColor.black.cgColor
        pill.layer.shadowOpacity = 0.12
        pill.layer.shadowRadius = 6
        pill.layer.shadowOffset = CGSize(width: 0, height: 2)
        pill.isHidden = true
        pill.addAction(UIAction { [weak self] _ in
            guard let self, let editor = self.editor else { return }
            editor.showWordCount(from: pill)
        }, for: .primaryActionTriggered)
        pill.translatesAutoresizingMaskIntoConstraints = false
        editor.view.addSubview(pill)
        NSLayoutConstraint.activate([
            pill.leadingAnchor.constraint(equalTo: editor.textHost.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            pill.bottomAnchor.constraint(equalTo: editor.view.keyboardLayoutGuide.topAnchor, constant: -16),
        ])
        // Selector-based: the observer goes away with this object.
        NotificationCenter.default.addObserver(self, selector: #selector(settingChanged), name: WordCountController.liveChanged, object: nil)
    }

    @objc private func settingChanged() { update() }

    /// After typing pauses briefly: counting reads the whole document.
    func setNeedsUpdate() {
        guard isOn else {
            if !pill.isHidden { pill.isHidden = true }
            return
        }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.update() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func update() {
        guard let editor, isOn, !editor.loading else {
            pill.isHidden = true
            return
        }
        let counts = editor.wordCounts()
        let total = counts.document.words
        let words = total == 1 ? "word" : "words"
        let title = counts.selection.map { "\($0.words.formatted()) of \(total.formatted()) \(words)" } ?? "\(total.formatted()) \(words)"
        if pill.configuration?.title != title { pill.configuration?.title = title }
        pill.accessibilityLabel = title
        pill.isHidden = false
        editor.view.bringSubviewToFront(pill)
    }
}
