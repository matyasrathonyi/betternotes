import UIKit
import NibEditing

/// The Export sheet: `Export All Pages` or `Export This Page`, a
/// close button and a blue check, three format cards (`PDF` Flattened, `Image`, and Nib's own
/// format), the PDF helper text, `Show Options` / `Hide Options`, the
/// filename and the format's switches. While exporting, the check becomes a spinner with the page
/// count, and the close button cancels.
///
/// The sheet only collects options and shows progress; `onExport` does the work (NotebookExport).
final class ExportSheetController: UIViewController {
    typealias Options = NotebookExport.Options

    var options: Options
    private let titleText: String
    /// Called with the options when the check is tapped. It reports progress through `setProgress`
    /// and finishes with `finish()`.
    var onExport: ((Options) -> Void)?
    /// Close while exporting.
    var onCancel: (() -> Void)?

    private let closeButton = UIButton(type: .system)
    private let checkButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let progressLabel = UILabel()
    private let titleLabel = UILabel()
    private var cards: [Options.Format: FormatCard] = [:]
    /// The cards in order, and the rows they are laid out in for the sheet's width (`ExportCardRows`): one row on
    /// iPad, two on a phone when the cards would be too narrow.
    private var cardOrder: [FormatCard] = []
    private let cardGrid = UIStackView()
    private var cardRowsShown: [Int] = []
    private let helper = UILabel()
    private let toggleOptions = UIButton(type: .system)
    private let optionsStack = UIStackView()
    private let filenameField = UITextField()
    private let switchesBox = UIStackView()
    private var showOptions = false
    private(set) var isExporting = false
    /// The PDF Data Format page, pushed inside the sheet over the options.
    private let formatPage = UIView()
    private let formatRows = UIStackView()

    /// The format cards shown, in order. The library shows the first three; the editor adds Nib Ink.
    private let formats: [Options.Format]
    private let content = UIStackView()

    init(title: String, options: Options, defaultFilename: String, style: UIUserInterfaceStyle = .dark,
         formats: [Options.Format] = [.pdf, .image, .nib]) {
        self.titleText = title
        self.options = options
        // Nib Ink JSON is a developer format, shown only to UI tests (DEBUG with
        // `-NibTestHooks`), never in the user's sheet.
        let shown = EditorTestHooks.isEnabled ? formats : formats.filter { $0 != .nibInk }
        self.formats = shown.isEmpty ? [.pdf] : shown
        if !self.formats.contains(options.format) { self.options.format = self.formats[0] }
        super.init(nibName: nil, bundle: nil)
        filenameField.placeholder = defaultFilename
        filenameField.text = options.filename.isEmpty ? nil : options.filename
        modalPresentationStyle = .formSheet
        preferredContentSize = CGSize(width: 536, height: 313)
        overrideUserInterfaceStyle = style
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = EditorPalette.panel
        view.accessibilityIdentifier = "export.sheet"

        func circle(_ b: UIButton, symbol: String, filled: Bool, id: String, label: String) {
            var c = filled ? UIButton.Configuration.filled() : UIButton.Configuration.gray()
            c.image = NibIcon.image(symbol)
            c.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .light)
            c.cornerStyle = .capsule
            if filled { c.baseBackgroundColor = NibPalette.confirm; c.baseForegroundColor = NibPalette.confirmGlyph }
            b.configuration = c
            b.accessibilityIdentifier = id
            b.accessibilityLabel = label
        }
        circle(closeButton, symbol: "xmark", filled: false, id: "export.close", label: "Close")
        circle(checkButton, symbol: "checkmark", filled: true, id: "export.confirm", label: "Export")
        closeButton.addAction(UIAction { [weak self] _ in self?.closeTapped() }, for: .primaryActionTriggered)
        checkButton.addAction(UIAction { [weak self] _ in self?.confirmTapped() }, for: .primaryActionTriggered)

        titleLabel.text = titleText
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textAlignment = .center
        progressLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        progressLabel.textColor = NibPalette.secondaryText
        progressLabel.textAlignment = .center
        progressLabel.isHidden = true
        progressLabel.accessibilityIdentifier = "export.progress"
        spinner.hidesWhenStopped = true

        // 157.5 x 90 pt cards 16 pt apart and 16 pt in (were 154 x 88, 15 apart, 22 in).
        cardGrid.axis = .vertical
        cardGrid.spacing = CGFloat(ExportCardRows.spacing)
        // The id keeps the old name ("Nib"), the card shows "Betternotes File".
        // Each format keeps its hue; `ink` is the selected card's text, icon and (light) ring,
        // a deeper shade in light and a lighter one in dark so it reaches 4.5:1 on the tinted fill (PDF was 2.54:1).
        let all: [(Options.Format, String, String, String?, String, UIColor, UIColor)] = [
            (.pdf, "PDF", "PDF", "Merged", "doc.richtext", UIColor.systemRed,
             FormatCard.ink(light: 0xB3001A, dark: 0xFF7A7C, tint: .systemRed)),
            (.image, "Image", "Image", nil, "image", UIColor.systemTeal,
             FormatCard.ink(light: 0x006A73, dark: nil, tint: .systemTeal)),
            (.nib, "Nib", "Betternotes File", nil, "notebook", UIColor(red: 0.55, green: 0.62, blue: 0.72, alpha: 1),
             FormatCard.ink(light: 0x4A5A70, dark: nil, tint: UIColor(red: 0.55, green: 0.62, blue: 0.72, alpha: 1))),
            (.nibInk, "Nib Ink", "Nib Ink", "JSON", "chevron.left.forwardslash.chevron.right", UIColor.systemIndigo,
             UIColor.systemIndigo),
        ]
        for (format, id, title, subtitle, symbol, tint, ink) in all where formats.contains(format) {
            let card = FormatCard(title: title, subtitle: subtitle, symbol: symbol, tint: tint, ink: ink)
            card.addAction(UIAction { [weak self] _ in self?.select(format) }, for: .touchUpInside)
            card.accessibilityIdentifier = "export.format.\(id)"
            cards[format] = card
            cardOrder.append(card)
        }
        layoutCards(rows: [cardOrder.count])
        // Mac: hover on the cards and the round buttons (`PointerChrome`), with their names as tooltips.
        // The card's own 22 pt corner (its border draws over the fill); the round buttons are 48 pt circles.
        for card in cardOrder { PointerChrome.install(on: card, corner: 22) }
        PointerChrome.install(on: closeButton, tooltip: "Cancel (Esc)", corner: 24)
        PointerChrome.install(on: checkButton, tooltip: "Export (Return)", corner: 24)

        // The PDF line is 413.5 pt wide on one line, 9.5 pt cap top to descender: 10.5 pt.
        helper.font = .systemFont(ofSize: 10.5)
        helper.textColor = NibPalette.secondaryText
        helper.textAlignment = .center
        helper.numberOfLines = 0

        var t = UIButton.Configuration.plain()
        t.imagePlacement = .leading
        t.imagePadding = 6
        t.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 12, weight: .light)
        // "Show Options" with its chevron is 109 pt wide, so 15 pt text.
        t.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
            var a = $0
            a.font = .systemFont(ofSize: 15)
            return a
        }
        t.baseForegroundColor = NibPalette.accentTextOnGrey // not system blue (3.15:1)
        toggleOptions.configuration = t
        toggleOptions.accessibilityIdentifier = "export.toggleOptions"
        toggleOptions.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            showOptions.toggle()
            update()
        }, for: .primaryActionTriggered)

        let filenameTitle = Self.sectionTitle("Name")
        filenameField.font = .systemFont(ofSize: 15)
        filenameField.backgroundColor = EditorPalette.panelRow
        filenameField.layer.cornerRadius = 22
        filenameField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 16, height: 1))
        filenameField.leftViewMode = .always
        filenameField.clearButtonMode = .whileEditing
        filenameField.returnKeyType = .done
        filenameField.accessibilityIdentifier = "export.filename"
        filenameField.addAction(UIAction { [weak self] _ in self?.filenameField.resignFirstResponder() },
                                for: .editingDidEndOnExit)
        switchesBox.axis = .vertical
        switchesBox.backgroundColor = EditorPalette.panelRow
        switchesBox.layer.cornerRadius = 22
        switchesBox.clipsToBounds = true
        let optionsTitle = Self.sectionTitle("Options")
        for v in [filenameTitle, filenameField, optionsTitle, switchesBox] { optionsStack.addArrangedSubview(v) }
        optionsStack.axis = .vertical
        // Filename label to field text 38 pt, field to Options 57, Options to rows 21.5.
        optionsStack.spacing = 10
        optionsStack.setCustomSpacing(7, after: filenameTitle)
        optionsStack.setCustomSpacing(26, after: filenameField)
        optionsStack.setCustomSpacing(6.5, after: optionsTitle)

        let header = UIView()
        for v in [closeButton, titleLabel, checkButton, spinner, progressLabel] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(v)
        }
        for v in [cardGrid, helper, toggleOptions, optionsStack] { content.addArrangedSubview(v) }
        content.axis = .vertical
        content.spacing = 20
        // From the sheet's top: cards 90 to 178, helper centred at 207, Show Options at 253,
        // bottom at 314.
        content.setCustomSpacing(21, after: cardGrid)
        content.setCustomSpacing(21, after: helper)
        // The Filename label's cap top 145 pt under the cards' top (was 124.5).
        content.setCustomSpacing(40.5, after: toggleOptions)
        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .onDrag
        for v in [header, scroll] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(content)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 76),
            closeButton.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 14),
            // The buttons' centres sit 32 pt under the sheet's top edge.
            closeButton.topAnchor.constraint(equalTo: header.topAnchor, constant: 8),
            closeButton.widthAnchor.constraint(equalToConstant: 48),
            closeButton.heightAnchor.constraint(equalToConstant: 48),
            checkButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -14),
            checkButton.topAnchor.constraint(equalTo: header.topAnchor, constant: 8),
            checkButton.widthAnchor.constraint(equalToConstant: 48),
            checkButton.heightAnchor.constraint(equalToConstant: 48),
            spinner.centerXAnchor.constraint(equalTo: checkButton.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: checkButton.centerYAnchor),
            titleLabel.centerXAnchor.constraint(equalTo: header.centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            progressLabel.centerXAnchor.constraint(equalTo: header.centerXAnchor),
            progressLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),

            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 14),
            content.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: Self.sideInset),
            content.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -Self.sideInset),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -Self.bottomInset),
            filenameField.heightAnchor.constraint(equalToConstant: 44),
        ])
        buildFormatPage()
        formatPage.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(formatPage)
        NSLayoutConstraint.activate([
            formatPage.topAnchor.constraint(equalTo: view.topAnchor),
            formatPage.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            formatPage.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            formatPage.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        update()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // A phone's sheet is the window's width: the cards wrap where they would be too narrow for their titles.
        let width = view.bounds.width - 2 * Self.sideInset
        guard width > 0 else { return }
        let rows = ExportCardRows.rows(count: cardOrder.count, width: Double(width))
        guard rows != cardRowsShown else { return }
        layoutCards(rows: rows)
        fitToContent()
    }

    /// The cards in `rows` (cards per row, in order), each row 90 pt tall; a short last row keeps the others' card
    /// width with an empty slot.
    private func layoutCards(rows: [Int]) {
        cardRowsShown = rows
        cardGrid.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let columns = rows.max() ?? 1
        var next = 0
        for n in rows {
            let row = UIStackView()
            row.axis = .horizontal
            row.spacing = CGFloat(ExportCardRows.spacing)
            row.distribution = .fillEqually
            for card in cardOrder[next..<next + n] { row.addArrangedSubview(card) }
            for _ in n..<columns { row.addArrangedSubview(UIView()) }
            next += n
            row.translatesAutoresizingMaskIntoConstraints = false
            row.heightAnchor.constraint(equalToConstant: 90).isActive = true
            cardGrid.addArrangedSubview(row)
        }
    }

    private static func sectionTitle(_ text: String) -> UIView {
        let l = UILabel()
        l.text = text
        l.font = .systemFont(ofSize: 15, weight: .semibold)
        l.textColor = NibPalette.secondaryText
        let wrap = UIView()
        l.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(l)
        NSLayoutConstraint.activate([
            l.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 16),
            l.topAnchor.constraint(equalTo: wrap.topAnchor),
            l.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
        ])
        return wrap
    }

    // MARK: Mac keys

    /// Mac (pointer first): Return exports (the default button), Escape cancels, Left and Right choose the format
    /// card (the filename field keeps its arrows while it edits).
    override var canBecomeFirstResponder: Bool { InputStyleMode.isPointerFirst || super.canBecomeFirstResponder }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if InputStyleMode.isPointerFirst, !filenameField.isFirstResponder { becomeFirstResponder() }
    }

    override var keyCommands: [UIKeyCommand]? {
        guard InputStyleMode.isPointerFirst else { return super.keyCommands }
        let export = UIKeyCommand(title: "Export", action: #selector(returnKey), input: "\r")
        let cancel = UIKeyCommand(title: "Cancel", action: #selector(escapeKey), input: UIKeyCommand.inputEscape)
        for c in [export, cancel] { c.wantsPriorityOverSystemBehavior = true }
        let left = UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: [], action: #selector(previousFormat))
        let right = UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: [], action: #selector(nextFormat))
        for c in [left, right] { c.wantsPriorityOverSystemBehavior = true }
        return (super.keyCommands ?? []) + [export, cancel, left, right]
    }

    @objc private func returnKey() { if formatPage.isHidden { confirmTapped() } }
    @objc private func escapeKey() { closeTapped() }
    @objc private func previousFormat() { stepFormat(-1) }
    @objc private func nextFormat() { stepFormat(1) }

    private func stepFormat(_ step: Int) {
        guard let i = formats.firstIndex(of: options.format), formats.indices.contains(i + step) else { return }
        select(formats[i + step])
    }

    private func select(_ format: Options.Format) {
        guard !isExporting else { return }
        options.format = format
        update()
    }

    private func update() {
        for (format, card) in cards { card.isChosen = format == options.format }
        cards[.pdf]?.subtitleText = dataFormatName
        helper.text = options.format == .pdf
            ? (options.pdfEditable ? "Handwriting is saved as PDF annotations that other PDF apps can edit."
               : "Writing and page are merged into one layer, so other apps can't change them.")
            : options.format == .nib ? "Everything stays editable in Betternotes, and the notebook stays readable without it."
            : options.format == .nibInk ? "Each page's strokes as open JSON files that other apps can read."
            // Every format has a caption, so Show Options and Filename stay put
            // when the format changes (they moved 28 pt for Image, the one format without one).
            : "Each page is saved as its own image."
        helper.isHidden = helper.text == nil
        var t = toggleOptions.configuration
        t?.title = showOptions ? "Fewer Options" : "More Options"
        t?.image = NibIcon.image(showOptions ? "chevron.up" : "chevron.down")
        toggleOptions.configuration = t
        optionsStack.isHidden = !showOptions
        rebuildSwitches()
        fitToContent()
    }

    /// The sheet ends at its content: 536 by 313.5 with the options hidden, taller
    /// with them shown, never taller than the screen allows.
    private static let bottomInset: CGFloat = 27
    /// Cards and the options group 16 pt in from the sheet's sides.
    private static let sideInset: CGFloat = 16

    /// With the options shown the sheet keeps one
    /// frame for every format, its top 87 pt down, so switching formats never moves the card row. The
    /// form sheet comes out 20 pt taller than this (measured: 659 gave a top at 77.5), and the PDF
    /// options scroll inside it rather than grow it.
    static let optionsHeight: CGFloat = 639

    private func fitToContent() {
        let width = preferredContentSize.width - 2 * Self.sideInset
        let fitted = content.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                                                     withHorizontalFittingPriority: .required,
                                                     verticalFittingPriority: .fittingSizeLevel)
        var height = min(76 + 14 + ceil(fitted.height) + Self.bottomInset, 700)
        if showOptions { height = Self.optionsHeight }
        preferredContentSize = CGSize(width: preferredContentSize.width, height: height)
    }

    /// Export flags (Include Annotation, Include Page Background, Include Comments,
    /// Include Sticky Notes).
    private func stickyRow() -> UIView {
        switchRow("Sticky Notes", id: "stickyNotes", on: options.includeStickyNotes) { [weak self] on in
            self?.options.includeStickyNotes = on
        }
    }

    private func rebuildSwitches() {
        switchesBox.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var rows: [UIView] = []
        switch options.format {
        case .pdf:
            rows.append(switchRow("Page Background", id: "background", on: options.includeBackground) { [weak self] on in
                self?.options.includeBackground = on
            })
            rows.append(switchRow("Writing and Drawings", id: "annotation", on: options.includeAnnotation) { [weak self] on in
                self?.options.includeAnnotation = on
            })
            rows.append(stickyRow())
            rows.append(dataFormatRow())
            rows.append(switchRow("Searchable Handwriting", id: "recognition", on: options.recognizeHandwriting) {
                [weak self] on in self?.options.recognizeHandwriting = on
            })
        case .image:
            rows.append(switchRow("Page Background", id: "background", on: options.includeBackground) { [weak self] on in
                self?.options.includeBackground = on
            })
            rows.append(switchRow("Writing and Drawings", id: "annotation", on: options.includeAnnotation) { [weak self] on in
                self?.options.includeAnnotation = on
            })
            rows.append(stickyRow())
            rows.append(switchRow("One Zip File", id: "zip", on: options.imagesAsZip) { [weak self] on in
                self?.options.imagesAsZip = on
            })
        case .nib:
            // Nib's own format has one option, Include Comments (off).
            rows.append(switchRow("Comments", id: "comments", on: options.includeComments) { [weak self] on in
                self?.options.includeComments = on
            })
        case .nibInk:
            break
        }
        switchesBox.isHidden = rows.isEmpty
        (optionsStack.arrangedSubviews[2]).isHidden = rows.isEmpty
        for (i, row) in rows.enumerated() {
            switchesBox.addArrangedSubview(row)
            if i < rows.count - 1 {
                let line = UIView()
                line.backgroundColor = EditorPalette.ink(0.12)
                line.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
                let inset = UIView()
                line.translatesAutoresizingMaskIntoConstraints = false
                inset.addSubview(line)
                NSLayoutConstraint.activate([
                    line.leadingAnchor.constraint(equalTo: inset.leadingAnchor, constant: 16),
                    line.trailingAnchor.constraint(equalTo: inset.trailingAnchor),
                    line.topAnchor.constraint(equalTo: inset.topAnchor),
                    line.bottomAnchor.constraint(equalTo: inset.bottomAnchor),
                ])
                switchesBox.addArrangedSubview(inset)
            }
        }
    }

    private func row(_ title: String, trailing: UIView) -> UIView {
        let label = UILabel()
        label.text = title
        // At Small Text Size: `Include Page Background` is 175 pt wide (15 pt).
        label.font = .systemFont(ofSize: 15)
        let row = UIStackView(arrangedSubviews: [label, trailing])
        row.axis = .horizontal
        row.alignment = .center
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)
        // Rows 44 pt apart (88 px at 2x).
        row.heightAnchor.constraint(equalToConstant: 44).isActive = true
        return row
    }

    private func switchRow(_ title: String, id: String, on: Bool, changed: @escaping (Bool) -> Void) -> UIView {
        let toggle = UISwitch()
        toggle.isOn = on
        toggle.onTintColor = NibPalette.switchOn
        toggle.accessibilityIdentifier = "export.\(id)"
        toggle.addAction(UIAction { [weak toggle] _ in changed(toggle?.isOn ?? false) }, for: .valueChanged)
        return row(title, trailing: toggle)
    }

    private var dataFormatName: String { options.pdfEditable ? "Editable" : "Merged" }

    /// `PDF Data Format`: the current value and a chevron; opens the PDF Data Format page.
    private func dataFormatRow() -> UIView {
        let label = UILabel()
        label.text = dataFormatName
        label.textColor = NibPalette.secondaryText
        label.font = .systemFont(ofSize: 15)
        let chevron = UIImageView(image: NibIcon.image("chevron.right"))
        chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 13, weight: .light)
        chevron.tintColor = NibPalette.disclosure
        let trailing = UIStackView(arrangedSubviews: [label, chevron])
        trailing.spacing = 10
        trailing.alignment = .center
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        let r = row("Ink", trailing: trailing)
        let button = UIButton(type: .custom)
        button.accessibilityIdentifier = "export.dataFormat"
        button.accessibilityLabel = "Ink, \(dataFormatName)"
        button.addAction(UIAction { [weak self] _ in self?.showDataFormatPage(true) }, for: .primaryActionTriggered)
        button.translatesAutoresizingMaskIntoConstraints = false
        r.addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: r.leadingAnchor), button.trailingAnchor.constraint(equalTo: r.trailingAnchor),
            button.topAnchor.constraint(equalTo: r.topAnchor), button.bottomAnchor.constraint(equalTo: r.bottomAnchor),
        ])
        return r
    }

    /// A back button (circle, chevron left), the title `PDF Data Format`, and one card
    /// with `Editable` and `Flattened`, the current one checked in blue. The sheet keeps its frame.
    private func buildFormatPage() {
        formatPage.backgroundColor = EditorPalette.panel
        formatPage.isHidden = true
        formatPage.accessibilityIdentifier = "export.dataFormatPage"
        let back = UIButton(type: .system)
        var c = UIButton.Configuration.gray()
        c.image = NibIcon.image("chevron.left")
        c.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .light)
        c.cornerStyle = .capsule
        back.configuration = c
        back.accessibilityIdentifier = "export.dataFormatBack"
        back.accessibilityLabel = titleText
        back.addAction(UIAction { [weak self] _ in self?.showDataFormatPage(false) }, for: .primaryActionTriggered)
        let title = UILabel()
        title.text = "Ink"
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        formatRows.axis = .vertical
        formatRows.backgroundColor = EditorPalette.panelRow
        formatRows.layer.cornerRadius = 22
        formatRows.clipsToBounds = true
        // What each choice does, under the card (the page was two rows over an empty sheet).
        let caption = UILabel()
        caption.numberOfLines = 0
        caption.font = .preferredFont(forTextStyle: .footnote)
        caption.adjustsFontForContentSizeCategory = true
        caption.textColor = NibPalette.secondaryText
        caption.text = "Editable: handwriting is saved as PDF annotations that other PDF apps can edit.\n"
            + "Merged: writing and page are merged into one layer, so other apps can't change them."
        caption.accessibilityIdentifier = "export.dataFormatCaption"
        for v in [back, title, formatRows, caption] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            formatPage.addSubview(v)
        }
        NSLayoutConstraint.activate([
            back.leadingAnchor.constraint(equalTo: formatPage.leadingAnchor, constant: 14),
            back.topAnchor.constraint(equalTo: formatPage.topAnchor, constant: 8),
            back.widthAnchor.constraint(equalToConstant: 48),
            back.heightAnchor.constraint(equalToConstant: 48),
            title.centerXAnchor.constraint(equalTo: formatPage.centerXAnchor),
            title.centerYAnchor.constraint(equalTo: back.centerYAnchor),
            // The rows start at the bar's bottom (54 pt from the sheet's top), 16 pt in.
            formatRows.topAnchor.constraint(equalTo: formatPage.topAnchor, constant: 64),
            // The options page's 22 pt inset, so the card does not jump wider on the push.
            formatRows.leadingAnchor.constraint(equalTo: formatPage.leadingAnchor, constant: 22),
            formatRows.trailingAnchor.constraint(equalTo: formatPage.trailingAnchor, constant: -22),
            caption.topAnchor.constraint(equalTo: formatRows.bottomAnchor, constant: 10),
            caption.leadingAnchor.constraint(equalTo: formatRows.leadingAnchor, constant: 16),
            caption.trailingAnchor.constraint(equalTo: formatRows.trailingAnchor, constant: -16),
        ])
    }

    private func rebuildFormatRows() {
        formatRows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        // Ids keep the old names; "Flattened" shows as "Merged".
        for (n, (id, name, editable)) in [("Editable", "Editable", true), ("Flattened", "Merged", false)].enumerated() {
            let check = UIImageView(image: NibIcon.image("checkmark"))
            check.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 15, weight: .light)
            check.tintColor = NibPalette.accent
            check.isHidden = options.pdfEditable != editable
            let r = row(name, trailing: check)
            let button = UIButton(type: .custom)
            button.accessibilityIdentifier = "export.dataFormat.\(id)"
            button.accessibilityLabel = name
            if options.pdfEditable == editable { button.accessibilityTraits.insert(.selected) }
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                options.pdfEditable = editable
                rebuildFormatRows()
                update()
            }, for: .primaryActionTriggered)
            button.translatesAutoresizingMaskIntoConstraints = false
            r.addSubview(button)
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: r.leadingAnchor), button.trailingAnchor.constraint(equalTo: r.trailingAnchor),
                button.topAnchor.constraint(equalTo: r.topAnchor), button.bottomAnchor.constraint(equalTo: r.bottomAnchor),
            ])
            formatRows.addArrangedSubview(r)
            if n == 0 {
                let line = UIView()
                line.backgroundColor = EditorPalette.ink(0.12)
                line.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
                formatRows.addArrangedSubview(line)
            }
        }
    }

    private func showDataFormatPage(_ shown: Bool) {
        guard !isExporting else { return }
        rebuildFormatRows()
        let width = view.bounds.width
        if shown {
            formatPage.isHidden = false
            formatPage.transform = CGAffineTransform(translationX: width, y: 0)
        }
        NibMotion.animate(NibMotion.sidebar) {
            self.formatPage.transform = shown ? .identity : CGAffineTransform(translationX: width, y: 0)
        } completion: { _ in
            if !shown { self.formatPage.isHidden = true }
            UIAccessibility.post(notification: .screenChanged, argument: shown ? self.formatPage : self.toggleOptions)
        }
    }

    // MARK: Actions and progress

    private func confirmTapped() {
        guard !isExporting else { return }
        options.filename = filenameField.text ?? ""
        filenameField.resignFirstResponder()
        isExporting = true
        checkButton.isHidden = true
        spinner.startAnimating()
        cards.values.forEach { $0.isEnabled = false }
        onExport?(options)
    }

    private func closeTapped() {
        if isExporting {
            onCancel?()
            progressLabel.text = "Cancelling…"
        } else {
            dismiss(animated: true)
        }
    }

    func setProgress(done: Int, total: Int) {
        guard total > 1 else { return }
        progressLabel.isHidden = false
        progressLabel.text = "\(min(done, total)) of \(total) pages"
    }

    /// Back to the options after a failure or a cancel.
    func finish() {
        isExporting = false
        spinner.stopAnimating()
        checkButton.isHidden = false
        progressLabel.isHidden = true
        cards.values.forEach { $0.isEnabled = true }
    }
}

/// One format card, 158 by 90: title top left (and `Flattened` under PDF), the icon bottom right,
/// tinted with the format's colour when chosen.
final class FormatCard: UIControl {
    private let title = UILabel()
    private let subtitle = UILabel()
    private let icon = UIImageView()
    private let tint: UIColor
    /// The chosen card's text and icon colour (4.5:1 on the tinted fill).
    private let ink: UIColor
    var isChosen = false { didSet { restyle() } }

    /// A colour that is `light` in light mode and `dark` in dark mode; a nil `dark` keeps `tint`, whose dark
    /// shade already passes (Image 6.28:1, Nib 4.60:1 on their fills).
    static func ink(light: Int, dark: Int?, tint: UIColor) -> UIColor {
        func rgb(_ v: Int) -> UIColor {
            UIColor(red: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        return UIColor { t in t.userInterfaceStyle == .dark ? dark.map(rgb) ?? tint.resolvedColor(with: t) : rgb(light) }
    }
    /// `Flattened` or `Editable` under PDF, as PDF Data Format says.
    var subtitleText: String? {
        get { subtitle.text }
        set {
            subtitle.text = newValue
            accessibilityLabel = newValue.map { "\(title.text ?? ""), \($0)" } ?? title.text
        }
    }

    init(title: String, subtitle: String?, symbol: String, tint: UIColor, ink: UIColor) {
        self.tint = tint
        self.ink = ink
        super.init(frame: .zero)
        layer.cornerRadius = 22
        layer.borderWidth = 2
        self.title.text = title
        // At 2x: "Image" 39 pt wide (14 pt), "Flattened" 42 pt (10 pt), icons 21.5 pt,
        // title 11 pt from the left edge, icon 12 pt from the right and 14 pt from the bottom.
        self.title.font = .systemFont(ofSize: 14, weight: .medium)
        // A narrow card (a phone's sheet): "Betternotes File" wraps to two lines inside the card.
        self.title.numberOfLines = 2
        self.subtitle.text = subtitle
        self.subtitle.font = .systemFont(ofSize: 10)
        icon.image = NibIcon.image(symbol)
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 19, weight: .regular)
        for v in [self.title, self.subtitle, icon] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.isUserInteractionEnabled = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            self.title.topAnchor.constraint(equalTo: topAnchor, constant: 11),
            self.title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            self.title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            self.subtitle.topAnchor.constraint(equalTo: self.title.bottomAnchor, constant: 3.5),
            self.subtitle.leadingAnchor.constraint(equalTo: self.title.leadingAnchor),
            icon.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            icon.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
        ])
        isAccessibilityElement = true
        accessibilityLabel = subtitle.map { "\(title), \($0)" } ?? title
        accessibilityTraits = .button
        restyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func restyle() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let chosenInk = ink
        let color: UIColor = isChosen ? chosenInk : .label
        title.textColor = color
        subtitle.textColor = color
        icon.tintColor = color
        // The chosen ring: the hue in dark (4.9:1 or more on the panel); in light the deep ink, as the light teal
        // and grey-blue hues are under 3:1 on #F2F2F7. Unselected outline #8A8A8E (3.08:1; was 1.83:1).
        let ring: UIColor = isChosen ? (dark ? tint : chosenInk) : NibPalette.disclosure
        layer.borderColor = ring.resolvedColor(with: traitCollection).cgColor
        backgroundColor = isChosen ? tint.withAlphaComponent(0.18) : .clear
        accessibilityTraits = isChosen ? [.button, .selected] : .button
    }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.7 : 1 } }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        restyle()   // the border colour resolves against the sheet's light or dark style
    }
}
