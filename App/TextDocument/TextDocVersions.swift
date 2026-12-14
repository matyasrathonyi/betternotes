import UIKit
import NibFormat
import NibStore

/// Version history (NibStore TextVersions.swift): the list of kept versions, a
/// read-only preview, Restore (the current document is kept first, then the version becomes current as one undo step;
/// later versions stay), and Name Current Version.
extension TextDocumentViewController {
    func showVersionHistory() {
        let list = TextVersionsController(editor: self)
        if InputStyleMode.isPointerFirst {
            let nav = UINavigationController(rootViewController: list)
            nav.preferredContentSize = CGSize(width: 360, height: 460)
            PointerPanel.configure(nav, from: moreButton, edge: .trailing)
            presentOnTop(nav)
        } else {
            let nav = UINavigationController(rootViewController: list)
            nav.modalPresentationStyle = .formSheet
            presentOnTop(nav)
        }
    }

    func versionList() async -> [TextVersionInfo] {
        (try? await package?.versions()) ?? []
    }

    func versionDocument(_ id: String) async -> TextDocument? {
        try? await package?.version(id).document
    }

    /// Saves, then keeps the saved document as a named version.
    func nameCurrentVersion(_ name: String) async -> Bool {
        guard isWritable, let package else { return false }
        do {
            try await saveNow()
            try await package.keepVersion(name: name, reason: .named)
            return true
        } catch {
            showError("The version could not be kept.")
            return false
        }
    }

    /// Restores a version: the current document is saved and kept as a version first, then the editor takes the
    /// version's blocks, page setup, comments and suggestions as one undo step, and saves.
    func restoreVersion(_ id: String) async -> Bool {
        // Only in Editing: Suggesting would need the whole replace as suggestions, Viewing is read only.
        guard isWritable, let package, editingMode == .editing else { return false }
        let version: TextVersion
        do {
            version = try await package.version(id)
            guard !version.document.access().isReadOnly else {
                showError("This version needs a newer Betternotes. Nothing was changed.")
                return false
            }
            try await saveNow()
            try await package.keepVersion(reason: .beforeRestore)
        } catch {
            showError("The version could not be restored. Nothing was changed.")
            return false
        }
        replaceDocument(with: version.document, actionName: "Restore Version")
        do {
            try await saveNow()
        } catch {
            showError("The version was restored but could not be saved yet. Betternotes tries again with the next change.")
        }
        return true
    }

    /// The whole text replaced by `doc` (and its page setup, comments, suggestions); undo puts the previous one back
    /// when the text is still what the replace left.
    func replaceDocument(with doc: TextDocument, actionName: String) {
        let storage = textView.textStorage
        let old = NSAttributedString(attributedString: storage)
        let state = (pageFormat, comments, suggestions, markdownTypingMode)
        let new = TextStyles.attributedString(doc, assetRoot: url)
        storage.setAttributedString(new)
        comments = doc.comments
        suggestions = doc.suggestions
        applyRestoredPage(doc.page)
        applyRestoredKind(doc.markdownTyping)
        attachHosts()
        textView.selectedRange = NSRange(location: 0, length: 0)
        let expected = new.string
        activeUndo.registerUndo(withTarget: self) { me in
            // Undo puts the old comments and suggestions back too, so it only runs while nothing changed since.
            guard me.textView.textStorage.string == expected, me.comments == doc.comments,
                  me.suggestions == doc.suggestions else {
                me.showError("The document changed since the restore, so it was not undone.")
                me.dropUndoHistory()
                return
            }
            var back = TextDocument(blocks: [])
            back.page = state.0
            back.comments = state.1
            back.suggestions = state.2
            back.markdownTyping = state.3
            me.replaceDocument(withText: old, state: back, actionName: actionName)
        }
        activeUndo.setActionName(actionName)
        afterWholeReplace()
    }

    /// Undo and redo of a whole replace: the saved attributed text and records.
    private func replaceDocument(withText text: NSAttributedString, state: TextDocument, actionName: String) {
        let storage = textView.textStorage
        let old = NSAttributedString(attributedString: storage)
        let previous = (pageFormat, comments, suggestions, markdownTypingMode)
        storage.setAttributedString(text)
        comments = state.comments
        suggestions = state.suggestions
        applyRestoredPage(state.page)
        applyRestoredKind(state.markdownTyping)
        attachHosts()
        textView.selectedRange = NSRange(location: 0, length: 0)
        let expected = text.string
        let records = (state.comments, state.suggestions)
        activeUndo.registerUndo(withTarget: self) { me in
            guard me.textView.textStorage.string == expected, me.comments == records.0, me.suggestions == records.1 else {
                me.showError("The document changed since, so it was not changed back.")
                me.dropUndoHistory()
                return
            }
            var back = TextDocument(blocks: [])
            back.page = previous.0
            back.comments = previous.1
            back.suggestions = previous.2
            back.markdownTyping = previous.3
            me.replaceDocument(withText: old, state: back, actionName: actionName)
        }
        activeUndo.setActionName(actionName)
        afterWholeReplace()
    }

    /// After a refused whole replace the steps below it were made on other text: they would edit the wrong ranges.
    private func dropUndoHistory() {
        DispatchQueue.main.async { [weak self] in
            self?.activeUndo.removeAllActions()
            self?.updateUndo()
        }
    }

    private func afterWholeReplace() {
        if storageEndsWithNewline { trailingAttributes = TextStyles.attributes(for: TextBlock(type: .paragraph)) }
        relayout()
        redrawMarks()
        updateHint()
        docSidebar.setNeedsReload()
        markEdited()
        finder.documentChanged()
        liveCount.setNeedsUpdate()
        reloadCommentPanels()
    }

    private var storageEndsWithNewline: Bool {
        let s = textView.textStorage
        return s.length > 0 && (s.string as NSString).character(at: s.length - 1) == 10
    }
}

/// The versions, newest first, under the current one.
final class TextVersionsController: UITableViewController {
    private weak var editor: TextDocumentViewController?
    private var versions: [TextVersionInfo] = []

    init(editor: TextDocumentViewController) {
        self.editor = editor
        super.init(style: .insetGrouped)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Version History"
        tableView.accessibilityIdentifier = "textdoc.versions"
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        let name = UIBarButtonItem(title: "Name Version", primaryAction: UIAction { [weak self] _ in self?.askName() })
        name.accessibilityIdentifier = "textdoc.versions.name"
        name.isEnabled = editor?.isWritable ?? false
        navigationItem.rightBarButtonItem = name
        reload()
    }

    func reload() {
        Task { @MainActor in
            versions = await editor?.versionList() ?? []
            tableView.reloadData()
        }
    }

    private func askName() {
        let alert = UIAlertController(title: "Name Current Version", message: "Keeps what is open now in the history under this name.", preferredStyle: .alert)
        alert.addTextField { f in
            f.placeholder = "Name"
            f.accessibilityIdentifier = "textdoc.versions.nameField"
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self, weak alert] _ in
            let text = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, let self else { return }
            Task { @MainActor in
                if await self.editor?.nameCurrentVersion(text) == true { self.reload() }
            }
        })
        present(alert, animated: true)
    }

    static func title(_ v: TextVersionInfo) -> String {
        v.name ?? v.created.formatted(date: .abbreviated, time: .shortened)
    }

    static func detail(_ v: TextVersionInfo) -> String {
        let kind = switch v.reason {
        case .auto: "Automatic"
        case .named: "Named"
        case .beforeRestore: "Kept before a restore"
        }
        return v.name == nil ? kind : "\(kind), \(v.created.formatted(date: .abbreviated, time: .shortened))"
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { section == 0 ? 1 : versions.count }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 1 ? "Versions are kept inside the document, up to \(TextVersionPolicy.maxCount)." : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell()
        var c = UIListContentConfiguration.subtitleCell()
        if indexPath.section == 0 {
            c.text = "Current Version"
            c.secondaryText = "What is open now"
            cell.selectionStyle = .none
        } else {
            let v = versions[indexPath.row]
            c.text = Self.title(v)
            c.secondaryText = Self.detail(v)
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "textdoc.versions.row.\(indexPath.row)"
        }
        c.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = c
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 1, let editor else { return }
        navigationController?.pushViewController(TextVersionPreviewController(editor: editor, version: versions[indexPath.row]), animated: true)
    }
}

/// One version, read only, with Restore This Version.
final class TextVersionPreviewController: UIViewController {
    private weak var editor: TextDocumentViewController?
    private let version: TextVersionInfo
    private let text = UITextView()

    init(editor: TextDocumentViewController, version: TextVersionInfo) {
        self.editor = editor
        self.version = version
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = TextVersionsController.title(version)
        view.backgroundColor = TextDocumentViewController.pageColor
        text.isEditable = false
        text.accessibilityIdentifier = "textdoc.versions.preview"
        text.textContainerInset = UIEdgeInsets(top: 20, left: 20, bottom: 40, right: 20)
        text.backgroundColor = .clear
        text.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(text)
        NSLayoutConstraint.activate([
            text.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            text.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            text.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            text.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        let restore = UIBarButtonItem(title: "Restore", primaryAction: UIAction { [weak self] _ in self?.confirmRestore() })
        restore.accessibilityIdentifier = "textdoc.versions.restore"
        restore.isEnabled = (editor?.isWritable ?? false) && editor?.editingMode == .editing
        navigationItem.rightBarButtonItem = restore
        Task { @MainActor in
            guard let doc = await editor?.versionDocument(version.id) else {
                text.text = "This version could not be read."
                return
            }
            text.attributedText = TextStyles.attributedString(doc.withoutSuggestions, assetRoot: editor?.url)
        }
    }

    private func confirmRestore() {
        let alert = UIAlertController(title: "Restore this version?",
                                      message: "The current document is kept in the history first.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Restore", style: .default) { [weak self] _ in
            guard let self, let editor else { return }
            let id = version.id
            Task { @MainActor in
                if await editor.restoreVersion(id) { self.navigationController?.dismiss(animated: true) }
            }
        })
        present(alert, animated: true)
    }
}
