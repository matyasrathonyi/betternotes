import UIKit
import NibEditing
import NibFormat
import NibStore
import NibVault

/// The quick switcher and the command palette: a search field over a list. Cmd-O is
/// File > Open and Cmd-P is Print, so they are Cmd-Shift-O (Go > Quick Open) and Cmd-Shift-P (View > Command Palette),
/// both unused before.
///
/// Quick Open: every document in the library (notebooks, whiteboards, text documents, Markdown notes) by fuzzy match, recent ones
/// first while the field is empty. Return opens; Command-Return opens in a new window on the Mac; a name that matches
/// nothing offers "Create note", which makes a Markdown note of that name at the top of the library.
/// Command Palette: the menu bar's commands that work in this window, run as their menu items run.
///
/// Both draw as the app's own menus: the menus' panel, rows, icons and
/// accent highlight (`PointerMenuPanel`, `PointerMenuRowView`) at the input style's density, over the window without a
/// sheet or scrim. A click or tap outside closes them.
final class QuickSwitcher: UIViewController, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate {
    enum Mode { case open, commands }

    struct Row {
        var title: String
        var detail: String?
        var symbol: String
        var run: (_ newWindow: Bool) -> Void
    }

    private let mode: Mode
    private let field = UITextField()
    private let table = UITableView(frame: .zero, style: .plain)
    private let panel = UIView()
    private let all: [Row]
    private let create: ((String) -> Void)?
    private var shown: [Row] = []
    private var selected = 0
    /// The app's menus' sizes for this input style (`PointerMenu`): pointer density on the Mac, touch on the iPad and
    /// the iPhone.
    private let metrics: MenuMetrics = InputStyleMode.isPointerFirst ? .pointerMenu : .touch
    private var heightConstraint: NSLayoutConstraint?
    /// Rows shown before the list scrolls.
    private static let visibleRows = 10

    init(mode: Mode, rows: [Row], create: ((String) -> Void)? = nil) {
        self.mode = mode
        all = rows
        self.create = create
        super.init(nibName: nil, bundle: nil)
        // The app's own panel over the window, as its menus (`PointerMenuPanel`): no sheet, no scrim.
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var name: String { mode == .open ? "quickOpen" : "commandPalette" }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        // A click or tap outside the panel closes it, as outside a menu.
        let outside = UITapGestureRecognizer(target: self, action: #selector(tapOutside(_:)))
        outside.cancelsTouchesInView = false
        view.addGestureRecognizer(outside)

        // The panel: the menus' colour, hairline border, soft shadow and corners (`PointerMenuPanel`).
        panel.backgroundColor = PointerMenu.background
        panel.layer.cornerRadius = metrics.corner
        panel.layer.cornerCurve = .continuous
        panel.layer.borderWidth = 1 / max(1, traitCollection.displayScale)
        panel.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        panel.layer.shadowColor = UIColor.black.cgColor
        panel.layer.shadowOpacity = 0.28
        panel.layer.shadowRadius = 12
        panel.layer.shadowOffset = CGSize(width: 0, height: 6)
        panel.accessibilityIdentifier = name
        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.panel.layer.borderColor = UIColor.separator.resolvedColor(with: self.traitCollection).cgColor
        }

        // The search row: the menus' icon column and title type.
        let glass = UIImageView(image: PointerMenu.icon("search") ?? UIImage(systemName: "magnifyingglass"))
        glass.tintColor = .secondaryLabel
        glass.contentMode = .center
        field.placeholder = mode == .open ? "Find or create a note\u{2026}" : "Type a command\u{2026}"
        field.font = .systemFont(ofSize: metrics.titleSize)
        field.textColor = .label
        field.tintColor = NibPalette.accent
        field.clearButtonMode = .whileEditing
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.returnKeyType = .go
        field.delegate = self
        field.accessibilityIdentifier = "\(name).field"
        field.addAction(UIAction { [weak self] _ in self?.filter() }, for: .editingChanged)
        let line = UIView()
        line.backgroundColor = .separator

        table.dataSource = self
        table.delegate = self
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.rowHeight = metrics.rowHeight
        table.contentInsetAdjustmentBehavior = .never
        table.contentInset = UIEdgeInsets(top: metrics.inset, left: 0, bottom: metrics.inset, right: 0)
        table.keyboardDismissMode = .none
        table.layer.cornerRadius = metrics.corner
        table.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        table.accessibilityIdentifier = "\(name).list"
        // The Mac: the highlight follows the pointer, as in the menus.
        if InputStyleMode.isPointerFirst {
            table.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
        }
        for v in [glass, field, line, table] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            panel.addSubview(v)
        }

        let lead = metrics.inset + PointerMenuRowView.padding
        let fieldHeight = metrics.rowHeight + 2 * metrics.inset
        let height = panel.heightAnchor.constraint(equalToConstant: 0)
        height.priority = .defaultHigh
        heightConstraint = height
        let width = panel.widthAnchor.constraint(equalToConstant: 560)
        width.priority = .defaultHigh
        let guide = view.safeAreaLayoutGuide
        let phone = PhoneLayout.isOn
        // A sixth of the way down the window on the iPad and the Mac (Spotlight's place), at least 60 pt.
        let sixth = NSLayoutConstraint(item: panel, attribute: .top, relatedBy: .equal, toItem: view, attribute: .bottom,
                                       multiplier: 0.16, constant: 0)
        sixth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            panel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            width,
            panel.leadingAnchor.constraint(greaterThanOrEqualTo: guide.leadingAnchor, constant: 16),
            guide.trailingAnchor.constraint(greaterThanOrEqualTo: panel.trailingAnchor, constant: 16),
            // Under the status bar on the iPhone.
            phone ? panel.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8) : sixth,
            panel.topAnchor.constraint(greaterThanOrEqualTo: guide.topAnchor, constant: phone ? 8 : 60),
            height,
            // Never under the keyboard.
            view.keyboardLayoutGuide.topAnchor.constraint(greaterThanOrEqualTo: panel.bottomAnchor, constant: 8),
            guide.bottomAnchor.constraint(greaterThanOrEqualTo: panel.bottomAnchor, constant: 8),

            glass.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: lead),
            glass.widthAnchor.constraint(equalToConstant: PointerMenuRowView.iconWidth),
            glass.centerYAnchor.constraint(equalTo: field.centerYAnchor),
            field.topAnchor.constraint(equalTo: panel.topAnchor, constant: metrics.inset),
            field.leadingAnchor.constraint(equalTo: glass.trailingAnchor, constant: PointerMenuRowView.iconGap),
            field.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -lead),
            field.heightAnchor.constraint(equalToConstant: fieldHeight - 2 * metrics.inset),
            line.topAnchor.constraint(equalTo: panel.topAnchor, constant: fieldHeight),
            line.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            line.heightAnchor.constraint(equalToConstant: 1 / max(1, traitCollection.displayScale)),
            table.topAnchor.constraint(equalTo: line.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
        ])
        filter()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        panel.layer.shadowPath = UIBezierPath(roundedRect: panel.bounds, cornerRadius: metrics.corner).cgPath
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        field.becomeFirstResponder()
    }

    private var query: String { (field.text ?? "").trimmingCharacters(in: .whitespaces) }

    private func filter() {
        let q = query
        if q.isEmpty {
            shown = Array(all.prefix(200))
        } else {
            shown = all.enumerated().compactMap { i, r -> (Int, Int, Row)? in
                guard let s = VaultCompletion.fuzzyScore(q, r.title) ?? r.detail.flatMap({ VaultCompletion.fuzzyScore(q, $0) }).map({ $0 - 20 })
                else { return nil }
                return (s, i, r)
            }.sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }.prefix(200).map(\.2)
        }
        if let create, !q.isEmpty, !all.contains(where: { VaultPath.fold($0.title) == VaultPath.fold(q) }) {
            shown.append(Row(title: "Create note \u{201C}\(q)\u{201D}", detail: nil, symbol: "plus") { _ in create(q) })
        }
        selected = 0
        // The panel fits its rows, up to `visibleRows`, as a menu does; an empty list keeps one row of space.
        let rows = CGFloat(min(max(shown.count, 1), Self.visibleRows))
        heightConstraint?.constant = metrics.rowHeight + 2 * metrics.inset + 1 / max(1, traitCollection.displayScale)
            + rows * metrics.rowHeight + 2 * metrics.inset
        table.reloadData()
        table.contentOffset = CGPoint(x: 0, y: -metrics.inset)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { shown.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = .clear
        cell.selectionStyle = .none
        cell.isAccessibilityElement = false
        return cell
    }

    /// The row is drawn when the cell has its final width (`PointerMenuRowView` lays out at its frame's width).
    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard indexPath.row < shown.count else { return }
        cell.contentView.subviews.forEach { $0.removeFromSuperview() }
        let r = shown[indexPath.row]
        // The menus' row (`PointerMenuRowView`): icon, title, the detail where a menu shows a shortcut, the accent
        // highlight with white type on the selected row, inset from the panel's sides as in a menu.
        let width = max(0, cell.bounds.width - 2 * metrics.inset)
        let row = PointerMenuRowView(frame: CGRect(x: metrics.inset, y: 0, width: width, height: metrics.rowHeight),
                                     title: r.title, image: PointerMenu.icon(r.symbol) ?? UIImage(systemName: r.symbol),
                                     shortcut: Self.trailing(r.detail), enabled: true, metrics: metrics)
        row.isHighlighted = indexPath.row == selected
        row.accessibilityIdentifier = "\(name).row.\(r.title)"
        cell.contentView.addSubview(row)
    }

    /// A row's detail at the trailing edge: a key equivalent as it is, a folder path by its last folder.
    private static func trailing(_ detail: String?) -> String? {
        guard let detail, !detail.isEmpty else { return nil }
        if detail.count <= 24 { return detail }
        return PointerMenu.trailing((detail as NSString).lastPathComponent)
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) { pick(indexPath.row, newWindow: false) }

    func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        setSelected(indexPath.row)
        return indexPath
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        pick(selected, newWindow: false)
        return false
    }

    private func pick(_ i: Int, newWindow: Bool) {
        guard i < shown.count else { return }
        let r = shown[i]
        dismiss(animated: true) { r.run(newWindow) }
    }

    override var keyCommands: [UIKeyCommand]? {
        let keys: [(String, UIKeyModifierFlags, Selector)] = [
            (UIKeyCommand.inputUpArrow, [], #selector(up)), (UIKeyCommand.inputDownArrow, [], #selector(down)),
            ("\r", .command, #selector(pickNewWindow)), (UIKeyCommand.inputEscape, [], #selector(close)),
        ]
        return keys.map { input, flags, action in
            let c = UIKeyCommand(input: input, modifierFlags: flags, action: action)
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
    }

    @objc private func up() { move(-1) }
    @objc private func down() { move(1) }
    @objc private func close() { dismiss(animated: true) }
    @objc private func pickNewWindow() { pick(selected, newWindow: LibraryWindows.supportsNewWindows) }

    @objc private func tapOutside(_ g: UITapGestureRecognizer) {
        if !panel.frame.contains(g.location(in: view)) { close() }
    }

    @objc private func hover(_ g: UIHoverGestureRecognizer) {
        guard g.state == .began || g.state == .changed,
              let path = table.indexPathForRow(at: g.location(in: table)) else { return }
        setSelected(path.row)
    }

    private func move(_ step: Int) {
        guard !shown.isEmpty else { return }
        setSelected(min(max(0, selected + step), shown.count - 1))
        table.scrollToRow(at: IndexPath(row: selected, section: 0), at: .none, animated: false)
    }

    private func setSelected(_ i: Int) {
        guard i != selected, i < shown.count else { return }
        rowView(selected)?.isHighlighted = false
        selected = i
        rowView(selected)?.isHighlighted = true
    }

    private func rowView(_ i: Int) -> PointerMenuRowView? {
        table.cellForRow(at: IndexPath(row: i, section: 0))?.contentView.subviews.first { $0 is PointerMenuRowView } as? PointerMenuRowView
    }

    // MARK: Presenting

    /// Quick Open in the window of `seam`.
    static func presentOpen(store: LibraryStore, seam: EditorSeam) {
        let recent = store.recentItems(limit: 20).filter(\.isNotebook)
        let recentIDs = Set(recent.map(\.id))
        let others = store.items.filter { $0.isNotebook && !recentIDs.contains($0.id) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let rows = (recent + others).map { item -> Row in
            let folder = item.entry.parentPath
            let symbol = item.entry.isMarkdown ? "number" : "notebook" // the New menu's icons for these kinds
            return Row(title: item.title, detail: folder.isEmpty ? nil : folder, symbol: symbol) { newWindow in
                if newWindow, LibraryWindows.supportsNewWindows {
                    LibraryWindows.openInNewWindow(item, store: store, from: seam)
                } else {
                    store.open(item, in: seam)
                }
            }
        }
        let switcher = QuickSwitcher(mode: .open, rows: rows) { name in
            Task {
                guard let made = try? await MarkdownNotes.create(in: store.root.documents, title: name,
                                                                 io: PackageIO(label: "nib.quick-open")) else { return }
                await store.reload()
                store.open(url: made, in: seam)
            }
        }
        present(switcher)
    }

    /// The command palette: the app menu's commands this window offers, and the open document's menu bar commands
    /// that its editor can run now.
    static func presentCommands(target: NibMenuTarget?) {
        var rows: [Row] = []
        for item in NewDefault.menuItems where MenuActions.isEnabled(item.action, target: target)
            && item.action != .sidebarLeft && item.action != .sidebarRight {
            let title = item.fullTitle.replacingOccurrences(of: "\u{2026}", with: "")
            rows.append(Row(title: title, detail: item.keyLabel, symbol: PointerMenuIcons.symbol(for: item.title) ?? "command") { _ in
                MenuActions.perform(item.action, target: target)
            })
        }
        var seen = Set(rows.map(\.title))
        let handlers = documentHandlers()
        for item in MacMenuBar.allItems {
            guard let handler = handlers.first(where: { $0.canRunMenuCommand(item.command) }) else { continue }
            let title = handler.menuTitle(for: item.command) ?? item.title
            guard seen.insert(title).inserted else { continue }
            rows.append(Row(title: title.replacingOccurrences(of: "\u{2026}", with: ""), detail: item.key?.label,
                            symbol: PointerMenuIcons.symbol(for: title) ?? item.command.symbol) { _ in handler.runMenuCommand(item.command) })
        }
        present(QuickSwitcher(mode: .commands, rows: rows))
    }

    /// The menu command handlers from the first responder up (the open document's editor), else the key window's
    /// visible editors.
    private static func documentHandlers() -> [MacMenuCommandHandling] {
        var out: [MacMenuCommandHandling] = []
        var r = FirstResponder.find()
        while let next = r {
            if let h = next as? MacMenuCommandHandling, !out.contains(where: { $0 === h }) { out.append(h) }
            r = next.next
        }
        if out.isEmpty {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            var stack: [UIViewController] = scenes.flatMap(\.windows).filter(\.isKeyWindow).compactMap(\.rootViewController)
            while let vc = stack.popLast() {
                if let h = vc as? MacMenuCommandHandling, vc.viewIfLoaded?.window != nil { out.append(h) }
                stack += vc.children
                if let p = vc.presentedViewController { stack.append(p) }
            }
        }
        return out
    }

    private static func present(_ c: UIViewController) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var top = scenes.flatMap(\.windows).first { $0.isKeyWindow }?.rootViewController
            ?? scenes.first?.windows.first?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        if top is QuickSwitcher { return }
        top?.present(c, animated: true)
    }
}

/// The first responder of the key window, found by sending an action to nil.
@MainActor
enum FirstResponder {
    private static weak var found: UIResponder?

    static func find() -> UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.nibReportFirstResponder(_:)), to: nil, from: nil, for: nil)
        return found
    }

    fileprivate static func report(_ r: UIResponder) { found = r }
}

extension UIResponder {
    @objc func nibReportFirstResponder(_ sender: Any?) { MainActor.assumeIsolated { FirstResponder.report(self) } }
}
