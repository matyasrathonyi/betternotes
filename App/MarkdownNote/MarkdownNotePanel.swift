import UIKit
import NibVault

/// Outline, Backlinks and Tags for a Markdown note (`MarkdownSidePanel`): a column at the right on the Mac and the
/// iPad, a sheet on the iPhone. The toolbar button and View > Show Sidebar toggle it; each window remembers it.
extension MarkdownNoteViewController {
    private static var panelKey = 0
    private static var observerKey = 0
    static let panelShownKey = "nib.markdown.panel"

    var panel: MarkdownSidePanel? {
        get { objc_getAssociatedObject(self, &Self.panelKey) as? MarkdownSidePanel }
        set { objc_setAssociatedObject(self, &Self.panelKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    var isPanelShown: Bool { panel?.window != nil }

    /// The toolbar button, before Source Mode.
    func installPanelButton() {
        let button = ChromeButton.make(symbol: "sidebar.right", id: "mdnote.panelButton", label: "Outline and Backlinks",
                                       pointSize: 17)
        button.addAction(UIAction { [weak self] _ in self?.togglePanel() }, for: .primaryActionTriggered)
        ChromeButton.size(button, 36, 36)
        (modeButton.superview as? UIStackView)?.insertArrangedSubview(button, at: 0)
        let token = NotificationCenter.default.addObserver(forName: VaultLibrary.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadPanel() }
        }
        objc_setAssociatedObject(self, &Self.observerKey, ObserverBox(token), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    @objc func togglePanel() {
        if PhoneLayout.isOn { return presentPanelSheet() }
        setPanel(shown: !isPanelShown)
    }

    func setPanel(shown: Bool) {
        if let session = view.window?.windowScene?.session {
            var info = session.userInfo ?? [:]
            info[Self.panelShownKey] = shown
            session.userInfo = info
        }
        guard shown != isPanelShown else { return }
        let trailing = view.constraints.first { ($0.firstItem as? UIView) === textView && $0.firstAttribute == .trailing }
        if shown {
            let p = makePanel()
            p.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(p)
            trailing?.isActive = false
            NSLayoutConstraint.activate([
                p.topAnchor.constraint(equalTo: toolRow.bottomAnchor),
                p.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                p.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                p.widthAnchor.constraint(equalToConstant: MarkdownSidePanel.width),
                textView.trailingAnchor.constraint(equalTo: p.leadingAnchor),
            ])
            panel = p
            reloadPanel()
        } else {
            panel?.removeFromSuperview()
            panel = nil
            if !view.constraints.contains(where: { ($0.firstItem as? UIView) === textView && $0.firstAttribute == .trailing && $0.isActive }) {
                textView.trailingAnchor.constraint(equalTo: view.trailingAnchor).isActive = true
            }
        }
        view.setNeedsLayout()
    }

    /// The window's last choice, once the note is open.
    func restorePanel() {
        guard !PhoneLayout.isOn, view.window?.windowScene?.session.userInfo?[Self.panelShownKey] as? Bool == true else { return }
        setPanel(shown: true)
    }

    private func makePanel() -> MarkdownSidePanel {
        let p = MarkdownSidePanel()
        p.onClose = { [weak self] in
            guard let self else { return }
            if PhoneLayout.isOn { self.dismiss(animated: true) } else { self.setPanel(shown: false) }
        }
        p.onHeading = { [weak self] h in
            guard let self else { return }
            if PhoneLayout.isOn { self.dismiss(animated: true) }
            self.jump(to: NSRange(location: h.location, length: 0))
        }
        p.onMention = { [weak self] m in
            guard let self, let vault = self.vault else { return }
            if PhoneLayout.isOn { self.dismiss(animated: true) }
            self.navigate(to: m.source, select: NSRange(location: m.location, length: 0), in: vault)
        }
        p.onTag = { [weak self] tag, cell in self?.showTagged(tag, from: cell) }
        return p
    }

    private func presentPanelSheet() {
        let p = makePanel()
        let host = UIViewController()
        host.view = p
        host.modalPresentationStyle = .pageSheet
        host.sheetPresentationController?.detents = [.medium(), .large()]
        host.sheetPresentationController?.prefersGrabberVisible = true
        panel = p
        reloadPanel()
        presentOnTop(host)
    }

    /// Outline from the text as it is now; backlinks and tags from the index, with each link's line read from its note.
    func reloadPanel() {
        guard let panel, let vault else { return }
        let source = vault.relativePath(of: file?.url ?? url)
        let headings = VaultNote(path: source ?? "", document: document).headings
        let tags = vault.index.tagCounts()
        let backlinks = source.map { vault.index.backlinks(to: $0).filter { $0.source != source } } ?? []
        panel.update(headings: headings, mentions: backlinks.map {
            .init(source: $0.source, location: $0.link.range.location, context: "")
        }, tags: tags)
        guard !backlinks.isEmpty else { return }
        let root = vault.rootURL
        Task.detached(priority: .userInitiated) { [weak panel] in
            var texts: [String: [Substring]] = [:]
            var out: [MarkdownSidePanel.Mention] = []
            for b in backlinks {
                if texts[b.source] == nil {
                    let data = (try? Data(contentsOf: root.appending(path: b.source))) ?? Data()
                    texts[b.source] = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
                }
                let lines = texts[b.source] ?? []
                let line = b.link.line < lines.count ? lines[b.link.line].trimmingCharacters(in: .whitespaces) : ""
                out.append(.init(source: b.source, location: b.link.range.location, context: String(line.prefix(240))))
            }
            await MainActor.run { panel?.update(headings: headings, mentions: out, tags: tags) }
        }
    }

    /// The outline follows typing (at most twice a second).
    func panelTextChanged() {
        guard panel != nil else { return }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(reloadPanelNow), object: nil)
        perform(#selector(reloadPanelNow), with: nil, afterDelay: 0.5)
    }

    @objc private func reloadPanelNow() { reloadPanel() }
}

private final class ObserverBox {
    nonisolated(unsafe) let token: NSObjectProtocol
    init(_ token: NSObjectProtocol) { self.token = token }
    deinit { NotificationCenter.default.removeObserver(token) }
}
