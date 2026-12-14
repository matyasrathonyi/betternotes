import UIKit
import PhotosUI
import NibFormat
import NibStore
import NibStroke
import NibEditing
import NibInk
import NibInkFile

/// Edits one card's front and back (Nib's design): a sheet with
/// Front / Back, the white card at the sheet's width, and Write or Type. Writing has Nib's compact pen
/// bar under the card: three ink colours, three widths, an eraser, undo and
/// redo. Typed text sits centred, or in a band at the top once the side has handwriting, so the two
/// never cover each other (the card views draw it the same way). Image adds a picture under both.
/// Done stores the handwriting and the image in the package, then hands the card back.
///
/// Ink: the card draws with Nib Ink's ball pen (an even line) at the pen bar's
/// colour and width in card face points, and the pen bar's eraser is Nib's Stroke eraser (whole strokes). Each stroke and
/// each erase gesture is one step on the sheet's own undo stack. A side's ink is Nib's model (`NibDrawing`) from load
/// (`CardInk.read`) to save (`CardInk.store`): the pen appends to it, the eraser cuts it, and undo keeps it as it was.
/// No PencilKit view or value is involved.
final class CardSideEditorController: UIViewController, UITextViewDelegate, PHPickerViewControllerDelegate,
    UIAdaptivePresentationControllerDelegate {
    private let model: StudySetModel
    private var card: StudyCard
    private let number: Int
    private let onDone: (StudyCard) -> Void
    private var showsBack: Bool
    /// Per side: handwriting drawn in face coordinates, typed text, image path. Loaded once per side.
    private var drawings: [Bool: NibDrawing] = [:]
    /// Per side, its stored ink file's read (`CardSideInk`): the pen and the eraser
    /// change a side only once its file was read (or it has none), so nothing drawn can stand in for ink not yet read;
    /// a side whose file cannot be read (an old `.pkdrawing` side, a damaged file) says so and keeps its file on Done.
    private var inkStates: [Bool: CardSideInk] = [:]
    private var texts: [Bool: String] = [:]
    private var images: [Bool: String?] = [:]
    private var imageData: [Bool: (Data, String)] = [:]
    private var writing = true
    /// Bumped when a live pen stroke is dropped (a side switch); a stroke's lift commits only when it began after.
    private var strokeSerial = 0
    /// `strokeSerial` when the live stroke began (nil between strokes).
    private var liveStrokeSerial: Int?

    private let segment = UISegmentedControl(items: ["Front", "Back"])
    private let modeControl: UISegmentedControl = {
        let write = NibIcon.image("fountainPen")!
        write.accessibilityLabel = "Write"
        let type = NibIcon.image("text")!
        type.accessibilityLabel = "Type"
        return UISegmentedControl(items: [write, type])
    }()
    private let cardView = UIView()
    private let imageView = UIImageView()
    private let textView = UITextView()
    /// The side's ink: the model, the Nib Ink surface and input, and eraser touches (face points).
    private let inkView = CardInkView()
    /// The eraser gesture (nil inside when the side had no strokes as it went down), and the side's ink when it began
    /// (the undo step's).
    private var cardErase: (erase: CardInkView.Erase?, before: NibDrawing)?
    /// The pen bar: colours, widths, eraser, undo and redo (shown while writing).
    private let penBar = UIStackView()
    private var colorButtons: [UIButton] = []
    private var widthButtons: [UIButton] = []
    private lazy var eraserButton = Self.barButton(icon: "eraserTool", label: "Eraser", id: "cardEditor.eraser")
    private lazy var undoButton = Self.barButton(icon: "arrow.uturn.backward", label: "Undo", id: "cardEditor.undo")
    private lazy var redoButton = Self.barButton(icon: "arrow.uturn.forward", label: "Redo", id: "cardEditor.redo")
    private var inkColor = CardPen.colors[0].color
    private var inkWidth = CardPen.widths[1]
    private var erasing = false
    private var textCentered: NSLayoutConstraint!
    /// The sheet's own undo stack for the pen bar: without it the canvas would use the set editor's
    /// (the presenting controller's), mixing ink steps into the card list's undo.
    private let inkUndo = UndoManager()
    override var undoManager: UndoManager? { inkUndo }
    private var textTop: NSLayoutConstraint!
    private let placeholder = UILabel()
    /// Under the card's ink while the side's stored ink is read, or when it cannot be read (`inkStates`).
    private let inkNote = UILabel()
    private lazy var imageButton = UIButton(configuration: .gray())
    private lazy var clearButton = UIButton(configuration: .gray())
    private var cardWidth: NSLayoutConstraint!
    /// The side, the card and its controls scroll above the keyboard
    /// instead of the card shrinking to fit (its text fell to about 8 pt and the card jumped in size).
    private let scroll = UIScrollView()
    /// The user typed, drew, cleared or picked an image since the sheet opened, so X asks
    /// before throwing that away (an untouched card closes at once).
    private var edited = false { didSet { navigationController?.isModalInPresentation = edited } }
    #if DEBUG
    /// UI test probe (`-NibTestHooks`): the shown side's ink as the editor holds it.
    private let inkProbe = UIView()
    #endif

    init(model: StudySetModel, card: StudyCard, number: Int, back: Bool, onDone: @escaping (StudyCard) -> Void) {
        self.model = model
        self.card = card
        self.number = number
        self.showsBack = back
        self.onDone = onDone
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .formSheet
        preferredContentSize = CGSize(width: 760, height: 660)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        if PointerMenu.isOn { view.adoptsSystemMenus = true } // the Mac: the Image menu is the app's own (`PointerMenu`)
        view.backgroundColor = .systemGroupedBackground
        title = "Card \(number)"
        let cancel = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.cancelTapped()
        })
        cancel.accessibilityIdentifier = "cardEditor.cancel"
        navigationItem.leftBarButtonItem = cancel
        let done = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.finish() })
        done.style = .done
        done.accessibilityIdentifier = "cardEditor.done"
        navigationItem.rightBarButtonItem = done

        segment.selectedSegmentIndex = showsBack ? 1 : 0
        segment.accessibilityIdentifier = "cardEditor.side"
        segment.addAction(UIAction { [weak self] _ in self?.switchSide(back: self?.segment.selectedSegmentIndex == 1) }, for: .valueChanged)

        cardView.backgroundColor = EditorPalette.dynamic(UIColor(white: 0.88, alpha: 1), light: .white)
        cardView.layer.cornerRadius = 16
        cardView.layer.cornerCurve = .continuous
        cardView.layer.shadowColor = UIColor.black.cgColor
        cardView.layer.shadowOpacity = 0.18
        cardView.layer.shadowRadius = 12
        cardView.layer.shadowOffset = CGSize(width: 0, height: 4)
        cardView.accessibilityIdentifier = "cardEditor.card"

        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        textView.backgroundColor = .clear
        textView.textAlignment = .center
        textView.textColor = .black
        textView.font = .systemFont(ofSize: 34)
        textView.delegate = self
        textView.isScrollEnabled = false
        textView.accessibilityIdentifier = "cardEditor.text"
        textView.inputAssistantItem.leadingBarButtonGroups = []
        textView.inputAssistantItem.trailingBarButtonGroups = []
        inkView.canvas.accessibilityIdentifier = "cardEditor.canvas"
        connectInk()
        placeholder.textColor = UIColor(white: 0.62, alpha: 1)
        placeholder.font = .systemFont(ofSize: 20)
        placeholder.textAlignment = .center
        placeholder.isUserInteractionEnabled = false
        inkNote.textColor = .secondaryLabel
        inkNote.font = .systemFont(ofSize: 15)
        inkNote.textAlignment = .center
        inkNote.numberOfLines = 0
        inkNote.isUserInteractionEnabled = false
        inkNote.accessibilityIdentifier = "cardEditor.inkNote"

        modeControl.selectedSegmentIndex = 0
        modeControl.accessibilityIdentifier = "cardEditor.mode"
        modeControl.addAction(UIAction { [weak self] _ in self?.setWriting(self?.modeControl.selectedSegmentIndex == 0) }, for: .valueChanged)

        // Round icon buttons (the titled capsules wrapped once the pen bar shared the row).
        var ic = imageButton.configuration
        ic?.image = NibIcon.image("image")
        ic?.cornerStyle = .capsule
        imageButton.configuration = ic
        imageButton.accessibilityLabel = "Image"
        imageButton.showsMenuAsPrimaryAction = true
        imageButton.accessibilityIdentifier = "cardEditor.image"
        var cc = clearButton.configuration
        cc?.image = NibIcon.image("trash")
        cc?.cornerStyle = .capsule
        clearButton.configuration = cc
        clearButton.accessibilityLabel = "Clear Side"
        clearButton.accessibilityIdentifier = "cardEditor.clear"
        clearButton.addAction(UIAction { [weak self] _ in self?.clearSide() }, for: .primaryActionTriggered)

        buildPenBar()
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        for b in [imageButton, clearButton] as [UIView] {
            b.widthAnchor.constraint(equalToConstant: 40).isActive = true
            b.heightAnchor.constraint(equalToConstant: 40).isActive = true
        }
        let controls = UIStackView(arrangedSubviews: [modeControl, penBar, spacer, imageButton, clearButton])
        controls.spacing = 12
        controls.alignment = .center
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = false
        scroll.isScrollEnabled = false
        scroll.keyboardDismissMode = .none
        view.addSubview(scroll)
        // Front / Back stays pinned under the header; only the card and its controls
        // scroll above the keyboard (the switch slid half under the header and a tap on Back hit the card).
        segment.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(segment)
        for v in [cardView, controls] {
            v.translatesAutoresizingMaskIntoConstraints = false
            scroll.addSubview(v)
        }
        for v in [imageView, placeholder, inkNote, textView, inkView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            cardView.addSubview(v)
        }
        cardWidth = cardView.widthAnchor.constraint(equalToConstant: 640)
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            segment.topAnchor.constraint(equalTo: g.topAnchor, constant: 16),
            scroll.topAnchor.constraint(equalTo: segment.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.contentLayoutGuide.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            controls.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            segment.centerXAnchor.constraint(equalTo: g.centerXAnchor),
            segment.widthAnchor.constraint(equalToConstant: 240),
            cardView.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            cardView.centerXAnchor.constraint(equalTo: g.centerXAnchor),
            cardWidth,
            cardView.heightAnchor.constraint(equalTo: cardView.widthAnchor, multiplier: CGFloat(StudyCard.faceSize.h / StudyCard.faceSize.w)),
            controls.topAnchor.constraint(equalTo: cardView.bottomAnchor, constant: 24),
            controls.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            controls.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            modeControl.widthAnchor.constraint(equalToConstant: 120),
            imageView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 20),
            imageView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -20),
            imageView.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 20),
            imageView.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -20),
            textView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 28),
            textView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -28),
            textView.heightAnchor.constraint(lessThanOrEqualTo: cardView.heightAnchor, constant: -24),
            placeholder.centerXAnchor.constraint(equalTo: cardView.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            inkNote.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 32),
            inkNote.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -32),
            inkNote.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -20),
            inkView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            inkView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            inkView.topAnchor.constraint(equalTo: cardView.topAnchor),
            inkView.bottomAnchor.constraint(equalTo: cardView.bottomAnchor),
        ])
        textCentered = textView.centerYAnchor.constraint(equalTo: cardView.centerYAnchor)
        textTop = textView.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 12)
        textCentered.isActive = true
        // A zero-size view tied to the keyboard guide, so a keyboard change runs a layout pass and
        // the card is fitted above the keyboard (viewDidLayoutSubviews).
        let keyboardProbe = UIView()
        keyboardProbe.isUserInteractionEnabled = false
        keyboardProbe.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(keyboardProbe)
        NSLayoutConstraint.activate([
            keyboardProbe.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            keyboardProbe.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboardProbe.widthAnchor.constraint(equalToConstant: 0),
            keyboardProbe.heightAnchor.constraint(equalToConstant: 0),
        ])
        #if DEBUG
        if EditorTestHooks.isEnabled {
            inkProbe.isAccessibilityElement = true
            inkProbe.accessibilityIdentifier = "cardEditor.ink"
            inkProbe.alpha = 0.02
            inkProbe.isUserInteractionEnabled = false
            inkProbe.frame = CGRect(x: 0, y: 0, width: 2, height: 2)
            view.addSubview(inkProbe)
        }
        #endif
        loadSide()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        navigationController?.presentationController?.delegate = self
        setWriting(writing)
        // The Mac: the sheet takes the keyboard from the set under it, so Escape reaches the editor's keys.
        if InputStyleMode.isPointerFirst, !Self.holdsKeyboard(view) { becomeFirstResponder() }
    }

    private static func holdsKeyboard(_ v: UIView) -> Bool {
        v.isFirstResponder || v.subviews.contains(where: holdsKeyboard)
    }

    override var canBecomeFirstResponder: Bool { InputStyleMode.isPointerFirst }

    /// The Mac: Escape is the X (an edited card asks first); Command-Return is Done.
    override var keyCommands: [UIKeyCommand]? {
        guard InputStyleMode.isPointerFirst else { return super.keyCommands }
        let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(macEscape))
        let done = UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(macDone))
        for c in [escape, done] { c.wantsPriorityOverSystemBehavior = true }
        return [escape, done]
    }

    @objc private func macEscape() { cancelTapped() }
    @objc private func macDone() { if navigationItem.rightBarButtonItem?.isEnabled != false { finish() } }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        view.endEditing(true)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The card keeps one size whatever the keyboard does; the sheet's width sets it.
        let available = min(view.bounds.width - 64, 720)
        fitAboveKeyboard()
        if abs(cardWidth.constant - available) > 0.5 {
            // The ink is in face coordinates: the ink view draws it at the new size (`CardInkView.layoutSubviews`).
            cardWidth.constant = available
            textView.font = .systemFont(ofSize: 26 * scale)
            view.layoutIfNeeded()
        }
    }

    /// With the keyboard up the content scrolls so the caret line shows above it.
    /// Without the keyboard nothing scrolls, so finger ink never pans.
    private func fitAboveKeyboard() {
        let overlap = max(0, view.bounds.maxY - keyboardTop)
        let typing = overlap > 80
        let inset = UIEdgeInsets(top: 0, left: 0, bottom: typing ? overlap + 16 : 0, right: 0)
        if scroll.contentInset != inset {
            scroll.contentInset = inset
            scroll.verticalScrollIndicatorInsets = inset
            // The keyboard went away: back to the top, where the card sits with no keyboard.
            if !typing { scroll.contentOffset.y = -scroll.adjustedContentInset.top }
        }
        // A sheet too short for the card (a small window) still scrolls.
        scroll.isScrollEnabled = typing || scroll.contentSize.height > scroll.bounds.height + 1
        if typing { showCaret() }
    }

    /// Scrolls the caret line (with a little room around it) into the part above the keyboard.
    private func showCaret() {
        guard textView.isFirstResponder, let end = textView.selectedTextRange?.end else { return }
        let caret = textView.convert(textView.caretRect(for: end), to: scroll).insetBy(dx: 0, dy: -24)
        scroll.scrollRectToVisible(caret, animated: false)
    }

    /// The keyboard's top edge in the view's coordinates (the view's bottom with no keyboard).
    private var keyboardTop: CGFloat {
        #if DEBUG
        if let top = DebugKeyboard.top(in: view) { return textView.isFirstResponder ? top : view.bounds.maxY }
        #endif
        return min(view.bounds.maxY, view.keyboardLayoutGuide.layoutFrame.minY)
    }

    private var scale: CGFloat { max(0.1, cardWidth.constant / CGFloat(StudyCard.faceSize.w)) }

    // MARK: Sides

    private func side(_ back: Bool) -> CardSide { back ? card.back : card.front }

    private func loadSide() {
        let back = showsBack
        let s = side(back)
        if texts[back] == nil { texts[back] = s.text ?? "" }
        if images[back] == nil { images[back] = s.image }
        textView.text = texts[back]
        textView.font = .systemFont(ofSize: 26 * scale)
        if let data = imageData[back] {
            imageView.image = UIImage(data: data.0)
        } else if let path = images[back] ?? nil {
            imageView.image = model.picture(path)
        } else {
            imageView.image = nil
        }
        if drawings[back] == nil {
            drawings[back] = NibDrawing()
            var state = CardSideInk(hasStoredInk: s.ink != nil)
            if let path = s.ink {
                let read = state.startRead()
                let package = model.package
                Task { [weak self] in
                    #if DEBUG
                    if let wait = Self.slowInkRead { try? await Task.sleep(for: .seconds(wait)) }
                    #endif
                    var d: NibDrawing?
                    if let package { d = await CardInk.read(path, from: package) }
                    self?.inkRead(read, d, side: back)
                }
            }
            inkStates[back] = state
        }
        // Write first when the side has handwriting or nothing; Type when it has only text.
        writing = !(s.plainText != nil && s.ink == nil)
        modeControl.selectedSegmentIndex = writing ? 0 : 1
        showDrawing()
        updateImageMenu()
        updatePlaceholder()
        updateInkNote()
        applyTool()
        if isViewLoaded, view.window != nil { setWriting(writing) }
    }

    #if DEBUG
    /// `-NibCardInkReadDelay <seconds>` (UI tests): each card side's stored ink is read that much later.
    private static var slowInkRead: Double? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibCardInkReadDelay"), i + 1 < args.count,
              let v = Double(args[i + 1]), v > 0 else { return nil }
        return v
    }
    #endif

    /// The read numbered `read` of a side's stored ink ended (`stored` nil: the file could not be read). A read that
    /// Clear Side made stale is dropped. The side takes ink from now on if the file was read; if not, it stays closed to
    /// the pen and says so, and Done keeps its file.
    private func inkRead(_ read: Int, _ stored: NibDrawing?, side back: Bool) {
        guard inkStates[back]?.finishRead(read, readable: stored != nil) == true else { return }
        if let stored { inkArrived(stored, side: back) }
        if showsBack == back {
            applyTool()
            updateInkNote()
            updatePlaceholder()
            #if DEBUG
            updateInkProbe()
            #endif
        }
    }

    /// Whether the pen and the eraser may change the side shown (its stored ink was read, or it has none).
    private var sideTakesInk: Bool { inkStates[showsBack]?.takesInk ?? true }

    /// Says when the side's stored ink is being read or could not be read.
    private func updateInkNote() {
        switch inkStates[showsBack]?.phase {
        case .loading?: inkNote.text = "Loading handwriting..."
        case .unreadable?: inkNote.text = "Betternotes could not read this side's handwriting. It stays with the card; Clear Side removes it."
        default: inkNote.text = nil
        }
        inkNote.isHidden = inkNote.text == nil
    }

    /// A side's stored ink, read after the side was shown. The side takes no ink until then (`CardSideInk`), so the
    /// merge below has nothing drawn to keep; it stays so that a stroke can never be lost if that changes.
    /// An eraser drag on the side ends first, and the side's undo starts over with the stored ink.
    private func inkArrived(_ stored: NibDrawing, side back: Bool) {
        if showsBack == back {
            endErase()
            var merged = stored
            merged.append(contentsOf: inkView.drawing)
            drawings[back] = merged
            showDrawing()
        } else {
            var merged = stored
            if let drawn = drawings[back] { merged.append(contentsOf: drawn) }
            drawings[back] = merged
        }
    }

    /// Ends an eraser drag still going (a side switch, ink arriving): what it erased so far stays, and it takes no more
    /// moves (its strokes are the side's as they were). Without this, a side switch mid-drag applied the front's
    /// positions to the back.
    private func endErase() {
        if cardErase?.erase?.changed == true { edited = true }
        cardErase = nil
    }

    /// Drops a pen stroke still being drawn (a side switch): its wet ink goes, and it is not committed to the side
    /// shown next.
    private func dropLiveStroke() {
        let input = inkView.canvas.inkInput
        guard input.builder != nil else { return }
        strokeSerial &+= 1
        input.isEnabled = false
        input.isEnabled = true
        inkView.dropLive()
    }

    /// Shows the side's ink (face points).
    private func showDrawing() {
        inkView.show(drawings[showsBack] ?? NibDrawing())
        // A new side (or its ink just loaded): undo starts over (its steps were the other side's).
        inkUndo.removeAllActions()
        if textTop != nil { updateAfterInkChange() }
    }

    /// The side on screen back into `drawings` (face points) and `texts`.
    private func stashDrawing() {
        guard drawings[showsBack] != nil else { return }
        drawings[showsBack] = inkView.drawing
        texts[showsBack] = textView.text
    }

    /// The side on screen has no strokes.
    private var inkIsEmpty: Bool { inkView.drawing.isEmpty }

    private func switchSide(back: Bool) {
        guard back != showsBack else { return }
        // A drag still going belongs to the side being left.
        endErase()
        dropLiveStroke()
        stashDrawing()
        showsBack = back
        // The card turns over about its horizontal axis, quickly
        // (`NibMotion.cardEditorTurn`). Back turns the top edge
        // away, Front brings it back. The side's content changes at the edge-on moment.
        let options: UIView.AnimationOptions = [back ? .transitionFlipFromBottom : .transitionFlipFromTop,
                                                .allowAnimatedContent, .curveEaseInOut]
        UIView.transition(with: cardView, duration: NibMotion.cardEditorTurn, options: options) {
            self.loadSide()
        }
    }

    private func setWriting(_ on: Bool) {
        writing = on
        inkView.isUserInteractionEnabled = on
        // Nib Ink's input never blocks a scroll view's pan, so while writing the card scrolls (a sheet
        // shorter than the card) only with two fingers, never with the Pencil: a stroke or an eraser drag does not move it.
        scroll.panGestureRecognizer.minimumNumberOfTouches = on ? 2 : 1
        scroll.panGestureRecognizer.allowedTouchTypes = on ? [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            : [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        applyTool()
        textView.isEditable = !on
        penBar.isHidden = !on
        if on {
            textView.resignFirstResponder()
        } else {
            #if DEBUG
            DebugKeyboard.attach(textView)
            #endif
            textView.becomeFirstResponder()
        }
        view.setNeedsLayout()
        updatePlaceholder()
        updateTextPlacement()
        updateUndoButtons()
    }

    /// Typed text moves to a band at the top while the side has handwriting, the
    /// same rule as `CardFaceView`.
    private func updateTextPlacement() {
        let top = !inkIsEmpty
        guard textTop.isActive != top else { return }
        textCentered.isActive = !top
        textTop.isActive = top
    }

    // MARK: Pen bar

    private static func barButton(icon: String, label: String, id: String) -> UIButton {
        var c = UIButton.Configuration.plain()
        c.image = NibIcon.image(icon, pointSize: 17)
        c.baseForegroundColor = .label
        c.contentInsets = .zero
        let b = UIButton(configuration: c)
        b.accessibilityLabel = label
        b.accessibilityIdentifier = id
        b.widthAnchor.constraint(equalToConstant: 30).isActive = true
        b.heightAnchor.constraint(equalToConstant: 34).isActive = true
        return b
    }

    private func buildPenBar() {
        penBar.axis = .horizontal
        penBar.alignment = .center
        penBar.spacing = 2
        for (i, c) in CardPen.colors.enumerated() {
            let b = UIButton(type: .custom)
            b.accessibilityLabel = c.name
            b.accessibilityIdentifier = "cardEditor.color.\(i)"
            b.widthAnchor.constraint(equalToConstant: 30).isActive = true
            b.heightAnchor.constraint(equalToConstant: 34).isActive = true
            b.addAction(UIAction { [weak self] _ in self?.pickColor(i) }, for: .primaryActionTriggered)
            colorButtons.append(b)
            penBar.addArrangedSubview(b)
        }
        penBar.setCustomSpacing(8, after: colorButtons.last!)
        for (i, w) in CardPen.widths.enumerated() {
            let b = UIButton(type: .custom)
            b.accessibilityLabel = ["Fine", "Medium", "Thick"][i]
            b.accessibilityIdentifier = "cardEditor.width.\(i)"
            b.widthAnchor.constraint(equalToConstant: 30).isActive = true
            b.heightAnchor.constraint(equalToConstant: 34).isActive = true
            b.addAction(UIAction { [weak self] _ in self?.pickWidth(w) }, for: .primaryActionTriggered)
            widthButtons.append(b)
            penBar.addArrangedSubview(b)
        }
        penBar.setCustomSpacing(8, after: widthButtons.last!)
        eraserButton.addAction(UIAction { [weak self] _ in self?.toggleEraser() }, for: .primaryActionTriggered)
        undoButton.addAction(UIAction { [weak self] _ in self?.undoInk() }, for: .primaryActionTriggered)
        redoButton.addAction(UIAction { [weak self] _ in self?.redoInk() }, for: .primaryActionTriggered)
        for b in [eraserButton, undoButton, redoButton] { penBar.addArrangedSubview(b) }
        penBar.setCustomSpacing(8, after: eraserButton)
        updatePenBar()
    }

    private func pickColor(_ i: Int) {
        inkColor = CardPen.colors[i].color
        erasing = false
        applyTool()
    }

    private func pickWidth(_ w: CGFloat) {
        inkWidth = w
        erasing = false
        applyTool()
    }

    private func toggleEraser() {
        erasing.toggle()
        applyTool()
    }

    /// Nib Ink's input takes the pen while the pen is chosen; with the eraser chosen its touches erase
    /// (`eraserTouches`). The hover shadow takes the new look.
    private func applyTool() {
        inkView.setDrawing(writing && !erasing && sideTakesInk)
        updatePenBar()
        HoverShadow.applyAll()
    }

    /// The pen bar's pen as Nib Ink draws it: the ball pen (an even line) at the chosen colour and width (face points).
    fileprivate var penStyle: StrokeStyle? {
        guard writing, !erasing, sideTakesInk else { return nil }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        inkColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        return StrokeStyle(tool: .ballPen, color: InkColor(r: Double(r), g: Double(g), b: Double(b), a: Double(a)),
                           width: Double(inkWidth))
    }

    /// The chosen colour has a ring, the chosen width a grey tile, the eraser its solid icon while on.
    private func updatePenBar() {
        traitCollection.performAsCurrent { drawPenBar() }
    }

    private func drawPenBar() {
        for (i, b) in colorButtons.enumerated() {
            let chosen = !erasing && CardPen.colors[i].color == inkColor
            b.setImage(CardPen.swatch(CardPen.colors[i].color, chosen: chosen), for: .normal)
            b.accessibilityTraits = chosen ? [.button, .selected] : .button
        }
        for (i, b) in widthButtons.enumerated() {
            let chosen = !erasing && CardPen.widths[i] == inkWidth
            b.setImage(CardPen.widthMark(CardPen.widths[i], chosen: chosen), for: .normal)
            b.accessibilityTraits = chosen ? [.button, .selected] : .button
        }
        var c = eraserButton.configuration
        c?.image = NibIcon.image(erasing ? "eraserTool.fill" : "eraserTool", pointSize: 17)
        eraserButton.configuration = c
        eraserButton.accessibilityTraits = erasing ? [.button, .selected] : .button
    }

    // MARK: Ink

    /// Wires the ink view's Nib Ink input and eraser touches to the side.
    private func connectInk() {
        let input = inkView.canvas.inkInput
        input.styleProvider = { [weak self] in self?.penStyle }
        input.onLive = { [weak self] builder, newest in
            guard let self else { return }
            if liveStrokeSerial == nil { liveStrokeSerial = strokeSerial }
            inkView.surface.strokeChanged(builder, newestTouch: newest)
        }
        input.onFinish = { [weak self] stroke in
            guard let self else { return }
            let began = liveStrokeSerial
            liveStrokeSerial = nil
            // A stroke cut off by a side switch: its wet ink was dropped; never commit it to the other side.
            guard began == nil || began == strokeSerial else {
                inkView.surface.strokeEnded(nil)
                return
            }
            inkView.surface.strokeEnded(stroke)
            commitStroke(stroke)
        }
        inkView.canvas.onEraserTouches = { [weak self] phase, points in self?.eraserTouches(phase, points) }
    }

    /// A finished stroke: the model takes it and the surface keeps it (already drawn with the same pieces); one undo
    /// step.
    private func commitStroke(_ stroke: EngineStroke?) {
        guard let stroke, !stroke.points.isEmpty, writing, !erasing, sideTakesInk else {
            if stroke != nil { inkView.dropLive() }
            return
        }
        let before = inkView.drawing
        inkView.append(stroke)
        edited = true
        registerInkStep(before: before)
        updateAfterInkChange()
    }

    /// The pen bar's eraser: Nib's Stroke eraser (whole strokes, a 4 pt circle on screen as on pages) on the side's
    /// model. The card shows the erase at once; the gesture is one undo step at the lift.
    private func eraserTouches(_ phase: UITouch.Phase, _ points: [CGPoint]) {
        guard writing, erasing, sideTakesInk else {
            if phase == .ended || phase == .cancelled { cardErase = nil }
            return
        }
        switch phase {
        case .began:
            let before = inkView.drawing
            var e = inkView.beginErase()
            e?.last = points.last
            cardErase = (e, before)
            erase(along: points)
        case .moved:
            erase(along: points)
        case .ended:
            erase(along: points)
            guard let e = cardErase else { return }
            cardErase = nil
            edited = true
            guard e.erase?.changed == true else { return }
            registerInkStep(before: e.before)
            updateAfterInkChange()
        default:
            if let e = cardErase?.erase { inkView.cancelErase(e) }
            cardErase = nil
        }
    }

    private func erase(along points: [CGPoint]) {
        guard var e = cardErase, !points.isEmpty else { return }
        cardErase = nil
        defer { cardErase = e }
        var stroke = ToolState()
        stroke.eraserMode = .stroke
        let radius = stroke.eraserRadius(screenScale: Double(inkView.scale))
        if var erase = e.erase {
            e.erase = nil
            inkView.erase(&erase, along: points, radius: radius, mode: .stroke)
            e.erase = erase
        }
    }

    /// One step on the sheet's undo stack (a stroke or an erase gesture): undo shows `before` again, redo what it
    /// replaced.
    private func registerInkStep(before: NibDrawing) {
        let side = showsBack
        inkUndo.registerUndo(withTarget: self) { target in target.restoreInk(before, side: side) }
    }

    private func restoreInk(_ drawing: NibDrawing, side: Bool) {
        guard side == showsBack else { return }
        // An eraser drag still going would put back the strokes from before this undo or redo.
        cardErase = nil
        let current = inkView.drawing
        inkUndo.registerUndo(withTarget: self) { target in target.restoreInk(current, side: side) }
        inkView.show(drawing)
    }

    private func undoInk() {
        edited = true
        inkUndo.undo()
        updateAfterInkChange()
    }

    private func redoInk() {
        edited = true
        inkUndo.redo()
        updateAfterInkChange()
    }

    private func updateUndoButtons() {
        undoButton.isEnabled = inkUndo.canUndo
        redoButton.isEnabled = inkUndo.canRedo
    }

    private func updateAfterInkChange() {
        updatePlaceholder()
        updateTextPlacement()
        updateUndoButtons()
        #if DEBUG
        updateInkProbe()
        #endif
        // The undo manager closes the event's group after this turn: the buttons read it again then.
        DispatchQueue.main.async { [weak self] in
            self?.updateUndoButtons()
            #if DEBUG
            self?.updateInkProbe()
            #endif
        }
    }

    #if DEBUG
    /// `estrokes` Nib Ink strokes, `strokes` all strokes (the same since every stroke is Nib's), the ink undo state,
    /// `ebox` the strokes' centre lines' bounds in card face points (one decimal), `file` the extension of the side's
    /// stored ink file (`-` for none), and `pkviews` the number of PencilKit views in the
    /// sheet (always 0: the side's canvas is Nib's own).
    private func updateInkProbe() {
        guard EditorTestHooks.isEnabled else { return }
        let engine = inkView.drawing.strokes
        var box = CGRect.null
        for e in engine { for p in e.pagePoints { box = box.union(CGRect(x: p.x, y: p.y, width: 0, height: 0)) } }
        if box.isNull { box = .zero }
        let file = side(showsBack).ink.map { ($0 as NSString).pathExtension } ?? "-"
        inkProbe.accessibilityValue = String(format: "estrokes=%d;strokes=%d;undo=%d;redo=%d;ebox=%.1f,%.1f,%.1f,%.1f;",
                                             engine.count, engine.count, inkUndo.canUndo ? 1 : 0, inkUndo.canRedo ? 1 : 0,
                                             box.minX, box.minY, box.width, box.height) + "file=\(file);"
            + "pkviews=\(Self.pencilKitViews(in: view));" + "load=\(inkStates[showsBack]?.phase.rawValue ?? "-");"
    }

    /// Views of PencilKit's classes (`PK` prefix) in `root`'s tree, found by class name (this file does not link PencilKit).
    private static func pencilKitViews(in root: UIView) -> Int {
        var n = 0
        var cls: AnyClass? = type(of: root)
        while let c = cls {
            if NSStringFromClass(c).hasPrefix("PK") { n += 1; break }
            cls = class_getSuperclass(c)
        }
        return root.subviews.reduce(n) { $0 + pencilKitViews(in: $1) }
    }
    #endif

    private func updatePlaceholder() {
        let empty = textView.text.isEmpty && inkIsEmpty && imageView.image == nil
        placeholder.text = writing ? "Write the \(showsBack ? "back" : "front") here" : ""
        placeholder.isHidden = !empty || !writing || !sideTakesInk
    }

    func textViewDidChange(_ textView: UITextView) {
        edited = true
        texts[showsBack] = textView.text
        updatePlaceholder()
        showCaret()
    }

    private func clearSide() {
        edited = true
        cardErase = nil // an eraser drag still going would bring the cleared ink back
        inkView.show(NibDrawing())
        // The ink steps before the clear belong to ink that is gone.
        inkUndo.removeAllActions()
        updateTextPlacement()
        updateUndoButtons()
        drawings[showsBack] = NibDrawing()
        // Cleared on purpose: Done stores no ink for this side, a read still in flight is dropped, and the pen draws.
        inkStates[showsBack, default: CardSideInk(hasStoredInk: false)].clear()
        applyTool()
        updateInkNote()
        textView.text = ""
        texts[showsBack] = ""
        images[showsBack] = .some(nil)
        imageData[showsBack] = nil
        imageView.image = nil
        updateImageMenu()
        updatePlaceholder()
    }

    // MARK: Image

    private func updateImageMenu() {
        var items: [UIMenuElement] = [UIAction(title: "Choose Photo", image: NibIcon.image("image")) { [weak self] _ in
            self?.pickPhoto()
        }]
        if imageView.image != nil {
            items.append(UIAction(title: "Remove Image", image: NibIcon.image("trash"), attributes: .destructive) { [weak self] _ in
                guard let self else { return }
                edited = true
                images[showsBack] = .some(nil)
                imageData[showsBack] = nil
                imageView.image = nil
                updateImageMenu()
                updatePlaceholder()
            })
        }
        imageButton.menu = UIMenu(children: items)
    }

    private func pickPhoto() {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else { return }
        let back = showsBack
        provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
            guard let image = object as? UIImage else { return }
            // Large photos are scaled to 1600 px on the long side (a card is small) and stored as JPEG.
            let data = Self.cardImageData(image)
            DispatchQueue.main.async { [weak self] in
                guard let self, let data else { return }
                edited = true
                imageData[back] = (data, "jpg")
                if showsBack == back {
                    imageView.image = UIImage(data: data)
                    updateImageMenu()
                    updatePlaceholder()
                }
            }
        }
    }

    nonisolated static func cardImageData(_ image: UIImage) -> Data? {
        let long = max(image.size.width, image.size.height)
        let factor = min(1, 1600 / max(1, long))
        let size = CGSize(width: image.size.width * factor, height: image.size.height * factor)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let scaled = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        return scaled.jpegData(compressionQuality: 0.85)
    }

    // MARK: Cancel and Done

    /// X on an edited card asks first, in a popover under the close button with the
    /// choices as buttons. A swipe down on an edited sheet asks the same (`isModalInPresentation`).
    private func cancelTapped() {
        guard edited else {
            dismiss(animated: true)
            return
        }
        view.endEditing(true)
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        sheet.view.accessibilityIdentifier = "cardEditor.discardPrompt"
        sheet.addAction(UIAlertAction(title: "Save Card", style: .default) { [weak self] _ in self?.finish() })
        sheet.addAction(UIAlertAction(title: "Discard Changes", style: .destructive) { [weak self] _ in
            self?.dismiss(animated: true)
        })
        sheet.addAction(UIAlertAction(title: "Keep Editing", style: .cancel))
        sheet.popoverPresentationController?.sourceItem = navigationItem.leftBarButtonItem
        present(sheet, animated: true)
    }

    func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
        cancelTapped()
    }

    private func finish() {
        stashDrawing()
        let doneItem = navigationItem.rightBarButtonItem
        doneItem?.isEnabled = false
        Task {
            do {
                var next = card
                for back in [false, true] {
                    var s = back ? next.back : next.front
                    if let t = texts[back] { s.text = t.isEmpty ? nil : t }
                    if let d = drawings[back], let state = inkStates[back] {
                        // A side whose stored ink is still read or could not be read keeps its file.
                        switch state.save(d) {
                        case .keep: break
                        case .remove: s.ink = nil
                        case .store(let d): s.ink = try await model.storeInk(d)
                        }
                    }
                    if let (data, ext) = imageData[back] {
                        s.image = try await model.storeImage(data, ext: ext)
                    } else if let chosen = images[back] {
                        s.image = chosen
                    }
                    if back { next.back = s } else { next.front = s }
                }
                onDone(next)
                dismiss(animated: true)
            } catch {
                doneItem?.isEnabled = true
                let alert = UIAlertController(title: "Not Saved", message: "Betternotes could not save this card: \(error.localizedDescription)",
                                              preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                present(alert, animated: true)
            }
        }
    }

    #if DEBUG
    /// Showcase scenes: a few strokes of handwriting on the shown side (Nib Ink ball pen, face points).
    func debugScribble() {
        let style = StrokeStyle(tool: .ballPen, color: InkColor(r: 0.07, g: 0.07, b: 0.08), width: 4)
        var drawing = inkView.drawing
        let words: [(Double, Double, Double)] = [(120, 150, 90), (230, 150, 70), (320, 150, 60)]
        for (k, (x, y, w)) in words.enumerated() {
            let s = SyntheticInk.stroke(name: "word", duration: 0.5, seed: UInt64(k + 1)) { u in
                let t = w * u
                return (x + t, y + sin(t / 7) * 14 + cos(t / 13) * 6)
            }
            var b = StrokeBuilder(style: style)
            b.add(s.samples)
            if let e = b.finish() { drawing.append(e) }
        }
        inkView.show(drawing)
        modeControl.selectedSegmentIndex = 0
        setWriting(true)
        updateAfterInkChange()
    }
    #endif
}

/// A card side's ink, in card face points at the view's size: the side's strokes as Nib's
/// model (`drawing`, a `NibDrawing`), drawn by Nib Ink's Metal surface (`InkSurfaceView`, as page slots and boards show
/// them), with Nib Ink's input, the eraser's touches and the hover and tool shadow on a plain canvas over it
/// (`CardInkCanvas`). No PencilKit view or value: the side's ink is the model from load to save, and the eraser cuts the
/// model's own strokes.
final class CardInkView: UIView {
    let surface = InkSurfaceView()
    let canvas = CardInkCanvas()
    /// The side's ink as shown. `strokes` is the array the surface draws.
    private(set) var drawing = NibDrawing()
    /// View points per face point.
    private(set) var scale: CGFloat = 1

    private static var face: CGSize { CGSize(width: StudyCard.faceSize.w, height: StudyCard.faceSize.h) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true
        addSubview(surface)
        // The highlighter's multiply layer under the ink layer (cards made from notes can carry highlighter strokes).
        layer.insertSublayer(surface.highlightLayer, below: surface.layer)
        addSubview(canvas)
        let input = canvas.inkInput
        input.fingerDraws = true
        // Widths are the pen bar's, in face points: the reference page width leaves them as they are, and the ball pen's
        // shaping is that of a page as wide as the card.
        input.fixedPageWidth = InkEngine.referencePageWidth
        input.tuningProvider = { style, _ in InkEngine.tuning(for: style, pageWidth: StudyCard.faceSize.w) }
        setDrawing(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Nib Ink's input takes the pen (true) or not (the eraser, or typing).
    func setDrawing(_ on: Bool) {
        canvas.inkInput.isEnabled = on
    }

    /// Shows a side's ink (face points).
    func show(_ drawing: NibDrawing) {
        self.drawing = drawing
        surface.setStrokes(drawing.strokes, pageOpen: true)
    }

    /// A finished stroke (pen lift): the surface already shows it (the same pieces), so nothing changes on screen.
    func append(_ stroke: EngineStroke) {
        drawing.append(stroke)
        surface.append(stroke)
    }

    /// The live stroke was dropped (cancelled, or the side cannot take it).
    func dropLive() { surface.dropEnded() }

    // MARK: Erasing

    /// One eraser gesture: the side's ink when it went down (a cancelled gesture puts it back) and the eraser's grid.
    struct Erase {
        var last: CGPoint?
        let original: NibDrawing
        var session: StrokeErasing.Session
        var changed = false
    }

    /// Starts an eraser gesture; nil when the side has no strokes.
    func beginErase() -> Erase? {
        guard !drawing.isEmpty else { return nil }
        return Erase(original: drawing, session: StrokeErasing.Session(drawing.strokes))
    }

    /// Erases along `points` (face points, after the gesture's last point) with a circle of `radius`: the model takes
    /// the same splices as the eraser's grid (a whole stroke out for the Stroke eraser), and the surface re-renders only
    /// the changed rect.
    func erase(_ e: inout Erase, along points: [CGPoint], radius: Double, mode: StrokeErasing.Mode) {
        guard !points.isEmpty else { return }
        var path: [CGPoint] = []
        path.reserveCapacity(points.count + 1)
        if let l = e.last { path.append(l) }
        path += points
        e.last = points.last
        let eraser = StrokeErasing.Eraser(points: path, radius: radius)
        guard let change = e.session.erase(eraser, mode: mode, erases: { _ in true }) else { return }
        for sp in change.splices.reversed() { drawing.splice(sp.index, with: sp.pieces) }
        e.changed = true
        surface.replace(drawing.strokes, dirty: change.dirty)
    }

    /// A cancelled gesture: the ink it started with.
    func cancelErase(_ e: Erase) {
        guard e.changed else { return }
        drawing = e.original
        surface.setStrokes(drawing.strokes)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let face = Self.face
        guard bounds.width > 0, bounds.height > 0 else { return }
        scale = bounds.width / face.width
        canvas.frame = bounds
        canvas.pin(zoom: scale, face: face)
        surface.frame = bounds
        surface.setVisible(pageRect: CGRect(origin: .zero, size: face), scale: scale)
    }
}

/// Claims a one-finger touch on the card's canvas for the canvas: the sheet's swipe down
/// to dismiss and the content's scroll never take a pen or eraser stroke that runs down the card. PencilKit's canvas
/// claimed such touches with its own recognisers; on Nib's plain canvas an eraser drag (Nib Ink's input is off then)
/// pulled the sheet, which asked to save or discard the card. It recognises at once, alongside the canvas's own
/// recognisers (Nib Ink's input, the touch observer, hover), never cancels or delays touches, and ends at a second touch,
/// so two fingers still scroll a sheet too short for the card.
final class CardTouchClaim: UIGestureRecognizer, UIGestureRecognizerDelegate {
    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        switch state {
        case .possible: state = (event.touches(for: self)?.count ?? touches.count) == 1 ? .began : .failed
        case .began, .changed: state = .ended
        default: break
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .began || state == .changed { state = .changed }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .began || state == .changed { state = .ended } else if state == .possible { state = .failed }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .began || state == .changed { state = .cancelled } else if state == .possible { state = .failed }
    }

    /// Alongside the canvas's own recognisers, and alongside a scroll view's pan that needs two or more fingers (the
    /// card sheet's content scroll while writing: two fingers still scroll it). Any other (the
    /// sheet's swipe to dismiss, a one-finger pan) loses to it.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        if other.view === view { return true }
        if let pan = other as? UIPanGestureRecognizer, pan.view is UIScrollView, pan.minimumNumberOfTouches >= 2 { return true }
        return false
    }
}

/// The card side's input host (in place of a `PKCanvasView`): a scroll view that never
/// scrolls, zoomed to the card's scale (view points per face point) so the hover shadow sizes its nib as on a page
/// (`HoverShadow` reads `zoomScale`). It hosts Nib Ink's input, a passive touch observer that hands the eraser its
/// touches in face points, and Nib's hover and tool shadow. Transparent: the surface under it shows the ink.
final class CardInkCanvas: UIScrollView, UIScrollViewDelegate {
    /// The view the zoom applies to (a scroll view zooms only through one): empty, the face's size at zoom 1.
    private let zoomed = UIView()
    private let touchObserver = TouchObserver()

    /// Eraser touches in face points.
    var onEraserTouches: ((UITouch.Phase, [CGPoint]) -> Void)?

    /// Nib's engine input, in face points.
    private(set) lazy var inkInput: InkInputRecognizer = {
        let g = InkInputRecognizer()
        g.toPage = { [weak self] p in
            let z = (self?.zoomScale ?? 1) > 0 ? (self?.zoomScale ?? 1) : 1
            return CGPoint(x: p.x / z, y: p.y / z)
        }
        g.isEnabled = false
        addGestureRecognizer(g)
        return g
    }()

    /// Nib's hover and tool shadow (the look comes from the editor, `HoverShadowHost`).
    private(set) lazy var hoverShadow: HoverShadow = {
        let h = HoverShadow(canvas: self)
        h.takesEngineInk = { [weak self] in self?.inkInput.isEnabled ?? false }
        return h
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isScrollEnabled = false
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        clipsToBounds = true
        delegate = self
        zoomed.isUserInteractionEnabled = false
        addSubview(zoomed)
        touchObserver.onTouches = { [weak self] phase, touches in self?.track(phase, touches) }
        addGestureRecognizer(touchObserver)
        addGestureRecognizer(CardTouchClaim())
        _ = inkInput
        _ = hoverShadow
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { zoomed }

    /// Zooms to `scale` with both limits pinned to it (no pinch), the face at the top left.
    func pin(zoom scale: CGFloat, face: CGSize) {
        guard scale > 0 else { return }
        if zoomed.bounds.size != face {
            let z = zoomScale
            zoomScale = 1
            zoomed.frame = CGRect(origin: .zero, size: face)
            contentSize = face
            zoomScale = z
        }
        if abs(zoomScale - scale) > 0.000_001 {
            minimumZoomScale = min(scale, zoomScale)
            maximumZoomScale = max(scale, zoomScale)
            setZoomScale(scale, animated: false)
        }
        minimumZoomScale = scale
        maximumZoomScale = scale
        pinchGestureRecognizer?.isEnabled = false
        contentOffset = .zero
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        pinchGestureRecognizer?.isEnabled = false
    }

    private func track(_ phase: UITouch.Phase, _ touches: [UITouch]) {
        // As a page canvas does (`PageCanvasView.track`): ink timing and latency, and no new background work while the
        // pen is down.
        if InkTiming.isEnabled { InkTiming.shared.touch(phase, timestamp: touches.last?.timestamp ?? CACurrentMediaTime()) }
        if InkLatency.isEnabled { InkLatency.noteTouch(phase, timestamp: touches.last?.timestamp ?? CACurrentMediaTime()) }
        switch phase {
        case .began: WorkScheduler.shared.penDown(true); PaperTrail.touch(true)
        case .ended, .cancelled: WorkScheduler.shared.penDown(false); PaperTrail.touch(false)
        default: break
        }
        let z = zoomScale > 0 ? zoomScale : 1
        let points = touches.map { t in
            let p = t.location(in: self)
            return CGPoint(x: p.x / z, y: p.y / z)
        }
        onEraserTouches?(phase, points)
    }
}

extension CardSideEditorController: HoverShadowHost {
    /// The ball pen's nib in the pen bar's colour, or the Stroke eraser's mark; nothing while typing.
    var hoverShadowLook: HoverShadow.Look? {
        guard writing else { return nil }
        if erasing { return HoverShadow.Look(nib: .strokeEraser, color: HoverShadow.ringStroke) }
        return penStyle.map(EditorViewController.hoverLook)
    }

    var toolShadowSilhouette: ToolSilhouette? {
        guard writing else { return nil }
        return erasing ? .eraserStroke : .ballPen
    }
}

/// The card editor's pen choices: three ink colours and three widths in card face points, and
/// the small images the pen bar draws for them.
@MainActor
enum CardPen {
    static let colors: [(name: String, color: UIColor)] = [
        ("Black", UIColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 1)),
        ("Blue", UIColor(red: 0.13, green: 0.40, blue: 0.85, alpha: 1)),
        ("Red", UIColor(red: 0.86, green: 0.22, blue: 0.20, alpha: 1)),
    ]
    static let widths: [CGFloat] = [2.5, 4, 7]

    /// A 22 pt dot; the chosen one has a 2 pt ring 2 pt outside it.
    static func swatch(_ color: UIColor, chosen: Bool) -> UIImage {
        let size = CGSize(width: 30, height: 30)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let c = ctx.cgContext
            if chosen {
                c.setStrokeColor(UIColor.label.cgColor)
                c.setLineWidth(2)
                c.strokeEllipse(in: CGRect(x: 1, y: 1, width: 28, height: 28))
            }
            c.setFillColor(color.cgColor)
            c.fillEllipse(in: CGRect(x: 5, y: 5, width: 20, height: 20))
            c.setStrokeColor(UIColor(white: 1, alpha: 0.25).cgColor)
            c.setLineWidth(0.5)
            c.strokeEllipse(in: CGRect(x: 5, y: 5, width: 20, height: 20))
        }.withRenderingMode(.alwaysOriginal)
    }

    /// A short line as thick as the width (2, 3.5, 6 pt); the chosen one on a grey rounded tile.
    static func widthMark(_ width: CGFloat, chosen: Bool) -> UIImage {
        let size = CGSize(width: 30, height: 30)
        let line: CGFloat = width < 3 ? 2 : width < 5 ? 3.5 : 6
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let c = ctx.cgContext
            if chosen {
                c.setFillColor(UIColor.tertiarySystemFill.cgColor)
                c.addPath(UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 8).cgPath)
                c.fillPath()
            }
            c.setStrokeColor(UIColor.label.cgColor)
            c.setLineWidth(line)
            c.setLineCap(.round)
            c.move(to: CGPoint(x: 8, y: 15))
            c.addLine(to: CGPoint(x: 22, y: 15))
            c.strokePath()
        }.withRenderingMode(.alwaysOriginal)
    }
}
