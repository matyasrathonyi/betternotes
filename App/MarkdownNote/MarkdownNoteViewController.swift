import UIKit
import UniformTypeIdentifiers
import NibFormat
import NibStore
import NibEditing
import NibMarkdown
import NibVault

/// A Markdown note: a plain `.md` file edited as its own source.
///
/// The text storage holds the file's text, character for character; parsing (`MarkdownDocument`, kept in step with
/// every edit) only sets attributes. Nothing is written back from a model: an open and close without typing writes
/// nothing, and a save writes exactly what the text view holds. Outside changes (Obsidian, Finder, another device) are
/// read through the file presenter and shown; with unsaved edits they are merged by line, and where both changed the
/// same lines the other version is kept whole as a conflict copy beside the note.
final class MarkdownNoteViewController: KindEditorController, UITextViewDelegate, NSTextStorageDelegate,
    NSTextLayoutManagerDelegate, UIGestureRecognizerDelegate {
    let textView = MarkdownTextView.make()
    private let tabRow = UIView()
    let toolRow = UIView()
    private let statusFill = UIView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private(set) var shareButton: UIButton!
    private(set) var modeButton: UIButton!
    /// The iPad and the iPhone: the Text Size button in the tool row (`MarkdownZoom.menu`).
    private(set) var textSizeButton: UIButton?
    private lazy var tabRowTop = tabRow.topAnchor.constraint(equalTo: view.topAnchor)
    /// `PhoneCompanion.typingRow`: the tool row slides up under the tab row while the keyboard is up, and its buttons
    /// (`toolRowRight`: Outline and Backlinks, Source Mode, Share) move to the tab row's end.
    private lazy var toolRowTop = toolRow.topAnchor.constraint(equalTo: tabRow.bottomAnchor)
    private lazy var tabBarTrailing = tabBar.trailingAnchor.constraint(equalTo: tabRow.trailingAnchor)
    private var toolRowRight: UIStackView?
    private var rightInToolRow: [NSLayoutConstraint] = []
    private lazy var rightInTabRow: [NSLayoutConstraint] = toolRowRight.map { right in [
        right.trailingAnchor.constraint(equalTo: tabRow.safeAreaLayoutGuide.trailingAnchor, constant: -10),
        right.centerYAnchor.constraint(equalTo: tabRow.centerYAnchor),
        tabBar.trailingAnchor.constraint(equalTo: right.leadingAnchor, constant: -4),
    ] } ?? []
    private var typingTopShown = false
    /// The row over the keyboard (`MarkdownTouchRow`), shown while the text is edited: the iPhone, and the iPad with
    /// its on-screen keyboard.
    private var phoneRow: MarkdownTouchRow?
    /// Find in the tool row (iPhone and iPad): the system find bar over the note.
    private var findButton: UIButton?

    private let io = PackageIO(label: "nib.markdown-note")
    private(set) var file: MarkdownNoteFile?
    private var presenter: NotebookPresenter?
    /// Writes without coordination (Obsidian, a text editor, a script on the Mac) reach no presenter: the file's vnode
    /// is watched too. Both only schedule a read that compares bytes.
    private var watcher: FileChangeWatcher?
    /// The open file, for the presenter's queue: a coordinated move updates the file's path before the main actor runs,
    /// so a save that starts in between already writes to the new path.
    private let fileRef = MarkdownFileRef()
    /// The file was deleted or moved out of the library: nothing is saved any more; the tab closes.
    private var gone = false
    /// The source mirrored as UTF-16 with its parse, updated from the text storage's edits.
    private(set) var document = MarkdownDocument("")
    let styles = MarkdownAttributes()
    /// The pictures of this note's images (MarkdownImages.swift).
    let images = MarkdownImageLoader()
    /// Notes embedded in this one (`MarkdownEmbeds.swift`).
    let embeds = MarkdownEmbedLoader()
    /// Files this editor put into the vault, by the path their embed names (`MarkdownAttachments.swift`): drawn before
    /// the vault's next scan lists them.
    var insertedAttachments: [String: URL] = [:]
    /// Photo Library, camera, scanner and file picker (`MarkdownAttachments.swift`), made on first use.
    var attachSourcesStore: AttachSources?
    /// Where pending pictures and files go, following the edits made while they are read and stored.
    var attachAnchors: [UUID: Int] = [:]
    /// Frontmatter as the Properties block (`MarkdownNoteProperties.swift`).
    let propertiesView = MarkdownPropertiesView()
    /// Edit as Source: the YAML shows in Live Preview and the caret may go in, until it leaves.
    var propertiesSource = false
    /// `.obsidian/types.json` of the vault (read only).
    var propertyTypes: [String: MDPropertyType] = [:]
    var propertiesRefreshQueued = false
    /// The column width the images were last laid out for.
    private var imageLayoutColumn: CGFloat = 0
    /// Live Preview hides syntax away from the caret; Source shows every character. Cmd-E switches; each window
    /// remembers its choice (`Self.modeKey` in the scene session).
    private(set) var mode: MDMode = .livePreview
    static let modeKey = "nib.markdown.mode"
    private var hasBOM = false
    private(set) var lineEnding: MarkdownFileText.LineEnding = .lf
    private(set) var isWritable = false
    private(set) var loading = true
    /// Attribute passes and outside text being applied: not the user's edits.
    private var applying = false
    private var applyingOutside = false
    private var editGeneration = 0
    private var savedGeneration = 0
    private var saveTask: Task<Void, Never>?
    private var syncTail: Task<Void, Never>?
    private var remoteTask: Task<Void, Never>?
    private var lastSelection: NSRange?
    /// The caret an edit styled its blocks for, until the caret move after it (`textViewDidChangeSelection`).
    private var editSelection: NSRange?
    /// Set while the caret is moved onto a table cell's text (`snapTableCaret`).
    private var snappingTableCaret = false
    /// Set while a note move places the caret: true for Option-arrows (in a grid table they cross cells as an arrow
    /// does), false for Cmd-arrows, Home and End (they stop at the cell's text edge); nil otherwise.
    var movingByKey: Bool?
    /// `editGeneration` at the last selection change: a selection change after an edit is the edit's, not a move.
    private var selectionEditGeneration = 0
    private weak var boxTap: UITapGestureRecognizer?
    /// The running Export as PDF or Word (MarkdownNoteExporting.swift).
    var noteExport: Task<Void, Never>?
    /// The column width the tables were last laid out in.
    private var tableLayoutColumn: CGFloat = 0
    /// A typing rule's own text changes are going in (`MarkdownNoteTyping`): not keystrokes to judge again.
    var applyingRule = false
    /// Closing characters a rule inserted for an opening one, still on the caret's line: typing one steps over it.
    var typingClosers: [Int] = []
    /// The note's undo steps (`MDUndoGroup`), most recent last: one Undo takes back the last group whole, whatever
    /// steps the text view kept for it (`MarkdownNoteTyping`).
    var undoGroups: [MDUndoGroup] = []
    /// Whether the last group still takes keys (a caret move, a pause or another kind of edit ends it).
    var groupOpen = false
    /// Groups an Undo took back, most recent last: one Redo puts the last one back whole.
    var redoGroups: [MDUndoGroup] = []
    /// The selection as the last key found it: where a group that starts with the next key began.
    var keySelection = NSRange(location: 0, length: 0)
    /// The pause mark waiting for half a second without keys (`MarkdownNoteTyping.schedulePauseMark`).
    var pauseMark: DispatchWorkItem?
    /// A pause mark not placed because the editor was closing: placed after all if the close is abandoned.
    var pauseSkipped = false
    /// The group an Undo took off the stack and has not finished with, and where it sat (`MDUndoGroup.restore`).
    var undoneGroup: (group: MDUndoGroup, since: Int)?
    /// An Undo just took back a pause mark: one more Undo follows.
    var passOverMark = false
    /// The next grouped Undo or Redo, waiting for the next main-queue pass.
    var pendingGroupStep: (() -> Void)?
    /// A further Undo or Redo of a group is running.
    var groupingUndo = false
    /// Counts edits that are not an Undo or Redo, and the user's own Undo and Redo commands: a grouped Undo or Redo
    /// still to come stops when one came between.
    var noteEdits = 0
    /// What each fold hides, whole lines, mapped through edits (MarkdownFolds.swift, the Mac): the view's state,
    /// never saved. The folded line is the one above. `foldHidden`: the same, sorted and merged.
    var foldRanges: [NSRange] = []
    var foldHidden: [NSRange] = []
    /// The foldable line under the pointer, and the chevrons shown beside lines (by line start).
    var hoverFoldLine: Int?
    var foldChevrons: [Int: UIButton] = [:]
    /// Foldable callouts (MarkdownCalloutFolds.swift, the Mac): folded or not by block start, when clicked since the
    /// open (the marker decides otherwise), and the chevrons after their titles. The view's state, never saved.
    var calloutFolds: [Int: Bool] = [:]
    var calloutChevrons: [Int: CalloutFoldControl] = [:]
    var calloutChevronsQueued = false
    /// The fixed end of a selection the note's own Shift moves made (`markdownMove`), while it is still the selection.
    var moveAnchor: (anchor: Int, selection: NSRange)?

    /// The readable column: 700 px of text (times the zoom) on the Mac, plus the text
    /// container's line padding on each side; 720 pt times the text size on the iPad, so a line keeps its words.
    static var columnWidth: CGFloat {
        InputStyleMode.isPointerFirst ? 700 * MarkdownAttributes.px * MarkdownAttributes.zoom + 10 : 720 * MarkdownAttributes.zoom
    }
    static let pageColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 1) : .white }

    private var bases: MarkdownBaseStore? { root.map { MarkdownBaseStore(support: $0.support) } }
    private var currentURL: URL { file?.url ?? url }
    var noteID: String { NotebookSummary.markdownID(currentURL) }
    var noteTitle: String { LibraryEntry.displayName(of: currentURL.lastPathComponent) }

    // MARK: View

    override func viewDidLoad() {
        super.viewDidLoad()
        #if DEBUG
        UndoClearLog.install()
        #endif
        if PointerMenu.isOn { view.adoptsSystemMenus = true } // the Mac: this screen's menus are the app's own (`PointerMenu`)
        view.backgroundColor = Self.pageColor
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        wireTabBar(tabBar)
        buildChrome()
        configureTextView()
        installTableContextMenu()
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)
        NSLayoutConstraint.activate([spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                                     spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor)])
        spinner.startAnimating()
        reloadTabs()
        Task { await open() }
    }

    private func configureTextView() {
        textView.delegate = self
        textView.textStorage.delegate = self
        textView.backgroundColor = .clear
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.accessibilityIdentifier = "mdnote.text"
        textView.isEditable = false
        textView.isFindInteractionEnabled = true
        // Byte for byte: nothing may change characters the person did not type.
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.autocapitalizationType = .sentences
        textView.allowsEditingTextAttributes = false
        // Writing Tools give plain text back: a list or a table they make would be rich text Markdown cannot hold.
        textView.allowedWritingToolsResultOptions = [.plainText]
        textView.contentInsetAdjustmentBehavior = .never
        textView.inputAssistantItem.leadingBarButtonGroups = []
        textView.inputAssistantItem.trailingBarButtonGroups = []
        SpellMarkUndo.configure(textView, .markdownNote)
        textView.textLayoutManager?.delegate = self
        textView.onToggleMode = { [weak self] in self?.toggleMode() }
        textView.onKey = { [weak self] key in self?.markdownKey(key) }
        textView.editableRange = { [weak self] range in
            guard let self, let allowed = self.propertiesGuard(range) else { return range }
            return allowed.length > 0 ? allowed : nil
        }
        textView.markdownKeysEnabled = { [weak self] in self?.canType ?? false }
        textView.onFollow = { [weak self] in self?.followLinkAtCaret() }
        textView.completionKeys = { [weak self] in self?.completionKeyCommands ?? [] }
        textView.onNavigate = { [weak self] step in if step < 0 { self?.goBack() } else { self?.goForward() } }
        installLinkTap()
        installProperties()
        images.changed = { [weak self] in self?.restyleImages() }
        NotificationCenter.default.addObserver(self, selector: #selector(webImagesSettingChanged),
                                               name: MarkdownImageLoader.webImagesChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(markdownZoomChanged),
                                               name: MarkdownZoom.changed, object: nil)
        installEmbeds()
        installWikilinks()
        textView.onMove = { [weak self] move in self?.markdownMove(move) }
        textView.onDelete = { [weak self] group in self?.markdownDelete(group: group) }
        textView.onUndoCommand = { [weak self] in
            self?.groupLog("undo command, can undo \(self?.sourceUndo.canUndo ?? false)")
            self?.finishGroupSteps()
            self?.noteEdits += 1
        }
        NotificationCenter.default.addObserver(self, selector: #selector(sourceDidUndo(_:)),
                                               name: .NSUndoManagerDidUndoChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(sourceDidRedo(_:)),
                                               name: .NSUndoManagerDidRedoChange, object: nil)
        textView.onPaste = { [weak self] text in self?.markdownPaste(text) ?? false }
        // The touch typing row's Attach (MarkdownTouchRow): the Insert button's choices.
        MarkdownTouchRow.insertAttachment = { editor, anchor in editor.presentAttachChoices(from: anchor) }
        textView.onPasteAttachments = { [weak self] in self?.pasteAttachments() ?? false }
        textView.canPasteAttachments = { [weak self] in self?.canPasteAttachments ?? false }
        textView.textDropDelegate = self
        installAttachmentDrop()
        let boxTap = UITapGestureRecognizer(target: self, action: #selector(tapBox(_:)))
        boxTap.delegate = self
        textView.addGestureRecognizer(boxTap)
        // The text view's own taps (caret placement) wait for a tap on a box to fail, so a box tap does not reveal it.
        for g in textView.gestureRecognizers ?? [] where g !== boxTap && g is UITapGestureRecognizer { g.require(toFail: boxTap) }
        self.boxTap = boxTap
        installFoldHover()
        textView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(textView)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: toolRow.bottomAnchor),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func buildChrome() {
        tabRow.backgroundColor = EditorPalette.tabRow
        toolRow.backgroundColor = EditorPalette.toolRow
        tabBar.activeColor = EditorPalette.tabActive
        for v in [tabRow, toolRow] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        tabBar.translatesAutoresizingMaskIntoConstraints = false
        tabRow.addSubview(tabBar)
        shareButton = ChromeButton.make(symbol: "square.and.arrow.up", id: "mdnote.share", label: "Share", pointSize: 18)
        shareButton.showsMenuAsPrimaryAction = true
        shareButton.menu = UIMenu(children: [
            UIAction(title: "Send a Copy", image: NibIcon.image("doc")) { [weak self] _ in self?.sendCopy() },
        ] + exportMenuActions + [PrintSheet.menuSection { [weak self] in self?.printNote() }])
        ChromeButton.size(shareButton, 36, 36)
        modeButton = ChromeButton.make(symbol: "chevron.left.forwardslash.chevron.right", id: "mdnote.mode",
                                       label: "Source Mode", pointSize: 17)
        modeButton.addAction(UIAction { [weak self] _ in self?.toggleMode() }, for: .primaryActionTriggered)
        ChromeButton.size(modeButton, 36, 36)
        var rightButtons: [UIView] = [modeButton, shareButton]
        if !InputStyleMode.isPointerFirst {
            // Touch: Find has no other way in without a hardware keyboard (the Mac has Command-F and Edit > Find).
            let find = ChromeButton.make(symbol: "search", id: "mdnote.find", label: "Find", pointSize: 17) { [weak self] in
                self?.presentFind()
            }
            ChromeButton.size(find, 36, 36)
            findButton = find
            rightButtons.insert(find, at: 0)
        }
        // iPad and iPhone: Insert (Photo Library, Take Photo, Scan Document, Choose File: any file). The Mac pastes,
        // drops and has Edit > Insert Picture instead (MarkdownAttachments.swift).
        if !InputStyleMode.isPointerFirst {
            let insert = ChromeButton.make(symbol: "photo.badge.plus", id: "mdnote.insert", label: "Insert Picture or File", pointSize: 18)
            insert.showsMenuAsPrimaryAction = true
            insert.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
                guard let self, canType else { return done([]) }
                done(attachSources.menu(files: true).children)
            }])
            ChromeButton.size(insert, 36, 36)
            rightButtons.insert(insert, at: 0)
        }
        if !InputStyleMode.isPointerFirst {
            // The iPad and the iPhone: Text Size, after the sidebar button (`installPanelButton` puts that first).
            let size = ChromeButton.make(symbol: "textformat.size", id: "mdnote.textSize", label: "Text Size", pointSize: 17)
            size.showsMenuAsPrimaryAction = true
            size.menu = MarkdownZoom.menu()
            ChromeButton.size(size, 36, 36)
            textSizeButton = size
            rightButtons.insert(size, at: 0)
        }
        let right = UIStackView(arrangedSubviews: rightButtons)
        right.spacing = 8
        right.translatesAutoresizingMaskIntoConstraints = false
        toolRow.addSubview(right)
        statusFill.backgroundColor = EditorPalette.tabRow
        statusFill.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(statusFill, at: 0)
        NSLayoutConstraint.activate([
            tabRowTop,
            tabRow.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tabRow.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tabRow.heightAnchor.constraint(equalToConstant: MacTitleBar.tabRowHeight),
            tabBar.leadingAnchor.constraint(equalTo: tabRow.leadingAnchor),
            tabBarTrailing,
            tabBar.topAnchor.constraint(equalTo: tabRow.topAnchor),
            tabBar.bottomAnchor.constraint(equalTo: tabRow.bottomAnchor),
            toolRowTop,
            toolRow.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            toolRow.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            toolRow.heightAnchor.constraint(equalToConstant: 44),
            statusFill.topAnchor.constraint(equalTo: view.topAnchor),
            statusFill.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            statusFill.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            statusFill.bottomAnchor.constraint(equalTo: tabRow.topAnchor),
        ])
        rightInToolRow = [right.trailingAnchor.constraint(equalTo: toolRow.safeAreaLayoutGuide.trailingAnchor, constant: -10),
                          right.centerYAnchor.constraint(equalTo: toolRow.centerYAnchor)]
        NSLayoutConstraint.activate(rightInToolRow)
        toolRowRight = right
        if PhoneLayout.isOn || MarkdownTouchRow.isOn {
            // iPhone: a keyboard change runs a layout pass, which sets the text's bottom inset over the keyboard
            // (`viewDidLayoutSubviews`). Without it the inset stayed 0 in landscape and the caret's line went under the
            // keyboard (simulator run).
            let probe = UIView()
            probe.isUserInteractionEnabled = false
            probe.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(probe)
            NSLayoutConstraint.activate([
                probe.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
                probe.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                probe.widthAnchor.constraint(equalToConstant: 0),
                probe.heightAnchor.constraint(equalToConstant: 0),
            ])
        }
        if PhoneCompanion.typingRow {
            // The tool row slides under the tab row, never over it.
            view.insertSubview(toolRow, belowSubview: tabRow)
        }
        if MarkdownTouchRow.isOn {
            let row = MarkdownTouchRow(editor: self)
            row.isHidden = true
            view.addSubview(row)
            phoneRow = row
            // A checkpoint too: plain typing keeps its group open and may close none.
            for name in [Notification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange,
                         .NSUndoManagerCheckpoint] {
                NotificationCenter.default.addObserver(self, selector: #selector(phoneRowUndoChanged(_:)), name: name, object: nil)
            }
        }
        installNavigationButtons()
        installPanelButton()
    }

    /// The row over the keyboard: shown while the text is edited, over the keyboard or, on the iPhone with none on
    /// screen (a hardware keyboard), at the bottom of the safe area. The iPad shows it only over its on-screen keyboard:
    /// with a hardware keyboard the note is as before, the shortcuts do the formatting.
    private func layOutPhoneRow() {
        guard let row = phoneRow else { return }
        let keyboardHeight = view.bounds.maxY - keyboardTop
        let show = textView.isFirstResponder && textView.isEditable && (PhoneLayout.isOn || keyboardHeight > 150)
        if row.isHidden == show {
            row.isHidden = !show
            if show { row.update() }
        }
        guard show else { return }
        let bottom = min(keyboardTop, view.bounds.maxY - view.safeAreaInsets.bottom)
        let frame = CGRect(x: 0, y: bottom - MarkdownTouchRow.height, width: view.bounds.width, height: MarkdownTouchRow.height)
        if row.frame != frame { row.frame = frame }
        if view.subviews.last !== row { view.bringSubviewToFront(row) }
    }

    /// The keyboard's top edge in the view; DEBUG `-NibSimulatedKeyboard <height>`: the stand-in panel's, for a
    /// simulator with a hardware keyboard connected (DebugKeyboard.swift), as text documents.
    var keyboardTop: CGFloat {
        #if DEBUG
        if textView.isFirstResponder, let top = DebugKeyboard.top(in: view) { return top }
        #endif
        return view.keyboardLayoutGuide.layoutFrame.minY
    }

    @objc private func phoneRowUndoChanged(_ note: Notification) {
        guard let row = phoneRow, !row.isHidden, (note.object as? UndoManager) === textView.undoManager else { return }
        // After the step is in place (a typing group closes before its edit is counted).
        DispatchQueue.main.async { [weak row] in row?.update() }
    }

    func textViewDidBeginEditing(_ textView: UITextView) { if phoneRow != nil { view.setNeedsLayout() } }
    /// "Keep Editing" after a failed close: the typing step the close left open ends now, as the skipped mark would have.
    override func exitAbandoned() {
        guard pauseSkipped else { return }
        pauseSkipped = false
        markPause(leaving: true)
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        if phoneRow != nil { view.setNeedsLayout() }
        // The Mac: a pause mark still due ends the note's typing step now, before another field takes keys.
        // Not while the note closes or is switched away from: the window's undo manager goes on to another editor.
        if let p = pauseMark, !p.isCancelled {
            p.cancel()
            if !isExiting, !gone { markPause(leaving: true) } else { pauseSkipped = !gone }
        }
    }

    /// `PhoneCompanion.typingRow` (proposal iPhone row 4): while the keyboard is up for the text, one top row, the tab
    /// row with the tool row's buttons at its end. Putting the keyboard away (a drag down) brings the tool row back.
    private func updateTypingTop() {
        guard PhoneCompanion.typingRow, let right = toolRowRight else { return }
        let compact = textView.isFirstResponder && view.keyboardLayoutGuide.layoutFrame.minY < view.bounds.maxY - 60
        guard compact != typingTopShown else { return }
        typingTopShown = compact
        NSLayoutConstraint.deactivate(compact ? rightInToolRow + [tabBarTrailing] : rightInTabRow)
        right.removeFromSuperview()
        (compact ? tabRow : toolRow).addSubview(right)
        NSLayoutConstraint.activate(compact ? rightInTabRow : rightInToolRow + [tabBarTrailing])
        toolRowTop.constant = compact ? -44 : 0
        toolRow.accessibilityElementsHidden = compact
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            UIView.animate(withDuration: 0.25) {
                self.toolRow.alpha = compact ? 0 : 1
                self.view.layoutIfNeeded()
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        var top = view.safeAreaInsets.top
        if let window = view.window, let scene = window.windowScene, window.bounds.size == scene.screen.bounds.size,
           let bar = scene.statusBarManager, !bar.isStatusBarHidden, bar.statusBarFrame.height > 0, !PhoneLayout.isOn {
            top = min(top, EditorTopBar.fullScreenTabRowTop)
        }
        if MacTitleBar.isOn { top = 0 } // Mac: the tab row is the title bar row (`MacTitleBar`)
        if tabRowTop.constant != top { tabRowTop.constant = top }
        updateTypingTop()
        // A centred column, as text documents; the full width minus a margin on a phone.
        let side = PhoneLayout.isOn ? 16 : max(24, (textView.bounds.width - Self.columnWidth) / 2)
        let textTop = layOutProperties(top: PhoneLayout.isOn ? 16 : 32, side: side)
        let insets = UIEdgeInsets(top: textTop, left: side, bottom: 200, right: side)
        if textView.textContainerInset != insets { textView.textContainerInset = insets }
        if !foldChevrons.isEmpty { DispatchQueue.main.async { [weak self] in self?.layOutFoldChevrons() } }
        if !calloutChevrons.isEmpty { queueCalloutChevrons() }
        layOutPhoneRow()
        let row = phoneRow.map { $0.isHidden ? 0 : MarkdownTouchRow.height } ?? 0
        let overlap = max(0, textView.frame.maxY - min(keyboardTop, view.bounds.maxY - (row > 0 ? view.safeAreaInsets.bottom : 0))) + row
        if abs(textView.contentInset.bottom - overlap) > 0.5 {
            textView.contentInset.bottom = overlap
            textView.verticalScrollIndicatorInsets.bottom = overlap
        }
        // Which grids are wider than the column, and how wide tables wrap, depends on its width.
        if abs(tableColumn.width - tableLayoutColumn) > 0.5 {
            tableLayoutColumn = tableColumn.width
            if !loading {
                let tables = document.blocks.indices.filter { document.blocks[$0].kind == .table }
                if !tables.isEmpty { restyle(blocks: tables, selection: textView.isFirstResponder ? textView.selectedRange : nil) }
            }
        }
        // Pictures are never wider than the column.
        if !loading, abs(imageColumn - imageLayoutColumn) > 0.5 { restyleImages() }
    }

    override func applyLightChrome(_ light: Bool) {
        statusFill.backgroundColor = EditorPalette.tabRow
    }

    // MARK: Open

    private func open() async {
        do {
            // iCloud: download first and keep every other device's version (merged by line or kept as a copy).
            try await CloudVersions.prepareForOpen(url, root: root)
            guard !didFinish else { return }
            let fileRef = self.fileRef
            let presenter = NotebookPresenter(url: url, onEvent: { [weak self] event in
                if case .moved(let newURL) = event { fileRef.file?.moved(to: newURL) }
                Task { @MainActor in self?.presenterEvent(event) }
            }, onSave: { [weak self] in
                try await self?.saveNow()
            })
            let file = MarkdownNoteFile(url: url, base: nil, io: io, presenter: presenter)
            self.presenter = presenter
            self.file = file
            fileRef.file = file
            let opened = try await file.open()
            guard !didFinish else { return }
            switch opened {
            case .editable(let text):
                show(text)
                isWritable = true
            case .readOnly(let message):
                let data = file.base ?? Data()
                show(MarkdownFileText(text: String(decoding: data, as: UTF8.self)))
                isWritable = false
                showError(message)
            }
            if let base = file.base { bases?.store(base, id: noteID) }
            host?.editor(self, opened: noteTitle, notebookID: noteID)
            loading = false
            spinner.stopAnimating()
            textView.isEditable = isWritable && !isClosing
            refreshProperties()
            loadPropertyTypes()
            // Live Preview starts the caret below the Properties block, never in the YAML.
            if mode == .livePreview, let fm = MarkdownProperties.showsBlock(document) {
                textView.selectedRange = NSRange(location: fm.bodyStart, length: 0)
            }
            applyPendingNavigation()
            restorePanel()
            showPendingPlace()
            ownUndo.removeAllActions()
            textView.undoManager?.removeAllActions()
            if let m = textView.undoManager { SpellMarkUndo.cleared(m) }
            clearUndoGroups()
            presenter.register()
            startWatcher(file.url)
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(didEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
            center.addObserver(self, selector: #selector(willEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
            if isWritable, document.length == 0 { textView.becomeFirstResponder() }
            #if DEBUG
            // UI tests: `-NibMarkdownCaret <offset>` opens the note with the caret there (the test simulator's arrow
            // keys do not reach the text view).
            if isWritable, let c = UserDefaults.standard.string(forKey: "NibMarkdownCaret").flatMap(Int.init),
               c >= 0, c <= document.length {
                DebugKeyboard.attach(textView)
                textView.becomeFirstResponder()
                textView.selectedRange = NSRange(location: c, length: 0)
            }
            #endif
        } catch {
            spinner.stopAnimating()
            showError("This note could not be opened: \(error.localizedDescription)")
        }
    }

    /// Replaces everything shown with `text` (the open).
    private func show(_ text: MarkdownFileText) {
        if let stored = storedMode { mode = stored }
        updateModeButton()
        hasBOM = text.hasBOM
        document = MarkdownDocument(text.text)
        clearFolds()
        lineEnding = MarkdownFileText.dominantLineEnding(document.units)
        let s = NSMutableAttributedString(string: text.text, attributes: styles.bodyAttributes)
        for run in MarkdownStyler.runs(in: document, range: NSRange(location: 0, length: document.length), selection: nil, mode: mode) {
            s.setAttributes(styles.attributes(run.style), range: run.range)
        }
        layOutTables(s, blocks: document.blocks.indices, selection: nil)
        layOutImages(s, blocks: document.blocks.indices, selection: nil)
        layOutMath(s, blocks: document.blocks.indices, selection: nil)
        layOutCallouts(s, blocks: document.blocks.indices)
        layOutWikilinks(s, blocks: document.blocks.indices)
        applying = true
        textView.attributedText = s
        applying = false
        textView.typingAttributes = styles.bodyAttributes
        lastSelection = nil
        queueCalloutChevrons()
        refreshProperties()
    }

    /// The text as the file will hold it.
    var currentText: MarkdownFileText { MarkdownFileText(text: textView.textStorage.string, hasBOM: hasBOM) }

    // MARK: Editing

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorage.EditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard !applying, editedMask.contains(.editedCharacters) else { return }
        let old = NSRange(location: editedRange.location, length: editedRange.length - delta)
        var buffer = [UInt16](repeating: 0, count: editedRange.length)
        (textStorage.string as NSString).getCharacters(&buffer, range: editedRange)
        if !typingClosers.isEmpty {
            typingClosers = MarkdownEditing.mapClosers(typingClosers, through: old,
                                                       old: document.units[old.location..<old.location + old.length], new: buffer)
        }
        let sameText = delta == 0 && document.units[old.location..<old.location + old.length].elementsEqual(buffer)
        noteTextEdit(old, old: document.units[old.location..<old.location + old.length], new: buffer)
        let dirty = document.replace(old, with: buffer)
        let refolded = mapFolds(old: old, newLength: buffer.count)
        mapCalloutFolds(old: old, newLength: buffer.count)
        mapAttachAnchors(old: old, newLength: buffer.count)
        queueCalloutChevrons()
        // Attributes may change here; characters may not.
        // The caret after the edit is a guess: the end of the edited range. The Mac also rewrites a stretch around a
        // typed key with the same characters (spelling): the caret stays where it is then, and the end of that stretch
        // can be a table's delimiter row (the guess would show the table as source). The caret move after an edit
        // restyles what the guess got wrong.
        let selection = sameText ? textView.selectedRange : NSRange(location: editedRange.location + editedRange.length, length: 0)
        editSelection = selection
        for run in MarkdownStyler.runs(in: document, range: dirty, selection: selection, mode: mode) {
            textStorage.setAttributes(styles.attributes(run.style), range: run.range)
        }
        if let first = document.blockIndex(at: dirty.location) {
            var last = first
            while last + 1 < document.blocks.count, document.blocks[last + 1].range.location < dirty.location + dirty.length { last += 1 }
            layOutTables(textStorage, blocks: first...last, selection: selection)
            layOutImages(textStorage, blocks: first...last, selection: selection)
            layOutMath(textStorage, blocks: first...last, selection: selection)
            layOutCallouts(textStorage, blocks: first...last)
            layOutWikilinks(textStorage, blocks: first...last)
            let start = min(dirty.location, document.blocks[first].range.location)
            let end = max(dirty.location + dirty.length, NSMaxRange(document.blocks[last].range))
            layOutFolds(textStorage, in: NSRange(location: start, length: min(end, textStorage.length) - start))
            SpellMarkUndo.restyled(textView, range: NSRange(location: start, length: min(end, textStorage.length) - start))
        } else {
            SpellMarkUndo.restyled(textView, range: NSRange(location: dirty.location, length: min(NSMaxRange(dirty), textStorage.length) - dirty.location))
        }
        #if DEBUG
        PerfCounters.edits += 1
        PerfCounters.restyledUnits += dirty.length
        if let first = document.blockIndex(at: dirty.location), let last = document.blockIndex(at: max(dirty.location, dirty.location + dirty.length - 1)) {
            PerfCounters.restyledBlocks += last - first + 1
        }
        #endif
        propertiesTextChanged(dirty)
        if let refolded { DispatchQueue.main.async { [weak self] in self?.restyleFolds(refolded) } }
        if !applyingOutside { markEdited() }
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard isWritable, !loading else { return false }
        if completionTakesReturn(text) { return false }
        // A delete reaching a code block's hidden fence line from outside shows it first (the caret onto it).
        if !applyingRule, !sourceUndo.isUndoing, !sourceUndo.isRedoing, textView.markedTextRange == nil, let stop = hiddenFenceStop(range) {
            stopAtFence(stop)
            return false
        }
        // Live Preview with the Properties block: the hidden YAML is edited only through the block.
        if !applyingRule, !sourceUndo.isUndoing, !sourceUndo.isRedoing, textView.markedTextRange == nil {
            if let allowed = propertiesGuard(range) {
                // Wholly in the YAML (Backspace at the text's start, Find and Replace in the YAML): nothing changes.
                // Reaching across into the text: only the part below the YAML changes, as one undo step.
                if range.location + range.length <= allowed.location { return false }
                let fixed = Self.normalizeLineEndings(text, to: lineEnding)
                let caret = NSRange(location: allowed.location + (fixed as NSString).length, length: 0)
                _ = apply(MDEdit(changes: [.init(allowed, fixed)], selection: caret))
                return false
            }
            if !text.isEmpty, range.length == 0, propertiesNeedLineBreak(at: range.location) {
                // Right after a closing `---` that ends the file: the text goes on a new line (the storage is edited
                // directly, so this does not come back here).
                let inserted = lineEndingString + Self.normalizeLineEndings(text, to: lineEnding)
                let caret = NSRange(location: range.location + (inserted as NSString).length, length: 0)
                _ = apply(MDEdit(changes: [.init(range, inserted)], selection: caret))
                return false
            }
        }
        // Typing only: not a paste, a replacement made in code (completion, a box, a link rewrite, Find and Replace),
        // Undo and Redo, or dictation.
        if !applyingRule, self.textView.commandEdits == 0, textView.markedTextRange == nil, !sourceUndo.isUndoing, !sourceUndo.isRedoing,
           textView.textInputMode?.primaryLanguage != "dictation", typingRule(range: range, text: text) { return false }
        // In a grid table, text the keyboard rules did not take (dictation, a text replacement, a drop, a paste the text
        // view makes, a cut) keeps the rows: line breaks as `<br>`, pipes escaped, and nothing over a pipe, the
        // delimiter row or a row's line break (the table's own rules and commands change those).
        if !applyingRule, !sourceUndo.isUndoing, !sourceUndo.isRedoing, textView.markedTextRange == nil {
            switch tableCellChange(range, text) {
            case .refuse: return false
            case .replace(let cell):
                guard let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
                      let end = textView.position(from: start, offset: range.length),
                      let r = textView.textRange(from: start, to: end) else { return false }
                textView.replace(r, withText: cell)
                // Before a table that starts the file the caret stays after the text, not on the header.
                if range.location == 0, range.length == 0, cell != text, cell.hasSuffix(lineEndingString) {
                    textView.selectedRange = NSRange(location: cell.utf16.count - lineEndingString.utf16.count, length: 0)
                }
                return false
            case .allow: break
            }
        }
        // A CRLF (or CR) note stays one: Return and pasted line breaks take the note's own ending.
        guard lineEnding != .lf, textView.markedTextRange == nil, text.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" })
        else { return true }
        let fixed = Self.normalizeLineEndings(text, to: lineEnding)
        guard fixed != text, let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
              let end = textView.position(from: start, offset: range.length),
              let textRange = textView.textRange(from: start, to: end) else { return true }
        textView.replace(textRange, withText: fixed)
        return false
    }

    static func normalizeLineEndings(_ s: String, to ending: MarkdownFileText.LineEnding) -> String {
        let lf = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return lf.replacingOccurrences(of: "\n", with: MarkdownFileText.string(for: ending))
    }

    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        // The Mac, in a table cell: the app's own menu at the pointer, the system's left empty.
        if presentTableContextMenu() { return UIMenu(children: []) }
        // Outside a table the system's own actions, as without this method (a nil here left UIKit's menu presentation
        // unfinished, so XCTest never saw the app idle).
        // Format right after the system's first group (Cut, Copy, Paste), where the system puts its own: at the end it
        // was pages away behind Replace, AutoFill and the rest (iPhone simulator).
        var children = MacMenu.appTransformations(suggestedActions, allowed: true)
        if let format = formatEditMenu() {
            // The system's own Format (Bold, Italic, Underline) showed beside it on the iPad: one Format, the note's.
            children = Self.withoutSystemFormat(children)
            children.insert(format, at: min(1, children.count))
        }
        return UIMenu(children: children + [tableMenu()].compactMap { $0 })
    }

    /// Touch: Format in the edit menu over a selection (the system's own Format needs rich text, which a note has
    /// not): the inline formats, each typing its Markdown as the row's buttons do.
    private func formatEditMenu() -> UIMenu? {
        guard !InputStyleMode.isPointerFirst, canType, textView.selectedRange.length > 0 else { return nil }
        let items: [(String, String, MarkdownKey)] = [("Bold", "bold", .bold), ("Italic", "italic", .italic),
                                                      ("Strikethrough", "strikethrough", .strike),
                                                      ("Highlight", "highlighter", .highlight), ("Code", "curlybraces", .inlineCode),
                                                      ("Link", "link", .link), ("Internal Link", "link.badge.plus", .wikilink)]
        return UIMenu(title: "Format", image: NibIcon.image("textformat"), children: items.map { title, icon, key in
            UIAction(title: title, image: NibIcon.image(icon)) { [weak self] _ in
                self?.markdownKey(key)
                self?.phoneRow?.update()
            }
        })
    }

    /// The edit menu's items without the system's Format submenu (and its Font and Text Style parts).
    private static func withoutSystemFormat(_ items: [UIMenuElement]) -> [UIMenuElement] {
        items.compactMap { e in
            guard let m = e as? UIMenu else { return e }
            if [UIMenu.Identifier.format, .textStyle, .font].contains(m.identifier) || m.title == "Format" { return nil }
            return m.replacingChildren(withoutSystemFormat(m.children))
        }
    }

    /// The formats that hold at the selection (`MarkdownEditing.activeFormats`), for the touch row's selected buttons.
    var activeFormats: MDActiveFormats {
        guard !loading else { return MDActiveFormats() }
        return MarkdownEditing.activeFormats(document, selection: textView.selectedRange)
    }

    /// Find (the tool row's button): the system find bar, as Command-F gives it; a short selection on one line
    /// becomes the search.
    func presentFind() {
        guard !loading, let find = textView.findInteraction else { return }
        let sel = textView.selectedRange
        if sel.length > 0, sel.length <= 200, NSMaxRange(sel) <= textView.textStorage.length {
            let s = (textView.textStorage.string as NSString).substring(with: sel)
            if !s.contains("\n"), !s.contains("\r") { find.searchText = s }
        }
        find.presentFindNavigator(showingReplace: false)
    }

    /// iPhone (simulator run, landscape): after a Return near the keyboard, UIKit's scroll to the caret
    /// stopped short and left the caret's line half under the keyboard. After each caret change, once the edit is laid
    /// out, the caret's whole line shows above the keyboard and the row over it (the text view's bottom inset): the note
    /// scrolls down that far and no further, and never up.
    private func keepCaretAboveKeyboard() {
        guard textView.isFirstResponder, textView.markedTextRange == nil, let end = textView.selectedTextRange?.end else { return }
        textView.scrollDownToShow(textView.caretRect(for: end).insetBy(dx: 0, dy: -4))
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        // Typing moves the caret too: `[[` and `#` completion follows both (MarkdownNoteCompletion.swift).
        defer { if !applying { updateCompletion() } }
        if let row = phoneRow, !row.isHidden { row.update() }
        noteSelection(textView.selectedRange)
        if PhoneLayout.isOn, textView.isFirstResponder {
            DispatchQueue.main.async { [weak self] in self?.keepCaretAboveKeyboard() }
        }
        guard !applying, !loading else { return }
        if skipFoldedCaret(from: lastSelection?.location ?? 0) { return }
        if !typingClosers.isEmpty {
            typingClosers = MarkdownEditing.liveClosers(typingClosers, units: document.units, selection: textView.selectedRange)
        }
        guard mode == .livePreview, textView.markedTextRange == nil else { return }
        if settlePropertiesSelection(textView.selectedRange) { return }
        // In a grid table the caret stays on a cell's text; moving it calls this again. Not after an edit: the caret
        // after typed text (a space after a cell's text) stays where the typing put it.
        let edited = editGeneration != selectionEditGeneration
        selectionEditGeneration = editGeneration
        if !snappingTableCaret, !edited {
            snappingTableCaret = true
            let moved = snapTableCaret(from: lastSelection)
            snappingTableCaret = false
            if moved { return }
        }
        let new = textView.selectedRange
        var blocks = MarkdownStyler.blocksToRestyle(document, from: lastSelection, to: new)
        if let guess = editSelection {
            blocks = Array(Set(blocks).union(MarkdownStyler.blocksToRestyle(document, from: guess, to: new))).sorted()
        }
        editSelection = nil
        lastSelection = new
        guard !blocks.isEmpty else { return }
        restyle(blocks: blocks, selection: new)
    }

    func restyle(blocks: [Int], selection: NSRange?) {
        applying = true
        let storage = textView.textStorage
        #if DEBUG
        PerfCounters.restyledBlocks += blocks.count
        #endif
        // One editing pass per run of adjacent blocks: a pass's edited range is everything from its first change to its
        // last, and what watches the storage (TextKit, SpellMarkUndo on the Mac) works on that whole range. Blocks far
        // apart (every image of a long note) in one pass made it the whole note (seconds on a 10,000-line note).
        for run in Self.adjacentRuns(blocks) {
            storage.beginEditing()
            for i in run where i < document.blocks.count {
                for r in MarkdownStyler.runs(for: document.blocks[i], units: document.units, selection: selection, mode: mode) {
                    storage.setAttributes(styles.attributes(r.style), range: r.range)
                }
            }
            layOutTables(storage, blocks: run, selection: selection)
            layOutImages(storage, blocks: run, selection: selection)
            layOutMath(storage, blocks: run, selection: selection)
            layOutCallouts(storage, blocks: run)
            layOutWikilinks(storage, blocks: run)
            if let a = run.first, let b = run.last, a < document.blocks.count {
                let from = document.blocks[a].range.location
                let to = NSMaxRange(document.blocks[min(b, document.blocks.count - 1)].range)
                layOutFolds(storage, in: NSRange(location: from, length: min(to, storage.length) - from))
            }
            storage.endEditing()
        }
        applying = false
        textView.typingAttributes = styles.bodyAttributes
        queueCalloutChevrons()
    }

    /// `blocks` sorted, without repeats, cut where an index is not the one before plus one.
    static func adjacentRuns(_ blocks: [Int]) -> [[Int]] {
        var runs: [[Int]] = []
        for i in Set(blocks).sorted() {
            if let last = runs.last?.last, last + 1 == i { runs[runs.count - 1].append(i) } else { runs.append([i]) }
        }
        return runs
    }

    /// The lines with pictures again: one loaded, or the column changed width.
    func restyleImages() {
        guard !loading, mode == .livePreview else { return }
        imageLayoutColumn = imageColumn
        let blocks = imageBlocks
        guard !blocks.isEmpty else { return }
        restyle(blocks: blocks, selection: textView.isFirstResponder ? textView.selectedRange : nil)
    }

    /// Live Preview grid tables: each cell padded to its column's width (`MDTableGrid.kerns`), measured as styled, so
    /// the pipes `MarkdownLayoutFragment` draws as lines stand in columns. A grid wider than the column as single lines
    /// wraps to fit it instead (`wrapTable`, MarkdownTableWrap.swift). Attributes only.
    func layOutTables(_ s: NSMutableAttributedString, blocks: some Sequence<Int>, selection: NSRange?) {
        for i in blocks where i < document.blocks.count {
            let block = document.blocks[i]
            guard block.kind == .table, !MarkdownStyler.tableShowsSource(block, selection: selection, mode: mode),
                  block.range.location + block.range.length <= s.length,
                  let grid = MDTableGrid(block, units: document.units) else { continue }
            func width(_ r: NSRange) -> Double {
                CTLineGetTypographicBounds(CTLineCreateWithAttributedString(s.attributedSubstring(from: r)), nil, nil, nil)
            }
            let widths = grid.rows.map { row in row.cells.map(width) }
            // 4 pt inside each line, on top of the source's spaces: the cells' padding.
            let kerns = grid.kerns(widths: widths, units: document.units, gutter: 4)
            // The widest row as a grid of single lines: the cells' widest plus the pipes, each a pipe's width.
            var columns: [Double] = []
            for w in widths { for (c, x) in w.enumerated() { if c < columns.count { columns[c] = max(columns[c], x) } else { columns.append(x) } } }
            let pipe = width(NSRange(location: grid.rows[0].pipes.first ?? block.range.location, length: grid.rows[0].pipes.isEmpty ? 0 : 1))
            let gridWidth = columns.reduce(0) { $0 + $1 + 8 } + pipe * Double(columns.count + 1)
            // 16 pt to spare, as the grid of single lines had.
            if gridWidth > Double(tableColumn.width) - 16 {
                wrapTable(grid, in: s)
                continue
            }
            for k in kerns where k.range.location + k.range.length <= s.length {
                s.addAttribute(.kern, value: k.kern, range: k.range)
            }
        }
    }

    /// The text size changed (View > Zoom In, Zoom Out, Actual Size on the Mac; the Text Size button, Settings or the
    /// system text size on the iPad and the iPhone): every block styled at the new size, the line at the top of the view
    /// kept there.
    @objc func markdownZoomChanged() {
        styles.zoomChanged()
        updateTextSizeMenu()
        guard !loading else { return }
        let anchor = zoomAnchor()
        let held = textView
        held.holdsScrollToVisible = true
        // UIKit's own scroll to the caret comes in this layout pass or the next turn of the run loop.
        DispatchQueue.main.async { held.holdsScrollToVisible = false }
        restyleAll()
        view.setNeedsLayout()
        view.layoutIfNeeded()
        if let anchor { restoreZoomAnchor(anchor) }
    }

    /// The paragraph at the top of the visible text and how far above the view's top it starts; nil at the very top.
    private func zoomAnchor() -> (location: Int, above: CGFloat)? {
        let top = textView.contentOffset.y + textView.adjustedContentInset.top - textView.textContainerInset.top
        guard top > 1, let lm = textView.textLayoutManager, let content = lm.textContentManager,
              let f = lm.textLayoutFragment(for: CGPoint(x: 1, y: top)) else { return nil }
        return (content.offset(from: content.documentRange.location, to: f.rangeInElement.location), top - f.layoutFragmentFrame.minY)
    }

    /// The Text Size menu shows the new size, also while it stays open after a step.
    private func updateTextSizeMenu() {
        guard let button = textSizeButton else { return }
        let menu = MarkdownZoom.menu()
        button.contextMenuInteraction?.updateVisibleMenu { _ in menu }
        button.menu = menu
    }

    private func restoreZoomAnchor(_ anchor: (location: Int, above: CGFloat)) {
        guard let lm = textView.textLayoutManager, let content = lm.textContentManager,
              let at = content.location(content.documentRange.location, offsetBy: anchor.location),
              let range = NSTextRange(location: content.documentRange.location, end: at) else { return }
        lm.ensureLayout(for: range)
        guard let f = lm.textLayoutFragment(for: at) else { return }
        let low = -textView.adjustedContentInset.top
        let high = max(low, textView.contentSize.height + textView.adjustedContentInset.bottom - textView.bounds.height)
        let y = f.layoutFragmentFrame.minY + anchor.above + textView.textContainerInset.top - textView.adjustedContentInset.top
        textView.contentOffset.y = min(max(y, low), high)
    }

    /// Every block styled again (a mode switch).
    func restyleAll() {
        restyle(blocks: Array(document.blocks.indices), selection: textView.selectedRange)
        lastSelection = textView.selectedRange
    }

    func markEdited() {
        editGeneration &+= 1
        // The edit's own selection change (if any) has run by the next turn of the run loop: moves after it snap.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.selectionEditGeneration = self.editGeneration
        }
        scheduleSave()
        panelTextChanged()
    }

    // MARK: Saving

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1000))
            guard !Task.isCancelled else { return }
            try? await self?.saveNow()
        }
    }

    /// Runs `op` after every save or outside change queued before it.
    private func inOrder(_ op: @escaping @MainActor () async throws -> Void) async throws {
        let previous = syncTail
        let task = Task { @MainActor in
            await previous?.value
            try await op()
        }
        syncTail = Task { _ = try? await task.value }
        try await task.value
    }

    override func saveNow() async throws {
        try await inOrder { [weak self] in try await self?.saveStep() }
    }

    private func saveStep() async throws {
        guard let file, isWritable, !loading, !gone, !evictsWithoutWrite, editGeneration != savedGeneration else { return }
        let generation = editGeneration
        let snapshot = currentText
        do {
            let result = try await file.save(snapshot)
            bases?.store(result.onDisk.data, id: noteID)
            if result.merged {
                // Someone else changed the file meanwhile: their changes are merged in; show them.
                await waitForComposition()
                applyOutside(result.onDisk, captured: snapshot)
            }
            if editGeneration == generation { savedGeneration = generation }
            vault?.noteSaved(file.url, text: result.onDisk.text)
            savedAnEdit = true
            scheduleAutoName()
            if let copy = result.conflictCopy { noteConflictCopy(copy) } else { saveBadge.update(.hidden) }
        } catch MarkdownNoteFile.SaveError.missing {
            // Outside the ordered chain: closing the tab saves through it. Not a success for whoever asked.
            Task { await fileWentMissing() }
            throw MarkdownNoteFile.SaveError.missing
        } catch MarkdownNoteFile.SaveError.notText(let copy) {
            isWritable = false
            textView.isEditable = false
            showError("The file was replaced with something that is not UTF-8 text. Your version was kept as \u{201C}\(copy.lastPathComponent)\u{201D}.")
        } catch {
            saveBadge.update(SaveBadge(text: "Not saved", tone: .error, detail: error.localizedDescription))
            throw error
        }
    }

    /// Mac: the window closed; write now (at most `timeout`).
    override func saveBlocking(timeout: TimeInterval) -> Bool {
        guard let file, isWritable, !loading, !gone, editGeneration != savedGeneration else { return true }
        saveTask?.cancel()
        let snapshot = currentText
        let saved = SaveFlag()
        // `MarkdownNoteFile` runs one save at a time: a save already writing finishes first and this one sees its bytes.
        let documents = root?.documents, io = io
        let finished = SaveFlag.wait(timeout: timeout) {
            do {
                _ = try await file.save(snapshot)
                saved.set()
            } catch MarkdownNoteFile.SaveError.missing {
                // Deleted while open: the window's last typing is kept as a copy, never by recreating the note.
                if await Self.keepUnsaved(snapshot.data, of: file.url, documents: documents, io: io) != nil { saved.set() }
            } catch {}
        }
        guard finished, saved.isSet else { return false }
        if let base = file.base { bases?.store(base, id: noteID) }
        savedGeneration = editGeneration
        return true
    }

    private func noteConflictCopy(_ copy: URL) {
        saveBadge.update(SaveBadge(text: "Conflict copy kept", tone: .warning,
                                   detail: "This note changed in two places at once. The other version is kept as \u{201C}\(copy.lastPathComponent)\u{201D} beside it."))
    }

    /// Waits while an input method composes: replacing text under it would break the composition.
    private func waitForComposition() async {
        var waited = 0
        while textView.markedTextRange != nil, waited < 600 {
            try? await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
    }

    // MARK: Outside changes

    private func presenterEvent(_ event: NotebookPresenter.Event) {
        switch event {
        case .packageChanged, .remoteChange:
            scheduleRemoteRead()
        case .saveRequested:
            break
        case .moved(let newURL):
            // Into a hidden folder (a vault's or the library's `.trash`): deleted, not moved; the tab closes.
            if Self.isHiddenPlace(newURL, documents: root?.documents) {
                Task { await closeAsGone() }
                return
            }
            file?.moved(to: newURL)
            watcher?.move(to: newURL)
            host?.editor(self, opened: noteTitle, notebookID: noteID)
            reloadTabs()
        case .versionsChanged:
            scheduleRemoteRead(versions: true)
        case .deleted:
            // Deleted elsewhere (Finder, Obsidian, another device): the tab closes.
            Task { await closeAsGone() }
        case .evictionRefused:
            break
        }
    }

    /// Changes come in bursts (an atomic replace reports more than once): read once they settle.
    private func scheduleRemoteRead(versions: Bool = false) {
        remoteTask?.cancel()
        remoteTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            try? await inOrder { [weak self] in await self?.remoteStep(versions: versions) }
        }
    }

    private func remoteStep(versions: Bool) async {
        guard let file, !loading, !didFinish, !gone, !isParked, !evictsWithoutWrite else { return }
        if versions, let root, root.mode == .iCloud {
            // Directly, with this editor's presenter: a coordinated read without it would ask this editor to save, and
            // that save would queue behind this very step.
            let copies = try? await MarkdownNoteFile.resolveConflictVersions(at: file.url, base: file.base, io: io,
                                                                             presenter: presenter)
            if let copy = copies?.last { noteConflictCopy(copy) }
        }
        guard let remote = try? await file.readRemote() else { return }
        switch remote {
        case .unchanged:
            return
        case .missing:
            Task { await fileWentMissing() }
        case .changed(let theirs, let data):
            await waitForComposition()
            guard let theirs else {
                file.accept(data)
                isWritable = false
                textView.isEditable = false
                showError("This note was replaced with something that is not UTF-8 text. It is shown read only.")
                return
            }
            let shown = currentText
            let baseText = file.base.flatMap(MarkdownFileText.init(data:))
            if editGeneration == savedGeneration || baseText == nil || shown == baseText {
                // Nothing unsaved: show theirs.
                applyOutside(theirs, captured: shown)
                hasBOM = theirs.hasBOM
                file.accept(data)
                bases?.store(data, id: noteID)
                savedGeneration = editGeneration
            } else {
                // Unsaved edits: merge by line onto theirs, save the merge.
                let merged = MarkdownMerge.merge(base: baseText!.text, ours: shown.text, theirs: theirs.text)
                if merged.conflicted {
                    // Theirs loses lines to ours: kept whole first. If that fails, nothing moves; the next save
                    // merges again (and writes the copy there).
                    do {
                        if let copy = try await file.keepConflictCopy(data) { noteConflictCopy(copy) }
                    } catch { return }
                }
                file.accept(data)
                bases?.store(data, id: noteID)
                applyOutside(MarkdownFileText(text: merged.text, hasBOM: theirs.hasBOM), captured: shown)
                hasBOM = theirs.hasBOM
                markEdited()
            }
        }
    }

    /// Shows `target`, which was built from `captured` (the text when the save or read started). Text typed since is
    /// kept: merged by line onto the target. Only the changed stretch is replaced; the caret follows; undo is cleared,
    /// so it can never write old text over what arrived.
    private func applyOutside(_ target: MarkdownFileText, captured: MarkdownFileText) {
        var goal = target.text
        let now = currentText
        if now != captured {
            goal = MarkdownMerge.merge(base: captured.text, ours: now.text, theirs: target.text).text
        }
        let old = textView.textStorage.string as NSString
        let new = goal as NSString
        guard old != new else { return }
        let oldLen = old.length, newLen = new.length
        var prefix = 0
        while prefix < oldLen, prefix < newLen, old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < oldLen - prefix, suffix < newLen - prefix,
              old.character(at: oldLen - 1 - suffix) == new.character(at: newLen - 1 - suffix) { suffix += 1 }
        // Never split a surrogate pair or a CRLF between the kept and the replaced text.
        func splits(_ s: NSString, _ i: Int) -> Bool {
            guard i > 0, i < s.length else { return false }
            let a = s.character(at: i - 1), b = s.character(at: i)
            return (UTF16.isLeadSurrogate(a) && UTF16.isTrailSurrogate(b)) || (a == 13 && b == 10)
        }
        while prefix > 0, splits(old, prefix) || splits(new, prefix) { prefix -= 1 }
        while suffix > 0, splits(old, oldLen - suffix) || splits(new, newLen - suffix) { suffix -= 1 }
        let replaced = NSRange(location: prefix, length: oldLen - prefix - suffix)
        let inserted = new.substring(with: NSRange(location: prefix, length: newLen - prefix - suffix))
        var selection = textView.selectedRange
        let delta = (newLen - oldLen)
        if selection.location >= replaced.location + replaced.length {
            selection.location += delta
        } else if selection.location > replaced.location {
            selection.location = prefix + (newLen - prefix - suffix)
            selection.length = 0
        }
        applyingOutside = true
        textView.textStorage.beginEditing()
        textView.textStorage.replaceCharacters(in: replaced, with: NSAttributedString(string: inserted, attributes: styles.bodyAttributes))
        textView.textStorage.endEditing()
        applyingOutside = false
        textView.selectedRange = NSRange(location: min(selection.location, newLen), length: min(selection.length, max(0, newLen - selection.location)))
        lineEnding = MarkdownFileText.dominantLineEnding(document.units)
        ownUndo.removeAllActions()
        textView.undoManager?.removeAllActions()
        if let m = textView.undoManager { SpellMarkUndo.cleared(m) }
        clearUndoGroups()
    }

    @objc private func didEnterBackground() {
        Task { try? await saveNow() }
        presenter?.unregister()
    }

    @objc private func willEnterForeground() {
        // A kept (hidden) note resumes when its tab shows again (`keptResume`).
        guard !didFinish, !isParked, presenter != nil else { return }
        presenter?.register()
        scheduleRemoteRead(versions: true)
    }

    // MARK: Name from the first line

    /// The name `autoName` gave this note last (its base, before any ` 2` on a clash).
    private var autoNameGiven: String?
    /// This editor saved typing: only then does a close name the note (opening and closing an `Untitled` renames nothing).
    private var savedAnEdit = false
    /// The user renamed the note here: no more automatic names.
    private var userNamed = false
    private var autoNameTask: Task<Void, Never>?
    /// `-NibMarkdownAutoNameOff YES`: notes keep `Untitled` (UI tests that read the file by that name).
    private static let autoNameOff = UserDefaults.standard.bool(forKey: "NibMarkdownAutoNameOff")

    /// After a save: one automatic rename at a time, outside the ordered save chain (the move makes the presenter ask
    /// for a save, which must not wait on itself).
    private func scheduleAutoName() {
        guard !Self.autoNameOff, autoNameTask == nil else { return }
        autoNameTask = Task { @MainActor [weak self] in
            await self?.autoName(closing: false)
            self?.autoNameTask = nil
        }
    }

    /// A new note takes its name from its first line (`MarkdownAutoName`): while its name is automatic
    /// (`Untitled`, or the one given here), the file is renamed once the caret has left the line the name comes from,
    /// and on close. A name the user gave is never touched; nothing happens in an opened vault (renamed in the Vaults
    /// tree) or in a read-only note.
    private func autoName(closing: Bool) async {
        guard !Self.autoNameOff, !userNamed, savedAnEdit, canRename, host != nil, file != nil, !gone,
              closing || !isExiting else { return }
        // Cheap first: a name the user gave never follows (the whole note is read only for an automatic one).
        let stemNow = currentURL.deletingPathExtension().lastPathComponent
        guard MarkdownAutoName.mayFollow(stem: stemNow, given: autoNameGiven) else { return }
        let text = textView.textStorage.string
        guard let line = MarkdownAutoName.titleLine(in: text) else { return }
        if !closing {
            // Still typing the line the name comes from: wait, so the note is not renamed letter by letter.
            let caret = textView.selectedRange
            if caret.location >= line.range.location, caret.location <= NSMaxRange(line.range) { return }
        }
        let current = currentURL
        let stem = current.deletingPathExtension().lastPathComponent
        guard let title = MarkdownAutoName.rename(stem: stem, text: text, given: autoNameGiven) else { return }
        let folder = current.deletingLastPathComponent()
        var existing = NameRules.existingNames(in: folder)
        existing.remove(current.lastPathComponent)
        let fileName = NameRules.uniqueName(base: title, ext: current.pathExtension, existing: existing)
        let newStem = (fileName as NSString).deletingPathExtension
        guard newStem != stem, !userNamed else { return }
        autoNameGiven = title
        // The library's rename of an open note, as Rename does: the tab, the file and the editor follow. A clash that
        // appears meanwhile only leaves the name as it was; it is not an error the user caused.
        _ = await host?.editorAutoNamed(self, to: newStem)
    }

    override func willCloseAfterSave(_ exit: EditorExit) async {
        // A rename started by the last save finishes before the tab goes.
        await autoNameTask?.value
        // Only exits that leave the tab where it is: a kind switch, a followed link or a new window take the note
        // elsewhere by its path.
        switch exit {
        case .home, .closeTab, .switchTo: await autoName(closing: true)
        default: break
        }
    }

    // MARK: KindEditorController

    override func setDocumentTitle(_ title: String) async throws {
        // The user named the note: it keeps that name from now on (`autoName`).
        userNamed = true
        await autoNameTask?.value
        // The title is the file name: the library's rename (`editorRenamed`) renames the file.
        try await saveNow()
    }

    /// A note of an opened vault is renamed in the Vaults tree (the library's rename does not reach it).
    override var canRename: Bool { isWritable && OpenVaults.shared.locate(url) == nil }

    /// The file watcher: an outside rename follows the note, a change is read once it settles.
    private func startWatcher(_ url: URL) {
        watcher?.stop()
        let watcher = FileChangeWatcher(url: url, onMove: { [weak self] moved in
            Task { @MainActor in self?.movedOutside(to: moved) }
        }, onChange: { [weak self] in
            Task { @MainActor in self?.scheduleRemoteRead() }
        })
        watcher.start()
        self.watcher = watcher
    }

    // MARK: Keep editors

    override var keptFile: URL { file?.url ?? url }
    override var keptStampFiles: [URL] { [keptFile] }
    override var keptGone: Bool { gone }

    override func keptSuspend() {
        saveTask?.cancel()
        saveTask = nil
        remoteTask?.cancel()
        remoteTask = nil
        presenter?.unregister()
        watcher?.stop()
    }

    override func keptResume() {
        guard let file, presenter != nil, !gone else { return }
        presenter?.register()
        startWatcher(file.url)
        scheduleRemoteRead(versions: true)
    }

    override func keptCancelWork() {
        saveTask?.cancel()
        saveTask = nil
        remoteTask?.cancel()
        remoteTask = nil
    }

    override func teardown() {
        closeCompletion()
        presenter?.unregister()
        watcher?.stop()
        embeds.stop()
        NotificationCenter.default.removeObserver(self, name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.willEnterForegroundNotification, object: nil)
        super.teardown()
    }

    /// The presenter follows coordinated moves by itself; this takes a move it missed from the library.
    override func packageDidMove(to url: URL) {
        file?.moved(to: url)
        watcher?.move(to: url)
    }

    // MARK: Moved or deleted outside

    /// The watcher saw the file renamed without coordination (Obsidian or Finder on the Mac). Inside the library it is
    /// followed; anywhere else (the Trash, a hidden folder, an editor's backup name) the
    /// missing-file check decides, after a second.
    private func movedOutside(to moved: URL) {
        guard file != nil, !gone, !didFinish else { return }
        guard isNoteInLibrary(moved) else {
            Task { await fileWentMissing() }
            return
        }
        follow(to: moved)
    }

    /// A path inside an opened vault or the library whose folders include a hidden one (`.trash`, `.obsidian`).
    static func isHiddenPlace(_ url: URL, documents: URL?) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        var bases = OpenVaults.shared.vaults.map { $0.url.resolvingSymlinksInPath().standardizedFileURL.path }
        if let documents { bases.append(documents.resolvingSymlinksInPath().standardizedFileURL.path) }
        for base in bases where path.hasPrefix(base + "/") {
            return String(path.dropFirst(base.count + 1)).split(separator: "/").contains { $0.hasPrefix(".") }
        }
        return false
    }

    private func isNoteInLibrary(_ url: URL) -> Bool {
        // A note of an opened vault follows a rename inside that same vault.
        if let here = OpenVaults.shared.locate(self.url), let there = OpenVaults.shared.locate(url) {
            return here.vault.id == there.vault.id && NibFormat.isMarkdown(url)
        }
        guard let documents = root?.documents.resolvingSymlinksInPath().standardizedFileURL.path else { return false }
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard path.hasPrefix(documents + "/") else { return false }
        let hidden = String(path.dropFirst(documents.count)).split(separator: "/").contains { $0.hasPrefix(".") }
        return !hidden && NibFormat.isMarkdown(url)
    }

    /// The note now lives at `moved` (found without coordination): the file, the presenter, the watcher and the tab
    /// follow.
    private func follow(to moved: URL) {
        guard let file else { return }
        file.moved(to: moved)
        if presenter?.presentedItemURL?.standardizedFileURL != moved.standardizedFileURL { presenter?.retarget(moved) }
        watcher?.move(to: moved)
        host?.editor(self, opened: noteTitle, notebookID: noteID)
        reloadTabs()
    }

    /// The file is not at its path. A coordinated move or an editor's save by rename may still be landing: look again
    /// after a second. Then: back at its path, carry on; moved with a folder above it (the open file knows where),
    /// follow; still in iCloud only, wait for it; else it was deleted or moved out of the library, so close.
    private func fileWentMissing() async {
        guard let file, !gone else { return }
        try? await Task.sleep(for: .seconds(1))
        guard !gone, !didFinish else { return }
        if FileManager.default.fileExists(atPath: file.url.path) {
            watcher?.move(to: file.url)
            scheduleRemoteRead()
            if editGeneration != savedGeneration { scheduleSave() }
            return
        }
        if let now = watcher?.currentURL(), FileManager.default.fileExists(atPath: now.path), isNoteInLibrary(now) {
            follow(to: now)
            scheduleRemoteRead()
            if editGeneration != savedGeneration { scheduleSave() }
            return
        }
        if MarkdownNoteFile.hasCloudPlaceholder(file.url) {
            saveBadge.update(SaveBadge(text: "Waiting for iCloud", tone: .warning,
                                       detail: "This note is not on this device right now. Your changes are saved once it downloads."))
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard let self, !self.gone, !self.didFinish, self.editGeneration != self.savedGeneration else { return }
                self.scheduleSave()
            }
            return
        }
        await closeAsGone()
    }

    /// Deleted or moved away elsewhere: the tab closes. Typing not yet saved is kept as a conflict
    /// copy beside where the note was (or at the library's top level when that folder is gone too), never by
    /// recreating the note. When even that fails, the tab stays open, read only, with the text to copy.
    private func closeAsGone() async {
        guard !gone else { return }
        gone = true
        textView.isEditable = false
        saveTask?.cancel()
        presenter?.unregister()
        watcher?.stop()
        if let file, isWritable, editGeneration != savedGeneration, currentText.data != file.base {
            guard await Self.keepUnsaved(currentText.data, of: file.url, documents: root?.documents, io: io) != nil else {
                showError("This note was deleted or moved outside Betternotes, and its last changes could not be saved anywhere. Copy the text before closing the tab.")
                return
            }
        }
        savedGeneration = editGeneration
        requestExit(.closeTab)
    }

    /// Writes `data` as a conflict copy beside `url`, or at the top of the library when that folder is gone.
    nonisolated static func keepUnsaved(_ data: Data, of url: URL, documents: URL?, io: PackageIO) async -> URL? {
        if let c = try? await MarkdownNotes.writeConflictCopy(data, of: url, io: io) { return c }
        guard let documents else { return nil }
        return try? await MarkdownNotes.writeConflictCopy(data, of: documents.appending(path: url.lastPathComponent), io: io)
    }

    override func setInputEnabled(_ on: Bool) { textView.isEditable = on && isWritable }

    // MARK: Live Preview and Source

    private var storedMode: MDMode? {
        switch view.window?.windowScene?.session.userInfo?[Self.modeKey] as? String {
        case "source": .source
        case "livePreview": .livePreview
        default: nil
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // A tab opened before its window was known, or moved to another window: that window's choice.
        if !loading, let stored = storedMode, stored != mode { setMode(stored) }
        showPendingPlace()
    }

    @objc func toggleMode() { setMode(mode == .livePreview ? .source : .livePreview) }

    /// Command-E while the text view is not first responder (a tap on the tab row); the text view's own comes first.
    override var keyCommands: [UIKeyCommand]? {
        let c = UIKeyCommand(title: "Source Mode", action: #selector(toggleMode), input: "e", modifierFlags: .command)
        c.wantsPriorityOverSystemBehavior = true
        // The Mac: Escape leaves the text for the bar (`MacTabRing.leaveTextKeys`).
        return MacMenu.listOnce([c]) + MacTabRing.leaveTextKeys(after: [c], in: self)
    }

    func setMode(_ new: MDMode) {
        guard textView.markedTextRange == nil else { return }
        if let session = view.window?.windowScene?.session {
            var info = session.userInfo ?? [:]
            info[Self.modeKey] = new == .source ? "source" : "livePreview"
            session.userInfo = info
        }
        guard new != mode else { return updateModeButton() }
        mode = new
        updateModeButton()
        guard !loading else { return }
        if new == .source { propertiesSource = false }
        restyleAll()
        refreshProperties()
        layOutFoldChevrons()
    }

    private func updateModeButton() {
        guard let modeButton else { return }
        modeButton.isSelected = mode == .source
        modeButton.tintColor = mode == .source ? .tintColor : .label
        modeButton.accessibilityValue = mode == .source ? "On" : "Off"
    }


    override func canRunDocumentCommand(_ command: MacMenuBar.Command) -> Bool {
        switch command {
        case .inlineCode: !loading
        // Format > Bold, Italic, Strikethrough, Highlight, Checklist, the indents, Link and the paragraph styles
        // Markdown has (Normal Text, Headings, the lists, Code Block) and Insert Table type their Markdown. Title,
        // Subtitle, Toggle List, Underline, sizes, alignment and the other table commands stay dimmed.
        case .bold, .italic, .strikethrough, .highlight, .checkList, .indent, .outdent, .link,
             .paragraph, .heading1, .heading2, .heading3, .bulletList, .numberedList, .codeBlock, .insertTable:
            canType && textView.isFirstResponder
        case .back: canGoBack
        case .forward: canGoForward
        case .toggleSidebar: !loading && !PhoneLayout.isOn
        // File > Export As > PDF and Word (MarkdownNoteExporting.swift).
        case .exportPDF, .exportWord: !loading && noteExport == nil
        // Edit > Insert Picture (MarkdownAttachments.swift).
        case .insertPicture: canType
        // View > Zoom In, Zoom Out and Actual Size: the Mac's text zoom (MarkdownZoom.swift).
        case .zoomIn, .zoomOut, .actualSize: InputStyleMode.isPointerFirst && !loading && MarkdownZoom.canRun(command)
        default: false
        }
    }

    override func runDocumentCommand(_ command: MacMenuBar.Command) {
        switch command {
        case .inlineCode: toggleMode()
        case .bold: markdownKey(.bold)
        case .italic: markdownKey(.italic)
        case .strikethrough: markdownKey(.strike)
        case .highlight: markdownKey(.highlight)
        case .checkList: markdownKey(.task)
        case .link: markdownKey(.link)
        case .paragraph: markdownKey(.heading(0))
        case .heading1: markdownKey(.heading(1))
        case .heading2: markdownKey(.heading(2))
        case .heading3: markdownKey(.heading(3))
        case .bulletList: markdownKey(.bulletList)
        case .numberedList: markdownKey(.numberedList)
        case .codeBlock: markdownKey(.codeBlock)
        case .insertTable: markdownKey(.insertTable)
        case .indent: markdownKey(.indentLines)
        case .outdent: markdownKey(.shiftTab)
        case .back: goBack()
        case .forward: goForward()
        case .toggleSidebar: togglePanel()
        case .exportPDF: exportNote(.pdf, savePanel: true)
        case .exportWord: exportNote(.word, savePanel: true)
        case .insertPicture: insertPictureAction()
        case .zoomIn, .zoomOut, .actualSize: if InputStyleMode.isPointerFirst { MarkdownZoom.run(command) }
        default: break
        }
    }

    /// Format > Inline Code (Command-E) is Source Mode in a Markdown note: inline code is typed with backticks.
    override func documentMenuTitle(for command: MacMenuBar.Command) -> String? {
        switch command {
        case .inlineCode: "Source Mode"
        case .toggleSidebar: isPanelShown ? "Hide Outline and Backlinks" : "Show Outline and Backlinks"
        default: nil
        }
    }

    override func documentMenuIsChecked(_ command: MacMenuBar.Command) -> Bool { command == .inlineCode && mode == .source }

    /// The tab menu: Kind and Convert to Betternotes Document (MarkdownNoteExporting.swift).
    override func extraTabMenuItems() -> [UIMenuElement] { kindMenuItems + convertMenuItems }

    // MARK: Drawn bullets, boxes and rules

    func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation,
                           in textElement: NSTextElement) -> NSTextLayoutFragment {
        #if DEBUG
        PerfCounters.fragments += 1
        #endif
        return MarkdownLayoutFragment(textElement: textElement, range: textElement.elementRange)
    }

    /// The task box under `point` (text view coordinates): the range of its `[ ]` and whether it is checked.
    func box(at point: CGPoint) -> (range: NSRange, checked: Bool)? {
        guard mode == .livePreview, isWritable, !loading, !gone, textView.isEditable, textView.markedTextRange == nil,
              let position = textView.closestPosition(to: point) else { return nil }
        let offset = textView.offset(from: textView.beginningOfDocument, to: position)
        let storage = textView.textStorage
        for i in [offset, offset - 1, offset - 2, offset + 1] where i >= 0 && i < storage.length {
            var effective = NSRange()
            guard let raw = storage.attribute(.mdDecoration, at: i, effectiveRange: &effective) as? String,
                  let kind = MarkdownDecoration(rawValue: raw), kind == .box || kind == .boxChecked,
                  let start = textView.position(from: textView.beginningOfDocument, offset: effective.location),
                  let end = textView.position(from: start, offset: effective.length),
                  let range = textView.textRange(from: start, to: end) else { continue }
            let rect = textView.firstRect(for: range).insetBy(dx: -8, dy: -6)
            guard rect.contains(point) else { return nil }
            // The state comes from the text, not the attribute run: `[ ]`, `[x]` or `[X]`, three characters.
            let source = storage.string as NSString
            guard effective.length == 3, effective.location + 3 <= source.length,
                  source.character(at: effective.location) == 0x5B, source.character(at: effective.location + 2) == 0x5D
            else { return nil }
            let mark = source.character(at: effective.location + 1)
            return (effective, mark != 0x20)
        }
        return nil
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === boxTap else { return true }
        return box(at: g.location(in: textView)) != nil
    }

    @objc private func tapBox(_ g: UITapGestureRecognizer) {
        guard let hit = box(at: g.location(in: textView)) else { return }
        toggleBox(hit.range, checked: hit.checked)
    }

    /// Checks or unchecks a task: one character inside `[ ]` changes, as typing it would (undo takes it back).
    func toggleBox(_ range: NSRange, checked: Bool) {
        guard range.length == 3, let start = textView.position(from: textView.beginningOfDocument, offset: range.location + 1),
              let end = textView.position(from: start, offset: 1), let r = textView.textRange(from: start, to: end) else { return }
        let selection = textView.selectedRange
        textView.replace(r, withText: checked ? " " : "x")
        textView.selectedRange = selection
        // The edit styled the line as if the caret sat in the box (revealed): style it for where the caret really is.
        if let i = document.blockIndex(at: range.location) { restyle(blocks: [i], selection: selection) }
        lastSelection = selection
    }

    /// The box tap takes part only in a touch on a box, so elsewhere nothing waits for it.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        return g !== boxTap || box(at: touch.location(in: textView)) != nil
    }

    /// On a box, the text view's other recognizers (caret placement, the loupe, links) wait for the box tap to fail,
    /// including those UIKit adds later (when the text view becomes editable). Not every one of UIKit's text taps is a
    /// `UITapGestureRecognizer` (the single tap and the loupe were not, and took a box tap about one time in three on
    /// the iPad); scrolling does not wait.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        g === boxTap && other !== g && other.view === textView
            && other !== textView.panGestureRecognizer && other !== textView.pinchGestureRecognizer
    }

    // MARK: Share

    private func sendCopy() {
        Task {
            try? await saveNow()
            let item = currentURL
            // The note's pictures and files go with it (Mail attaches them, Save to Files and AirDrop copy them), so
            // its embeds still open where it lands. Files still in iCloud only are left out.
            var items: [Any] = [item]
            if let vault, let path = vault.relativePath(of: item) {
                let note = VaultNote(path: path, text: textView.textStorage.string)
                items += VaultAttachments.attachedFiles(of: note, index: vault.index).map { vault.url(of: $0) }
                    .filter { FileManager.default.fileExists(atPath: $0.path) }
            }
            let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = shareButton
            presentOnTop(sheet)
        }
    }
}

/// The note's text view. Its own key commands come before UITextView's: Command-E is Source Mode here, not the find
/// interaction's "Use Selection for Find". (On the Mac the Format menu's item with this key reads Source Mode too.)
final class MarkdownTextView: SpellMarkTextView {
    /// Edit > Transformations change only the characters of the note's plain text (`SpellMarkTextView`), below the
    /// hidden properties (`editableRange`), and never a link's target (`MarkdownCaseChange`).
    override var allowsTransformations: Bool { true }
    /// The part of a range an edit may change (Live Preview keeps the hidden YAML out); nil: none of it.
    var editableRange: ((NSRange) -> NSRange?)?
    override func transformableRange(_ range: NSRange) -> NSRange? { editableRange.map { $0(range) } ?? range }
    override func transformedText(_ text: String, _ change: (String) -> String) -> String {
        MarkdownCaseChange.apply(text, change)
    }

    /// Accessibility: while accessibility is on for apps (VoiceOver, Voice Control, Switch Control, UI tests, or on the
    /// Mac any app that reads other apps' windows), UIKit posts a value change after every edit, and the text view's
    /// value converts the whole attributed text into an accessibility string. At the end of a 10,000-line note that
    /// was about 110 ms of each key's 135 on a Mac. A long note's value is its plain text:
    /// a note holds no attachments, so the characters are the same; only the attributes are left out, and a client that
    /// wants them still asks `accessibilityAttributedValue` (UIKit's, unchanged). Range reads (UITextInput) are
    /// untouched. Short notes keep UIKit's value.
    override var accessibilityValue: String? {
        get {
            let storage = textStorage
            guard storage.length > Self.plainAccessibilityLength else { return super.accessibilityValue }
            return storage.string
        }
        set { super.accessibilityValue = newValue }
    }

    /// Above this many UTF-16 units the accessibility value is the plain text (about 1,100 lines of a typical note).
    static let plainAccessibilityLength = 100_000

    var onToggleMode: (() -> Void)?

    // Wide grid tables wrapped to fit the column draw their own cells (MarkdownTableWrap.swift): the caret, the
    // selection and taps on their rows come from the cells' layout, not from the hidden characters' glyphs.

    override func caretRect(for position: UITextPosition) -> CGRect {
        let at = offset(from: beginningOfDocument, to: position)
        if let wrapped = wrappedCaretRect(at) { return wrapped }
        let r = super.caretRect(for: position)
        // The Mac: the caret is the text's glyph box high and one Mac point wide (`MarkdownCaret`).
        guard MarkdownCaret.isOn, r.height > 0, let font = caretFont(at: at) else { return r }
        return MarkdownCaret.rect(r, font: font)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { installMarkdownCaret() }
    }

    override func closestPosition(to point: CGPoint) -> UITextPosition? {
        if let i = wrappedIndex(at: point) { return position(from: beginningOfDocument, offset: i) }
        return super.closestPosition(to: point)
    }

    override func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? {
        if let i = wrappedIndex(at: point) {
            let lo = offset(from: beginningOfDocument, to: range.start), hi = offset(from: beginningOfDocument, to: range.end)
            return position(from: beginningOfDocument, offset: min(max(i, lo), hi))
        }
        return super.closestPosition(to: point, within: range)
    }

    override func characterRange(at point: CGPoint) -> UITextRange? {
        guard let i = wrappedIndex(at: point), let a = position(from: beginningOfDocument, offset: i),
              let b = position(from: a, offset: i < textStorage.length ? 1 : 0) else { return super.characterRange(at: point) }
        return textRange(from: a, to: b)
    }

    override func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
        let lo = offset(from: beginningOfDocument, to: range.start), hi = offset(from: beginningOfDocument, to: range.end)
        return wrappedSelectionRects(NSRange(location: lo, length: hi - lo)) ?? super.selectionRects(for: range)
    }

    override func firstRect(for range: UITextRange) -> CGRect {
        let lo = offset(from: beginningOfDocument, to: range.start), hi = offset(from: beginningOfDocument, to: range.end)
        if hi > lo, let first = wrappedSelectionRects(NSRange(location: lo, length: hi - lo))?.first { return first.rect }
        if hi == lo, let caret = wrappedCaretRect(lo) { return caret }
        return super.firstRect(for: range)
    }

    /// iPhone (simulator, landscape): with the text's bottom inset over the keyboard, a Return on the third
    /// line had UIKit scroll the caret "to visible" to the note's largest offset (5 to 176 pt), putting the caret above
    /// the view and every line out of sight, though the caret rectangle was right and already in view. The note then
    /// scrolls the caret itself: not at all while it shows above the keyboard, otherwise only as far as it takes. A
    /// rectangle taller than the room (UIKit asked for a whole 274 pt block there) gives way to the caret's. The iPad
    /// and the Mac keep UIKit's scroll.
    /// Set while the Mac's text zoom lays the note out again (`markdownZoomChanged`): the zoom keeps the line at the
    /// top in place, and UIKit's scroll to the caret after the restyle would move the note to the caret.
    var holdsScrollToVisible = false

    override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {
        if holdsScrollToVisible { return }
        guard PhoneLayout.isOn else { return super.scrollRectToVisible(rect, animated: animated) }
        let inset = adjustedContentInset
        var target = rect
        if rect.height > bounds.height - inset.top - inset.bottom, let caret = selectedTextRange?.end {
            target = caretRect(for: caret)
        }
        guard let y = offsetShowing(target) else { return super.scrollRectToVisible(rect, animated: animated) }
        if abs(y - contentOffset.y) > 0.5 { setContentOffset(CGPoint(x: contentOffset.x, y: y), animated: animated) }
    }

    override func scrollRangeToVisible(_ range: NSRange) {
        guard PhoneLayout.isOn, let end = position(from: beginningOfDocument, offset: NSMaxRange(range)) else {
            return super.scrollRangeToVisible(range)
        }
        scrollRectToVisible(caretRect(for: end), animated: false)
    }


    /// Edits the text view is making for a command, not a key (a paste, a replacement made in code): the typing rules
    /// leave them alone. The keyboard's own typing does not come through public methods to mark it by.
    private(set) var commandEdits = 0
    /// Whether the note takes the Markdown keys now (`canType`): when not, Tab and the others go on as usual.
    var markdownKeysEnabled: (() -> Bool)?

    /// Paste of plain text: true when a rule took it (a URL over a selection becomes a link).
    var onPaste: ((String) -> Bool)?
    /// Word and line moves (`MarkdownMotion`).
    var onMove: ((MarkdownMove) -> Void)?

    /// An arrow key is down: a caret move now is a key's (in a grid table only a key's Left or Right crosses into the
    /// next cell; a tap stays where it lands).
    private(set) var arrowKeyDown = false
    /// An arrow key has come through `pressesBegan` in this run; until then taps and keys are told apart by distance.
    private(set) static var arrowsSeen = false

    /// Up and Down presses this view moved the caret for itself (a wrapped table row's lines): their ends are its own.
    private var handledPresses: Set<UIPress> = []

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        // Up and Down in or into a wide table's wrapped row: its cells' lines, not the hidden characters' one line.
        if presses.count == 1, let press = presses.first, let key = press.key,
           key.modifierFlags.isDisjoint(with: [.shift, .command, .alternate, .control]),
           key.keyCode == .keyboardUpArrow || key.keyCode == .keyboardDownArrow,
           let to = wrappedVerticalMove(up: key.keyCode == .keyboardUpArrow) {
            handledPresses.insert(press)
            arrowKeyDown = true
            Self.arrowsSeen = true
            selectedRange = NSRange(location: to, length: 0)
            return
        }
        // Plain arrows only: Cmd- and Option-arrows are the note's moves (`MarkdownMotion`).
        if presses.contains(where: { Self.arrows.contains($0.key?.keyCode)
            && $0.key?.modifierFlags.isDisjoint(with: [.command, .alternate, .control]) == true }) {
            arrowKeyDown = true
            Self.arrowsSeen = true
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let own = presses.intersection(handledPresses)
        handledPresses.subtract(own)
        if own.count < presses.count { super.pressesEnded(presses.subtracting(own), with: event) }
        arrowsUp(presses)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let own = presses.intersection(handledPresses)
        handledPresses.subtract(own)
        if own.count < presses.count { super.pressesCancelled(presses.subtracting(own), with: event) }
        arrowsUp(presses)
    }

    private static let arrows: Set<UIKeyboardHIDUsage?> = [.keyboardLeftArrow, .keyboardRightArrow, .keyboardUpArrow,
                                                          .keyboardDownArrow]

    private func arrowsUp(_ presses: Set<UIPress>) {
        guard presses.contains(where: { Self.arrows.contains($0.key?.keyCode) }) else { return }
        // After the move the key made, which may come on the next turn of the run loop.
        DispatchQueue.main.async { [weak self] in self?.arrowKeyDown = false }
    }

    /// Paste of pictures or files (`MarkdownAttachments.swift`): true when the note took them.
    var onPasteAttachments: (() -> Bool)?
    /// Pictures or files on the clipboard the note can take: Paste is offered for them.
    var canPasteAttachments: (() -> Bool)?

    override func paste(_ sender: Any?) {
        if onPasteAttachments?() == true { return }
        if markdownKeysEnabled?() != false, UIPasteboard.general.hasStrings, let text = UIPasteboard.general.string,
           onPaste?(text) == true { return }
        commandEdits += 1
        defer { commandEdits -= 1 }
        super.paste(sender)
    }

    override func replace(_ range: UITextRange, withText text: String) {
        commandEdits += 1
        defer { commandEdits -= 1 }
        super.replace(range, withText: text)
    }
    /// Back and Forward through notes visited by links (Command-Option-Left and Right).
    var onNavigate: ((Int) -> Void)?
    /// Arrows, Return, Tab and Escape while the `[[` or `#` completion list is open.
    var completionKeys: (() -> [UIKeyCommand])?

    override var keyCommands: [UIKeyCommand]? {
        let mode = UIKeyCommand(title: "Source Mode", action: #selector(toggleSourceMode), input: "e", modifierFlags: .command)
        mode.wantsPriorityOverSystemBehavior = true
        let back = UIKeyCommand(title: "Back", action: #selector(navigateBack), input: UIKeyCommand.inputLeftArrow,
                                modifierFlags: [.command, .alternate])
        let forward = UIKeyCommand(title: "Forward", action: #selector(navigateForward), input: UIKeyCommand.inputRightArrow,
                                   modifierFlags: [.command, .alternate])
        back.wantsPriorityOverSystemBehavior = true
        forward.wantsPriorityOverSystemBehavior = true
        let follow = UIKeyCommand(title: "Follow Link", action: #selector(followAtCaret), input: "\r", modifierFlags: .alternate)
        follow.wantsPriorityOverSystemBehavior = true
        func key(_ title: String, _ action: Selector, _ input: String, _ flags: UIKeyModifierFlags) -> UIKeyCommand {
            let c = UIKeyCommand(title: title, action: action, input: input, modifierFlags: flags)
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
        // Tab as a command: a hardware keyboard's Tab on the iPad otherwise moves the focus instead of typing.
        let typing = markdownKeysEnabled?() == false ? [] : [key("Indent", #selector(tabKey), "\t", []),
                      key("Outdent", #selector(shiftTabKey), "\t", .shift),
                      key("Line Break", #selector(shiftReturnKey), "\r", .shift),
                      key("Insert Link", #selector(linkKey), "k", .command),
                      key("Toggle Checkbox", #selector(taskKey), "l", .command),
                      key("Toggle Comment", #selector(commentKey), "/", .command),
                      key("Delete Line", #selector(deleteLineKey), "k", [.command, .shift]),
                      key("Add Property", #selector(addPropertyKey), ";", .command)]
        let deletes = markdownKeysEnabled?() == false ? [] : [key("Delete Word", #selector(deleteGroupKey), UIKeyCommand.inputDelete, .alternate),
                                                               key("Delete to Line Start", #selector(deleteLineStartKey), UIKeyCommand.inputDelete, .command)]
        // Keys the menu bar binds too (Source Mode, Back, Forward) are listed once, under their menu.
        return (completionKeys?() ?? []) + MacMenu.listOnce([mode, back, forward, follow] + typing + deletes + moveCommands)
            + (super.keyCommands ?? [])
    }

    /// Option-Left and Right by word group, Option-Up and Down by line, Cmd-arrows, Home and End to the line's text
    /// (`MarkdownMotion`).
    private var moveCommands: [UIKeyCommand] {
        var out: [UIKeyCommand] = []
        for extend in [false, true] {
            let shift: UIKeyModifierFlags = extend ? .shift : []
            for (input, forward) in [(UIKeyCommand.inputLeftArrow, false), (UIKeyCommand.inputRightArrow, true)] {
                out.append(moveCommand(input, [.alternate, shift], .group(forward: forward, extend: extend)))
                out.append(moveCommand(input, [.command, shift], .line(forward: forward, extend: extend)))
            }
            out.append(moveCommand(UIKeyCommand.inputUpArrow, [.alternate, shift], .paragraph(forward: false, extend: extend)))
            out.append(moveCommand(UIKeyCommand.inputDownArrow, [.alternate, shift], .paragraph(forward: true, extend: extend)))
            out.append(moveCommand(UIKeyCommand.inputHome, shift, .line(forward: false, extend: extend)))
            out.append(moveCommand(UIKeyCommand.inputEnd, shift, .line(forward: true, extend: extend)))
        }
        return out
    }

    private func moveCommand(_ input: String, _ flags: UIKeyModifierFlags, _ move: MarkdownMove) -> UIKeyCommand {
        let c = UIKeyCommand(title: "", action: #selector(moveKey(_:)), input: input, modifierFlags: flags, propertyList: move.propertyList)
        c.wantsPriorityOverSystemBehavior = true
        return c
    }

    /// The Mac's Edit > Undo and Redo (Cmd-Z, Shift-Cmd-Z) on this view, before they run.
    var onUndoCommand: (() -> Void)?
    override func undoFromMenu(_ sender: Any?) { onUndoCommand?(); super.undoFromMenu(sender) }
    override func redoFromMenu(_ sender: Any?) { onUndoCommand?(); super.redoFromMenu(sender) }

    /// Option-Backspace and Cmd-Backspace (`MarkdownNoteTyping.markdownDelete`).
    var onDelete: ((Bool) -> Void)?
    @objc func deleteGroupKey() { onDelete?(true) }
    @objc func deleteLineStartKey() { onDelete?(false) }

    @objc func moveKey(_ sender: UIKeyCommand) {
        guard let move = MarkdownMove(propertyList: sender.propertyList) else { return }
        onMove?(move)
    }

    @objc func toggleSourceMode() { onToggleMode?() }
    /// Option-Return follows the link at the caret.
    var onFollow: (() -> Void)?
    @objc func followAtCaret() { onFollow?() }
    @objc func navigateBack() { onNavigate?(-1) }
    @objc func navigateForward() { onNavigate?(1) }

    /// Command-; (Add Property).
    var onAddProperty: (() -> Void)?
    /// False for a point on a view laid over the text (the Properties block): the text view's gestures other than
    /// scrolling do not begin there.
    var ownsTouch: ((CGPoint) -> Bool)?

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g !== panGestureRecognizer, let owns = ownsTouch, !owns(g.location(in: self)) { return false }
        return super.gestureRecognizerShouldBegin(g)
    }
    @objc func addPropertyKey() { onAddProperty?() }

    /// The Markdown keys (`MarkdownNoteTyping`).
    var onKey: ((MarkdownKey) -> Void)?
    @objc func tabKey() { onKey?(.tab) }
    @objc func shiftTabKey() { onKey?(.shiftTab) }
    @objc func shiftReturnKey() { onKey?(.shiftReturn) }
    @objc func linkKey() { onKey?(.link) }
    @objc func taskKey() { onKey?(.task) }
    @objc func commentKey() { onKey?(.comment) }
    @objc func deleteLineKey() { onKey?(.deleteLine) }

    /// Cmd-B and Cmd-I (the system's Bold and Italic) type Markdown markers; Markdown has no underline.
    override func toggleBoldface(_ sender: Any?) { onKey?(.bold) }
    override func toggleItalics(_ sender: Any?) { onKey?(.italic) }
    override func toggleUnderline(_ sender: Any?) {}

    /// iPadOS's menu bar binds Command-E to Edit > Find > Use Selection for Find, which a text view can do, so it
    /// would win over the key command above. A Markdown note declines it (Command-F still finds).
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(UIResponder.useSelectionForFind(_:)) { return false }
        if action == #selector(toggleBoldface(_:)) || action == #selector(toggleItalics(_:)) { return isEditable }
        if action == #selector(toggleUnderline(_:)) { return false }
        if action == #selector(paste(_:)), canPasteAttachments?() == true { return true }
        return super.canPerformAction(action, withSender: sender)
    }
}

/// The open `MarkdownNoteFile`, readable from the file presenter's queue: nonisolated, or the app's default main actor
/// isolation would trap when a rename or move reaches the presenter off the main thread.
nonisolated final class MarkdownFileRef: @unchecked Sendable {
    private let lock = NSLock()
    private var value: MarkdownNoteFile?
    var file: MarkdownNoteFile? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
