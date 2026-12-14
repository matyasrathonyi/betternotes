import UIKit
import NibFormat
import NibEditing
import NibInk
import NibInkFile

/// Lasso Convert and Edit Handwriting:
/// the selected handwriting read on the device (Vision on Nib's raster of the strokes, as search reads it;
/// nothing leaves the device) and turned into a text box in its place. The bar's A|
/// button and Edit Handwriting open the recognised text for checking first; Convert > Text converts
/// at once.
extension ObjectsController {
    /// The selected strokes that are handwriting (highlighter strokes are not converted, nor the outline of a filled
    /// shape: it is a drawing, and Convert left its fill behind).
    func handwritingStrokes(_ sel: Selection) -> (indices: IndexSet, strokes: NibDrawing) {
        guard !sel.strokes.isEmpty, let d = ink(sel) else { return ([], NibDrawing()) }
        let picked = IndexSet(looseStrokes(sel).filter { d.strokes.indices.contains($0) && d.strokes[$0].tool != .highlighter })
        return (picked, d.subset(picked))
    }

    var selectionHasHandwriting: Bool {
        guard let sel = selection else { return false }
        return !handwritingStrokes(sel).strokes.isEmpty
    }

    /// The text of `ink`, read on the device by Vision on Nib's raster of the strokes, one read
    /// (`HandwritingRecognizer.visionOneRead`; search merges two). Nothing leaves the device.
    static func recognizedText(_ ink: NibDrawing) async -> String {
        let vision = await HandwritingRecognizer.visionOneRead(InkOCRRaster.readable(ink.strokes))
        return vision.lines.map(\.text).joined(separator: "\n")
    }

    /// Convert > Text: the handwriting becomes a text box at once.
    func convertSelectionToText() {
        guard let sel = selection else { return }
        let (indices, strokes) = handwritingStrokes(sel)
        guard !strokes.isEmpty else { return }
        let revision = sel.revision
        Task { [weak self] in
            let text = await Self.recognizedText(strokes)
            guard let self, let now = selection, now.pageID == sel.pageID, now.revision == revision else { return }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return host.showError("Betternotes could not read this handwriting.")
            }
            replaceInk(indices, strokes: strokes, on: sel.pageID, with: text)
        }
    }

    /// The A| button and Edit Handwriting: the recognised text in a small editor, then Convert.
    func showEditHandwriting(from anchor: UIView) {
        guard let sel = selection else { return }
        let (indices, strokes) = handwritingStrokes(sel)
        guard !strokes.isEmpty else { return }
        let revision = sel.revision
        let vc = HandwritingTextPopover { [weak self] text in
            guard let self, let now = selection, now.pageID == sel.pageID, now.revision == revision else { return }
            replaceInk(indices, strokes: strokes, on: sel.pageID, with: text)
        }
        popover(vc, from: anchor, arrow: [.up, .down])
        Task { [weak vc] in
            let text = await Self.recognizedText(strokes)
            vc?.show(text)
        }
    }

    /// One undo step: the strokes go, a text box with `text` takes their place (their colour, a size
    /// from their line height), selected.
    func replaceInk(_ indices: IndexSet, strokes: NibDrawing, on pageID: PageID, with text: String) {
        guard let session, let i = session.index(of: pageID), var d = ink(of: session.pages[i]), !strokes.isEmpty,
              var o = session.pages[i].objects, session.pages[i].objectsWritable else {
            return host.showError("This page cannot be changed.")
        }
        let bounds = strokes.bounds
        let lines = max(1, text.components(separatedBy: .newlines).count)
        var style = textDefaults.style
        style.size = min(48, max(12, ((bounds.height / CGFloat(lines)) * 0.62).rounded()))
        let c = strokes.strokes[0].color
        style.rgba = RGBA(red: c.r, green: c.g, blue: c.b, alpha: c.a)
        let width = max(bounds.width + 2 * style.padding, style.size * 2)
        var t = TextObject(header: ObjectHeader(z: "a0", frame: Rect(x: bounds.minX - style.padding, y: bounds.minY,
                                                                    w: width, h: 10)), text: text, style: style)
        t.header.frame.h = fittedHeight(t, width: width)
        d.remove(indices)
        do { try PageObjectEditing.insert(.text(t), into: &o, placement: .aboveInk) } catch { return }
        clearSelection()
        guard commit(pageID, ink: d, objects: o, actionName: "Convert to Text"), let j = session.index(of: pageID) else { return }
        setMode(.lasso)
        setSelection(singleSelection(t.header.id, kind: .text, page: session.pages[j], session: session))
    }

    /// Lasso More: `Convert` > `Text`, `Math`. Nib has no on-device math recogniser yet,
    /// so Math is shown dimmed, as unbuilt rows are elsewhere.
    func convertMenu() -> UIMenu {
        UIMenu(title: "Convert", image: NibIcon.image("character.textbox"), children: [
            UIAction(title: "Text", image: NibIcon.image("text.cursor")) { [weak self] _ in self?.convertSelectionToText() },
            UIAction(title: "Math", image: NibIcon.image("x.squareroot"), attributes: .disabled) { _ in },
        ])
    }
}

/// Edit Handwriting: the recognised text, editable, with Convert (to a text box) and Copy.
final class HandwritingTextPopover: UIViewController {
    private let onConvert: (String) -> Void
    private let textView = UITextView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let convert = UIButton(type: .system)

    init(onConvert: @escaping (String) -> Void) {
        self.onConvert = onConvert
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 340, height: 220)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = EditorPalette.surround
        let title = UILabel()
        title.text = "Edit Handwriting"
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textAlignment = .center
        textView.font = .systemFont(ofSize: 17)
        textView.backgroundColor = EditorPalette.card
        textView.layer.cornerRadius = 10
        textView.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        textView.accessibilityIdentifier = "handwriting.text"
        textView.isEditable = false
        var c = UIButton.Configuration.filled()
        c.title = "Convert to Text"
        c.cornerStyle = .capsule
        convert.configuration = c
        convert.isEnabled = false
        convert.accessibilityIdentifier = "handwriting.convert"
        convert.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let text = textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
            PopoverMotion.dismiss(self)
            if !text.isEmpty { onConvert(text) }
        }, for: .primaryActionTriggered)
        var cc = UIButton.Configuration.gray()
        cc.title = "Copy"
        cc.cornerStyle = .capsule
        let copy = UIButton(configuration: cc, primaryAction: UIAction { [weak self] _ in
            UIPasteboard.general.string = self?.textView.text
        })
        let buttons = UIStackView(arrangedSubviews: [copy, convert])
        buttons.spacing = 10
        buttons.distribution = .fillProportionally
        let stack = UIStackView(arrangedSubviews: [title, textView, buttons])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.startAnimating()
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),
            buttons.heightAnchor.constraint(equalToConstant: 40),
            spinner.centerXAnchor.constraint(equalTo: textView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: textView.centerYAnchor),
        ])
    }

    /// The recogniser's text arrived (empty when nothing was read).
    func show(_ text: String) {
        loadViewIfNeeded()
        spinner.stopAnimating()
        spinner.isHidden = true
        textView.isEditable = true
        textView.text = text.isEmpty ? "" : text
        convert.isEnabled = !text.isEmpty
        if text.isEmpty { textView.text = "No handwriting recognised." ; textView.textColor = .secondaryLabel }
        textView.delegate = self
    }
}

extension HandwritingTextPopover: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
        textView.textColor = .label
        convert.isEnabled = !textView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
