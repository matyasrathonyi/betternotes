import SwiftUI
import UIKit
import NibFormat
import NibStore
import NibInk
import NibInkFile

/// Lasso > More > Create Card: the selection becomes one side of a new card in a study set, with
/// a link back to the page. Create Card sits in the lasso's More menu after the other "make something
/// from this selection" rows (Take Screenshot, Create Element).
///
/// What a selection becomes: only handwriting stays handwriting (moved and, if needed, scaled onto the
/// card); only text boxes become typed text; anything else (images, shapes, a mix) a picture of the
/// selection.
struct CardCapture {
    var side: CardSide
    var files: [String: Data]
    var preview: UIImage?
    var source: CardSource
}

extension EditorViewController {
    /// Builds the capture from the current lasso selection and shows the Create Card sheet.
    func createStudyCard() {
        guard let sel = objects.selection, let session, let i = session.index(of: sel.pageID),
              let tabs = host as? EditorTabsController else { return }
        let page = session.pages[i]
        let selected = objects.selectedInk(sel)
        let items = objects.selectedItems()
        let preview = objects.selectionImage(sel, page: page, scale: 2, opaque: true)
        var side = CardSide()
        var files: [String: Data] = [:]
        let texts = items.compactMap { item -> String? in
            if case .text(let t) = item { return t.text } else { return nil }
        }
        // The card keeps Nib's model of the selected strokes, as the page holds them.
        let ink = selected.isEmpty ? NibDrawing() : CardInk.fitOnCard(selected)
        if items.isEmpty, CardInk.isStorable(ink) {
            let data = CardInk.encode(ink)
            let path = CardInk.path(for: data)
            files[path] = data
            side.ink = path
        } else if selected.isEmpty, !texts.isEmpty, texts.count == items.count {
            side.text = texts.joined(separator: "\n")
        } else if let png = objects.selectionImage(sel, page: page, scale: 2, opaque: false)?.pngData() {
            let path = "\(NibFormat.assetsFolder)/\(SHA.hex(png)).png"
            files[path] = png
            side.image = path
        }
        guard !side.isEmpty else { return }
        let b = sel.bounds
        let source = CardSource(notebookID: session.notebookID, pageID: sel.pageID, title: session.title, pageNumber: i + 1,
                                rect: Rect(x: Double(b.minX), y: Double(b.minY), w: Double(b.width), h: Double(b.height)))
        let capture = CardCapture(side: side, files: files, preview: preview, source: source)
        let store = tabs.store
        let sets = store.studySets
        let sheet = UIHostingController(rootView: AnyView(EmptyView()))
        sheet.rootView = AnyView(CreateCardSheet(capture: capture, sets: sets.map { CreateCardSheet.SetChoice(id: $0.entry.relativePath, title: $0.title, url: $0.url) },
                                                 onCancel: { [weak sheet] in sheet?.dismiss(animated: true) },
                                                 onCreate: { [weak self, weak sheet] choice, asBack, otherText in
            sheet?.dismiss(animated: true)
            self?.addCard(capture, to: choice, asBack: asBack, otherText: otherText, store: store, seam: tabs.seam)
        }))
        sheet.modalPresentationStyle = .formSheet
        // Tall enough for two sets, New Study Set and the source note (620 cut the list).
        sheet.preferredContentSize = CGSize(width: 540, height: 695)   // the source note is footer text
        presentOnTop(sheet)
    }

    private func addCard(_ capture: CardCapture, to choice: CreateCardSheet.SetChoice?, asBack: Bool, otherText: String,
                         store: LibraryStore, seam: EditorSeam) {
        let other = otherText.trimmingCharacters(in: .whitespacesAndNewlines)
        var card = StudyCard(source: capture.source)
        if asBack {
            card.back = capture.side
            if !other.isEmpty { card.front.text = other }
        } else {
            card.front = capture.side
            if !other.isEmpty { card.back.text = other }
        }
        Task {
            if let choice {
                let run = { [weak self] in
                    Task {
                        do {
                            try await StudySetPackage.append([card], files: capture.files, to: choice.url, root: store.root)
                            NotificationCenter.default.post(name: StudySetViewController.didChangeOnDisk, object: choice.url)
                            self?.showCardAdded(choice.title)
                        } catch {
                            self?.showError("Betternotes could not add the card to \u{201C}\(choice.title)\u{201D}: \(error.localizedDescription)")
                        }
                    }
                }
                if PackageFiles.needsUnlock(choice.url) {
                    store.withUnlocked(choice.url, title: choice.title, in: seam, message: "Enter your password to add a card to it.") { run() }
                } else {
                    run()
                }
            } else {
                // New Study Set, next to the notebook, named after it.
                let folder = host?.tabs.tab(tabID)?.folderPath ?? ""
                let title = "\(capture.source.title ?? "Notes") Cards"
                if await store.createStudySet(in: folder, title: title, set: StudySet(cards: [card]), files: capture.files,
                                              seam: nil, open: false) != nil {
                    showCardAdded(title)
                }
            }
        }
    }

    /// A short note under the tool row: "Card added to Spanish".
    func showCardAdded(_ title: String) {
        let label = PaddedLabel()
        label.text = "Card added to \u{201C}\(title)\u{201D}"
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = .label
        label.backgroundColor = EditorPalette.capsule
        label.layer.cornerRadius = 18
        label.layer.masksToBounds = true
        label.accessibilityIdentifier = "studyset.cardAdded"
        label.translatesAutoresizingMaskIntoConstraints = false
        label.alpha = 0
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 110),
            label.heightAnchor.constraint(equalToConstant: 36),
        ])
        // The fade out starts after the fade in ends (both at once, the delayed one began from the fade in's first
        // frame now that animations begin from what shows, `NibMotion.interruptible`). Out at 2.2 s as before.
        NibMotion.animate(NibMotion.panel) { label.alpha = 1 } completion: { _ in
            NibMotion.animate(NibMotion.panel, delay: 2.2 - NibMotion.panel) { label.alpha = 0 } completion: { _ in
                label.removeFromSuperview()
            }
        }
    }
}

final class PaddedLabel: UILabel {
    override var intrinsicContentSize: CGSize {
        let s = super.intrinsicContentSize
        return CGSize(width: s.width + 36, height: s.height)
    }

    override func drawText(in rect: CGRect) { super.drawText(in: rect.insetBy(dx: 18, dy: 0)) }
}

/// The Create Card sheet: a preview of the selection, which study set (or a new one), whether the
/// selection is the front or the back, and optional text for the other side.
struct CreateCardSheet: View {
    struct SetChoice: Identifiable, Hashable {
        let id: String
        let title: String
        let url: URL
    }

    let capture: CardCapture
    let sets: [SetChoice]
    let onCancel: () -> Void
    let onCreate: (SetChoice?, Bool, String) -> Void
    @State private var selected: String
    @State private var side = 0
    @State private var other = ""
    private static let newID = "__new__"

    init(capture: CardCapture, sets: [SetChoice], onCancel: @escaping () -> Void, onCreate: @escaping (SetChoice?, Bool, String) -> Void) {
        self.capture = capture
        self.sets = sets
        self.onCancel = onCancel
        self.onCreate = onCreate
        _selected = State(initialValue: sets.first?.id ?? Self.newID)
    }

    var body: some View {
        NavigationStack {
            Form {
                // The segmented control says what the selection becomes, under
                // its own header, and the field below is always the other side, named for it. The
                // source note is the list's footer text, not a filled row.
                Section {
                    if let preview = capture.preview {
                        Image(uiImage: preview)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 150)
                            .padding(.vertical, 6)
                            .accessibilityLabel("Selection")
                    }
                    Picker("Use Selection As", selection: $side) {
                        Text("Front").tag(0)
                        Text("Back").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("createCard.side")
                } header: {
                    Text("Use Selection As")
                }
                Section(side == 0 ? "Type the Back" : "Type the Front") {
                    TextField("Optional", text: $other, axis: .vertical)
                        .lineLimit(1...4)
                        .accessibilityIdentifier("createCard.other")
                }
                Section {
                    Picker("Study Set", selection: $selected) {
                        ForEach(sets) { s in Text(s.title).tag(s.id) }
                        Text("New Study Set").tag(Self.newID)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .accessibilityIdentifier("createCard.set")
                } header: {
                    Text("Add to Study Set")
                } footer: {
                    Text("The card links back to \(CardSourceText.text(capture.source)).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Create Card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // The round X and check of every Nib sheet, not text capsules.
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close, action: onCancel)
                        .accessibilityIdentifier("createCard.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        onCreate(sets.first { $0.id == selected }, side == 1, other)
                    }
                    .tint(Color.nibConfirm) // the sheets' pale confirm check
                    .accessibilityLabel("Create")
                    .accessibilityIdentifier("createCard.create")
                }
            }
        }
    }
}

enum CardSourceText {
    static func text(_ s: CardSource) -> String {
        let title = s.title ?? "the notebook"
        return s.pageNumber.map { "\(title), page \($0)" } ?? title
    }
}

extension ObjectsController {
    /// The hook in the lasso More menu: Create Card, in notebooks only (the editor that hosts this
    /// controller makes the card).
    func createCardRow() -> [UIMenuElement] {
        guard let editor = hostView.next as? EditorViewController, !editor.isViewOnly else { return [] }
        let action = UIAction(title: "Create Card", image: NibIcon.image("studyset")) { [weak editor] _ in
            editor?.createStudyCard()
        }
        action.accessibilityIdentifier = "selection.createCard"
        return [action]
    }
}
