import UIKit
import NibVault

/// The Markdown note's right panel, in the text document sidebar's shape: a header with
/// a title and a close button, three segments and a list. Outline lists the note's headings (indented by level; a tap
/// scrolls there). Backlinks lists the notes that link here, each link with its line for context (a tap opens that
/// note at the link). Tags lists every tag in the vault with its count, nested tags indented (a tap lists the notes
/// that carry it). Mac and iPad: a column on the right that the text makes room for; iPhone: a sheet.
final class MarkdownSidePanel: UIView, UITableViewDataSource, UITableViewDelegate {
    static let width: CGFloat = 320

    enum Section: Int { case outline, backlinks, tags }

    struct Mention {
        var source: String
        var location: Int
        var context: String
    }

    var onClose: (() -> Void)?
    var onHeading: ((VaultHeading) -> Void)?
    var onMention: ((Mention) -> Void)?
    var onTag: ((String, UIView) -> Void)?

    let segments = UISegmentedControl(items: ["Outline", "Backlinks", "Tags"])
    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let empty = UILabel()
    private var headings: [VaultHeading] = []
    private var mentions: [(source: String, rows: [Mention])] = []
    private var tags: [(name: String, count: Int)] = []

    var section: Section { Section(rawValue: segments.selectedSegmentIndex) ?? .outline }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = EditorPalette.adaptive(dark: .black, light: UIColor(white: 0.957, alpha: 1))
        accessibilityIdentifier = "mdnote.panel"
        let close = ChromeButton.make(symbol: "xmark", id: "mdnote.panel.close", label: "Close", pointSize: 17) { [weak self] in
            self?.onClose?()
        }
        segments.selectedSegmentIndex = 0
        segments.accessibilityIdentifier = "mdnote.panel.segments"
        segments.addAction(UIAction { [weak self] _ in self?.table.reloadData(); self?.updateEmpty() }, for: .valueChanged)
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.accessibilityIdentifier = "mdnote.panel.list"
        table.sectionHeaderTopPadding = 4
        empty.font = .preferredFont(forTextStyle: .subheadline)
        empty.textColor = .secondaryLabel
        empty.textAlignment = .center
        empty.numberOfLines = 0
        empty.accessibilityIdentifier = "mdnote.panel.empty"
        for v in [close, segments, table, empty] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            close.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            close.widthAnchor.constraint(equalToConstant: 36), close.heightAnchor.constraint(equalToConstant: 36),
            segments.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            segments.trailingAnchor.constraint(equalTo: close.leadingAnchor, constant: -8),
            segments.centerYAnchor.constraint(equalTo: close.centerYAnchor),
            table.topAnchor.constraint(equalTo: close.bottomAnchor, constant: 8),
            table.leadingAnchor.constraint(equalTo: leadingAnchor),
            table.trailingAnchor.constraint(equalTo: trailingAnchor),
            table.bottomAnchor.constraint(equalTo: bottomAnchor),
            empty.topAnchor.constraint(equalTo: close.bottomAnchor, constant: 40),
            empty.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            empty.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ s: Section) {
        segments.selectedSegmentIndex = s.rawValue
        table.reloadData()
        updateEmpty()
    }

    /// New content; the list keeps its segment.
    func update(headings: [VaultHeading], mentions: [Mention], tags: [(name: String, count: Int)]) {
        self.headings = headings.filter { !$0.text.isEmpty }
        var grouped: [(source: String, rows: [Mention])] = []
        for m in mentions {
            if let i = grouped.firstIndex(where: { $0.source == m.source }) { grouped[i].rows.append(m) } else { grouped.append((m.source, [m])) }
        }
        self.mentions = grouped
        self.tags = tags
        let n = mentions.count
        segments.setTitle(n == 0 ? "Backlinks" : "Backlinks \(n)", forSegmentAt: Section.backlinks.rawValue)
        table.reloadData()
        updateEmpty()
    }

    private func updateEmpty() {
        switch section {
        case .outline: empty.text = headings.isEmpty ? "Headings in this note show here. Start a line with # and a space." : nil
        case .backlinks: empty.text = mentions.isEmpty ? "No other note links here yet. Type [[ in a note to link to this one." : nil
        case .tags: empty.text = tags.isEmpty ? "No tags yet. Type # and a word, like #idea." : nil
        }
        empty.isHidden = empty.text == nil
    }

    func numberOfSections(in tableView: UITableView) -> Int { section == .backlinks ? mentions.count : 1 }

    func tableView(_ tableView: UITableView, titleForHeaderInSection s: Int) -> String? {
        guard section == .backlinks, s < mentions.count else { return nil }
        return VaultPath.title(of: mentions[s].source)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection s: Int) -> Int {
        switch section {
        case .outline: headings.count
        case .backlinks: s < mentions.count ? mentions[s].rows.count : 0
        case .tags: tags.count
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var c = cell.defaultContentConfiguration()
        switch section {
        case .outline:
            let h = headings[indexPath.row]
            let top = headings.map(\.level).min() ?? 1
            c.text = h.text
            c.textProperties.font = .systemFont(ofSize: 15, weight: h.level == top ? .semibold : .regular)
            cell.indentationLevel = min(5, h.level - top)
            cell.indentationWidth = 14
            cell.accessibilityIdentifier = "mdnote.panel.heading.\(h.text)"
        case .backlinks:
            let m = mentions[indexPath.section].rows[indexPath.row]
            c.text = m.context
            c.textProperties.font = .systemFont(ofSize: 14)
            c.textProperties.numberOfLines = 3
            cell.accessibilityIdentifier = "mdnote.panel.mention.\(VaultPath.title(of: m.source))"
        case .tags:
            let t = tags[indexPath.row]
            let depth = t.name.split(separator: "/").count - 1
            c.text = "#" + (depth == 0 ? t.name : String(t.name.split(separator: "/").last ?? ""))
            c.secondaryText = "\(t.count)"
            c.prefersSideBySideTextAndSecondaryText = true
            cell.indentationLevel = depth
            cell.indentationWidth = 14
            cell.accessibilityIdentifier = "mdnote.panel.tag.\(t.name)"
        }
        cell.contentConfiguration = c
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch section {
        case .outline: onHeading?(headings[indexPath.row])
        case .backlinks: onMention?(mentions[indexPath.section].rows[indexPath.row])
        case .tags:
            if let cell = tableView.cellForRow(at: indexPath) { onTag?(tags[indexPath.row].name, cell) }
        }
    }
}
