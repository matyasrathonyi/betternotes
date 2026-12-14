import UIKit
import NibEditing

/// Cmd-K in a text document: the smallest link editor. A popover by the selection with the
/// link's text and its address; Return saves, Escape cancels. On a link it edits that link, on a selection it links
/// the selected text, at a caret it inserts a new link. An empty address removes the link. One undo step.
final class TextLinkEditor: UIViewController, UITextFieldDelegate, UIPopoverPresentationControllerDelegate {
    let textField = UITextField()
    let urlField = UITextField()
    private let onSave: (String, String) -> Void

    init(text: String, url: String, onSave: @escaping (_ text: String, _ url: String) -> Void) {
        self.onSave = onSave
        super.init(nibName: nil, bundle: nil)
        textField.text = text
        urlField.text = url
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "textdoc.linkEditor"
        for (field, placeholder, id) in [(textField, "Text", "textdoc.link.text"), (urlField, "Link", "textdoc.link.url")] {
            field.placeholder = placeholder
            field.accessibilityIdentifier = id
            field.borderStyle = .roundedRect
            field.clearButtonMode = .whileEditing
            field.returnKeyType = .done
            field.delegate = self
        }
        urlField.keyboardType = .URL
        urlField.autocapitalizationType = .none
        urlField.autocorrectionType = .no
        urlField.spellCheckingType = .no
        textField.autocorrectionType = .no
        let stack = UIStackView(arrangedSubviews: [textField, urlField])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
        ])
        preferredContentSize = CGSize(width: 320, height: 104)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Text first when there is none yet (a caret), else the address. Again on the next turn: the Mac's popover
        // window is not key yet when it appears.
        let field = textField.text?.isEmpty ?? true ? textField : urlField
        field.becomeFirstResponder()
        DispatchQueue.main.async { [weak field] in
            guard let field, !field.isFirstResponder else { return }
            field.becomeFirstResponder()
        }
    }

    override var keyCommands: [UIKeyCommand]? {
        let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancel))
        escape.wantsPriorityOverSystemBehavior = true
        return [escape]
    }

    @objc private func cancel() { dismiss(animated: true) }

    /// Escape from a hardware keyboard when the text field passes it on instead of the key command.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.key?.keyCode == .keyboardEscape }) { return cancel() }
        super.pressesBegan(presses, with: event)
    }

    func textFieldShouldReturn(_ field: UITextField) -> Bool {
        let text = textField.text ?? "", url = urlField.text ?? ""
        dismiss(animated: true) { [onSave] in onSave(text, url) }
        return false
    }

    // A popover on the iPhone too (the editor is small).
    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        .none
    }
}

extension TextDocumentViewController {
    /// The link under the caret or selection start: its range and address (nil when there is none).
    func linkRange(at location: Int) -> (range: NSRange, url: String)? {
        let s = textView.textStorage
        for at in [location, location - 1] where at >= 0 && at < s.length {
            var r = NSRange()
            if let v = s.attribute(.link, at: at, longestEffectiveRange: &r, in: NSRange(location: 0, length: s.length)) {
                let url = (v as? URL)?.absoluteString ?? (v as? String) ?? ""
                return (r, url)
            }
        }
        return nil
    }

    /// Cmd-K, Format > Link, the phone Format sheet's Link.
    func showLinkEditor() {
        guard canEdit, formatCell == nil else { return }
        let sel = textView.selectedRange
        let ns = textView.textStorage.string as NSString
        var range = sel
        var url = ""
        if let link = linkRange(at: sel.location), sel.length == 0 || NSIntersectionRange(link.range, sel).length == sel.length {
            range = link.range
            url = link.url
        }
        // A selection stays inside its paragraph's text (no break, no block).
        let pr = paragraphRange(at: range.location)
        var content = pr
        if content.length > 0, ns.character(at: NSMaxRange(content) - 1) == 10 { content.length -= 1 }
        guard NSMaxRange(range) <= NSMaxRange(content), !ns.substring(with: range).contains("\u{FFFC}") else { return }
        let editor = TextLinkEditor(text: ns.substring(with: range), url: url) { [weak self] text, url in
            self?.saveLink(range: range, text: text, url: url)
        }
        editor.modalPresentationStyle = .popover
        if let p = editor.popoverPresentationController {
            p.sourceView = textView
            let start = textView.position(from: textView.beginningOfDocument, offset: range.location)
            let end = textView.position(from: textView.beginningOfDocument, offset: NSMaxRange(range))
            if let start, let end, let tr = textView.textRange(from: start, to: end) {
                p.sourceRect = textView.firstRect(for: tr).union(textView.caretRect(for: start))
            }
            p.permittedArrowDirections = [.up, .down]
            p.delegate = editor
        }
        presentOnTop(editor)
    }

    /// The link editor's Save: the text takes the address (none: the link goes), one undo step; the caret after it.
    func saveLink(range: NSRange, text: String, url: String) {
        let storage = textView.textStorage
        guard canEdit, NSMaxRange(range) <= storage.length else { return }
        let address = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = text.isEmpty ? address : text
        guard !label.isEmpty else { textView.becomeFirstResponder(); return }
        var attrs = range.length > 0 ? storage.attributes(at: range.location, effectiveRange: nil) : textView.typingAttributes
        let old = storage.attributedSubstring(from: range)
        let new: NSMutableAttributedString
        // Suggesting: the link is formatting and applies directly; new or changed text is typed as usual instead.
        if editingMode == .suggesting, label != old.string { textView.becomeFirstResponder(); return }
        if label == old.string {
            new = NSMutableAttributedString(attributedString: old)
        } else {
            attrs[.link] = nil
            new = NSMutableAttributedString(string: label, attributes: attrs)
        }
        let full = NSRange(location: 0, length: new.length)
        if address.isEmpty {
            new.removeAttribute(.link, range: full)
        } else {
            let fixed = address.contains(":") ? address : "https://" + address
            guard let u = URL(string: fixed) else { textView.becomeFirstResponder(); return }
            new.addAttribute(.link, value: u, range: full)
        }
        var typing = textView.typingAttributes
        typing[.link] = nil
        replaceForMarkdown(range, with: new, selection: NSRange(location: range.location + new.length, length: 0),
                           typing: typing, trailing: nil, name: address.isEmpty ? "Remove Link" : "Link")
        textView.becomeFirstResponder()
    }
}
