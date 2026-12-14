import NibImportWording
import SwiftUI
import os
import NibImportModel
import NibTips
import NibEditing

/// Where a person is in the first run, persisted under `nib.onboarding.stage` so a relaunch
/// returns to the right place.
enum OnboardingStage: String, CaseIterable, Sendable {
    /// Intro pages 1 to 3: Write like on paper; Notes, PDFs, boards and cards; Find anything.
    case intro1, intro2, intro3
    /// Page 4, the start page: New notebook, Bring my notes, Go to my library.
    case start
    /// Screen B: Bring my notes was chosen, no import has started.
    case guide
    /// An import started from the flow and the cover is gone (the library's banner).
    case importing
    /// That import finished and its summary has not been opened yet (the banner offers it).
    case summaryReady
    /// New notebook, Go to my library, Not now, or the summary was opened: the flow never shows again by itself.
    case done

    /// The intro pages in order, for Continue and the swipe. Without ink input (`InkInputMode`: iPhone, Mac) page 1,
    /// Write like on paper, is skipped: it teaches writing with Apple Pencil, which that device cannot do.
    @MainActor static var introPages: [OnboardingStage] {
        InkInputMode.policy.introPages([.intro1, .intro2, .intro3], writing: .intro1)
    }

    /// `stage`, or the first intro page shown when `stage` is an intro page this device skips (a stored stage, the
    /// launch arguments).
    @MainActor static func shown(_ stage: OnboardingStage) -> OnboardingStage {
        let all: [OnboardingStage] = [.intro1, .intro2, .intro3]
        guard all.contains(stage), !introPages.contains(stage) else { return stage }
        return introPages.first ?? .start
    }
}

/// The first-run flow: its stage, the screen the cover shows, and every move between them. Screens call the
/// methods here and never present or dismiss anything themselves.
@MainActor @Observable
final class OnboardingCenter {
    static let shared = OnboardingCenter()
    static let stageKey = "nib.onboarding.stage"
    /// Which way a person went through the first run (`OnboardingPath`, NibTips), read by the tip rules (decision 4:
    /// on the `imported` path, tips marked `sameInImportSource` never show). The capsule and Bring my notes
    /// store the import path; the guide's back chevron, New notebook and Go to my library store `intro`.
    static let pathKey = OnboardingPath.key
    /// The page the guide was opened from, for its back chevron (a relaunch on the guide keeps it).
    static let guideOriginKey = "nib.onboarding.guideFrom"

    /// The stored path, nil before the first run chose one.
    static var path: OnboardingPath? {
        OnboardingPath.stored(in: .standard)
    }

    /// `-NibOnboarding on`: the flow from intro page 1 at every launch, whatever the library holds and whatever was
    /// stored (shows the first run again on a device with data). `-NibOnboarding off`: never.
    static let argument = "-NibOnboarding"
    /// `-NibOnboardingStage intro1|intro2|intro3|start|guide|arriving|importing|summaryReady|done`: start at that stage
    /// or screen (UI tests). `arriving` shows screen C with no import running; `welcome` (today's tests) is `start`.
    static let stageArgument = "-NibOnboardingStage"

    private(set) var stage: OnboardingStage = .done
    /// The screen the cover shows; nil while the cover is down.
    private(set) var screen: OnboardingScreenID?
    /// One line in the system red under screen B's buttons: a wrong file, or a run that failed at its start.
    var guideNote: String?

    @ObservationIgnored private var afterCoverDismiss: (() -> Void)?
    @ObservationIgnored private var began = false
    @ObservationIgnored private let log = Logger(subsystem: "com.matyasrathonyi.nib", category: "Onboarding")

    var isCoverShown: Bool { screen != nil }

    /// During onboarding the importer's own sheet stays down: the cover shows the run (screen C), the library's
    /// banner and the import summary show it afterwards. An interrupted run resumes without a question
    /// (`LibraryArrival.resumeInterruptedRun`). The banner's tap asks for the progress sheet on purpose.
    var hidesImportSheet: Bool {
        if isCoverShown { return true }
        if progressRequested { return false }
        guard stage == .importing || stage == .summaryReady else { return false }
        return LibraryImportCenter.shared.resumable == nil
    }

    /// The banner was tapped during a run: the importer's progress sheet (current notebook, Cancel Import) shows
    /// until it is closed.
    private(set) var progressRequested = false
    /// The report of the run that ended in onboarding, kept for the banner's offer (closing the importer's sheet
    /// resets its phase).
    private(set) var finishedReport: LibraryImportReport?

    // MARK: Launch

    /// Called once per window after the library's first scan (RootView). Picks the stage and raises the cover
    /// without an animation, so a first launch opens on screen A.
    func begin(_ store: LibraryStore) {
        guard !began else {
            if let screen = coverScreen(for: stage), self.screen == nil { show(screen, animated: false) }
            return
        }
        began = true
        // During onboarding a run Nib was closed in the middle of continues without a question.
        defer { LibraryArrival.shared.resumeInterruptedRun(store) }
        // Opening the import summary once ends the flow, wherever it was opened from (C, the banner, Settings).
        ImportSummaryCenter.shared.onOpened = { [weak self] in self?.summaryOpened() }
        log.notice("begin, \(store.items.count) items")
        let defaults = UserDefaults.standard
        let args = ProcessInfo.processInfo.arguments
        func value(_ name: String) -> String? {
            args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        }
        if let name = value(Self.stageArgument) {
            if name == OnboardingScreenID.arriving.rawValue {
                setStage(.guide)
                show(.arriving, animated: false)
            } else if let stage = OnboardingStage(rawValue: name == "welcome" ? OnboardingStage.start.rawValue : name) {
                setStage(stage)
                if let screen = coverScreen(for: stage) { show(screen, animated: false) }
            }
            return
        }
        switch value(Self.argument) {
        case "on":
            setStage(.intro1)
            if let screen = coverScreen(for: .intro1) { show(screen, animated: false) }
            return
        case "off":
            return
        default:
            break
        }
        // DEBUG test libraries never see the flow unless an argument above asks for it.
        if args.contains(StorageSession.rootArgument) { return }
        let stored = defaults.string(forKey: Self.stageKey).flatMap(OnboardingStage.init(rawValue:))
        let firstRun = store.items.isEmpty && !defaults.bool(forKey: LibraryImportCenter.welcomeKey)
        var stage = stored ?? (firstRun ? .intro1 : .done)
        // A stored run stage with no run left to show (the report lives only in memory, nothing to resume): over.
        let importer = LibraryImportCenter.shared
        if stage == .importing || stage == .summaryReady, importer.resumable == nil, !importer.isRunning { stage = .done }
        setStage(stage)
        if let screen = coverScreen(for: stage) { show(screen, animated: false) }
    }

    // MARK: Moves (screens call these)

    /// Pages 1 to 3: Continue (and the swipe to the next page). Page 3 goes on to the start page.
    func continueIntro() {
        let pages = OnboardingStage.introPages
        guard let i = pages.firstIndex(of: stage) else { return }
        go(to: i + 1 < pages.count ? pages[i + 1] : .start)
    }

    /// Pages 2 and 3: the swipe back to the page before.
    func backIntro() {
        let pages = OnboardingStage.introPages
        guard let i = pages.firstIndex(of: stage), i > 0 else { return }
        go(to: pages[i - 1])
    }

    /// Pages 1 to 3: Skip intro, to the start page (everyone passes the one fork).
    func skipIntro() {
        go(to: .start)
    }

    /// Pages 1 to 3: the import capsule, and the start page's Bring my notes: screen B.
    func bringNotes() {
        if let origin = coverScreen(for: stage), origin != .guide {
            UserDefaults.standard.set(stage.rawValue, forKey: Self.guideOriginKey)
        }
        setPath(.imported)
        guideNote = nil
        setStage(.guide)
        show(.guide)
    }

    /// B's back chevron: the page the guide was opened from (the start page when that is not known).
    func leaveGuide() {
        guideNote = nil
        setPath(.intro)
        go(to: guideOrigin)
    }

    /// The page B's back chevron returns to.
    var guideOrigin: OnboardingStage {
        let stored = UserDefaults.standard.string(forKey: Self.guideOriginKey).flatMap(OnboardingStage.init(rawValue:))
        guard let stored, OnboardingStage.introPages.contains(stored) || stored == .start else { return .start }
        return stored
    }

    /// The start page's Go to my library, and B's Not now. The library, with its empty state (screen F).
    func startFresh() {
        if stage == .start { setPath(.intro) }
        LibraryImportCenter.shared.welcomeAnswered()
        setStage(.done)
        dismissCover()
    }

    /// The start page's New notebook: the cover goes, then a notebook opens with the pen ready. The notebook is made as
    /// the library's New > Notebook makes it on an untouched sheet (the remembered cover, paper and size, at the
    /// library's top level), not a Quick Note.
    func newNotebook(store: LibraryStore, seam: EditorSeam) {
        setPath(.intro)
        LibraryImportCenter.shared.welcomeAnswered()
        setStage(.done)
        FieldPerf.beginCreate("notebook", opens: true)
        let made = Task { @MainActor () -> URL? in
            let remembered = await NewNotebookSheet.remembered()
            return await NewNotebookSheet.make(store: store, folder: "", title: "", selection: remembered.selection,
                                               language: remembered.language).value
        }
        dismissCover { Task { if let url = await made.value { store.open(url: url, in: seam, isNew: true) } } }
    }

    /// C: Write something now. The cover goes, then a Quick Note opens as the library's New menu does.
    func writeNow(store: LibraryStore, seam: EditorSeam) {
        leaveArriving()
        dismissCover { Self.openFirstNotebook(store: store, seam: seam) }
    }

    /// A Quick Note, opened as the library's New menu does.
    private static func openFirstNotebook(store: LibraryStore, seam: EditorSeam) {
        FieldPerf.beginCreate("quickNote", opens: true)
        let made = store.takeQuickNote()
        Task { if let url = await made.value { store.open(url: url, in: seam, isNew: true) } }
    }

    /// C: Go to my library.
    func goToLibrary() {
        leaveArriving()
        dismissCover()
    }

    /// C's main button after the run finished: the cover goes, then the import summary opens over the library.
    func seeWhatCameOver() {
        leaveArriving()
        dismissCover { ImportSummaryCenter.shared.presentLatest() }
    }

    /// The library banner during a run: the importer's progress sheet.
    func showImportProgress() {
        progressRequested = true
        LibraryImportCenter.shared.showsSheet = true
    }

    /// The importer's sheet closed (OnboardingHook).
    func importSheetClosed() {
        progressRequested = false
    }

    /// An interrupted run whose backup file is gone. With the cover up, screen B says so; otherwise the
    /// summary opens as a partial one whose first line says the import stopped.
    func interruptedRunLost(_ journal: LibraryImportJournal) {
        if isCoverShown {
            guideNote = "The last import stopped early and its backup file is gone. Choose the backup again: notebooks already here are skipped."
            setStage(.guide)
            show(.guide, animated: false)
        } else {
            setStage(.summaryReady)
            ImportSummaryCenter.shared.presentInterrupted(journal, canResume: false)
        }
    }

    /// The import summary was opened: the flow is over.
    func summaryOpened() {
        if stage != .done { setStage(.done) }
    }

    // MARK: The importer

    /// The import started (share sheet, file picker, resume) while the cover is up: screen C.
    func importStarted() {
        guard let screen, screen != .arriving else { return }
        guideNote = nil
        show(.arriving)
    }

    /// The import ended. On C a run that brought nothing goes back to B with the reason; otherwise C's main button
    /// becomes See what came over. With the cover down the summary opens over the library, never over the editor
    /// (there the stage waits for the library's banner).
    func importFinished(_ report: LibraryImportReport, editorOpen: Bool) {
        if screen == .arriving {
            if let reason = Self.failureAtStart(report) {
                guideNote = reason
                setStage(.guide)
                show(.guide)
            }
            return
        }
        guard stage == .importing else { return }
        finishedReport = report
        setStage(.summaryReady)
        // Over the editor, or with the importer's progress sheet up (it shows the report itself), the library's
        // banner offers the summary instead.
        if !editorOpen && !progressRequested { ImportSummaryCenter.shared.present(report) }
    }

    /// Plain words for a run that stopped before any notebook came over, nil when something did.
    static func failureAtStart(_ report: LibraryImportReport) -> String? {
        guard report.imported.isEmpty, report.skipped.isEmpty else { return nil }
        if case .outOfSpace(let needed, _) = report.stop {
            let size = ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)
            return "Not enough free space. This backup needs about \(size)."
        }
        if report.stop == .cancelled { return nil }
        return ImportWording.unreadableBackup
    }

    // MARK: Presentation (OnboardingCover calls these)

    func coverDidDismiss() {
        AppTips.setOnboardingCover(false) // onboarding L3: tips wait while the cover is up
        let action = afterCoverDismiss
        afterCoverDismiss = nil
        action?()
    }

    // MARK: Private

    private func leaveArriving() {
        if case .finished = LibraryImportCenter.shared.phase {
            if stage != .done { setStage(.summaryReady) }
        } else {
            setStage(.importing)
        }
    }

    private func coverScreen(for stage: OnboardingStage) -> OnboardingScreenID? {
        // An intro page this device skips shows the first one it keeps (`OnboardingStage.shown`).
        switch OnboardingStage.shown(stage) {
        case .intro1: .intro1
        case .intro2: .intro2
        case .intro3: .intro3
        case .start: .start
        case .guide: .guide
        case .importing, .summaryReady, .done: nil
        }
    }

    private func go(to stage: OnboardingStage) {
        setStage(stage)
        if let screen = coverScreen(for: stage) { show(screen) }
    }

    private func setPath(_ path: OnboardingPath) {
        UserDefaults.standard.set(path.rawValue, forKey: Self.pathKey)
    }

    private func setStage(_ stage: OnboardingStage) {
        let stage = OnboardingStage.shown(stage)
        log.notice("stage \(stage.rawValue, privacy: .public)")
        self.stage = stage
        UserDefaults.standard.set(stage.rawValue, forKey: Self.stageKey)
    }

    private func show(_ screen: OnboardingScreenID, animated: Bool = true) {
        guard self.screen != screen else { return }
        AppTips.setOnboardingCover(true)
        log.notice("screen \(screen.rawValue, privacy: .public) animated \(animated)")
        if animated {
            withAnimation(UIAccessibility.isReduceMotionEnabled ? .linear(duration: NibMotion.dissolve) : .easeOut(duration: NibMotion.panel)) {
                self.screen = screen
            }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { self.screen = screen }
        }
    }

    private func dismissCover(then action: (() -> Void)? = nil) {
        afterCoverDismiss = action
        screen = nil
    }
}
