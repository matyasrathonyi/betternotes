import UIKit

/// Add Link and Link in a small form sheet instead of an alert. The alert with a field
/// and five buttons was pushed against the tab bar by the keyboard, cut off Cancel and truncated the
/// field's placeholder. Here Cancel and Add stay in the sheet's bar, the field has the full width, and
/// the page choices are a list under it, in the system's own form sheet layout.
final class LinkPromptController: UITableViewController, UITextFieldDelegate {
    /// A page the link can point at: its row title and zero-based index.
    struct PageChoice {
        let title: String
        let index: Int
    }

    private let field = UITextField()
    private let message: String
    private let pages: [PageChoice]
    private let showsRemove: Bool
    private let onText: (String) -> Void
    private let onPage: (Int) -> Void
    private let onRemove: () -> Void
    private let initialText: String
    private lazy var addItem = UIBarButtonItem(title: confirmTitle, primaryAction: UIAction { [weak self] _ in self?.add() })
    private let confirmTitle: String

    /// `text` prefills the field (Edit Link: the current target); `confirmTitle` names the bar button.
    init(title: String, message: String, pages: [PageChoice], showsRemove: Bool, text: String = "",
         confirmTitle: String = "Add",
         onText: @escaping (String) -> Void, onPage: @escaping (Int) -> Void, onRemove: @escaping () -> Void = {}) {
        self.message = message
        self.initialText = text
        self.confirmTitle = confirmTitle
        self.pages = pages
        self.showsRemove = showsRemove
        self.onText = onText
        self.onPage = onPage
        self.onRemove = onRemove
        super.init(style: .insetGrouped)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The sheet, ready to present.
    func wrapped() -> UINavigationController {
        let nav = UINavigationController(rootViewController: self)
        nav.modalPresentationStyle = .formSheet
        let rows = CGFloat(1 + pages.count + (showsRemove ? 1 : 0))
        nav.preferredContentSize = CGSize(width: 440, height: min(560, 150 + rows * 52 + (pages.isEmpty ? 0 : 40)))
        return nav
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.accessibilityIdentifier = "link.sheet"
        tableView.keyboardDismissMode = .none
        let cancel = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        cancel.accessibilityIdentifier = "link.cancel"
        navigationItem.leftBarButtonItem = cancel
        addItem.style = .done
        addItem.accessibilityIdentifier = "link.add"
        navigationItem.rightBarButtonItem = addItem
        field.placeholder = "https://example.com or a page number"
        field.keyboardType = .URL
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.clearButtonMode = .whileEditing
        field.returnKeyType = .done
        field.delegate = self
        field.accessibilityIdentifier = "link.field"
        field.addAction(UIAction { [weak self] _ in self?.updateAdd() }, for: .editingChanged)
        field.text = initialText
        updateAdd()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        field.becomeFirstResponder()
    }

    private var trimmed: String { field.text?.trimmingCharacters(in: .whitespaces) ?? "" }

    private func updateAdd() { addItem.isEnabled = !trimmed.isEmpty }

    private func add() {
        let text = trimmed
        guard !text.isEmpty else { return }
        dismiss(animated: true) { [onText] in onText(text) }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        add()
        return false
    }

    // MARK: Table

    private enum Section { case field, pages, remove }

    private var sections: [Section] {
        [.field] + (pages.isEmpty ? [] : [.pages]) + (showsRemove ? [.remove] : [])
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch sections[section] {
        case .field, .remove: 1
        case .pages: pages.count
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        sections[section] == .pages ? "Page in This Notebook" : nil
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        sections[section] == .field ? message : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        switch sections[indexPath.section] {
        case .field:
            cell.selectionStyle = .none
            field.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(field)
            let m = cell.contentView.layoutMarginsGuide
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: m.leadingAnchor),
                field.trailingAnchor.constraint(equalTo: m.trailingAnchor),
                field.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
                field.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor),
                field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            ])
        case .pages:
            var c = cell.defaultContentConfiguration()
            c.text = pages[indexPath.row].title
            c.textProperties.color = view.tintColor
            cell.contentConfiguration = c
            cell.accessibilityIdentifier = "link.page.\(pages[indexPath.row].title)"
            cell.accessibilityTraits = .button
        case .remove:
            var c = cell.defaultContentConfiguration()
            c.text = "Remove Link"
            c.textProperties.color = .systemRed
            cell.contentConfiguration = c
            cell.accessibilityIdentifier = "link.remove"
            cell.accessibilityTraits = .button
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        sections[indexPath.section] != .field
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section] {
        case .field: break
        case .pages:
            let index = pages[indexPath.row].index
            dismiss(animated: true) { [onPage] in onPage(index) }
        case .remove:
            dismiss(animated: true) { [onRemove] in onRemove() }
        }
    }
}
