import UIKit
import PhotosUI
import UniformTypeIdentifiers
import NibFormat
import NibStore
import NibEditing
import NibTextLayout

/// The Text Doc editor: a pageless block editor on TextKit 2.
/// Its own tool row (`Aa` Format & Styles, table, image, audio in the centre; Share and
/// More at the right), the `/` quick tools menu, the first line as the title.
final class TextDocumentViewController: KindEditorController, UITextViewDelegate, NSTextLayoutManagerDelegate, NSTextContentStorageDelegate,
                                        BlockAttachmentHost, UIGestureRecognizerDelegate {
    private(set) var package: TextDocumentPackage?
    /// The document fields (`page` aside) and the base `currentDocument()` reads the blocks onto: the last document
    /// saved, opened or merged in from another device.
    var baseDocument = TextDocument.empty()
    /// The document's page setup as edited (Page Setup panel). Kept apart from `baseDocument`, which a save in
    /// flight replaces with the document it wrote.
    var pageFormat = TextPageFormat()
    /// The document's Markdown typing mode as edited (`TextDocument.markdownTyping`: true Hybrid, false Document,
    /// nil the Settings switch). Kept apart from `baseDocument` as `pageFormat` is (TextDocKind.swift).
    var markdownTypingMode: Bool?
    /// The header or footer being edited in the page view (TextPageBands.swift), and the tap that opens it.
    var bandEditor: PageBandEditor?
    let bandOverlay = BandOverlayView()
    let bandTapDelegate = PageBandTapDelegate()
    let textView = DocumentTextView(usingTextLayoutManager: true)
    private let tabRow = UIView()
    private let toolRow = UIView()
    private lazy var undoCapsule = UndoCapsule(onUndo: { [weak self] in self?.undo() }, onRedo: { [weak self] in self?.redo() })
    /// iPhone held landscape, keyboard down: undo and redo in the tool row beside the sidebar button, in
    /// place of the floating pill, which sat on the first lines of text there (portrait keeps a strip for it).
    /// `-NibPhoneLandscapeUndoInRow NO` keeps the pill.
    static let landscapeUndoInRow: Bool = PhoneLayout.isOn
        && (UserDefaults.standard.object(forKey: "NibPhoneLandscapeUndoInRow") == nil
            || UserDefaults.standard.bool(forKey: "NibPhoneLandscapeUndoInRow"))
    private lazy var rowUndo = ChromeButton.make(symbol: "arrow.uturn.backward", id: "textdoc.rowUndo", label: "Undo",
                                                 pointSize: 17) { [weak self] in self?.undo() }
    private lazy var rowRedo = ChromeButton.make(symbol: "arrow.uturn.forward", id: "textdoc.rowRedo", label: "Redo",
                                                 pointSize: 17) { [weak self] in self?.redo() }
    private lazy var rowUndoPair = UIStackView(arrangedSubviews: [rowUndo, rowRedo])
    private let spinner = UIActivityIndicatorView(style: .large)
    private(set) var isWritable = false
    /// Changes to the document are allowed: writable and not in Viewing. Every path that changes the text, its blocks,
    /// comments or suggestions checks this.
    var canEdit: Bool { isWritable && editingMode != .viewing }
    /// Direct changes outside the suggestion path (Replace, table and column cells): only in Editing.
    var canEditDirectly: Bool { isWritable && editingMode == .editing }
    var canEditBlocks: Bool { canEditDirectly }
    private(set) var editGeneration: UInt64 = 0
    var savedGeneration: UInt64 = 0
    /// Edits (own and merged from another device) against the library preview on disk (`writePreview`).
    var previewEdits = PreviewEdits()
    /// Saves and merges from other devices run one after another (TextDocSync.swift): each reads the editor's
    /// document only after the one before it was shown.
    var syncTail: Task<Void, Never>?
    var remoteTask: Task<Void, Never>?
    /// Until when the "merged" badge stays up (a save right after a merge would hide it at once).
    var mergeNoticeUntil: Date?
    private var saveTask: Task<Void, Never>?
    private(set) var loading = true
    var lastParagraphCount = 0
    weak var slashMenu: UIViewController?
    /// The slash menu on pointer-first devices (TextDocPointerSlash); nil while closed and on the iPad.
    var pointerSlash: PointerMenuView?
    /// The hint under an empty title. TextKit makes no fragment for an empty last
    /// paragraph, so it is a label at that paragraph's caret instead of a drawn placeholder.
    let hintLabel = UILabel()
    private let debugLabel = UILabel()
    /// The block of the empty paragraph after the last newline. It has no characters to carry
    /// attributes, so without this it typed with whatever came before (the title at first).
    var trailingAttributes = TextStyles.attributes(for: TextBlock(type: .paragraph))
    /// The paragraph (its start) where a font or size was picked in the format bar for the caret (no selection): the
    /// document's default font (`applyDefaultFontTyping`) leaves the typing attributes alone there, also after a
    /// character typed and deleted, until the caret is in another paragraph.
    var typingFontPickedIn: Int?
    /// A Markdown conversion the keystroke being typed completes, run once its character is in (TextMarkdownTyping.swift).
    var pendingMarkdown: (() -> Void)?
    /// Closers inline Markdown typing paired (`[` gave `[]`), by offset: typing the closer steps over them.
    var markdownClosers: [Int] = []
    /// Paragraphs hidden under collapsed toggles, by start offset.
    private var hiddenStarts = Set<Int>()
    /// Whether the paragraph starting at `start` is under a collapsed toggle (find leaves it out).
    func isHiddenParagraph(at start: Int) -> Bool { hiddenStarts.contains(start) }
    var slashLocation: Int?
    private(set) var formatButton: UIButton!
    private(set) var tableButton: UIButton!
    private(set) var imageButton: UIButton!
    /// Photo Library, camera, scanner and file picker (TextDocAttachments.swift), made on first use.
    var attachSourcesStore: AttachSources?
    /// Where pictures being read go: places in the text that follow edits until they arrive (TextDocAttachments.swift).
    var pictureAnchors: [UUID: Int] = [:]
    var pictureAnchorObserver: NSObjectProtocol?
    private(set) var shareButton: UIButton!
    private(set) var moreButton: UIButton!
    private(set) weak var audioButton: UIButton?
    /// Find and replace (TextDocFind.swift): the system find bar over Nib's own searching of the blocks.
    private(set) lazy var finder = TextDocFinder(editor: self)
    private(set) lazy var findInteraction = UIFindInteraction(sessionDelegate: self)
    /// A library search hit's match, centred again after page view passes until the date (TextDocOpenPlace.swift).
    var openPlaceCentre: (range: NSRange, until: Date)?
    /// The live word count while typing (TextDocWordCount.swift), off unless turned on in Word Count.
    lazy var liveCount = LiveWordCount(editor: self)
    /// The sidebar (`nexus-content`): Outline and Audio (TextDocSidebar.swift).
    let docSidebar = TextDocSidebar()
    private(set) var sidebarButton: UIButton!
    private(set) var isSidebarShown = false
    /// The formatting bar (TextFormatting.swift) and the state it last showed.
    var formatBar: ObjectBar?
    var lastFormatState: FormatState?
    /// iPhone width (TextPhoneFormat.swift): the row over the keyboard, the open format sheet, and the height of the
    /// text the sheet covers (kept scrollable above it).
    var phoneFormatRow: PhoneFormatRow?
    weak var phoneFormatSheet: PhoneFormatSheet?
    var phoneSheetCover: CGFloat = 0
    /// A bold, italic, underline or strikethrough turned on or off at a caret, for what is typed there next (UIKit
    /// puts the typing attributes back to the text's when the selection is set again).
    var phonePendingTyping: (location: Int, attributes: [NSAttributedString.Key: Any])?
    /// The table cell last typed in (`formatCell`, TextFormatting.swift).
    weak var focusedTable: TableBlockView?
    weak var focusedCell: TableCellTextView?
    private lazy var sidebarLeading = docSidebar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: -TextDocSidebar.width)
    private lazy var kindAudio = KindAudio(host: self, button: audioButton,
                                           notebookID: { [weak self] in await self?.package?.manifest.id }, page: { nil })

    /// 11 inch, in points: a 720 pt column from x 245, the title's line 79 pt under the
    /// tool row (y 193 against 114).
    static let columnWidth: CGFloat = 720
    /// The document's page colour (also the table's body cells).
    static let pageColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 1) : .white }
    static let topInset: CGFloat = 79
    /// The format bar's strip under the tool row (a fixed toolbar, the document starts under it): the undo
    /// capsule's 45 pt with 12 pt above and below. The text view starts under the strip, so text, a find match or the
    /// caret never scrolls under the bar; pageless, the title keeps its place 79 pt under the tool row.
    static let formatStripHeight: CGFloat = 12 + 45 + 12
    /// Behind the undo capsule and the format bar, in the text view's colour.
    private let formatStrip = UIView()
    private lazy var formatStripHeightConstraint = formatStrip.heightAnchor.constraint(equalToConstant: 0)
    static let slashRoom: CGFloat = 300
    private let statusFill = UIView()
    private lazy var tabRowTop = tabRow.topAnchor.constraint(equalTo: view.topAnchor, constant: 0)
    /// `PhoneCompanion.typingRow`: the tool row slides up under the tab row while typing, and Share and More
    /// (`toolRowRight`) move to the tab row's end.
    private lazy var toolRowTop = toolRow.topAnchor.constraint(equalTo: tabRow.bottomAnchor)
    private lazy var tabBarTrailing = tabBar.trailingAnchor.constraint(equalTo: tabRow.trailingAnchor)
    private var toolRowRight: UIStackView?
    private var rightInToolRow: [NSLayoutConstraint] = []
    private lazy var rightInTabRow: [NSLayoutConstraint] = toolRowRight.map { right in [
        right.trailingAnchor.constraint(equalTo: tabRow.safeAreaLayoutGuide.trailingAnchor, constant: -10),
        right.centerYAnchor.constraint(equalTo: tabRow.centerYAnchor),
        tabBar.trailingAnchor.constraint(equalTo: right.leadingAnchor, constant: -4),
    ] } ?? []
    private(set) var typingTopShown = false
    /// The page view (TextPageView.swift), the default on iPad and Mac; nil while the document is pageless (its Page
    /// Setup choice, `TextPageFormat.pageless`), on a phone, and until the document is read.
    private(set) var pageView: TextPageView?
    /// The text container's line fragment padding in the pageless editor (the page view sets 0).
    private var pagelessPadding: CGFloat = 5
    private var switchingPageMode = false
    /// The kind of the last Page Setup undo step registered in this event: true for a header or footer step, false for
    /// a setup change (`setPageFormat`; cleared on the next main-queue turn).
    private var pageStepInEvent: Bool?
    /// The band editor `endBandEditing` is closing, while its last commit runs.
    var closingBand: PageBandEditor?
    /// While the page view re-applies its pushes: the text storage reports an edit that is not one.
    var isApplyingPageView = false
    /// Pageless text drawn at this times the document's sizes (TextDocTextSize.swift); the storage keeps its own.
    var textScale: CGFloat = 1
    /// The iPad: Text Size in the tool row, hidden on sheets (TextDocTextSize.swift).
    var textSizeButton: UIButton?
    /// Comment threads by id (TextDocComments.swift); their anchors are the text's `nib.comments` attribute.
    var comments: [String: TextComment] = [:]
    /// Suggestion records by id and the editing mode (TextDocSuggestions.swift). The mode is per open editor, not stored.
    var suggestions: [String: TextSuggestion] = [:]
    var editingMode = EditingMode.editing
    /// The Mac: autocorrection in the body, keeping the corrected word's block and formatting (`DocumentAutocorrect`).
    var autocorrect: DocumentAutocorrect?
    private(set) var modeButton: UIButton?
    /// The comments panel as a column beside the text (wide windows) or in a sheet (phone width).
    var commentsColumn: TextCommentsPanel?
    var commentsSheet: CommentsSheetController?
    private(set) var commentsButton: UIButton?
    private var lastActiveComment: String?
    private var commentReloadPending = false
    private lazy var textTrailing = textHost.trailingAnchor.constraint(equalTo: view.trailingAnchor)
    /// Holds the text view and takes its place in the layout. In page view a window narrower than the paper scales the
    /// text view down to fit (`placeTextView`); pageless and at full width the text view fills it unscaled.
    let textHost = UIView()
    /// Between the host and the text view: carries the scale, so the text view itself never has a transform (UIKit then
    /// sizes, hit-tests and reports it to accessibility through its frame as usual).
    private let textScaler = UIView()
    /// Page view zoomed wider than the text area (Mac pinch, zoom keys): scrolls the scaled page sideways. Holds the
    /// scaler; without zoom its content is the area itself and it does not scroll (`placeTextView`).
    let pageScroller = UIScrollView()
    /// Mac page view: the text's vertical scroller at the area's right edge at its normal size, whatever the scale
    /// (`TextPageScroller`).
    let pageVScroller = TextPageScroller()
    /// Page view zoom, times the default fit (`TextPageZoom`); per editor, never stored in the document.
    var pageZoom: CGFloat = 1
    /// The page view's scale: 1, or less while the text is narrower than the paper plus the desk margins (the whole
    /// sheet scaled to fit, still editable). The text view keeps the paper's width in its
    /// own points, so lines break where the paginator breaks them; only its transform makes it smaller or larger. Its
    /// layers draw at the screen's scale times this one (`TextPageRasterWalk`), so the text stays sharp at every zoom
    /// without the text view's point size changing.
    private(set) var pageScale: CGFloat = 1
    private var rasterSettle: DispatchWorkItem?
    /// Below `TextPageView.minimumScale` the page view would be too small to read: the document shows pageless until
    /// the window is wide enough again. Its stored choice is left alone (Page Setup says why it shows pageless).
    private(set) var pageTooNarrow = false {
        didSet { if oldValue != pageTooNarrow { NotificationCenter.default.post(name: Self.pageModeChanged, object: self) } }
    }
    private var pageModeSwitchQueued = false
    /// Pages or pageless on screen changed without a change to the stored setup (the window's width): Page Setup's note.
    static let pageModeChanged = Notification.Name("NibTextPageModeChanged")

    /// Whether the text area is too narrow for this setup's pages (`TextPageView.minimumScale`); false before it has a
    /// width.
    func isTooNarrow(_ format: TextPageFormat) -> Bool {
        let width = textHost.bounds.width
        return TextPageView.shows(format) && width > 0 && width / TextPageView.fitWidth(format) < TextPageView.minimumScale
    }
    var commentsTopAnchor: NSLayoutYAxisAnchor { toolRow.bottomAnchor }
    func setTextTrailing(_ constant: CGFloat) {
        guard textTrailing.constant != constant else { return }
        textTrailing.constant = constant
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        #if DEBUG
        // `-NibTextPageZoom <zoom>`: the page view opens at that zoom (times the fit), for sharpness captures and speed runs.
        if let z = UserDefaults.standard.string(forKey: "NibTextPageZoom").flatMap(Double.init), z > 0 { pageZoom = CGFloat(z) }
        #endif
        if PointerMenu.isOn { view.adoptsSystemMenus = true } // the Mac: this screen's menus are the app's own (`PointerMenu`)
        // The page and the tab and tool rows follow the system appearance, as in notebooks.
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        view.backgroundColor = Self.pageColor
        wireTabBar(tabBar)
        buildChrome()
        updateFormatEnabled()
        // Typing goes into an undo group that is still open when textViewDidChange runs,
        // so the capsule read "nothing to undo" until the next edit of another kind. Follow the undo
        // manager itself instead.
        for name in [NSNotification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerCheckpoint,
                     .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(undoStackChanged(_:)), name: name, object: nil)
        }
        textView.delegate = self
        // Markdown typing: `---` must stay three hyphens (no dash substitution).
        // and `"` pairs up as typed (no curly quotes). Settings > Editor can turn it off at any time.
        applyMarkdownTypingSetting()
        NotificationCenter.default.addObserver(self, selector: #selector(markdownTypingSettingChanged),
                                               name: Self.markdownTypingChanged, object: nil)
        // Text size (TextDocTextSize.swift): every platform follows a change from Settings, More or the tool row.
        TextDocTextSize.observeSystemSize()
        NotificationCenter.default.addObserver(self, selector: #selector(textSizeChanged), name: TextDocTextSize.changed, object: nil)
        textView.onCommandReturn = { [weak self] in self?.insertPageBreak() }
        // Pictures by paste and drop (TextDocAttachments.swift).
        textView.onPastePictures = { [weak self] in self?.pastePictures() ?? false }
        textView.onPasteProviders = { [weak self] providers in self?.pastePictures(providers) ?? false }
        textView.canPastePictures = { [weak self] in self?.canPastePictures ?? false }
        textView.textDropDelegate = self
        installPictureDrop()
        // iPad and iPhone: the text view accepts pictures and files too (UIKit's own paste of them reaches
        // `paste(itemProviders:)`, which the document takes). Not on the Mac: there the text view then claims a Finder
        // drop and refuses it (a Markdown note, real drag); Command-V reaches `paste(_:)` there (real keys).
        if !InputStyleMode.isPointerFirst {
            let accepted = textView.pasteConfiguration ?? UIPasteConfiguration()
            accepted.addAcceptableTypeIdentifiers([UTType.image.identifier, UTType.fileURL.identifier])
            textView.pasteConfiguration = accepted
        }
        textView.textLayoutManager?.delegate = self
        textView.textLayoutManager?.textContentManager?.delegate = self
        pagelessPadding = textView.textContainer.lineFragmentPadding
        installBandEditing()
        textView.backgroundColor = .clear
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.accessibilityIdentifier = "textdoc.text"
        textView.allowsEditingTextAttributes = true
        // The Mac: spelling marks on, their undo steps stepped over (SpellMarkUndo); autocorrection as the Mac's setting
        // says, tracked in Suggesting, the corrected word keeping its block and formatting (DocumentAutocorrect). Table
        // cells and columns keep it off.
        SpellMarkUndo.configure(textView, .documentBody)
        DocumentAutocorrect.install(on: self)
        textView.isEditable = false
        textView.textContainerInset = UIEdgeInsets(top: Self.topInset, left: 0, bottom: 200, right: 0)
        // The text view stays full height and the keyboard becomes a bottom inset (see
        // `updateKeyboardInset`); shrinking the view with the keyboard scrolled the caret line
        // under the tool row (the empty title sat half under the chrome).
        textView.contentInsetAdjustmentBehavior = .never
        // No shortcuts row over the keyboard (undo, paste, B I U); the tool row and undo
        // capsule already have them.
        textView.inputAssistantItem.leadingBarButtonGroups = []
        textView.inputAssistantItem.trailingBarButtonGroups = []
        let tap = UITapGestureRecognizer(target: self, action: #selector(markerTap(_:)))
        tap.delegate = self
        textView.addGestureRecognizer(tap)
        textView.addInteraction(findInteraction)
        // A zero-size view tied to the keyboard guide, so a keyboard change runs a layout pass
        // (`updateKeyboardInset` runs in viewDidLayoutSubviews); nothing else refers to the guide.
        let keyboardProbe = UIView()
        keyboardProbe.isUserInteractionEnabled = false
        docSidebar.isHidden = true
        formatStrip.backgroundColor = Self.pageColor
        for v in [formatStrip, textHost, docSidebar, undoCapsule, spinner, keyboardProbe] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        textHost.clipsToBounds = true
        textHost.autoresizesSubviews = false
        textScaler.autoresizesSubviews = false
        pageScroller.autoresizesSubviews = false
        pageScroller.contentInsetAdjustmentBehavior = .never
        pageScroller.showsVerticalScrollIndicator = false
        pageScroller.alwaysBounceVertical = false
        pageScroller.alwaysBounceHorizontal = false
        pageScroller.scrollsToTop = false
        pageScroller.delaysContentTouches = false
        pageScroller.isScrollEnabled = false
        pageScroller.accessibilityIdentifier = "textdoc.pageScroller"
        pageScroller.delegate = self
        textHost.addSubview(pageScroller)
        pageScroller.addSubview(textScaler)
        textScaler.addSubview(textView)
        textHost.addSubview(pageVScroller)
        pageVScroller.attach(to: textView)
        pageVScroller.isOverPaper = { [weak self] point in
            guard let self, pageView != nil else { return false }
            // The paper is centred in the text view, the desk on both sides (`TextPageView.fitWidth`).
            let x = pageVScroller.convert(point, to: textView).x
            let paper = TextPageView.fitWidth(pageFormat) - 2 * TextPageView.deskMargin
            let left = (textView.bounds.width - paper) / 2
            return x >= left && x <= left + paper
        }
        installPageZoom()
        NSLayoutConstraint.activate([
            keyboardProbe.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            keyboardProbe.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboardProbe.widthAnchor.constraint(equalToConstant: 0),
            keyboardProbe.heightAnchor.constraint(equalToConstant: 0),
        ])
        NSLayoutConstraint.activate([
            sidebarLeading,
            docSidebar.topAnchor.constraint(equalTo: toolRow.bottomAnchor),
            docSidebar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            // iPhone: the sidebar is the window's width and covers the text instead of pushing it, as the board's
            // list does (`WhiteboardViewController`); a 375 pt column left the text a sliver beside it.
            PhoneLayout.isOn ? docSidebar.widthAnchor.constraint(equalTo: view.widthAnchor)
                : docSidebar.widthAnchor.constraint(equalToConstant: TextDocSidebar.width),
            formatStrip.topAnchor.constraint(equalTo: toolRow.bottomAnchor),
            PhoneLayout.isOn ? formatStrip.leadingAnchor.constraint(equalTo: view.leadingAnchor)
                : formatStrip.leadingAnchor.constraint(equalTo: docSidebar.trailingAnchor),
            formatStrip.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            formatStripHeightConstraint,
            textHost.topAnchor.constraint(equalTo: formatStrip.bottomAnchor),
            PhoneLayout.isOn ? textHost.leadingAnchor.constraint(equalTo: view.leadingAnchor)
                : textHost.leadingAnchor.constraint(equalTo: docSidebar.trailingAnchor),
            textTrailing,
            textHost.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            undoCapsule.leadingAnchor.constraint(equalTo: textHost.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            undoCapsule.topAnchor.constraint(equalTo: toolRow.bottomAnchor, constant: 12),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        installFormatBar()
        installPhoneFormat()
        if let formatBar {
            // Level with the undo capsule, centred over the text, never over the capsule.
            let centre = formatBar.centerXAnchor.constraint(equalTo: textHost.centerXAnchor)
            centre.priority = .defaultHigh
            NSLayoutConstraint.activate([
                formatBar.centerYAnchor.constraint(equalTo: undoCapsule.centerYAnchor),
                centre,
                formatBar.leadingAnchor.constraint(greaterThanOrEqualTo: undoCapsule.trailingAnchor, constant: 12),
            ])
        }
        spinner.startAnimating()
        reloadTabs()
        kindAudio.install()
        installSidebar()
        liveCount.install()
        NotificationCenter.default.addObserver(forName: CommentMarks.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.loading else { return }
                self.redrawMarks()
                self.reloadCommentPanels()
            }
        }
        Task { await open() }
    }

    /// Layout passes of this view (DEBUG: `textdoc.fitprobe`, a loop shows as a count that keeps rising).
    private(set) var layoutPasses = 0

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutPasses &+= 1
        defer { layoutBlockViews(); placePointerSlash() }
        #if DEBUG
        defer { pageFitProbe() }
        #endif
        updateTypingTop()
        updateTabRowTop()
        updateLandscapeUndo()
        placeTextView()
        updateKeyboardInset()
        layoutPhoneFormatRow()
        let width: CGFloat
        if let pageView {
            // The page body's width, under the sheets' bodies.
            let insets = pageView.insets(width: textView.bounds.width)
            let old = textView.textContainerInset
            if old != insets {
                textView.textContainerInset = insets
                // The column keeps its width (no new pass), but the paper moved with it: the sheets follow now.
                pageView.placeSheets()
                hintFollowsInsets(from: old, to: insets)
            }
            width = textView.bounds.width - insets.left - insets.right
        } else {
            // A centred column (title text at x 245 of 1210 on the 11 inch), centred in what the sidebar
            // leaves.
            let side = max(24, (textView.bounds.width - Self.columnWidth) / 2)
            let insets = UIEdgeInsets(top: Self.topInset - formatStripHeightConstraint.constant, left: side, bottom: 200, right: side)
            let old = textView.textContainerInset
            if old != insets {
                textView.textContainerInset = insets
                hintFollowsInsets(from: old, to: insets)
            }
            width = textView.bounds.width - 2 * side
        }
        // When the sidebar opens or closes the column changes width and TextKit
        // keeps the old fragments (and estimated ones under them), so the table and columns were placed
        // where the toggles now are. Lay the whole document out again for the new width.
        if abs(width - laidOutWidth) > 0.5 {
            laidOutWidth = width
            if !loading { DispatchQueue.main.async { [weak self] in self?.refitTitle(); self?.relayout() } }
        }
    }

    /// The text column width the block views were last placed for.
    private var laidOutWidth: CGFloat = 0

    /// Fills the host with the text view, scaled down in page view when the host is narrower than the paper plus the
    /// desk margins. The text view's own size is the host's divided by the scale, so its width is never less than the
    /// paper's: the column stays the body width the paginator measured. The scaler gets bounds and centre, never a
    /// frame (a frame is not defined under a transform); the text view fills the scaler's bounds.
    private func placeTextView() {
        let host = textHost.bounds.size
        guard host.width > 0, host.height > 0 else { return }
        // Level-triggered: whenever the mode on screen is not the one the width and the setup ask for (a resize, a new
        // paper, the end of opening), switch. `updatePageMode` decides again from the same numbers.
        if !loading, !switchingPageMode, !pageModeSwitchQueued,
           (pageView != nil) != (TextPageView.shows(pageFormat) && !isTooNarrow(pageFormat)) {
            pageModeSwitchQueued = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                pageModeSwitchQueued = false
                // Text being composed is finished first; the switch lays every paragraph out again (as `setPageless`).
                textView.unmarkText()
                updatePageMode()
            }
        }
        // The default scale fits the paper and the desk in the width; the page zoom multiplies it, and a page
        // wider than the area overflows into the page scroller (`TextPageZoom`).
        let zoom = pageView == nil ? nil : TextPageZoom(host: host, fitWidth: TextPageView.fitWidth(pageFormat), zoom: pageZoom)
        let scale = zoom?.scale ?? 1
        let size = zoom?.textSize ?? host
        if pageScroller.frame != textHost.bounds { pageScroller.frame = textHost.bounds }
        let contentWidth = zoom?.contentWidth ?? host.width
        if pageScroller.contentSize != CGSize(width: contentWidth, height: host.height) {
            pageScroller.contentSize = CGSize(width: contentWidth, height: host.height)
        }
        let maxX = max(0, contentWidth - host.width)
        pageScroller.isScrollEnabled = maxX > 0.5
        if pageScroller.contentOffset.x > maxX || pageScroller.contentOffset.x < 0 || pageScroller.contentOffset.y != 0 {
            pageScroller.contentOffset = CGPoint(x: min(max(pageScroller.contentOffset.x, 0), maxX), y: 0)
        }
        if pageScale != scale {
            pageScale = scale
            textScaler.transform = CGAffineTransform(scaleX: scale, y: scale)
            // The text view's layers at the screen's pixels at this scale, once the scale holds still: a pinch or a
            // window resize changes it every frame, and the transform stretches the last pixels until then.
            settleRasterScale()
            // The text view's height changed (the host's over the scale): a pass measures the pages again there.
            pageView?.setNeedsPaginate()
        }
        // VoiceOver (and the zoom key tests) hear the page's zoom.
        let zoomValue = zoom.map { _ in "\(Int((scale * 100).rounded())) percent" }
        if pageScroller.accessibilityValue != zoomValue { pageScroller.accessibilityValue = zoomValue }
        if textScaler.bounds != CGRect(origin: .zero, size: size) { textScaler.bounds = CGRect(origin: .zero, size: size) }
        let centre = CGPoint(x: (zoom?.textMinX ?? 0) + size.width * scale / 2, y: host.height / 2)
        if textScaler.center != centre { textScaler.center = centre }
        if textView.frame != textScaler.bounds { textView.frame = textScaler.bounds }
        // Mac page view: the scaled text view's own indicator would be scaled too; the strip shows it unscaled,
        // above the sideways scroller while the page is wider than the area.
        pageVScroller.place(host: host, scale: scale, bottomReserve: pageScroller.isScrollEnabled ? TextPageScroller.width : 0,
                            active: pageView != nil && InputStyleMode.isPointerFirst)
    }

    /// Gives the text view its page scale for drawing (`TextPageRasterWalk`) 0.2 s after the last scale change.
    private func settleRasterScale() {
        rasterSettle?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            textView.pageRasterScale = pageView == nil ? nil : pageScale
        }
        rasterSettle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    /// `PhoneCompanion.typingRow` (proposal iPhone row 4): while the row over the keyboard shows (text being typed),
    /// one top row: the tab row with Share and More at its end. The tool row's other buttons are in the row over the
    /// keyboard, and the floating undo pill gives way to its undo. Hiding the keyboard brings the rows back.
    private func updateTypingTop() {
        guard PhoneCompanion.typingRow, let right = toolRowRight else { return }
        let compact = phoneRowShown
        guard compact != typingTopShown else { return }
        typingTopShown = compact
        NSLayoutConstraint.deactivate(compact ? rightInToolRow + [tabBarTrailing] : rightInTabRow)
        right.removeFromSuperview()
        (compact ? tabRow : toolRow).addSubview(right)
        NSLayoutConstraint.activate(compact ? rightInTabRow : rightInToolRow + [tabBarTrailing])
        toolRowTop.constant = compact ? -44 : 0
        toolRow.accessibilityElementsHidden = compact
        undoCapsule.accessibilityElementsHidden = compact
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            UIView.animate(withDuration: 0.25) {
                self.toolRow.alpha = compact ? 0 : 1
                self.undoCapsule.alpha = compact ? 0 : 1
                self.view.layoutIfNeeded()
            }
        }
    }

    /// `landscapeUndoInRow`: on an iPhone held landscape the pill gives way to undo and redo in the tool row.
    private func updateLandscapeUndo() {
        guard Self.landscapeUndoInRow else { return }
        let inRow = view.bounds.width > view.bounds.height
        guard rowUndoPair.isHidden == inRow else { return }
        rowUndoPair.isHidden = !inRow
        undoCapsule.isHidden = inRow
    }

    /// Record, from the row over the keyboard (`PhoneCompanion.typingRow`): the tool row's own recorder.
    func phoneRecord() { kindAudio.recordTapped() }

    /// The notebook chrome's rule (`EditorTopBar.fullScreenTabRowTop`): full screen with the
    /// status bar showing, the tab row starts 24 pt from the top (tab row 24 to 70, tool row 70 to
    /// 114), not at the 32 pt safe area; in a window it keeps the safe area.
    private func updateTabRowTop() {
        let safe = view.safeAreaInsets.top
        var top = safe
        // iPhone typing in landscape (`typingHidesRows`): the tab and tool rows leave by the top.
        let hide = rowsHiddenForTyping
        if hide != rowsAreHiddenForTyping {
            rowsAreHiddenForTyping = hide
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                UIView.animate(withDuration: 0.25) {
                    self.tabRow.alpha = hide ? 0 : 1
                    self.toolRow.alpha = hide ? 0 : 1
                    self.view.layoutIfNeeded()
                }
            }
        }
        if hide {
            // Both rows off the top: with the typing row the tool row is already up under the tab row
            // (`updateTypingTop`), so the tab row goes up by its own height only and the text starts at the top.
            let off = -(Self.rowsHeight + toolRowTop.constant)
            if tabRowTop.constant != off { tabRowTop.constant = off }
            return
        }
        if let window = view.window, let scene = window.windowScene, window.bounds.size == scene.screen.bounds.size,
           let bar = scene.statusBarManager, !bar.isStatusBarHidden, bar.statusBarFrame.height > 0,
           // iPhone: the top safe area holds the Dynamic Island or notch; the rows stay under all of it.
           !PhoneLayout.isOn {
            top = min(safe, EditorTopBar.fullScreenTabRowTop)
        }
        if MacTitleBar.isOn { top = 0 } // Mac: the tab row is the title bar row (`MacTitleBar`)
        if tabRowTop.constant != top { tabRowTop.constant = top }
    }

    /// On an iPhone, typing in landscape left about one line of text between the two
    /// top rows and the keyboard. While the keyboard is up for the text in landscape, the tab row and the tool row
    /// slide off the top: the row over the keyboard keeps the format buttons, undo and Hide Keyboard, and hiding the
    /// keyboard brings the rows back. On by default with the typing row (`PhoneCompanion.typingRow`; before,
    /// three lines were left beside the one top row); `-NibPhoneTypingHidesRows NO` keeps the top row,
    /// YES hides the rows without the typing row too.
    static let typingHidesRows: Bool = {
        guard PhoneLayout.isOn else { return false }
        guard UserDefaults.standard.object(forKey: "NibPhoneTypingHidesRows") != nil else { return PhoneCompanion.typingRow }
        return UserDefaults.standard.bool(forKey: "NibPhoneTypingHidesRows")
    }()
    /// The tab row (46 pt) and the tool row (44 pt).
    static let rowsHeight: CGFloat = 46 + 44
    private var rowsAreHiddenForTyping = false

    private var rowsHiddenForTyping: Bool {
        guard Self.typingHidesRows, view.bounds.width > view.bounds.height, textView.isFirstResponder else { return false }
        return keyboardTop < view.bounds.maxY - 60
    }

    /// The keyboard's overlap as the text view's bottom inset, so the caret is scrolled into view
    /// only when the keyboard would cover it.
    func updateKeyboardInset() {
        // While the slash menu is open, room below the end of the text so the caret line can be
        // scrolled up far enough for the whole menu above the keyboard.
        // iPhone: the row over the keyboard, and the part an open format sheet covers.
        let phone = phoneRowShown ? Self.phoneRowHeight : 0
        // The keyboard's overlap is in the window's points; the inset is in the (scaled) text view's.
        let overlap = max(max(0, textHost.frame.maxY - keyboardTop) / pageScale + phone, phoneSheetCover) + (slashMenu != nil ? Self.slashRoom : 0)
            + (pageView?.extraBottom ?? 0)
        if abs(textView.contentInset.bottom - overlap) > 0.5 {
            textView.contentInset.bottom = overlap
            // The paper under the last line is content the thumb scrolls to, not room the keyboard covers: the
            // scroller's track keeps the area's height (it ended that far above the bottom before).
            textView.verticalScrollIndicatorInsets.bottom = max(0, overlap - (pageView?.extraBottom ?? 0))
            pageVScroller.sync()
        }
        fitSlashMenu()
    }

    /// The keyboard's top edge in the view's coordinates (the view's bottom with no keyboard).
    var keyboardTop: CGFloat {
        #if DEBUG
        if let top = DebugKeyboard.top(in: view) { return top }
        #endif
        return view.keyboardLayoutGuide.layoutFrame.minY
    }

    /// The slash menu stays open, at the insertion point, when the
    /// keyboard comes or goes; it takes the room the keyboard left (up to its 288 pt) or gives it back.
    private func fitSlashMenu() {
        guard let menu = slashMenu, menu.presentingViewController != nil, !menu.isBeingDismissed else { return }
        placeSlashMenu(menu)
    }

    /// The smallest slash menu worth showing: its header and two and a half rows.
    static let slashMinimum: CGFloat = 132
    /// The first section's header and all its rows.
    static let slashMaximum: CGFloat = 44 + 11 * 36

    /// The menu always opens under the caret line with its arrow
    /// up; it never flips above the caret, where it covered the tool row. When the keyboard leaves too
    /// little room under the caret, the text is scrolled up just enough for the smallest menu (at most
    /// to the top of the visible text) and the menu takes the room left above the keyboard, scrolling
    /// its rows inside.
    private func placeSlashMenu(_ menu: UIViewController) {
        guard let start = textView.selectedTextRange?.start else { return }
        textView.layoutIfNeeded()
        var caret = textView.caretRect(for: start)
        let visible = visibleTextFrame
        var below = visible.maxY - textView.convert(caret, to: view).maxY
        if below < Self.slashMinimum + 18 {
            // Only as far as the smallest menu needs (the title stays in view), and never past the top
            // of the visible text.
            let highest = textView.convert(caret, to: view).minY - (visible.minY + 24)
            let shift = min(highest, Self.slashMinimum + 18 - below)
            let maxOffset = max(0, textView.contentSize.height + textView.contentInset.bottom - textView.bounds.height)
            let y = min(max(0, textView.contentOffset.y + shift / pageScale), maxOffset)
            if abs(y - textView.contentOffset.y) > 0.5 {
                textView.contentOffset.y = y
                textView.layoutIfNeeded()
                caret = textView.caretRect(for: start)
                below = visible.maxY - textView.convert(caret, to: view).maxY
            }
        }
        // The menu ends on a whole row, never on a row sliced in half by its edge.
        // Up to the whole first section (its header and 11 rows, 440 pt) when the room
        // under the caret allows; a fixed 288 pt cut the list after six rows with 340 pt free.
        let size = CGSize(width: 280, height: SlashMenuController.wholeRows(max(Self.slashMinimum, min(Self.slashMaximum, below - 18))))
        if menu.preferredContentSize != size { menu.preferredContentSize = size }
        if menu.popoverPresentationController?.sourceRect != caret { menu.popoverPresentationController?.sourceRect = caret }
        debugNote("slash: below=\(Int(below)) height=\(Int(size.height)) caretY=\(Int(textView.convert(caret, to: view).maxY)) keyboardTop=\(Int(keyboardTop))")
    }

    /// The strip under the tool row is there while the format bar shows.
    func setFormatStrip(shown: Bool) {
        let height = shown ? Self.formatStripHeight : 0
        guard formatStripHeightConstraint.constant != height else { return }
        formatStripHeightConstraint.constant = height
        view.setNeedsLayout()
    }

    /// The visible part of the text view above the keyboard, in the view's coordinates.
    var visibleTextFrame: CGRect {
        let top = textHost.frame.minY
        let bottom = min(view.bounds.maxY, keyboardTop)
        return CGRect(x: 0, y: top, width: view.bounds.width, height: max(0, bottom - top))
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        NotificationCenter.default.addObserver(self, selector: #selector(willResignActive),
                                               name: UIApplication.willResignActiveNotification, object: nil)
        showPendingPlace()
    }

    @objc private func willResignActive() {
        // A header or footer being typed is part of what is saved.
        bandEditor?.commit()
        Task { try? await saveNow() }
    }

    // MARK: Chrome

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
        let sidebar = ChromeButton.make(symbol: "sidebar", id: "nexus-content", label: "Sidebar", pointSize: 16) { [weak self] in
            self?.toggleSidebar()
        }
        sidebarButton = sidebar
        formatButton = ChromeButton.make(symbol: "textformat", id: "nexus-text", label: "Format & Styles", pointSize: 19) { [weak self] in
            self?.showFormat()
        }
        tableButton = ChromeButton.make(symbol: "tablecells", id: "nexus-table", label: "Table", pointSize: 18) { [weak self] in
            self?.insertTable()
        }
        imageButton = ChromeButton.make(symbol: "image", id: "nexus-image", label: "Image", pointSize: 18)
        imageButton.showsMenuAsPrimaryAction = true
        // Photo Library, Take Photo, Scan Document, Choose Picture (TextDocAttachments.swift).
        imageButton.menu = pictureMenu
        var ic = imageButton.configuration
        ic?.image = ChromeButton.withChevron("image", pointSize: 18)
        imageButton.configuration = ic
        // Record (`nexus-audio`) records into this document's audio folder.
        let audio = ChromeButton.make(symbol: "record", id: "nexus-audio", label: "Record", pointSize: 18) { [weak self] in
            self?.kindAudio.recordTapped()
        }
        audioButton = audio
        shareButton = ChromeButton.make(symbol: "square.and.arrow.up", id: "share", label: "Share", pointSize: 18)
        shareButton.showsMenuAsPrimaryAction = true
        shareButton.menu = UIMenu(children: [
            UIAction(title: "Export as PDF", image: NibIcon.image("doc.richtext")) { [weak self] _ in self?.exportPDF() },
            // Only while the document has suggestions: the PDF with them drawn as they show in the editor.
            UIDeferredMenuElement.nibUncached { [weak self] done in
                guard let self, hasSuggestionMarks else { return done([]) }
                done([UIAction(title: "Export as PDF with Suggestions", image: NibIcon.image("doc.richtext")) { [weak self] _ in
                    self?.exportPDF(withSuggestions: true)
                }])
            },
        ] + exchangeMenuActions + [PrintSheet.menuSection { [weak self] in self?.printDocument() }]) // Markdown and Word: TextDocExchange.swift
        moreButton = ChromeButton.make(symbol: "ellipsis.circle", id: "more", label: "More", pointSize: 18) { [weak self] in
            self?.showMore()
        }
        // The Mac (pointer first): Format & Styles and More are native menus (TextDocPointerMenus.swift).
        installPointerMenus()
        let center = UIStackView(arrangedSubviews: [formatButton, tableButton, imageButton, audio])
        // iPhone: 6 pt apart, so the row keeps clear of Share at 375 pt (12 left them touching).
        center.spacing = PhoneLayout.isOn ? 6 : 12
        // Comments (TextDocComments.swift): beside Share; at phone width the row has no room, so More and the text's
        // menu open them.
        var rightButtons: [UIButton] = [shareButton, moreButton]
        if !PhoneLayout.isOn {
            if !InputStyleMode.isPointerFirst {
                let size = makeTextSizeButton()
                textSizeButton = size
                rightButtons.insert(size, at: 0)
            }
            // Editing, Suggesting, Viewing: the mode menu at the toolbar's end.
            let mode = ChromeButton.make(symbol: "pencil", id: "textdoc.modeButton", label: "Mode", pointSize: 17) {}
            mode.showsMenuAsPrimaryAction = true
            ChromeButton.size(mode, 36, 36)
            modeButton = mode
            rightButtons.insert(mode, at: 0)
            let comments = ChromeButton.make(symbol: "text.bubble", id: "textdoc.commentsButton", label: "Comments", pointSize: 18) { [weak self] in
                self?.toggleComments()
            }
            ChromeButton.size(comments, 36, 36)
            commentsButton = comments
            rightButtons.insert(comments, at: 0)
        }
        let right = UIStackView(arrangedSubviews: rightButtons)
        right.spacing = 8
        for (b, w) in [(sidebar, 36.0), (formatButton!, 36), (tableButton!, 36), (imageButton!, 52), (audio, 36), (shareButton!, 36), (moreButton!, 36)] {
            ChromeButton.size(b, CGFloat(w), 36)
        }
        for v in [sidebar, center, right] {
            v.translatesAutoresizingMaskIntoConstraints = false
            toolRow.addSubview(v)
        }
        if Self.landscapeUndoInRow {
            for b in [rowUndo, rowRedo] { ChromeButton.size(b, 36, 36) }
            rowUndoPair.spacing = 8
            rowUndoPair.isHidden = true
            rowUndoPair.translatesAutoresizingMaskIntoConstraints = false
            toolRow.addSubview(rowUndoPair)
            NSLayoutConstraint.activate([
                rowUndoPair.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 12),
                rowUndoPair.centerYAnchor.constraint(equalTo: toolRow.centerYAnchor),
            ])
        }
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
            sidebar.leadingAnchor.constraint(equalTo: toolRow.safeAreaLayoutGuide.leadingAnchor, constant: 4),
            sidebar.centerYAnchor.constraint(equalTo: toolRow.centerYAnchor),
            center.centerXAnchor.constraint(equalTo: toolRow.centerXAnchor),
            center.centerYAnchor.constraint(equalTo: toolRow.centerYAnchor),
        ])
        rightInToolRow = [right.trailingAnchor.constraint(equalTo: toolRow.safeAreaLayoutGuide.trailingAnchor, constant: -10),
                          right.centerYAnchor.constraint(equalTo: toolRow.centerYAnchor)]
        NSLayoutConstraint.activate(rightInToolRow)
        toolRowRight = right
        // The tool row slides under the tab row while typing (`updateTypingTop`), never over it.
        if PhoneCompanion.typingRow { view.insertSubview(toolRow, belowSubview: tabRow) }
        // The status bar area matches the tab row.
        statusFill.backgroundColor = EditorPalette.tabRow
        statusFill.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(statusFill, at: 0)
        NSLayoutConstraint.activate([statusFill.topAnchor.constraint(equalTo: view.topAnchor),
                                     statusFill.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                                     statusFill.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                                     statusFill.bottomAnchor.constraint(equalTo: tabRow.topAnchor)])
    }

    // MARK: Sidebar (TextDocSidebar.swift)

    private func installSidebar() {
        docSidebar.headings = { [weak self] in self?.headings ?? [] }
        docSidebar.onSelect = { [weak self] id in
            self?.scrollToHeading(id)
            // iPhone: the sidebar covers the text; a pick shows the heading at once, as a board pick does.
            if PhoneLayout.isOn { self?.setSidebar(shown: false) }
        }
        docSidebar.onClose = { [weak self] in self?.setSidebar(shown: false) }
        // S4w4's recordings list (KindRecordings): the sidebar's second segment; Record in the list
        // presses the tool row's microphone, so `kindAudio` stays the one recorder.
        let recordings = KindRecordings(host: self, notebookID: { [weak self] in await self?.package?.manifest.id })
        recordings.recordButton = audioButton
        docSidebar.installRecordings(recordings)
        let showAudio = { [weak self] in
            guard let self else { return }
            if !isSidebarShown { setSidebar(shown: true) }
            docSidebar.showRecordings()
        }
        kindAudio.pill.onOpenAudio = showAudio
        recordings.onDebugShow = showAudio
    }

    func toggleSidebar() { setSidebar(shown: !isSidebarShown) }

    func setSidebar(shown: Bool, animated: Bool = true) {
        isSidebarShown = shown
        // iPhone: the sidebar is the window's width, so it slides in from that far out, over the text's capsules.
        let hidden = PhoneLayout.isOn ? max(view.bounds.width, TextDocSidebar.width) : TextDocSidebar.width
        if shown {
            if docSidebar.isHidden, PhoneLayout.isOn {
                sidebarLeading.constant = -hidden
                view.layoutIfNeeded()
                view.bringSubviewToFront(docSidebar)
            }
            docSidebar.isHidden = false
            docSidebar.reload()
        }
        sidebarButton.isSelected = shown
        sidebarLeading.constant = shown ? 0 : -hidden
        let done = { (_: Bool) in if !self.isSidebarShown { self.docSidebar.isHidden = true } }
        if animated {
            NibMotion.animate(NibMotion.sidebar, animations: { self.view.layoutIfNeeded() }, completion: done)
        } else {
            view.layoutIfNeeded()
            done(true)
        }
    }

    // MARK: Open and save

    private func open() async {
        do {
            // iCloud mode: download, then keep every version from another device before the open (as notebooks do).
            try await CloudVersions.prepareForOpen(url, root: root)
            let pkg = try await TextDocumentPackage.open(url, root: root)
            package = pkg
            baseDocument = await pkg.document
            pageFormat = baseDocument.page
            markdownTypingMode = baseDocument.markdownTyping
            applyMarkdownTypingSetting()
            comments = baseDocument.comments
            suggestions = baseDocument.suggestions
            // Pages or pageless before the text goes in, so the first layout is the document's own.
            updatePageMode()
            #if DEBUG
            pageViewDebugModeChanged()
            #endif
            isWritable = await !pkg.isReadOnly
            let manifest = await pkg.manifest
            host?.editor(self, opened: manifest.title, notebookID: manifest.id)
            let text = TextStyles.attributedString(baseDocument, assetRoot: url)
            textView.attributedText = text
            attachHosts()
            lastParagraphCount = paragraphCount
            textView.typingAttributes = TextStyles.attributes(for: baseDocument.blocks.first ?? TextBlock(type: .title))
            if baseDocument.blocks.count > 1, let last = baseDocument.blocks.last, last.text.isEmpty, !last.type.isAtomic {
                trailingAttributes = TextStyles.attributes(for: last)
            }
            // A new document starts in its empty title.
            if baseDocument.blocks.first?.type == .title, baseDocument.blocks.first?.text.isEmpty == true {
                textView.selectedRange = NSRange(location: 0, length: 0)
            }
            textViewDidChangeSelection(textView)
            textView.isEditable = isWritable && editingMode != .viewing
            updateModeButton()
            loading = false
            spinner.stopAnimating()
            // The width may have crossed the page view's smallest scale while the document was read (its own paper).
            updatePageMode()
            relayout()   // collapsed toggles hide their children; block views take their places
            pageView?.setNeedsPaginate(after: .zero)
            updateHint()
            liveCount.setNeedsUpdate()
            ownUndo.removeAllActions()
            updateUndo()
            if isWritable, baseDocument.title.isEmpty {
                textView.selectedRange = NSRange(location: 0, length: 0)
                textView.becomeFirstResponder()
            }
            if !isWritable { showError("This document opens read-only. Nothing in it was changed.") }
            // `-NibTextMergeOff YES` (TextMergeSwitch): the open document does not follow another device's writes.
            if TextMergeSwitch.isOn { startRemoteChanges(pkg) }
            showPendingPlace()
            #if DEBUG
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.runDebugPanel() }
            #endif
        } catch {
            spinner.stopAnimating()
            let alert = UIAlertController(title: "Document Not Opened", message: SaveBadge.describe((error as? StoreError) ?? .coordinationFailed(String(describing: error))), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in
                guard let self else { return }
                host?.editor(self, didExit: .openFailed, page: nil)
            })
            presentOnTop(alert)
        }
    }

    /// The document as typed.
    func currentDocument() -> TextDocument {
        var doc = TextStyles.document(from: textView.textStorage, base: baseDocument, trailing: trailingAttributes) { [weak self] fixes in
            guard let self else { return }
            ownUndo.disableUndoRegistration()
            for (range, id) in fixes where NSMaxRange(range) <= textView.textStorage.length {
                textView.textStorage.addAttribute(.nibBlockID, value: id, range: range)
                textView.textStorage.removeAttribute(.nibConflict, range: range)
            }
            ownUndo.enableUndoRegistration()
        }
        doc.page = pageFormat
        doc.markdownTyping = markdownTypingMode
        doc.comments = comments
        doc.suggestions = suggestions
        doc.suggestions = doc.prunedSuggestionRecords()
        return doc.droppingOrphanCommentMarks()
    }

    /// `currentDocument()` with the merge stamps of the shown document (`baseDocument`) on blocks whose content is
    /// unchanged, so Keep This Version finds a copy's lineage after a save. Saving stamps afresh against the package's
    /// document: a block it lacks gets a new run whatever it brings. Copies a merge in the editor made are in the
    /// package's document (`TextDocumentPackage.adoptEditorCopies`), so they keep their stamps.
    func currentDocumentWithStamps() -> TextDocument {
        var doc = currentDocument()
        let base = Dictionary(baseDocument.blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in doc.blocks.indices where doc.blocks[i].sync == nil {
            if let b = base[doc.blocks[i].id], b.sync != nil, TextMerge.same(b, doc.blocks[i]) { doc.blocks[i].sync = b.sync }
        }
        return doc
    }

    /// Page Setup (TextDocPageSetup.swift): stores the new paper, orientation or margins, lays the sheets out for them
    /// and saves. Undo puts the previous setup back.
    static let pageFormatChanged = Notification.Name("NibTextPageFormatChanged")

    /// A restored version's page setup (TextDocVersions.swift): the restore's own undo puts the old one back.
    func applyRestoredPage(_ format: TextPageFormat) {
        guard format != pageFormat else { return }
        pageFormat = format
        if !updatePageMode(), pageView?.setSetup(PageSetup(format)) == true {
            view.setNeedsLayout()
            view.layoutIfNeeded()
        }
        NotificationCenter.default.post(name: Self.pageFormatChanged, object: self)
    }

    /// `undoable` false: no undo step (a header typed while a save or merge runs). `undoFrom`: the setup the undo step
    /// goes back to, when earlier silent changes led here.
    func setPageFormat(_ format: TextPageFormat, undoable: Bool = true, undoFrom: TextPageFormat? = nil) {
        guard canEdit else { return }
        let undo = activeUndo
        let replaying = undo.isUndoing || undo.isRedoing
        // A header or footer's own step: its commit (`isCommitting`) or the step of its silent commits (`undoFrom`).
        let fromBand = undoFrom != nil || (bandEditor ?? closingBand)?.isCommitting == true
        // A header typed with silent commits gets its undo step registered first, so undoing this change does not go
        // back past the header text. Not while undo or redo runs a step: that would put a second step on the other
        // stack and redo would end without the header text.
        if undoable, undoFrom == nil, !replaying { bandEditor?.flushUndo() }
        let old = undoFrom ?? pageFormat
        if undoable, old != format {
            // A header or footer step and a setup change in the same event (typed text, then Different First Page,
            // Pageless or another Page Setup change with the band open; or a setup change that closes the band) go into
            // undo groups of their own: one Undo takes back one of them (one group took back both).
            if !replaying, let last = pageStepInEvent, last != fromBand, undo.groupsByEvent, undo.groupingLevel == 1 {
                undo.endUndoGrouping()
                undo.beginUndoGrouping()
            }
            undo.registerUndo(withTarget: self) { $0.setPageFormat(old) }
            undo.setActionName("Page Setup")
            if !replaying {
                if pageStepInEvent == nil {
                    // The event's group closes when the main run loop turns; the next main-queue turn is after it.
                    DispatchQueue.main.async { [weak self] in self?.pageStepInEvent = nil }
                }
                pageStepInEvent = fromBand
            }
        }
        guard format != pageFormat else { return }
        pageFormat = format
        markEdited()
        // While a switch closes the band editor (its commit comes here), the outgoing page view is not laid out again.
        if !switchingPageMode, !updatePageMode(), pageView?.setSetup(PageSetup(format)) == true {
            view.setNeedsLayout()
            view.layoutIfNeeded()
            relayout()
        }
        NotificationCenter.default.post(name: Self.pageFormatChanged, object: self)
    }

    /// Pages or Pageless (Page Setup, View > Pageless on the Mac): one undo step, like the other Page Setup changes.
    func setPageless(_ on: Bool) {
        // Text being composed is finished first; the switch lays every paragraph out again.
        textView.unmarkText()
        // A header or footer being typed is written first, as its own step, while its sheet is still there.
        endBandEditing()
        var f = pageFormat
        f.pageless = on ? true : nil
        setPageFormat(f)
    }

    /// Shows the document on sheets or pageless as `TextPageView.shows` says for its page setup (the launch argument
    /// and phones first). Returns whether it switched; a switch lays everything out again for the new column.
    @discardableResult
    func updatePageMode() -> Bool {
        pageTooNarrow = isTooNarrow(pageFormat)
        let want = TextPageView.shows(pageFormat) && !pageTooNarrow
        // Closing an open band editor below writes its text through `setPageFormat`, which comes back here.
        guard !switchingPageMode, want != (pageView != nil) else { return false }
        switchingPageMode = true
        defer { switchingPageMode = false }
        let tcm = textView.textLayoutManager?.textContentManager
        if want {
            let pages = TextPageView(editor: self, textView: textView)
            pages.setSetup(PageSetup(pageFormat))
            pageView = pages
            // It forwards the collapsed-toggle filter to this controller and adds the pushes.
            tcm?.delegate = pages
            textView.backgroundColor = TextPageView.deskColor
            formatStrip.backgroundColor = TextPageView.deskColor
            // The column is exactly the page body the paginator measured: no padding inside it.
            textView.textContainer.lineFragmentPadding = 0
            pages.onApplied = { [weak self] in self?.pageViewApplied() }
        } else {
            // Undo or redo of a switch: the band's text goes in without an undo step of its own, which would land on
            // the other stack and come back out of order (as `setPageFormat` avoids for `flushUndo`).
            if let e = bandEditor, activeUndo.isUndoing || activeUndo.isRedoing {
                e.commit(silently: true)
                e.forgetUndoBase()
            }
            endBandEditing()
            pageView?.remove()
            pageView = nil
            tcm?.delegate = self
            textView.backgroundColor = .clear
            formatStrip.backgroundColor = Self.pageColor
            textView.textContainer.lineFragmentPadding = pagelessPadding
        }
        #if DEBUG
        pageViewDebugModeChanged()
        #endif
        // Pageless text at the text size, sheets at the paper's: taken before the paragraphs are asked for again.
        textScale = wantedTextScale
        textSizeButton?.isHidden = pageView != nil
        guard !loading else {
            // Opening: the first layout passes ran pageless; the next one takes the page view's insets.
            view.setNeedsLayout()
            return true
        }
        // Every paragraph again from the content storage: pushed copies go (or come), and attachments measure anew.
        isApplyingPageView = true
        let storage = textView.textStorage
        storage.beginEditing()
        storage.edited(.editedAttributes, range: NSRange(location: 0, length: storage.length), changeInLength: 0)
        storage.endEditing()
        isApplyingPageView = false
        view.setNeedsLayout()
        view.layoutIfNeeded()
        relayout()
        updateKeyboardInset()
        return true
    }

    override func saveNow() async throws {
        try await inSyncOrder { [weak self] in try await self?.saveStep() }
    }

    private func saveStep() async throws {
        // Keep editors: evicted (kept, saved and stopped): nothing more is written.
        guard !evictsWithoutWrite else { return }
        // A header or footer being typed goes into this save.
        if isWritable, !loading { bandEditor?.commit(silently: true) }
        guard let package, isWritable, !loading, editGeneration != savedGeneration else { return }
        let generation = editGeneration
        let doc = currentDocumentWithStamps()
        do {
            let outcome: TextSaveOutcome
            do {
                outcome = try await package.saveMerging(doc)
            } catch StoreError.packageMissing {
                // Switched to a Markdown note on another device while open here, and the move reached this device as a
                // removal: the document is kept (`KeptPackages`), so this save goes there and is not lost.
                let id = await package.manifest.id
                guard let root, let kept = KeptPackages.entries(root).first(where: { $0.record.notebookID == id }) else {
                    throw StoreError.packageMissing(url.lastPathComponent)
                }
                await package.didMove(to: kept.package)
                outcome = try await package.saveMerging(doc)
            }
            if outcome.theirsKeptAt != nil { debugNote("save: theirs kept beside") }
            if let merged = outcome.merged {
                // Another device changed the file: the merge was written; show it (with anything typed meanwhile).
                await waitForComposition()
                await showMerged(merged, captured: doc)
                if editGeneration == generation { savedGeneration = generation }
            } else {
                baseDocument = doc
                savedGeneration = generation
            }
            if mergeNoticeUntil.map({ Date() >= $0 }) ?? true { saveBadge.update(.hidden) }
            let title = doc.title
            if !title.isEmpty, host?.tabs.tab(tabID)?.title != title {
                let id = await package.manifest.id
                host?.editor(self, opened: title, notebookID: id)
            }
        } catch {
            saveBadge.update(SaveBadge(text: "Not saved", tone: .error,
                                       detail: SaveBadge.describe((error as? StoreError) ?? .coordinationFailed(String(describing: error)))))
            throw error
        }
    }

    /// Mac: the window closed (`KindEditorController`): the document as it is now, written before another window can
    /// open it.
    override func saveBlocking(timeout: TimeInterval) -> Bool {
        bandEditor?.commit()
        guard let package, isWritable, !loading, editGeneration != savedGeneration else { return true }
        saveTask?.cancel()
        let generation = editGeneration
        let doc = currentDocument()
        let saved = SaveFlag()
        let finished = SaveFlag.wait(timeout: timeout) {
            if (try? await package.save(doc)) != nil { saved.set() }
        }
        guard finished, saved.isSet else { return false }
        baseDocument = doc
        savedGeneration = generation
        return true
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1000))
            guard !Task.isCancelled else { return }
            try? await self?.saveNow()
        }
    }

    override func writePreview() async {
        guard let package else { return }
        let edits = previewEdits.mark
        let root = await package.url
        if let id = await package.previewPageID,
           !previewEdits.needsWrite(existing: root.appending(path: Page.thumbnailPath(for: id)),
                                    content: [root.appending(path: TextDocument.path)]) { return }
        let size = CGSize(width: 612, height: 792)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let s = TextExport.exportString(currentDocument(), assetRoot: url, light: true)
            s.draw(with: CGRect(x: 48, y: 56, width: size.width - 96, height: size.height - 80),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        }
        let thumb = image.preparingThumbnail(of: CGSize(width: 306, height: 396)) ?? image
        if let png = thumb.pngData(), (try? await package.writeThumbnail(png)) != nil { previewEdits.wrote(edits) }
    }

    override func setDocumentTitle(_ title: String) async throws {
        guard canEdit else { return }
        // The first line is the title: Rename changes it too.
        let ns = textView.textStorage.string as NSString
        let first = ns.paragraphRange(for: NSRange(location: 0, length: 0))
        var content = first
        if content.length > 0, ns.character(at: NSMaxRange(content) - 1) == 10 { content.length -= 1 }
        // The title keeps its paragraph formatting (alignment, spacing) through a rename.
        let current = first.length > 0 ? textView.textStorage.attributes(at: first.location, effectiveRange: nil) : [:]
        // The title keeps its block id: another device's merge reads a rename as an edit, not a delete and an insert.
        let titleBlock = TextBlock(id: current[.nibBlockID] as? String ?? UUID().uuidString, type: .title,
                                   paragraphFormat: Self.paragraphFormat(current))
        textView.textStorage.replaceCharacters(in: content, with: NSAttributedString(string: title, attributes: TextStyles.attributes(for: titleBlock)))
        markEdited()
        try await saveNow()
        try await package?.setTitle(title)
    }

    override var canRename: Bool { isWritable }
    override func teardown() {
        stopRemoteChanges()
        super.teardown()
    }

    // MARK: Keep editors

    override var keptStampFiles: [URL] { [url.appending(path: TextDocument.path)] }

    /// Keep editors: the last stop or start of remote watching; each one runs after the one before (a quick leave and
    /// return must not end with watching off).
    private var keptWatch: Task<Void, Never>?

    override func keptSuspend() {
        saveTask?.cancel()
        saveTask = nil
        guard let package else { return }
        let previous = keptWatch
        keptWatch = Task {
            await previous?.value
            await package.stopWatching()
        }
    }

    override func keptResume() {
        guard let package, remoteTask != nil else { return }
        let previous = keptWatch
        keptWatch = Task { [weak self] in
            await previous?.value
            await package.watchRemoteChanges()
            self?.remoteChanged(TextRemoteNote(versions: true))
        }
    }

    override func keptCancelWork() {
        saveTask?.cancel()
        saveTask = nil
        stopRemoteChanges()
    }
    override func packageDidMove(to url: URL) { Task { await package?.didMove(to: url) } }
    override func setInputEnabled(_ on: Bool) { textView.isEditable = on && isWritable && editingMode != .viewing }

    func markEdited() {
        editGeneration &+= 1
        previewEdits.edited()
        scheduleSave()
        updateUndo()
        #if DEBUG
        markdownStateNote()
        #endif
    }

    // MARK: Undo

    /// The text view's undo manager (the responder chain gives it this controller's `ownUndo`; the
    /// capsule follows whichever the typing really lands in).
    var activeUndo: UndoManager { textView.undoManager ?? ownUndo }
    func undo() { if canEdit { SpellMarkUndo.undo(activeUndo) }; updateUndo() }
    func redo() { if canEdit { SpellMarkUndo.redo(activeUndo) }; updateUndo() }
    func updateUndo() {
        let u = activeUndo
        // The Mac: whether a change of the user's lies under the spelling-mark steps (SpellMarkUndo).
        if let canUndo = SpellMarkUndo.canUndo(u), let canRedo = SpellMarkUndo.canRedo(u) {
            undoCapsule.update(canUndo: canEdit && canUndo, canRedo: canEdit && canRedo)
            phoneFormatRow?.updateUndo(canUndo: canEdit && canUndo, canRedo: canEdit && canRedo)
            updateRowUndo(canUndo: canEdit && canUndo, canRedo: canEdit && canRedo)
            return
        }
        // An open typing group holds an edit that undo can take back.
        let pending = u.groupingLevel > 0 && editGeneration > 0 && u.isUndoRegistrationEnabled
        // Viewing is read only: undo would change the document.
        undoCapsule.update(canUndo: canEdit && (u.canUndo || pending), canRedo: canEdit && u.canRedo)
        phoneFormatRow?.updateUndo(canUndo: canEdit && (u.canUndo || pending), canRedo: canEdit && u.canRedo)
        updateRowUndo(canUndo: canEdit && (u.canUndo || pending), canRedo: canEdit && u.canRedo)
    }
    private func updateRowUndo(canUndo: Bool, canRedo: Bool) {
        guard Self.landscapeUndoInRow else { return }
        rowUndo.isEnabled = canUndo
        rowRedo.isEnabled = canRedo
    }
    @objc private func undoStackChanged(_ note: Notification) {
        guard let u = note.object as? UndoManager, u === activeUndo else { return }
        updateUndo()
    }

    // MARK: Paragraphs

    var paragraphCount: Int {
        var n = 0
        (textView.textStorage.string as NSString).enumerateSubstrings(in: NSRange(location: 0, length: textView.textStorage.length),
                                                                       options: [.byParagraphs, .substringNotRequired]) { _, _, _, _ in n += 1 }
        return n
    }

    func paragraphRange(at location: Int) -> NSRange {
        (textView.textStorage.string as NSString).paragraphRange(for: NSRange(location: min(location, textView.textStorage.length), length: 0))
    }

    /// Paragraph ranges touched by the selection.
    var selectedParagraphs: [NSRange] {
        let ns = textView.textStorage.string as NSString
        let sel = textView.selectedRange
        var out: [NSRange] = []
        var loc = sel.location
        repeat {
            let pr = ns.paragraphRange(for: NSRange(location: min(loc, ns.length), length: 0))
            out.append(pr)
            loc = NSMaxRange(pr)
        } while loc < NSMaxRange(sel) && loc < ns.length
        return out
    }

    func blockAttributes(at location: Int) -> [NSAttributedString.Key: Any] {
        let s = textView.textStorage
        guard s.length > 0 else { return textView.typingAttributes }
        if isTrailingEmpty(location) { return trailingAttributes }
        let pr = paragraphRange(at: location)
        if pr.length == 0 { return textView.typingAttributes }
        return s.attributes(at: min(pr.location, s.length - 1), effectiveRange: nil)
    }

    /// Whether `location` is in the empty paragraph after the text's last newline.
    func isTrailingEmpty(_ location: Int) -> Bool {
        let s = textView.textStorage
        return s.length > 0 && location >= s.length && (s.string as NSString).character(at: s.length - 1) == 10
    }

    /// Whether `location` is in the document's title, the first paragraph (a later Title paragraph is a style).
    func isDocumentTitle(_ location: Int) -> Bool {
        blockType(at: location) == .title && paragraphRange(at: location).location == 0
    }

    func blockType(at location: Int) -> TextBlockType {
        TextBlockType(rawValue: blockAttributes(at: location)[.nibBlockType] as? String ?? "paragraph")
    }

    /// Turns the selected paragraphs into `type` (Format & Styles, the style picker, the `/` menu, shortcuts). Tables,
    /// images and other atomic blocks in the selection stay as they are, each paragraph keeps its character
    /// formatting (bold, links, colour, its own font and size), and the change is one undo step.
    func setBlockType(_ type: TextBlockType) {
        guard canEdit, formatCell == nil else { return }
        let storage = textView.textStorage
        let sel = textView.selectedRange
        let paragraphs = selectedParagraphs
        let span = paragraphs.dropFirst().reduce(paragraphs.first ?? sel) { NSUnionRange($0, $1) }
        let before = span.length > 0 && NSMaxRange(span) <= storage.length ? storage.attributedSubstring(from: span) : nil
        storage.beginEditing()
        for pr in paragraphs {
            let attrs = pr.length > 0 ? storage.attributes(at: pr.location, effectiveRange: nil) : textView.typingAttributes
            let current = TextBlockType(rawValue: attrs[.nibBlockType] as? String ?? "paragraph")
            if current == .title && pr.location == 0 { continue }
            if pr.length > 0, storage.attribute(.attachment, at: pr.location, effectiveRange: nil) is BlockAttachment { continue }
            let block = TextBlock(id: attrs[.nibBlockID] as? String ?? UUID().uuidString, type: type,
                                  indent: type.isListItem ? (attrs[.nibIndent] as? Int ?? 0) : 0,
                                  checked: type == .check ? false : nil, paragraphFormat: Self.paragraphFormat(attrs))
            let a = TextStyles.attributes(for: block)
            if pr.length > 0 { restyle(pr, as: block, attributes: a) }
            if NSLocationInRange(sel.location, pr) || sel.location == NSMaxRange(pr) { textView.typingAttributes = a }
            if pr.length == 0 && isTrailingEmpty(pr.location) { trailingAttributes = a }
        }
        storage.endEditing()
        if let before { registerAttributeUndo(before, at: span, name: TextNamedStyles.name(for: type)) }
        textView.selectedRange = sel
        relayout()
        markEdited()
    }

    /// Gives the paragraph at `pr` the look of `block`'s type and keeps its runs: the paragraph is read as a block (as
    /// saving reads it), takes the new type, and is laid out again over the same characters.
    private func restyle(_ pr: NSRange, as block: TextBlock, attributes a: [NSAttributedString.Key: Any]) {
        let storage = textView.textStorage
        let ns = storage.string as NSString
        var content = pr
        if content.length > 0, ns.character(at: NSMaxRange(content) - 1) == 10 { content.length -= 1 }
        var shown: NSAttributedString?
        if content.length > 0,
           var read = TextStyles.document(from: storage.attributedSubstring(from: content), base: TextDocument(blocks: [])).blocks.first {
            read.id = block.id
            read.type = block.type
            read.indent = block.indent
            read.checked = block.checked
            read.collapsed = nil
            read.paragraphFormat = block.paragraphFormat
            shown = TextStyles.paragraph(read, assetRoot: nil)
        }
        if let shown, shown.string == ns.substring(with: content) {
            shown.enumerateAttributes(in: NSRange(location: 0, length: shown.length)) { attrs, r, _ in
                storage.setAttributes(attrs, range: NSRange(location: content.location + r.location, length: r.length))
            }
            if pr.length > content.length { storage.setAttributes(a, range: NSRange(location: NSMaxRange(content), length: 1)) }
        } else {
            // An empty paragraph, or text the block reading would change (an inline attachment): the whole paragraph
            // takes the style's attributes, as before.
            storage.setAttributes(a, range: pr)
        }
    }

    func toggleInline(_ key: NSAttributedString.Key, value: Any) {
        if let target = formatCell { return toggleCellInline(key, value: value, target) }
        let r = textView.selectedRange
        guard canEdit, r.length > 0 else { return }
        let has = textView.textStorage.attribute(key, at: r.location, effectiveRange: nil) != nil
        if has { textView.textStorage.removeAttribute(key, range: r) } else { textView.textStorage.addAttribute(key, value: value, range: r) }
        markEdited()
    }

    func toggleTrait(_ trait: UIFontDescriptor.SymbolicTraits) {
        if let target = formatCell { return toggleCellTrait(trait, target) }
        let r = textView.selectedRange
        guard canEdit, r.length > 0 else { return }
        let s = textView.textStorage
        let first = (s.attribute(.font, at: r.location, effectiveRange: nil) as? UIFont) ?? .systemFont(ofSize: 17)
        let adding = !first.fontDescriptor.symbolicTraits.contains(trait)
        s.beginEditing()
        s.enumerateAttribute(.font, in: r) { value, sub, _ in
            let f = (value as? UIFont) ?? .systemFont(ofSize: 17)
            var t = f.fontDescriptor.symbolicTraits
            if adding { t.insert(trait) } else { t.remove(trait) }
            if let d = f.fontDescriptor.withSymbolicTraits(t) { s.addAttribute(.font, value: UIFont(descriptor: d, size: f.pointSize), range: sub) }
        }
        s.endEditing()
        markEdited()
    }

    func setColor(_ color: UIColor?) {
        if let target = formatCell { return setCellColor(color, target) }
        let r = textView.selectedRange
        guard canEdit, r.length > 0 else { return }
        if let color { textView.textStorage.addAttribute(.foregroundColor, value: color, range: r) } else {
            textView.textStorage.addAttribute(.foregroundColor, value: TextStyles.textColor, range: r)
        }
        markEdited()
    }

    /// Inserts an atomic block (table, divider, image, table of contents) as its own paragraph:
    /// in place of an empty paragraph, else after the current one; a paragraph follows it.
    func insertBlock(_ block: TextBlock) {
        // In a table cell the document's selection is elsewhere: nothing to insert there (a table holds text only).
        // Blocks are not suggested: only in Editing.
        guard canEditDirectly, formatCell == nil else { return }
        let storage = textView.textStorage
        let sel = textView.selectedRange
        let pr = paragraphRange(at: sel.location)
        let ns = storage.string as NSString
        var content = pr
        if content.length > 0, ns.character(at: NSMaxRange(content) - 1) == 10 { content.length -= 1 }
        let isTitle = blockType(at: sel.location) == .title && pr.location == 0
        let piece = NSMutableAttributedString()
        let blockText = TextStyles.paragraph(block, assetRoot: url)
        var insertAt: Int
        if content.length == 0 && !isTitle {
            insertAt = content.location
            piece.append(blockText)
            if NSMaxRange(pr) >= ns.length {
                piece.append(NSAttributedString(string: "\n", attributes: TextStyles.attributes(for: block)))
            } else {
                // The empty paragraph's newline now ends the block.
                storage.addAttributes(TextStyles.attributes(for: block), range: NSRange(location: content.location, length: pr.length))
            }
            storage.replaceCharacters(in: content, with: piece)
            insertAt += piece.length
        } else {
            insertAt = NSMaxRange(content)
            piece.append(NSAttributedString(string: "\n", attributes: storage.length > 0 && content.length > 0
                                            ? storage.attributes(at: content.location, effectiveRange: nil) : textView.typingAttributes))
            piece.append(blockText)
            let atEnd = NSMaxRange(pr) >= ns.length
            if atEnd { piece.append(NSAttributedString(string: "\n", attributes: TextStyles.attributes(for: block))) }
            storage.insert(piece, at: insertAt)
            insertAt += piece.length
        }
        let para = TextBlock(type: .paragraph)
        if insertAt >= storage.length {
            storage.append(NSAttributedString(string: "", attributes: TextStyles.attributes(for: para)))
        }
        attachHosts()
        textView.selectedRange = NSRange(location: min(insertAt, storage.length), length: 0)
        textView.typingAttributes = TextStyles.attributes(for: para)
        relayout()
        markEdited()
    }

    func insertTable() { insertBlock(TextBlock(type: .table, rows: [["", ""], ["", ""]])) }

    /// Cmd-Return and the slash menu's Page Break. The break goes at the caret: the text after it moves to the new
    /// page, and the caret goes with it. The paragraph splits at the caret first (unless the caret is at its start or
    /// end), the break goes between the two halves, and the caret lands at the start of the paragraph after the break.
    /// A selection is replaced; at a collapsed toggle the break goes after its hidden children. One undo step takes
    /// the whole insertion back.
    func insertPageBreak() {
        // A block, so only in Editing (Suggesting does not suggest blocks; Viewing is read only).
        guard canEditDirectly else { return }
        // Its step (the whole text before it) goes on top; the steps before it stay (`keepingUndo`).
        keepingUndo { insertPageBreakKeeping() }
    }

    private func insertPageBreakKeeping() {
        let storage = textView.textStorage
        let before = NSAttributedString(attributedString: storage)
        let beforeSelection = textView.selectedRange
        var sel = textView.selectedRange
        if sel.length > 0, NSMaxRange(sel) <= storage.length {
            storage.deleteCharacters(in: sel)
            sel.length = 0
        }
        let pr = paragraphRange(at: sel.location)
        let ns = storage.string as NSString
        func contentEnd(_ r: NSRange) -> Int {
            var e = NSMaxRange(r)
            if e > r.location, e <= ns.length, ns.character(at: e - 1) == 10 { e -= 1 }
            return e
        }
        let end = contentEnd(pr)
        let attrs = pr.location < storage.length ? storage.attributes(at: pr.location, effectiveRange: nil) : [:]
        let type = blockType(at: sel.location)
        if type == .toggle, attrs[.nibCollapsed] as? Bool == true {
            // After the toggle's hidden children, so they stay with it.
            let indent = attrs[.nibIndent] as? Int ?? 0
            var last = end, next = NSMaxRange(pr)
            while next < ns.length {
                let q = paragraphRange(at: next)
                guard (storage.attribute(.nibIndent, at: q.location, effectiveRange: nil) as? Int ?? 0) > indent else { break }
                last = contentEnd(q)
                next = NSMaxRange(q)
            }
            textView.selectedRange = NSRange(location: last, length: 0)
        } else if sel.location > pr.location, sel.location < end, !type.isAtomic {
            // Split: the second half starts a paragraph of the same kind; the break goes after the first half.
            let a = storage.attributes(at: sel.location - 1, effectiveRange: nil)
            storage.insert(NSAttributedString(string: "\n", attributes: a), at: sel.location)
            textView.selectedRange = NSRange(location: sel.location, length: 0)
        } else if sel.location == pr.location, pr.location > 0, end > pr.location {
            // At a paragraph's start: the break goes after the paragraph before it.
            textView.selectedRange = NSRange(location: pr.location - 1, length: 0)
        } else {
            textView.selectedRange = sel
        }
        insertBlock(TextBlock(type: .pageBreak))
        // The caret leaves the break's own paragraph (typing there would turn the break into text).
        let loc = textView.selectedRange.location
        if loc < storage.length, (storage.string as NSString).character(at: loc) == 10 {
            textView.selectedRange = NSRange(location: loc + 1, length: 0)
            let at = loc + 1
            if at < storage.length, (storage.string as NSString).character(at: at) != 10 {
                textView.typingAttributes = storage.attributes(at: at, effectiveRange: nil)
            }
        }
        activeUndo.registerUndo(withTarget: self) { $0.restoreText(before, selection: beforeSelection) }
        activeUndo.setActionName("Page Break")
        updateUndo()
    }

    /// Puts back a whole earlier text (undo of a page break), registering the inverse for redo.
    func restoreText(_ text: NSAttributedString, selection: NSRange) {
        guard canEdit else { return }
        let now = NSAttributedString(attributedString: textView.textStorage)
        let nowSelection = textView.selectedRange
        activeUndo.registerUndo(withTarget: self) { $0.restoreText(now, selection: nowSelection) }
        keepingUndo { textView.textStorage.setAttributedString(text) }
        attachHosts()
        let len = textView.textStorage.length
        textView.selectedRange = NSRange(location: min(selection.location, len), length: min(selection.length, len - min(selection.location, len)))
        relayout()
        markEdited()
    }

    func attachHosts() {
        let s = textView.textStorage
        s.enumerateAttribute(.attachment, in: NSRange(location: 0, length: s.length)) { v, _, _ in
            (v as? BlockAttachment)?.host = self
        }
    }

    // MARK: Live block views (tables, columns, dividers, images, table of contents)

    /// Each atomic block's live view, placed over the space TextKit reserves for its attachment.
    private var blockViews: [ObjectIdentifier: UIView] = [:]

    func blockView(for id: ObjectIdentifier) -> UIView? { blockViews[id] }
    func tableView(for attachment: BlockAttachment) -> TableBlockView? { blockViews[ObjectIdentifier(attachment)] as? TableBlockView }

    /// The live view of the atomic block whose attachment character is at `location`.
    func blockView(at location: Int) -> UIView? {
        let s = textView.textStorage
        guard location < s.length, let att = s.attribute(.attachment, at: location, effectiveRange: nil) as? BlockAttachment else { return nil }
        return blockViews[ObjectIdentifier(att)]
    }

    /// Every live block view by its attachment's location in the storage.
    func blockViewsByLocation() -> [(Int, UIView)] {
        let s = textView.textStorage
        var out: [(Int, UIView)] = []
        s.enumerateAttribute(.attachment, in: NSRange(location: 0, length: s.length)) { v, r, _ in
            if let att = v as? BlockAttachment, let view = blockViews[ObjectIdentifier(att)] { out.append((r.location, view)) }
        }
        return out
    }

    func layoutBlockViews() {
        guard let tlm = textView.textLayoutManager, let tcm = tlm.textContentManager else { return }
        let s = textView.textStorage
        var seen = Set<ObjectIdentifier>()
        s.enumerateAttribute(.attachment, in: NSRange(location: 0, length: s.length)) { v, r, _ in
            guard let att = v as? BlockAttachment,
                  let loc = tcm.location(tcm.documentRange.location, offsetBy: r.location),
                  let end = tcm.location(loc, offsetBy: r.length),
                  let range = NSTextRange(location: loc, end: end) else { return }
            if att.host == nil { att.host = self }
            let id = ObjectIdentifier(att)
            seen.insert(id)
            let view: UIView
            if let existing = blockViews[id] {
                view = existing
            } else {
                view = BlockViews.make(att)
                textView.addSubview(view)
                blockViews[id] = view
            }
            if hiddenStarts.contains(paragraphRange(at: r.location).location) {
                view.isHidden = true
                return
            }
            // From the document start: fragments before an attachment that were never laid out have
            // estimated heights, and the block view would sit at the estimate.
            if let upTo = NSTextRange(location: tcm.documentRange.location, end: end) {
                tlm.ensureLayout(for: upTo)
            } else {
                tlm.ensureLayout(for: range)
            }
            guard let frag = tlm.textLayoutFragment(for: loc) else { view.isHidden = true; return }
            var frame = frag.frameForTextAttachment(at: loc)
            frame.origin.x += frag.layoutFragmentFrame.minX + textView.textContainerInset.left
            frame.origin.y += frag.layoutFragmentFrame.minY + textView.textContainerInset.top
            view.isHidden = frame.isEmpty
            if view.frame != frame { view.frame = frame }
            // A table's rows move when its page view gaps change, which may keep its frame. Only then: laying every table
            // out again on every key cost a 60-page document about 12 ms of main thread per key.
            if let table = view as? TableBlockView, table.laidOutGaps != att.tableGaps { table.setNeedsLayout() }
        }
        for (id, view) in blockViews where !seen.contains(id) {
            view.removeFromSuperview()
            blockViews[id] = nil
        }
    }

    func relayout() {
        hiddenStarts = collapsedChildren()
        guard let tlm = textView.textLayoutManager else { return }
        tlm.invalidateLayout(for: tlm.documentRange)
        textView.setNeedsLayout()
        textView.layoutIfNeeded()
        layoutBlockViews()
        pageView?.setNeedsPaginate()
    }

    // MARK: BlockAttachmentHost

    var headings: [(id: String, level: Int, text: String)] { currentDocument().headings }

    var pageBodyHeight: CGFloat? { pageView.map { CGFloat($0.geometry.setup.bodyRect.height) } }

    var showsPages: Bool { pageView != nil }

    var defaultFontFamily: String? { baseDocument.defaultFamily(in: TextFonts.families) }

    func attachmentChanged(_ attachment: BlockAttachment) {
        markEdited()
        finder.documentChanged()
        liveCount.setNeedsUpdate()
    }

    func attachmentResized(_ attachment: BlockAttachment) {
        // Only the attachment's paragraph needs new layout; the others keep theirs.
        let s = textView.textStorage
        var found: NSRange?
        s.enumerateAttribute(.attachment, in: NSRange(location: 0, length: s.length)) { v, r, stop in
            if (v as AnyObject) === attachment { found = r; stop.pointee = true }
        }
        guard let r = found, let tlm = textView.textLayoutManager, let tcm = tlm.textContentManager,
              let start = tcm.location(tcm.documentRange.location, offsetBy: r.location),
              let end = tcm.location(start, offsetBy: r.length),
              let range = NSTextRange(location: start, end: end) else { return relayout() }
        tlm.invalidateLayout(for: range)
        textView.setNeedsLayout()
        textView.layoutIfNeeded()
        layoutBlockViews()
        pageView?.setNeedsPaginate()
    }

    func jumpToBlock(_ id: String) {
        let s = textView.textStorage
        var target: Int?
        s.enumerateAttribute(.nibBlockID, in: NSRange(location: 0, length: s.length)) { v, r, stop in
            if v as? String == id { target = r.location; stop.pointee = true }
        }
        guard let target else { return }
        textView.selectedRange = NSRange(location: target, length: 0)
        textView.scrollRangeToVisible(NSRange(location: target, length: 1))
    }

    // MARK: UITextViewDelegate

    /// When the keyboard came up, UIKit scrolled a document that fits entirely above
    /// it so the empty title sat under the tool row (title at y 129 instead of 215). Text that
    /// fits in the visible part never scrolls away from the top.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView === textView, scrollView.isTracking { openPlaceCentre = nil }
        if scrollView === pageScroller {
            // The page moved sideways: what is placed over it in the view follows.
            if pointerSlash != nil { placePointerSlash() }
            if bandEditor != nil { placeBandEditor() }
            return
        }
        if scrollView === textView { pageVScroller.textScrolled() }
        if scrollView === textView, pointerSlash != nil { placePointerSlash() }
        if scrollView === textView, bandEditor != nil { placeBandEditor() }
        guard scrollView === textView, !scrollView.isDragging, !scrollView.isDecelerating, slashMenu == nil,
              scrollView.contentOffset.y > 0 else { return }
        let visible = min(textView.bounds.height, (keyboardTop - textHost.frame.minY) / pageScale)
        // The 200 pt of room under the last line is not content.
        if textView.contentSize.height - textView.textContainerInset.bottom <= visible { scrollView.contentOffset.y = 0 }
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard canEdit else { return false }
        // UIKit's own Undo and Redo of its typing steps replay here: they go in as they were made, never as a
        // suggestion, a Markdown-style conversion or a Return of the app's (an Undo in Suggesting of typing done in
        // Editing struck and re-inserted it).
        if let m = textView.undoManager, m.isUndoing || m.isRedoing { return true }
        // The Mac's own replacements (autocorrection and the like) stay out of code, and out of struck text when
        // suggesting (DocumentAutocorrect).
        if textView === self.textView, !DocumentAutocorrect.takes(self, range: range, text: text) { return false }
        // Typing into the empty last paragraph uses its own block, not whatever was typed before.
        if range.length == 0, isTrailingEmpty(range.location) { textView.typingAttributes = trailingAttributes }
        // Typing attributes UIKit put back without Nib's keys: from the text again, so what is saved is what is drawn.
        if textView === self.textView, range.length == 0 { restoreNibTypingKeys() }
        // A new document's default font, for text typed into an empty paragraph (TextDocFont.swift).
        if !text.isEmpty, text != "\n" { applyDefaultFontTyping(at: range.location) }
        applyPhonePendingTyping(range: range, text: text)
        // A conversion a keystroke left pending that never ran (its character did not go in) is dropped.
        pendingMarkdown = nil
        // `# `, `- `, three backticks and the rest (TextMarkdownTyping.swift).
        if markdownBlockTyping(range: range, text: text) { return false }
        // `**x**`, `[`, a marker over a selection (TextMarkdownInline.swift).
        if markdownInlineTyping(range: range, text: text) { return false }
        let attrs = blockAttributes(at: range.location)
        let type = TextBlockType(rawValue: attrs[.nibBlockType] as? String ?? "paragraph")
        let pr = paragraphRange(at: range.location)
        let ns = textView.textStorage.string as NSString
        var content = pr
        if content.length > 0, ns.character(at: NSMaxRange(content) - 1) == 10 { content.length -= 1 }
        if text == "\n", editingMode == .suggesting, range.length > 0 {
            // Suggesting: Return over a selection strikes it, then breaks the paragraph after the struck text (the
            // break itself is not a suggestion).
            // The break goes after the struck text, but before a selected trailing break or block (as typing does).
            var end = NSMaxRange(range)
            while end > range.location, [10, 0xFFFC].contains(ns.character(at: end - 1)) { end -= 1 }
            let after = end - ownInsertedLength(in: NSRange(location: range.location, length: end - range.location))
            guard suggestChange(range, "") else { return false }
            let at = min(after, textView.textStorage.length)
            textView.selectedRange = NSRange(location: at, length: 0)
            // The text changed under UIKit's range: never hand true back for it. A plain break (a code block) goes in
            // through insertText, which asks again for the empty range.
            if self.textView(textView, shouldChangeTextIn: NSRange(location: at, length: 0), replacementText: "\n") {
                textView.insertText("\n")
            }
            return false
        }
        if text == "\n" {
            // Return in an empty list item leaves the list; in a list item it continues it; after a
            // heading or the title the next block is a paragraph.
            if type.isListItem && content.length == 0 {
                // A nested item moves out one level first.
                if outdentEmptyNestedItem(attrs: attrs) { return false }
                setBlockType(.paragraph)
                return false
            }
            // A quote goes on as lists do; Return in an empty quote ends it.
            if type == .quote && content.length == 0 {
                setBlockType(.paragraph)
                return false
            }
            let indentHere = attrs[.nibIndent] as? Int ?? 0
            // Return on a toggle starts its first child (an indented paragraph).
            let toggleChild = type == .toggle && !(attrs[.nibCollapsed] as? Bool ?? false)
            let nextType: TextBlockType = toggleChild ? .paragraph : type.isListItem || type == .quote ? type : (type == .code ? .code : .paragraph)
            if type == .code {
                // The break is plain text: no suggestion or comment mark from the typing attributes.
                clearReviewTyping()
                return true
            }
            var next = TextBlock(type: nextType, indent: toggleChild ? indentHere + 1 : type.isListItem || type == .paragraph ? indentHere : 0)
            if nextType == .check { next.checked = false }
            // A new paragraph of the same kind keeps the paragraph's formatting.
            if nextType == type { next.paragraphFormat = Self.paragraphFormat(attrs) }
            let a = TextStyles.attributes(for: next)
            // A font or size picked for the caret in this paragraph (`typingFontPickedIn`) goes on into the new one, a
            // pick of System included, as typing goes on in a picked font, not back to the default.
            var typingNext = a
            let pickedHere = typingFontPickedIn == paragraphRange(at: range.location).location
            if pickedHere, nextType != .code {
                let family = (textView.typingAttributes[.nibFontFamily] as? String).flatMap { TextFonts.families.contains($0) ? $0 : nil }
                let size = (textView.typingAttributes[.nibFontSize] as? Double).flatMap { TextFonts.sizeRange.contains($0) ? CGFloat($0) : nil }
                typingNext[.font] = TextStyles.runFont(block: TextStyles.font(for: nextType), bold: false, italic: false, family: family, size: size)
                typingNext[.nibFontFamily] = family
                typingNext[.nibFontSize] = size.map(Double.init)
            }
            // Return is an undo step of its own: the text is edited here, not by UIKit, so UIKit's typing step must
            // not run on over it.
            // The undo steps before it stay: its exact step goes on top (`keepingUndo`).
            keepingUndo {
                let undoSpan = NSUnionRange(paragraphRange(at: range.location), paragraphRange(at: NSMaxRange(range)))
                let undoBefore = beginExactUndo(undoSpan)
                var breakAttributes = textView.typingAttributes
                for key in Self.reviewKeys { breakAttributes[key] = nil }
                textView.textStorage.replaceCharacters(in: range, with: NSAttributedString(string: "\n", attributes: breakAttributes))
                let loc = range.location + 1
                if loc < textView.textStorage.length {
                    let newPara = paragraphRange(at: loc)
                    if newPara.length > 0 {
                        // The moved text keeps its comments and suggestion marks (the rest of its attributes take the new
                        // block's, as before).
                        let marks = reviewMarkRuns(in: newPara)
                        textView.textStorage.setAttributes(a, range: newPara)
                        restoreReviewMarkRuns(marks)
                    }
                } else {
                    trailingAttributes = typingNext
                }
                textView.selectedRange = NSRange(location: loc, length: 0)
                textView.typingAttributes = typingNext
                if pickedHere { typingFontPickedIn = paragraphRange(at: loc).location }
                relayout()
                markEdited()
                endExactUndo(undoBefore, newLength: undoSpan.length - range.length + 1, name: "Typing")
            }
            return false
        }
        if text.isEmpty, range.length == 1, range.location == content.location - 1 || (content.length == 0 && range.location == pr.location - 1) {
            // Backspace at the start of a list item or heading turns it back into a paragraph first.
            let here = paragraphRange(at: range.location + 1)
            let hereType = blockType(at: here.location)
            if hereType != .paragraph && !(hereType == .title && here.location == 0) && !hereType.isAtomic
                && here.location == range.location + 1 {
                textView.selectedRange = NSRange(location: here.location, length: 0)
                setBlockType(.paragraph)
                return false
            }
        }
        if text == "\t", type.isListItem || type == .paragraph {
            indent(by: 1)
            return false
        }
        applyCommentTyping(replacing: range)
        // Typed text never continues a suggestion by its attributes (Suggesting marks its own insertions below).
        textView.typingAttributes[.nibSuggestInsert] = nil
        textView.typingAttributes[.nibSuggestDelete] = nil
        // Suggesting: the change is made as a suggestion (TextDocSuggestions.swift).
        if suggestChange(range, text) {
            runPendingMarkdown()
            return false
        }
        return true
    }

    func textViewDidChange(_ textView: UITextView) {
        debugNote("change loading=\(loading)")
        openPlaceCentre = nil
        guard !loading, !isApplyingPageView else { return }
        // UIKit's undo moved the text under the paired closers' offsets.
        if activeUndo.isUndoing || activeUndo.isRedoing { markdownClosers.removeAll() }
        // The Markdown conversion the character just typed completes (it edits and lays out on its own).
        runPendingMarkdown()
        let count = paragraphCount
        if count != lastParagraphCount {
            lastParagraphCount = count
            relayout()
        }
        let hidden = collapsedChildren()
        if hidden != hiddenStarts { relayout() }
        let sel = textView.selectedRange
        if sel.length == 0, isTrailingEmpty(sel.location), textView.typingAttributes[.nibBlockType] != nil {
            trailingAttributes = textView.typingAttributes
        }
        layoutBlockViews()
        checkSlash()
        updateHint()
        markEdited()
        docSidebar.setNeedsReload()
        pageView?.setNeedsPaginate()
        if isCommentsShown, !comments.isEmpty, !commentReloadPending {
            commentReloadPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.commentReloadPending = false
                self?.reloadCommentPanels()
            }
        }
        finder.documentChanged()
        liveCount.setNeedsUpdate()
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        // The document's text took the caret: the format controls act on it, not on a table cell any more.
        focusedTable = nil
        focusedCell = nil
        updateFormatEnabled()
    }
    func textViewDidEndEditing(_ textView: UITextView) { updateFormatEnabled() }

    /// `Aa` is dimmed unless the caret is in a body
    /// block (not the title) while editing.
    func updateFormatEnabled() {
        guard let formatButton else { return }
        let loc = textView.selectedRange.location
        let on = formatCell != nil || textView.isFirstResponder && canEdit && (textView.textStorage.length == 0 || !isDocumentTitle(min(loc, max(0, textView.textStorage.length - 1))) || isTrailingEmpty(loc))
        if formatButton.isEnabled != on { formatButton.isEnabled = on }
        updateFormatBar()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        // After the typing attributes below are settled, so the bar shows what typing will use.
        defer { updateFormatBar() }
        // After the typing attributes below: a document's default font in an empty paragraph, so the bar shows it.
        defer { if textView === self.textView, textView.selectedRange.length == 0 { applyDefaultFontTyping(at: textView.selectedRange.location) } }
        defer { pageScrollerFollowsCaret() }
        defer { commentSelectionChanged() }
        #if DEBUG
        defer { pageFitProbe() }
        #endif
        if pointerSlash != nil { updatePointerSlash() }
        // iPhone: the caret's line whole above the keyboard and the row over it (`UIScrollView.scrollDownToShow`), once
        // the edit is laid out. The page view places its text itself (`pageScrollerFollowsCaret`).
        if PhoneLayout.isOn, textView === self.textView, textView.isFirstResponder, pageView == nil {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.textView.isFirstResponder, self.textView.markedTextRange == nil,
                      let end = self.textView.selectedTextRange?.end else { return }
                self.textView.scrollDownToShow(self.textView.caretRect(for: end).insetBy(dx: 0, dy: -4))
            }
        }
        forgetClosers()
        if let p = phonePendingTyping, textView.selectedRange != NSRange(location: p.location, length: 0) { phonePendingTyping = nil }
        updateFormatEnabled()
        liveCount.setNeedsUpdate()
        guard textView.selectedRange.length == 0, textView.textStorage.length > 0 else { return }
        if isTrailingEmpty(textView.selectedRange.location) {
            textView.typingAttributes = trailingAttributes
            return
        }
        let attrs = blockAttributes(at: textView.selectedRange.location)
        if attrs[.nibBlockType] != nil, textView.typingAttributes[.nibBlockType] as? String != attrs[.nibBlockType] as? String {
            let block = TextStyles.document(from: textView.textStorage.attributedSubstring(from: paragraphRange(at: textView.selectedRange.location)),
                                            base: TextDocument(blocks: [])).blocks.first
            if let block, !block.type.isAtomic {
                var typing = TextStyles.attributes(for: block)
                // Typing goes on in the family and size of the character before the caret (only text that has them).
                let loc = textView.selectedRange.location, pr = paragraphRange(at: loc), s = textView.textStorage
                if loc > pr.location, loc <= s.length {
                    let prev = s.attributes(at: loc - 1, effectiveRange: nil)
                    if prev[.nibFontFamily] != nil || prev[.nibFontSize] != nil {
                        for key in [NSAttributedString.Key.font, .nibFontFamily, .nibFontSize] { typing[key] = prev[key] ?? typing[key] }
                    }
                }
                textView.typingAttributes = typing
            }
        } else if let id = attrs[.nibBlockID] as? String, textView.typingAttributes[.nibBlockID] as? String != id,
                  !TextBlockType(rawValue: attrs[.nibBlockType] as? String ?? "paragraph").isAtomic {
            // Same type, another block (the caret at a paragraph's start takes the previous newline's attributes): the
            // paragraph's own keys, so typed text does not carry the previous block's format, indent or id. Character
            // attributes stay as UIKit picked them.
            var typing = textView.typingAttributes
            for key in [NSAttributedString.Key.nibBlockID, .nibIndent, .nibChecked, .nibCollapsed, .nibBlockExtra,
                        .nibParagraphFormat, .paragraphStyle] {
                typing[key] = attrs[key]
            }
            textView.typingAttributes = typing
        }
    }

    /// Typing attributes UIKit has put back on its own (seen after a tap on the iPhone): the face and character
    /// attributes of the character before the caret, without Nib's keys. Text typed with them would show the family
    /// but save none, and the Format sheet read System. The paragraph's block keys go back in, and the family and size
    /// of the character before the caret when the face is its own; bold, underline, colour and the rest stay as UIKit
    /// set them. The empty last paragraph takes its own attributes.
    func restoreNibTypingKeys() {
        let s = textView.textStorage, loc = textView.selectedRange.location
        guard textView.selectedRange.length == 0, s.length > 0, textView.typingAttributes[.nibBlockType] == nil else { return }
        if isTrailingEmpty(loc) {
            textView.typingAttributes = trailingAttributes
            return
        }
        let attrs = blockAttributes(at: loc)
        guard attrs[.nibBlockType] != nil else { return }
        var typing = textView.typingAttributes
        for key in [NSAttributedString.Key.nibBlockType, .nibBlockID, .nibIndent, .nibChecked, .nibCollapsed, .nibBlockExtra,
                    .nibParagraphFormat, .paragraphStyle] {
            typing[key] = attrs[key]
        }
        if loc > paragraphRange(at: loc).location, loc <= s.length {
            let prev = s.attributes(at: loc - 1, effectiveRange: nil)
            if let face = typing[.font] as? UIFont, face == prev[.font] as? UIFont {
                typing[.nibFontFamily] = prev[.nibFontFamily]
                typing[.nibFontSize] = prev[.nibFontSize]
            }
        }
        textView.typingAttributes = typing
    }

    func changeIndent(by delta: Int) {
        let s = textView.textStorage
        for pr in selectedParagraphs where pr.length > 0 {
            let attrs = s.attributes(at: pr.location, effectiveRange: nil)
            let type = TextBlockType(rawValue: attrs[.nibBlockType] as? String ?? "paragraph")
            // Lists nest; a paragraph indents too, which is how it goes inside a toggle.
            guard type.isListItem || type == .paragraph else { continue }
            let indent = max(0, min(6, (attrs[.nibIndent] as? Int ?? 0) + delta))
            s.addAttribute(.nibIndent, value: indent, range: pr)
            s.addAttribute(.paragraphStyle, value: TextStyles.paragraph(for: type, indent: indent, format: Self.paragraphFormat(attrs)),
                           range: pr)
        }
        // Typing at the caret goes on at the new level; the empty last paragraph (no characters) keeps its block in
        // `trailingAttributes`, so it indents there.
        let sel = textView.selectedRange
        if sel.length == 0 {
            if isTrailingEmpty(sel.location) {
                let type = TextBlockType(rawValue: trailingAttributes[.nibBlockType] as? String ?? "paragraph")
                if type.isListItem || type == .paragraph {
                    let indent = max(0, min(6, (trailingAttributes[.nibIndent] as? Int ?? 0) + delta))
                    var a = trailingAttributes
                    a[.nibIndent] = indent == 0 ? nil : indent
                    a[.paragraphStyle] = TextStyles.paragraph(for: type, indent: indent, format: Self.paragraphFormat(a))
                    // Its own undo step (an attribute undo needs characters).
                    setTrailingBlock(a, name: "Indent")
                }
            } else if sel.location < s.length {
                let a = s.attributes(at: paragraphRange(at: sel.location).location, effectiveRange: nil)
                var typing = textView.typingAttributes
                typing[.nibIndent] = a[.nibIndent]
                typing[.paragraphStyle] = a[.paragraphStyle]
                textView.typingAttributes = typing
            }
        }
        relayout()
        markEdited()
    }

    // MARK: Page view (TextPageView.swift)

    /// The blocks TextKit shows (not those under a collapsed toggle, nor the empty paragraph after a final newline,
    /// which has no layout fragment) and their paragraphs, in order: what the page view paginates.
    func visibleBlocks() -> (document: TextDocument, paragraphs: [NSRange]) {
        var doc = currentDocument()
        let ns = textView.textStorage.string as NSString
        var blocks: [TextBlock] = []
        var paragraphs: [NSRange] = []
        var loc = 0
        var i = 0
        while loc < ns.length, i < doc.blocks.count {
            let pr = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            if !hiddenStarts.contains(pr.location) {
                blocks.append(doc.blocks[i])
                paragraphs.append(pr)
            }
            loc = NSMaxRange(pr)
            i += 1
        }
        doc.blocks = blocks
        return (doc, paragraphs)
    }

    /// New pushes are in: the block views follow their paragraphs and the scroll room follows the last sheet.
    private func pageViewApplied() {
        layoutBlockViews()
        if let c = openPlaceCentre {
            if Date() < c.until { FindAtOpen.place(c.range, in: textView) } else { openPlaceCentre = nil }
        }
        // A pushed paragraph moved the end of the document, where the hint sits.
        updateHint()
        updateKeyboardInset()
        placeBandEditor()
        #if DEBUG
        pageViewDebugApplied()
        #endif
    }

    // MARK: Toggle children (NSTextContentManagerDelegate)

    /// Start offsets of paragraphs inside a collapsed toggle: the blocks after it that are indented
    /// deeper, up to the next block at the toggle's level or shallower.
    private func collapsedChildren() -> Set<Int> {
        let s = textView.textStorage
        let ns = s.string as NSString
        var out = Set<Int>()
        var collapsed: [Int] = []   // indents of the open collapsed toggles
        var loc = 0
        while loc < ns.length {
            let pr = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            let attrs = s.attributes(at: pr.location, effectiveRange: nil)
            let indent = attrs[.nibIndent] as? Int ?? 0
            while let last = collapsed.last, last >= indent { collapsed.removeLast() }
            if !collapsed.isEmpty { out.insert(pr.location) }
            if attrs[.nibBlockType] as? String == TextBlockType.toggle.rawValue, attrs[.nibCollapsed] as? Bool == true {
                collapsed.append(indent)
            }
            loc = NSMaxRange(pr)
        }
        return out
    }

    /// Pageless: each paragraph at the text size (TextDocTextSize.swift); the storage's own at scale 1.
    nonisolated func textContentStorage(_ textContentStorage: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        let storage = UncheckedRef(textContentStorage)
        return MainActor.assumeIsolated { () -> UncheckedRef<NSTextParagraph?> in
            guard let text = storage.value.textStorage else { return UncheckedRef(nil) }
            return UncheckedRef(displayParagraph(text, range: range))
        }.value
    }

    nonisolated func textContentManager(_ textContentManager: NSTextContentManager, shouldEnumerate textElement: NSTextElement,
                                        options: NSTextContentManager.EnumerationOptions) -> Bool {
        let ref = UncheckedRef(textElement), manager = UncheckedRef(textContentManager)
        return MainActor.assumeIsolated {
            guard !hiddenStarts.isEmpty, let start = ref.value.elementRange?.location else { return true }
            let tcm = manager.value
            let offset = tcm.offset(from: tcm.documentRange.location, to: start)
            return !hiddenStarts.contains(offset)
        }
    }

    // MARK: NSTextLayoutManagerDelegate

    func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation,
                           in textElement: NSTextElement) -> NSTextLayoutFragment {
        #if DEBUG
        PerfCounters.fragments += 1
        #endif
        let fragment = BlockLayoutFragment(textElement: textElement, range: textElement.elementRange)
        guard let p = textElement as? NSTextParagraph, let tcm = textLayoutManager.textContentManager else { return fragment }
        let a = p.attributedString
        let attrs = a.length > 0 ? a.attributes(at: 0, effectiveRange: nil) : [:]
        let type = TextBlockType(rawValue: attrs[.nibBlockType] as? String ?? "paragraph")
        fragment.type = type
        fragment.indent = attrs[.nibIndent] as? Int ?? 0
        fragment.checked = attrs[.nibChecked] as? Bool ?? false
        fragment.collapsed = attrs[.nibCollapsed] as? Bool ?? false
        fragment.pushedBy = attrs[.nibPagePush] as? CGFloat ?? 0
        fragment.conflict = attrs[.nibConflict] != nil
        fragment.reviewMarks = reviewMarks(in: a)
        fragment.markerScale = textScale
        let offset = tcm.offset(from: tcm.documentRange.location, to: textElement.elementRange?.location ?? tcm.documentRange.location)
        if type == .number { fragment.number = number(at: offset) }
        let empty = a.string.trimmingCharacters(in: .newlines).isEmpty
        if empty && type == .title && offset == 0 {
            fragment.placeholder = "Untitled"
            fragment.placeholderFont = TextStyles.font(for: .title).withSize(TextStyles.font(for: .title).pointSize * textScale)
        } else if empty && type == .paragraph && isSecondAndDocEmpty(offset) {
            // The empty document's hint.
            fragment.placeholder = "Write, type \u{201C}/\u{201D} for quick tools"
            fragment.placeholderFont = .systemFont(ofSize: 17 * textScale)
        }
        return fragment
    }

    private func number(at offset: Int) -> Int {
        let s = textView.textStorage
        let ns = s.string as NSString
        var n = 1
        var loc = offset
        let indent = offset < s.length ? (s.attribute(.nibIndent, at: offset, effectiveRange: nil) as? Int ?? 0) : 0
        while loc > 0 {
            let prev = ns.paragraphRange(for: NSRange(location: loc - 1, length: 0))
            guard prev.length > 0 else { break }
            let a = s.attributes(at: prev.location, effectiveRange: nil)
            let t = a[.nibBlockType] as? String
            let i = a[.nibIndent] as? Int ?? 0
            if i > indent { loc = prev.location; continue }
            guard t == "number", i == indent else { break }
            n += 1
            loc = prev.location
        }
        return n
    }

    /// The hint sits at the caret of the empty document, in the text view's points: when the column moves (the window
    /// or a column beside it changed width) it moves with it: by the inset's change at once, then to the caret once
    /// TextKit has laid the text out at the new inset.
    /// Without it, a new document on the Mac kept the hint, and the sheet, where a wider window had
    /// put them, beside the title.
    private func hintFollowsInsets(from old: UIEdgeInsets, to new: UIEdgeInsets) {
        guard !hintLabel.isHidden, hintLabel.superview != nil else { return }
        hintLabel.frame.origin.x += new.left - old.left
        hintLabel.frame.origin.y += new.top - old.top
        DispatchQueue.main.async { [weak self] in self?.updateHint() }
    }

    func updateHint() {
        let ns = textView.textStorage.string as NSString
        let first = ns.paragraphRange(for: NSRange(location: 0, length: 0))
        // Only the empty title and one empty paragraph after it.
        let show = ns.length > 0 && NSMaxRange(first) == ns.length && ns.substring(with: first).trimmingCharacters(in: .newlines).isEmpty
        if hintLabel.superview == nil {
            hintLabel.text = "Write, type \u{201C}/\u{201D} for quick tools"
            // 16 pt.
            hintLabel.font = .systemFont(ofSize: 16)
            hintLabel.textColor = .tertiaryLabel
            hintLabel.isUserInteractionEnabled = false
            textView.addSubview(hintLabel)
        }
        hintLabel.isHidden = !show
        guard show else { return }
        textView.layoutIfNeeded()
        let caret = textView.caretRect(for: textView.endOfDocument)
        hintLabel.sizeToFit()
        hintLabel.frame.origin = CGPoint(x: caret.minX + 1, y: caret.midY - hintLabel.bounds.height / 2)
    }

    private func isSecondAndDocEmpty(_ offset: Int) -> Bool {
        let ns = textView.textStorage.string as NSString
        let first = ns.paragraphRange(for: NSRange(location: 0, length: 0))
        return offset == NSMaxRange(first) && NSMaxRange(first) >= ns.length - 1
    }

    // MARK: Check box and toggle taps

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { markerParagraph(at: g.location(in: textView)) != nil }

    private func markerParagraph(at point: CGPoint) -> NSRange? {
        guard canEdit, let tlm = textView.textLayoutManager, let tcm = tlm.textContentManager else { return nil }
        let p = CGPoint(x: point.x - textView.textContainerInset.left, y: point.y - textView.textContainerInset.top)
        guard let frag = tlm.textLayoutFragment(for: p) as? BlockLayoutFragment,
              frag.type == .check || frag.type == .toggle else { return nil }
        let indent = TextStyles.listIndent * frag.markerScale
        let markerStart = frag.layoutFragmentFrame.minX + frag.textStartX - indent
        guard p.x >= markerStart - 6, p.x <= markerStart + indent + 2 else { return nil }
        let loc = tcm.offset(from: tcm.documentRange.location, to: frag.rangeInElement.location)
        return paragraphRange(at: loc)
    }

    @objc private func markerTap(_ g: UITapGestureRecognizer) {
        guard let pr = markerParagraph(at: g.location(in: textView)), pr.length > 0 else { return }
        let s = textView.textStorage
        let attrs = s.attributes(at: pr.location, effectiveRange: nil)
        let type = TextBlockType(rawValue: attrs[.nibBlockType] as? String ?? "")
        let sel = textView.selectedRange
        if type == .check {
            setChecked(!(attrs[.nibChecked] as? Bool ?? false), paragraph: pr)
        } else {
            s.addAttribute(.nibCollapsed, value: !(attrs[.nibCollapsed] as? Bool ?? false), range: pr)
        }
        textView.selectedRange = sel
        relayout()
        markEdited()
    }

    /// Ticks or unticks the check item at `pr`, keeping its runs' own faces.
    func setChecked(_ on: Bool, paragraph pr: NSRange) {
        let s = textView.textStorage
        let attrs = s.attributes(at: pr.location, effectiveRange: nil)
        var block = TextBlock(id: attrs[.nibBlockID] as? String ?? UUID().uuidString, type: .check,
                              indent: attrs[.nibIndent] as? Int ?? 0, checked: on, paragraphFormat: Self.paragraphFormat(attrs))
        block.extra = (attrs[.nibBlockExtra] as? JSONBox)?.value ?? [:]
        // Runs with their own family or size keep their face; the block's attributes reset `.font` elsewhere.
        var runFonts: [(NSRange, Any)] = []
        s.enumerateAttributes(in: pr) { a, r, _ in
            if a[.nibFontFamily] != nil || a[.nibFontSize] != nil, let f = a[.font] { runFonts.append((r, f)) }
        }
        s.addAttributes(TextStyles.attributes(for: block), range: pr)
        for (r, f) in runFonts { s.addAttribute(.font, value: f, range: r) }
        if !on {
            s.removeAttribute(.strikethroughStyle, range: pr)
            s.addAttribute(.foregroundColor, value: TextStyles.textColor, range: pr)
        }
    }

    // MARK: Mac menu bar (MacMenu): Format

    /// The tab menu: the document's kind (TextDocKind.swift), Save as Markdown Note (TextDocExchange.swift).
    override func extraTabMenuItems() -> [UIMenuElement] { kindMenuItems + saveAsMarkdownMenuItems }

    override func canRunDocumentCommand(_ command: MacMenuBar.Command) -> Bool {
        if command == .toggleSidebar || command == .showComments { return true }
        if Self.pageZoomCommands.contains(command) { return pageView != nil }
        if command == .addComment { return canAddComment }
        if [.modeEditing, .modeSuggesting, .modeViewing].contains(command) { return isWritable }
        if command == .versionHistory { return package != nil }
        if [.exportPDF, .exportWord, .exportMarkdown].contains(command) { return true }
        if command == .exportPDFWithSuggestions { return hasSuggestionMarks }
        if command == .insertPicture { return canEditDirectly && formatCell == nil }
        if command == .pageless { return canEdit && !PhoneLayout.isOn }
        if command == .acceptAllSuggestions || command == .rejectAllSuggestions { return canEdit && hasSuggestionMarks }
        guard canEdit else { return false }
        if command == .link { return formatCell == nil && textView.isFirstResponder }
        if formatCell != nil {
            // In a table cell: character formatting and alignment; paragraph styles, lists and indents are the document's.
            switch command {
            case .bold, .italic, .underline, .strikethrough, .highlight, .alignLeft, .alignCenter, .alignRight,
                 .biggerText, .smallerText, .addTableRow, .addTableColumn, .deleteTableRow, .deleteTableColumn: return true
            case .repeatTableHeader: return formatCell.map { $0.table.cellCount.rows > 1 } ?? false
            default: return false
            }
        }
        switch command {
        case .paragraph, .title, .subtitle, .heading1, .heading2, .heading3, .bulletList, .numberedList, .checkList, .toggleList, .codeBlock,
             .alignLeft, .alignCenter, .alignRight, .justify, .indent, .outdent, .biggerText, .smallerText, .insertTable:
            return true
        case .bold, .italic, .underline:
            // The text view's own Bold, Italic and Underline: on the selection or for what is typed next.
            return textView.isFirstResponder
        case .strikethrough, .inlineCode, .highlight:
            return textView.selectedRange.length > 0
        default:
            return false
        }
    }

    override func runDocumentCommand(_ command: MacMenuBar.Command) {
        if Self.pageZoomCommands.contains(command) { return runPageZoomCommand(command) }
        switch command {
        case .paragraph: setBlockType(.paragraph)
        case .title: setBlockType(.title)
        case .subtitle: setBlockType(.subtitle)
        case .heading1: setBlockType(.heading1)
        case .heading2: setBlockType(.heading2)
        case .heading3: setBlockType(.heading3)
        case .bulletList: setBlockType(.bullet)
        case .numberedList: setBlockType(.number)
        case .checkList: setBlockType(.check)
        case .toggleList: setBlockType(.toggle)
        case .codeBlock: setBlockType(.code)
        case .bold: if formatCell != nil { toggleTrait(.traitBold) } else { textView.toggleBoldface(nil) }
        case .italic: if formatCell != nil { toggleTrait(.traitItalic) } else { textView.toggleItalics(nil) }
        case .underline:
            if formatCell != nil { toggleInline(.underlineStyle, value: NSUnderlineStyle.single.rawValue) } else { textView.toggleUnderline(nil) }
        case .strikethrough: toggleInline(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue)
        case .inlineCode: codeKey()
        case .highlight: highlightKey()
        case .link: showLinkEditor()
        case .alignLeft: setAlignment(.left)
        case .alignCenter: setAlignment(.center)
        case .alignRight: setAlignment(.right)
        case .justify: setAlignment(.justified)
        case .indent: indent(by: 1)
        case .outdent: indent(by: -1)
        case .biggerText: stepFontSize(1)
        case .smallerText: stepFontSize(-1)
        case .insertTable: insertTable()
        case .insertPicture: insertPictureAction()
        case .addTableRow, .addTableColumn, .deleteTableRow, .deleteTableColumn:
            guard let (table, cell) = formatCell else { break }
            let r = cell.tag / 1000, c = cell.tag % 1000
            let edit: TableEdit = switch command {
            case .addTableRow: .addRow(after: r)
            case .addTableColumn: .addColumn(after: c)
            case .deleteTableRow: .deleteRow(r)
            default: .deleteColumn(c)
            }
            table.runTableEdit(edit, from: cell)
        case .repeatTableHeader: formatCell?.table.setRepeatHeader(!(formatCell?.table.repeatsHeader ?? true))
        case .toggleSidebar: toggleSidebar()
        case .addComment: addComment()
        case .showComments: toggleComments()
        case .versionHistory: showVersionHistory()
        case .exportPDF: saveExport(.pdf)
        case .exportPDFWithSuggestions: saveExport(.pdfWithSuggestions)
        case .exportWord: saveExport(.word)
        case .exportMarkdown: saveExport(.markdown)
        case .modeEditing: setEditingMode(.editing)
        case .modeSuggesting: setEditingMode(.suggesting)
        case .modeViewing: setEditingMode(.viewing)
        case .pageless: setPageless(pageFormat.pageless != true)
        case .acceptAllSuggestions: resolveSuggestions(nil, accept: true)
        case .rejectAllSuggestions: resolveSuggestions(nil, accept: false)
        default: break
        }
    }

    override func documentMenuIsChecked(_ command: MacMenuBar.Command) -> Bool {
        switch command {
        case .modeEditing: editingMode == .editing
        case .modeSuggesting: editingMode == .suggesting
        case .modeViewing: editingMode == .viewing
        case .pageless: pageFormat.pageless == true
        default: false
        }
    }

    override func documentMenuTitle(for command: MacMenuBar.Command) -> String? {
        switch command {
        case .toggleSidebar: isSidebarShown ? "Hide Sidebar" : "Show Sidebar"
        case .showComments: isCommentsShown ? "Hide Comments" : "Show Comments"
        case .repeatTableHeader: formatCell?.table.repeatsHeader == true ? "Don\u{2019}t Repeat Header Row" : "Repeat Header Row"
        default: nil
        }
    }

    // MARK: Keyboard

    override var keyCommands: [UIKeyCommand]? {
        var out: [UIKeyCommand] = pointerSlashKeyCommands
        let styles: [(String, TextBlockType, String)] = [("0", .paragraph, "Normal Text"), ("1", .heading1, "Heading 1"),
                                                         ("2", .heading2, "Heading 2"), ("3", .heading3, "Heading 3"),
                                                         ("4", .bullet, "Bullet List"), ("5", .number, "Numbered List"),
                                                         ("6", .check, "Check List"), ("7", .toggle, "Toggle List"),
                                                         ("8", .code, "Code Block")]
        for (key, _, title) in styles {
            let c = UIKeyCommand(title: title, action: #selector(styleKey(_:)), input: key, modifierFlags: [.command, .alternate])
            out.append(c)
        }
        out.append(UIKeyCommand(title: "Inline Code", action: #selector(codeKey), input: "e", modifierFlags: .command))
        out.append(UIKeyCommand(title: "Highlight", action: #selector(highlightKey), input: "h", modifierFlags: [.command, .shift]))
        out.append(UIKeyCommand(title: "Link", action: #selector(linkKey), input: "k", modifierFlags: .command))
        out.append(UIKeyCommand(title: "Insert Table", action: #selector(tableKey), input: "t", modifierFlags: [.command, .alternate]))
        // Option-Command-M adds a comment.
        out.append(UIKeyCommand(title: "Add Comment", action: #selector(addCommentKey), input: "m", modifierFlags: [.command, .alternate]))
        out += formatKeyCommands
        out += markdownKeyCommands
        out += findKeyCommands
        // Keys the menu bar binds too are listed once, under their menu (the iPad's menu bar).
        return MacMenu.listOnce(out) + MacTabRing.leaveTextKeys(after: out, in: self)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if let applies = markdownKeyApplies(action) { return applies }
        return super.canPerformAction(action, withSender: sender)
    }

    @objc func styleKey(_ c: UIKeyCommand) {
        let map: [String: TextBlockType] = ["0": .paragraph, "1": .heading1, "2": .heading2, "3": .heading3, "4": .bullet,
                                            "5": .number, "6": .check, "7": .toggle, "8": .code]
        if let t = c.input.flatMap({ map[$0] }) { setBlockType(t) }
    }
    @objc private func codeKey() { toggleInline(.nibInlineCode, value: true) }
    @objc private func highlightKey() { toggleInline(.backgroundColor, value: UIColor.systemYellow.withAlphaComponent(0.45)) }
    @objc private func tableKey() { insertTable() }
    @objc private func linkKey() { showLinkEditor() }
    @objc private func addCommentKey() { addComment() }

    /// The selection changed: typing at a caret follows the comment rule, the panel outlines the comment the caret is in
    /// and Add follows the selection.
    private func commentSelectionChanged() {
        let sel = textView.selectedRange
        if sel.length == 0 { applyCommentTyping(replacing: sel) }
        guard isCommentsShown else { return }
        let active = activeCommentID
        if active != lastActiveComment {
            lastActiveComment = active
            reloadCommentPanels()
        } else {
            commentsColumn?.updateAdd()
            commentsSheet?.panel.updateAdd()
        }
    }

    // MARK: Images

    // MARK: Panels

    private func showFormat() {
        // iPhone: the format sheet (Text and Paragraph tabs) instead of the 393 pt popover.
        if PhoneLayout.isOn { return showPhoneFormatSheet() }
        if PopoverToggle.closesInstead(from: formatButton) { return }
        let page = FormatStylesController(editor: self)
        page.modalPresentationStyle = .popover
        page.preferredContentSize = CGSize(width: 393, height: 295)
        page.popoverPresentationController?.sourceView = formatButton
        page.popoverPresentationController?.permittedArrowDirections = .up
        page.popoverPresentationController?.delegate = PopoverAdaptivity.shared
        page.popoverPresentationController?.passthroughViews = [textView]
        page.popoverPresentationController?.backgroundColor = EditorPalette.panel
        presentOnTop(page)
    }

    private func showMore() {
        if PopoverToggle.closesInstead(from: moreButton) { return }
        // A "More" title over one Settings group.
        let vc = UINavigationController(rootViewController: TextDocMoreController(editor: self))
        vc.modalPresentationStyle = .popover
        // 326 pt wide, the notebook panels' #1A1D1E.
        // A height of 234 drew 59 pt too tall (the navigation popover adds its bar to
        // this height).
        // Find and Replace and Word Count above Settings: two 50 pt rows and their section's spacing.
        vc.preferredContentSize = CGSize(width: 326, height: 178 + TextDocMoreController.toolsHeight + TextDocMoreController.textSizeHeight)
        vc.navigationBar.titleTextAttributes = [.font: UIFont.systemFont(ofSize: 15, weight: .semibold)]
        vc.popoverPresentationController?.backgroundColor = EditorPalette.panel
        vc.popoverPresentationController?.sourceView = moreButton
        vc.popoverPresentationController?.permittedArrowDirections = .up
        vc.popoverPresentationController?.delegate = PopoverAdaptivity.shared
        presentOnTop(vc)
    }

    // MARK: Slash menu

    func checkSlash() {
        // The slash menu inserts blocks and changes block types, which are not suggested: Editing only.
        guard editingMode == .editing else { return }
        if InputStyleMode.isPointerFirst { return checkPointerSlash() }
        let sel = textView.selectedRange
        guard sel.length == 0, sel.location > 0 else { return debugNote("slash: selection \(sel)") }
        let ns = textView.textStorage.string as NSString
        guard ns.character(at: sel.location - 1) == 47 /* / */ else { return debugNote("slash: no slash before \(sel.location)") }
        let before = sel.location - 1
        let pr = paragraphRange(at: before)
        let atStart = before == pr.location || (before > 0 && ns.character(at: before - 1) == 32)
        let type = blockType(at: before)
        guard atStart, !isDocumentTitle(before) else { return debugNote("slash: atStart=\(atStart) type=\(type.rawValue) pr=\(pr)") }
        slashLocation = before
        let menu = SlashMenuController { [weak self] item in self?.pickSlash(item) }
        menu.modalPresentationStyle = .popover
        // 280 pt wide, under the caret line with its arrow (placeSlashMenu).
        textView.layoutIfNeeded()
        textView.scrollRangeToVisible(textView.selectedRange)
        slashMenu = menu
        updateKeyboardInset()   // the room under the text for the caret line to scroll up
        menu.popoverPresentationController?.sourceView = textView
        placeSlashMenu(menu)
        let caret = menu.popoverPresentationController?.sourceRect ?? .zero
        menu.popoverPresentationController?.permittedArrowDirections = .up
        menu.popoverPresentationController?.delegate = PopoverAdaptivity.shared
        menu.popoverPresentationController?.passthroughViews = [textView]
        menu.popoverPresentationController?.backgroundColor = SlashMenuController.background
        // The menu starts 41 pt left of the caret (arrow near its left end, menu at
        // x 211 for a caret at 252); UIKit centres it, so its left margin holds it there.
        let caretX = textView.convert(caret, to: nil).minX
        menu.popoverPresentationController?.popoverLayoutMargins = UIEdgeInsets(top: 0, left: max(10, caretX - 41), bottom: 0, right: 10)
        presentOnTop(menu)
    }

    /// DEBUG: the last slash-menu decision, readable by UI tests as `textdoc.debug`'s label.
    func debugNote(_ text: String) {
        #if DEBUG
        if debugLabel.superview == nil {
            debugLabel.accessibilityIdentifier = "textdoc.debug"
            debugLabel.alpha = 0.02
            debugLabel.frame = CGRect(x: 0, y: 0, width: 4, height: 4)
            view.addSubview(debugLabel)
        }
        debugLabel.accessibilityLabel = text
        #endif
    }

    func pickSlash(_ item: SlashMenuController.Item) {
        // Pointer first: the "/" and the query typed after it go; the iPad's popover takes only the "/".
        var length = 1
        if pointerSlash != nil {
            if let loc = slashLocation, textView.selectedRange.location > loc { length = textView.selectedRange.location - loc }
            let trigger = slashLocation
            closePointerSlash()
            slashLocation = trigger
        } else {
            PopoverMotion.dismiss(self)
        }
        let trigger = slashLocation
        slashLocation = nil
        if let loc = trigger, loc + length <= textView.textStorage.length,
           (textView.textStorage.string as NSString).character(at: loc) == 47 {
            // Through UITextInput, so the keyboard's own copy of the text (predictions,
            // autocorrection) loses the "/" too; deleted in the storage behind its back, the keyboard
            // put it back with the next word.
            textView.unmarkText()
            let attrs = textView.typingAttributes
            if let start = textView.position(from: textView.beginningOfDocument, offset: loc),
               let end = textView.position(from: start, offset: length), let range = textView.textRange(from: start, to: end) {
                loading = true
                textView.replace(range, withText: "")
                loading = false
            } else {
                textView.textStorage.deleteCharacters(in: NSRange(location: loc, length: length))
            }
            textView.selectedRange = NSRange(location: loc, length: 0)
            textView.typingAttributes = attrs
        }
        switch item {
        case .block(let t):
            switch t {
            case .table: insertTable()
            case .divider: insertBlock(TextBlock(type: .divider))
            case .pageBreak: insertPageBreak()
            case .toc: insertBlock(TextBlock(type: .toc))
            case .columns: insertBlock(TextBlock(type: .columns, columns: [[], [], []]))
            default: setBlockType(t)
            }
        case .image: attachSources.pickPhotos()
        case .date:
            let s = Date().formatted(date: .long, time: .omitted)
            textView.insertText(s)
        case .inlineEquation:
            var a = textView.typingAttributes
            a[.nibInlineEquation] = true
            a[.font] = UIFont(name: "TimesNewRomanPS-ItalicMT", size: 18) ?? UIFont.italicSystemFont(ofSize: 18)
            let s = NSAttributedString(string: "x", attributes: a)
            let loc = textView.selectedRange.location
            textView.textStorage.insert(s, at: loc)
            textView.selectedRange = NSRange(location: loc, length: 1)
        }
        markEdited()
    }

    // MARK: Export

    /// PDF export draws the text without pending suggestions unless `withSuggestions`.
    func exportPDFFromMenu() { exportPDF() }

    private func exportPDF(withSuggestions: Bool = false) {
        guard let file = pdfFile(withSuggestions: withSuggestions) else { return }
        if EditorTestHooks.exportDirectory != nil { return }
        let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        share.popoverPresentationController?.sourceView = shareButton
        presentOnTop(share)
    }

    /// Share > Print and the Mac's File > Print: the PDF Export as PDF writes (pending suggestions left out) in the
    /// system print UI.
    func printDocument() {
        guard let file = pdfFile(withSuggestions: false) else { return }
        PrintSheet.present(file, jobName: file.deletingPathExtension().lastPathComponent, from: shareButton)
    }

    /// The PDF in a new temporary folder (UI tests: `-NibExportDirectory`); nil after showing why it failed.
    func pdfFile(withSuggestions: Bool) -> URL? {
        let doc = exportDocument(showingSuggestions: withSuggestions)
        let title = doc.title.isEmpty ? (host?.tabs.tab(tabID)?.title ?? "Text Doc") : doc.title
        let data = TextPDF.pdf(doc, assetRoot: url, title: title)
        let folder = EditorTestHooks.exportDirectory
            ?? FileManager.default.temporaryDirectory.appending(path: "textdoc-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "\(NameRules.sanitize(title)).pdf")
        do { try data.write(to: file, options: .atomic) } catch {
            showError("The PDF could not be written.")
            return nil
        }
        return file
    }
}

