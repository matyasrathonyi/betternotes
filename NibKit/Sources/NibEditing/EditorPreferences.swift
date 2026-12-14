import Foundation

/// Every value the Settings sheet stores. Per user and per device, kept as one
/// JSON value in UserDefaults; never inside a notebook. The editor and library read these and redraw
/// when `EditorPreferences.didChange` is posted.
///
/// Reading: `EditorPreferences.current` (cheap: a decoded copy cached in memory, refreshed on save).
/// Writing: `EditorPreferences.update { $0.pullToAddPage = false }` saves, refreshes `current` and posts
/// `didChange` on the main queue with the old and new values in `userInfo` (`oldKey`, `newKey`).
/// Decoding is lenient: a missing key or an unknown enum value keeps the default, so an older or newer
/// build never loses the rest of the settings.
public struct EditorPreferences: Codable, Sendable, Hashable {
    public static let currentVersion = 1
    public var version = Self.currentVersion

    // MARK: Document Editing

    /// `Automatic Screen Lock`. Off: the editor keeps the screen awake (`isIdleTimerDisabled`) while a
    /// notebook is open in the foreground.
    public var automaticScreenLock = true
    /// `Status Bar`. Off: the editor hides the iPadOS status bar.
    public var showsStatusBar = true
    /// `Pull to Add Page`: pulling past the last page adds a page.
    public var pullToAddPage = true
    /// `Show Page Number`: the page number pill in the editor.
    public var showsPageNumber = true
    /// `Scrolling Direction`.
    public var scrollDirection: ScrollDirection = .vertical
    /// `Show Hover Preview`: Apple Pencil hover shows where the stroke will land.
    public var showsHoverPreview = true

    // MARK: Toolbar

    /// `Toolbar Customization`: tools and accessories shown in the toolbar, in order.
    public var toolbar = ToolbarLayout()
    /// `Tool Position`.
    public var toolPosition: ToolPosition = .top
    /// `Undo and Redo Position`.
    public var undoRedoPosition: UndoRedoPosition = .left

    // MARK: Zoom Window, Document Opening

    /// `Auto Advance` in the zoom window.
    public var zoomWindowAutoAdvance = true
    /// `Automatically Open New Imported Documents`.
    public var openImportedDocuments = true
    /// `Open Documents as New Tabs`. Off: opening a document replaces the current tab.
    public var openDocumentsAsNewTabs = true

    // MARK: Bundle-only Document Editing rows

    /// `Object Selection`: images and text boxes can be tapped and selected from any tool, without
    /// switching to the lasso (off by default).
    public var objectSelection = false
    /// Unused: kept in the stored format only. `Align Objects` lives in `AlignObjectsSetting` (off by default),
    /// which the editor, the More panel and Settings all read and write.
    public var alignObjects = false
    /// `Sidebar`: the pages sidebar's edge.
    public var sidebarPosition: SidebarPosition = .left

    // MARK: Stylus & Palm Rejection

    /// `Smart Stylus`.
    public var smartStylus: SmartStylus = .none
    /// `Single Finger Panning` (shown with Apple Pencil): one finger scrolls, only the Pencil draws.
    public var singleFingerPanning = false
    /// `Palm Rejection` > `Sensitivity`: how readily a large resting touch is ignored while writing
    /// (the editor's finger-touch filter reads it; iPadOS' own Pencil palm rejection always applies).
    /// Unused now (palm rejection follows Apple); kept so stored preferences still decode.
    public var palmSensitivity: PalmSensitivity = .medium
    /// `Palm Rejection` > `Writing Posture`: where the hand rests relative to the pen, so the filter
    /// knows which side of the nib a palm lands on.
    public var writingPosture: WritingPosture = .rightBelow

    // MARK: Language, Handwriting Recognition, Writing Aids

    /// `Default Language for New Documents`: `RecognitionLanguage.autoDetect` or a BCP 47 code.
    public var defaultRecognitionLanguage = RecognitionLanguage.autoDetect
    /// `Installed Languages`: the recognition languages the user added (BCP 47 codes, in order).
    /// Empty means not chosen yet: the device's preferred languages that iPadOS can read are shown.
    public var installedRecognitionLanguages: [String] = []
    /// `Index PDF and Handwritten Notes`: off stops the background indexer (search shows titles only).
    public var indexHandwriting = true
    /// `Enable Spellcheck for New Documents`.
    public var spellcheckNewDocuments = true
    /// `Custom Words`: the personal dictionary, sorted, unique (case-insensitive).
    public var customWords: [String] = []

    public init() {}

    /// True when the finger should not draw: Apple Pencil chosen and Single Finger Panning on.
    public var fingerPans: Bool { smartStylus == .applePencil && singleFingerPanning }

    // MARK: Values

    public enum ScrollDirection: String, Codable, Sendable, CaseIterable, Identifiable {
        case horizontal, vertical
        public var id: String { rawValue }
        public var title: String { self == .horizontal ? "Horizontal" : "Vertical" }
    }

    public enum ToolPosition: String, Codable, Sendable, CaseIterable, Identifiable {
        case top, bottom
        public var id: String { rawValue }
        public var title: String { self == .top ? "Top" : "Bottom" }
    }

    public enum UndoRedoPosition: String, Codable, Sendable, CaseIterable, Identifiable {
        case left, right
        public var id: String { rawValue }
        public var title: String { self == .left ? "Left" : "Right" }
    }

    public enum SidebarPosition: String, Codable, Sendable, CaseIterable, Identifiable {
        case left, right
        public var id: String { rawValue }
        public var title: String { self == .left ? "Left" : "Right" }
    }

    public enum PalmSensitivity: String, Codable, Sendable, CaseIterable, Identifiable {
        case low, medium, high
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .low: "Low"
            case .medium: "Medium"
            case .high: "High"
            }
        }
    }

    /// The eight writing postures: the hand above, beside or below the line,
    /// or upright, for the left and the right hand.
    public enum WritingPosture: String, Codable, Sendable, CaseIterable, Identifiable {
        case leftAbove, rightAbove, leftSide, rightSide, leftBelow, rightBelow, leftUpright, rightUpright
        public var id: String { rawValue }
        public var isLeftHanded: Bool { rawValue.hasPrefix("left") }
        public var title: String {
            let hand = isLeftHanded ? "Left hand" : "Right hand"
            switch self {
            case .leftAbove, .rightAbove: return "\(hand), above the line"
            case .leftSide, .rightSide: return "\(hand), beside the line"
            case .leftBelow, .rightBelow: return "\(hand), below the line"
            case .leftUpright, .rightUpright: return "\(hand), upright"
            }
        }
    }

    public enum SmartStylus: String, Codable, Sendable, CaseIterable, Identifiable {
        case applePencil, none
        public var id: String { rawValue }
        public var title: String { self == .applePencil ? "Apple Pencil" : "None" }
    }

    // MARK: Custom words

    /// Adds a word (trimmed; ignored when empty or already there in any case). Returns true when added.
    @discardableResult
    public mutating func addCustomWord(_ word: String) -> Bool {
        let w = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty, !customWords.contains(where: { $0.caseInsensitiveCompare(w) == .orderedSame }) else {
            return false
        }
        customWords.append(w)
        customWords.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return true
    }

    public mutating func removeCustomWords(_ words: Set<String>) {
        customWords.removeAll { words.contains($0) }
    }

    // MARK: Codable (lenient)

    private enum CodingKeys: String, CodingKey {
        case version, automaticScreenLock, showsStatusBar, pullToAddPage, showsPageNumber, scrollDirection
        case showsHoverPreview, toolbar, toolPosition, undoRedoPosition, zoomWindowAutoAdvance
        case openImportedDocuments, openDocumentsAsNewTabs, objectSelection, alignObjects, sidebarPosition, smartStylus
        case singleFingerPanning, defaultRecognitionLanguage, indexHandwriting, spellcheckNewDocuments, customWords
        case palmSensitivity, writingPosture, installedRecognitionLanguages
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        let d = EditorPreferences()
        version = value(.version, d.version)
        automaticScreenLock = value(.automaticScreenLock, d.automaticScreenLock)
        showsStatusBar = value(.showsStatusBar, d.showsStatusBar)
        pullToAddPage = value(.pullToAddPage, d.pullToAddPage)
        showsPageNumber = value(.showsPageNumber, d.showsPageNumber)
        scrollDirection = value(.scrollDirection, d.scrollDirection)
        showsHoverPreview = value(.showsHoverPreview, d.showsHoverPreview)
        toolbar = value(.toolbar, d.toolbar).normalized()
        toolPosition = value(.toolPosition, d.toolPosition)
        undoRedoPosition = value(.undoRedoPosition, d.undoRedoPosition)
        zoomWindowAutoAdvance = value(.zoomWindowAutoAdvance, d.zoomWindowAutoAdvance)
        openImportedDocuments = value(.openImportedDocuments, d.openImportedDocuments)
        openDocumentsAsNewTabs = value(.openDocumentsAsNewTabs, d.openDocumentsAsNewTabs)
        objectSelection = value(.objectSelection, d.objectSelection)
        alignObjects = value(.alignObjects, d.alignObjects)
        sidebarPosition = value(.sidebarPosition, d.sidebarPosition)
        smartStylus = value(.smartStylus, d.smartStylus)
        singleFingerPanning = value(.singleFingerPanning, d.singleFingerPanning)
        palmSensitivity = value(.palmSensitivity, d.palmSensitivity)
        writingPosture = value(.writingPosture, d.writingPosture)
        installedRecognitionLanguages = value(.installedRecognitionLanguages, d.installedRecognitionLanguages)
        defaultRecognitionLanguage = value(.defaultRecognitionLanguage, d.defaultRecognitionLanguage)
        indexHandwriting = value(.indexHandwriting, d.indexHandwriting)
        spellcheckNewDocuments = value(.spellcheckNewDocuments, d.spellcheckNewDocuments)
        customWords = value(.customWords, d.customWords)
    }
}

/// A recognition language choice: `autoDetect` or a BCP 47 code such as `en-US`.
public enum RecognitionLanguage {
    public static let autoDetect = "auto"

    /// The row title for a code: `Auto Detect`, or the language's own name (`Deutsch`, `English (US)`).
    /// The region shows only where it says something: English keeps a short
    /// `(US)` / `(UK)`, Portuguese keeps it (`Português (Brasil)`), a language outside its likely region
    /// keeps it, and the likely region is dropped (`de-DE` is `Deutsch`, not `Deutsch (Deutschland)`).
    public static func title(_ code: String) -> String {
        if code == autoDetect { return "Auto Detect" }
        let locale = Locale(identifier: code)
        // Only plain `language-REGION` codes are shortened; script codes (`zh-Hans`) keep the full name.
        let parts = code.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        let language = parts.first ?? code
        let region = parts.count == 2 && parts[1].count == 2 ? parts[1].uppercased() : nil
        let name: String
        if let region {
            let bare = locale.localizedString(forLanguageCode: language) ?? code
            let home = Locale.Language(identifier: language).maximalIdentifier
                .split(separator: "-").last.map(String.init)
            if language == "en" {
                name = "\(bare) (\(region == "GB" ? "UK" : region))"
            } else if home == region && language != "pt" { // Portuguese keeps `Português (Brasil)`
                name = bare
            } else {
                name = locale.localizedString(forIdentifier: code) ?? code
            }
        } else {
            name = locale.localizedString(forIdentifier: code) ?? code
        }
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// The Language list opens with these, in this order; the rest follow alphabetically.
    public static let leading = ["de", "en", "es", "fr", "it", "nl", "pt"]

    /// Sorts codes as the Language lists show them: `leading` languages first, then by title.
    public static func sorted(_ codes: [String]) -> [String] {
        func rank(_ code: String) -> Int {
            let language = code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? code
            return leading.firstIndex(of: language) ?? leading.count
        }
        return codes.sorted {
            let (a, b) = (rank($0), rank($1))
            if a != b { return a < b }
            return title($0).localizedCaseInsensitiveCompare(title($1)) == .orderedAscending
        }
    }
}

// MARK: Toolbar layout

/// A tool in the main toolbar (`Toolbar Customization` > `Tools`): the editor's `EditorToolbar.Item`, so the
/// editor and Settings share one vocabulary. Lasso is always shown and is not listed, and Record and
/// Accessories are not tools here.
public typealias ToolbarTool = EditorToolbar.Item

extension EditorToolbar.Item: Identifiable {
    public var id: String { rawValue }

    /// The tools `Toolbar Customization` lists, in the default order.
    public static let customizable: [EditorToolbar.Item] = [.writing, .eraser, .text, .element, .image, .shapes,
                                                            .stickyNote, .laser]

    /// The tools a new toolbar shows. Elements and Laser Pointer wait in
    /// `More Tools` until added; the laser also shows by itself while the iPad mirrors or presents
    /// (`ChromeLayout.presenting`).
    public static let defaultVisible: [EditorToolbar.Item] = customizable.filter { $0 != .element && $0 != .laser }

    /// The row title in Toolbar Customization (plurals there).
    public var customizationTitle: String {
        switch self {
        case .writing: "Writing Tools"
        case .element: "Elements"
        case .image: "Images"
        case .stickyNote: "Sticky Notes"
        default: title
        }
    }

    /// The tool's Nib icon (Design/Icons/manifest.tsv): the tool row and its Settings row.
    public var symbol: String {
        switch self {
        case .lasso: "lasso"
        case .writing: "writing"
        case .eraser: "eraserTool"
        case .text: "text"
        case .element: "sticker"
        case .image: "image"
        case .shapes: "shapes"
        case .stickyNote: "stickyNote"
        case .laser: "laser"
        case .record: "record"
        case .accessories: "accessories"
        }
    }
}

/// A tool in the Writing Tools group (`Writing Tools Customization`): the editor's `WritingTool`.
extension WritingTool: Codable, Identifiable {
    public var id: String { rawValue }
    /// The sub-tool's Nib icon (Design/Icons/manifest.tsv).
    public var symbol: String {
        switch self {
        case .pen: "fountainPen"
        case .pencil: "pencil"
        case .highlighter: "highlighter"
        case .tape: "tape"
        case .drawShape: "drawShape"
        }
    }
}

/// An accessory that can sit in the toolbar (`Toolbar Customization` > `Accessories`).
public enum ToolbarAccessory: String, Codable, Sendable, CaseIterable, Identifiable {
    case showRecordings, zoomWindow, ruler, timeKeeper
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .showRecordings: "Show Recordings"
        case .zoomWindow: "Zoom Window"
        case .ruler: "Ruler"
        case .timeKeeper: "Time Keeper"
        }
    }
    /// The accessory's Nib icon (Design/Icons/manifest.tsv).
    public var symbol: String {
        switch self {
        case .showRecordings: "audio"
        case .zoomWindow: "rectangle.and.text.magnifyingglass"
        case .ruler: "ruler"
        case .timeKeeper: "timer"
        }
    }
}

/// What the toolbar shows, in order. Hidden entries are the rest of each `allCases`, in their default order.
public struct ToolbarLayout: Codable, Sendable, Hashable {
    public var tools: [ToolbarTool] = ToolbarTool.defaultVisible
    public var writingTools: [WritingTool] = WritingTool.defaultVisible
    public var accessories: [ToolbarAccessory] = []
    /// `Record` heads Visible in Toolbar and can be removed like the other accessories;
    /// removed, it heads More Accessories and the toolbar has no Record button (the sidebar's Audio tab
    /// still records).
    public var showsRecord = true

    public init() {}

    public init(tools: [ToolbarTool], writingTools: [WritingTool], accessories: [ToolbarAccessory]) {
        self.tools = tools
        self.writingTools = writingTools
        self.accessories = accessories
    }

    public var hiddenTools: [ToolbarTool] { ToolbarTool.customizable.filter { !tools.contains($0) } }
    public var hiddenWritingTools: [WritingTool] { WritingTool.allCases.filter { !writingTools.contains($0) } }
    public var hiddenAccessories: [ToolbarAccessory] { ToolbarAccessory.allCases.filter { !accessories.contains($0) } }

    /// `At least one tool must be visible in the toolbar.`
    public var canHideTool: Bool { tools.count > 1 }
    /// `At least one tool must be visible in writing tools.`
    public var canHideWritingTool: Bool { writingTools.count > 1 }

    public mutating func hide(_ tool: ToolbarTool) {
        guard canHideTool else { return }
        tools.removeAll { $0 == tool }
    }

    /// Shows a hidden tool at the end.
    public mutating func show(_ tool: ToolbarTool) {
        if !tools.contains(tool) { tools.append(tool) }
    }

    public mutating func hide(_ tool: WritingTool) {
        guard canHideWritingTool else { return }
        writingTools.removeAll { $0 == tool }
    }

    public mutating func show(_ tool: WritingTool) {
        if !writingTools.contains(tool) { writingTools.append(tool) }
    }

    public mutating func hide(_ accessory: ToolbarAccessory) { accessories.removeAll { $0 == accessory } }

    public mutating func show(_ accessory: ToolbarAccessory) {
        if !accessories.contains(accessory) { accessories.append(accessory) }
    }

    /// `Reset to Default Writing Tools Layout`.
    public mutating func resetWritingTools() { writingTools = WritingTool.defaultVisible }
    /// `Reset to Default Accessories Layout`.
    public mutating func resetAccessories() {
        accessories = []
        showsRecord = true
    }

    /// Drops duplicates and keeps at least one tool and one writing tool (a hand-edited or damaged
    /// value never leaves an empty toolbar).
    public func normalized() -> ToolbarLayout {
        func unique<T: Hashable>(_ a: [T]) -> [T] {
            var seen = Set<T>()
            return a.filter { seen.insert($0).inserted }
        }
        var out = ToolbarLayout(tools: unique(tools.filter { ToolbarTool.customizable.contains($0) }), writingTools: unique(writingTools), accessories: unique(accessories))
        if out.tools.isEmpty { out.tools = ToolbarTool.defaultVisible }
        if out.writingTools.isEmpty { out.writingTools = WritingTool.defaultVisible }
        out.showsRecord = showsRecord
        return out
    }

    private enum CodingKeys: String, CodingKey { case tools, writingTools, accessories, showsRecord }

    /// Unknown entries (a tool from a newer build) are skipped, not fatal.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func list<T: RawRepresentable>(_ key: CodingKeys, _ fallback: [T]) -> [T] where T.RawValue == String {
            guard let raw = try? c.decodeIfPresent([String].self, forKey: key) else { return fallback }
            return raw.compactMap(T.init(rawValue:))
        }
        tools = list(.tools, ToolbarTool.defaultVisible).filter { ToolbarTool.customizable.contains($0) }
        writingTools = list(.writingTools, WritingTool.defaultVisible)
        accessories = list(.accessories, [])
        showsRecord = (try? c.decodeIfPresent(Bool.self, forKey: .showsRecord)) ?? true
    }
}

// MARK: Store

extension EditorPreferences {
    /// UserDefaults key.
    public static let defaultsKey = "editorPreferences"
    /// Posted on the main queue after `update` or `save`; `userInfo[oldKey]` and `[newKey]` hold the values.
    public static let didChange = Notification.Name("NibEditorPreferencesDidChange")
    public static let oldKey = "old"
    public static let newKey = "new"

    nonisolated(unsafe) private static var cache: EditorPreferences?
    private static let lock = NSLock()

    /// The saved preferences (defaults when nothing is saved or the value is unreadable).
    public static func load(from defaults: some ToolStateStorage = UserDefaults.standard) -> EditorPreferences {
        guard let data = defaults.data(forKey: defaultsKey),
              let p = try? JSONDecoder().decode(EditorPreferences.self, from: data) else { return EditorPreferences() }
        return p
    }

    /// The saved preferences of the standard defaults, cached in memory.
    public static var current: EditorPreferences {
        lock.lock()
        defer { lock.unlock() }
        if let cache { return cache }
        let p = load()
        cache = p
        return p
    }

    /// Saves `self`. With the standard defaults it also refreshes `current` and posts `didChange`.
    public func save(to defaults: some ToolStateStorage = UserDefaults.standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
        guard (defaults as AnyObject) === UserDefaults.standard else { return }
        Self.lock.lock()
        let old = Self.cache ?? self
        Self.cache = self
        Self.lock.unlock()
        guard old != self else { return }
        let new = self
        let post = {
            NotificationCenter.default.post(name: Self.didChange, object: nil,
                                            userInfo: [Self.oldKey: old, Self.newKey: new])
        }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
    }

    /// Changes the standard preferences in place and saves them.
    public static func update(_ change: (inout EditorPreferences) -> Void) {
        var p = current
        change(&p)
        p.save()
    }

    /// Forgets the cached copy (tests, or after another process changed the defaults).
    public static func resetCache() {
        lock.lock()
        cache = nil
        lock.unlock()
    }
}
