import NibImportWording
import SwiftUI
import UniformTypeIdentifiers
import os
import NibFormat
import NibImportModel
import NibStore
#if !targetEnvironment(macCatalyst)
import BackgroundTasks
#endif

// The notebook import: the whole library from a backup ZIP, a folder export ZIP or a backup folder, picked in the import sheet (onboarding or Settings), and single notebooks
// arriving through the share sheet. The engine is `ImportEngine.current` (ImportEngine.swift); this file is the
// app side: sources, destination, progress, cancel, resume, the report and the background task.

extension UTType {
    /// The import's notebook document type (declared by the app that writes it).
    static let importNotebookDocument = UTType(importedAs: "com.goodnotesapp.goodnotes.v5", conformingTo: .zip)
}

/// One import at a time, app-wide: the sheet, Settings and the share sheet all show this run.
@MainActor @Observable
final class LibraryImportCenter {
    static let shared = LibraryImportCenter()

    enum Phase {
        case idle
        /// Planning (downloading and listing the sources) or importing.
        case running
        case finished(LibraryImportReport)
    }

    /// Where the imported folder tree goes.
    enum Destination: Hashable {
        /// A new folder with this name at the top of the library (a free name is picked).
        case newFolder(String)
        /// An existing folder ("" is the top of the library).
        case folder(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var progress = LibraryImportProgress()
    /// The import sheet (RootView presents it).
    var showsSheet = false
    /// Files handed to Nib by another app, waiting for a destination (a library ZIP while the library has notebooks).
    private(set) var pendingSources: [URL] = []
    /// An import that was killed (journal on disk), offered for resume.
    private(set) var resumable: LibraryImportJournal?

    /// Import pages on screen (sheet or Settings): the finished report shows there instead of a new sheet.
    @ObservationIgnored var pagesOnScreen = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var incoming: [URL] = []
    /// Single notebooks being imported outside a run (`handleIncoming`): the launch sweep never touches them.
    @ObservationIgnored private var importingSingles: [URL] = []
    @ObservationIgnored private var incomingFlush: Task<Void, Never>?
    @ObservationIgnored private let log = Logger(subsystem: "com.matyasrathonyi.nib", category: "Import")
    #if !targetEnvironment(macCatalyst)
    @ObservationIgnored private var background: ImportBackgroundTask?
    #endif

    var isRunning: Bool { if case .running = phase { true } else { false } }

    static func journalURL(_ root: StorageRoot) -> URL {
        root.support.appending(path: "Import", directoryHint: .isDirectory).appending(path: "goodnotes-import.json")
    }

    // MARK: First run

    /// Set once the person has answered the first-run question (the onboarding flow, App/Onboarding, owns it now:
    /// `OnboardingCenter` reads it to decide whether a launch is a first run).
    static let welcomeKey = "nib.onboarding.goodnotesOffered"

    /// DEBUG `-NibLibraryImport <path>`: imports that file or folder at launch (UI tests of the progress and
    /// report sheet; the system file picker is not driven by tests). With `-NibLibraryImportExit [seconds]` the app
    /// prints the run time and peak memory and quits when the import ends (after `seconds` more, when given).
    func startFromLaunchArguments(_ store: LibraryStore) {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibLibraryImport"), i + 1 < args.count else { return }
        showsSheet = true
        start([URL(filePath: args[i + 1])], destination: store.items.isEmpty ? .folder("") : .newFolder(LibraryImportView.defaultFolder),
              store: store)
        #endif
    }

    /// DEBUG `-NibOpenIncoming <path>`: hands that file to Nib as the share sheet would (UI tests).
    func openIncomingFromLaunchArguments(_ store: LibraryStore, seam: EditorSeam) async {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibOpenIncoming"), i + 1 < args.count else { return }
        await store.openIncoming(URL(filePath: args[i + 1]), in: seam)
        #endif
    }

    /// The first-run question was answered (onboarding): never offered again.
    func welcomeAnswered() {
        UserDefaults.standard.set(true, forKey: Self.welcomeKey)
    }

    /// A journal left by a run that did not end (killed, crashed): offer to resume it.
    func checkForInterruptedRun(_ store: LibraryStore) {
        guard !isRunning else { return }
        let journal = LibraryImportJournal.load(Self.journalURL(store.root))
        removeStaleInboxCopies(store, keeping: journal)
        guard let journal else { return }
        resumable = journal
        showsSheet = true
    }

    func discardInterruptedRun(_ store: LibraryStore) {
        let journal = resumable ?? LibraryImportJournal.load(Self.journalURL(store.root))
        try? FileManager.default.removeItem(at: Self.journalURL(store.root))
        resumable = nil
        // No resume will read its files now: Nib's own copies of them go.
        removeInboxCopies(Self.sources(of: journal), store: store)
    }

    // MARK: Incoming files (share sheet, Files "Open in Nib")

    /// Notebook documents and ZIPs another app hands over. Several files shared at once arrive as several
    /// open requests; they are gathered for half a second and handled as one batch with one report.
    func receive(_ url: URL, folder: String, store: LibraryStore, seam: EditorSeam) {
        recordReceived([url], root: store.root)
        incoming.append(url)
        incomingFlush?.cancel()
        incomingFlush = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            let urls = self.incoming
            self.incoming = []
            await self.handleIncoming(urls, folder: folder, store: store, seam: seam)
        }
    }

    private func handleIncoming(_ urls: [URL], folder: String, store: LibraryStore, seam: EditorSeam) async {
        let documents = urls.allSatisfy { LibraryStore.importKind(of: $0) == .notebookDocument }
        if documents && urls.count == 1 {
            // One notebook goes into the open folder and opens.
            // Already imported (same file): open the notebook that is in the library.
            importingSingles += urls
            let made = await store.importLibrary(urls, in: folder, includingExisting: true)
            importingSingles.removeAll { urls.contains($0) }
            removeInboxCopies(urls, store: store)
            await store.reload()
            if let first = made.first { store.open(url: first, in: seam) }
            return
        }
        if isRunning {
            // The copies stay (the message says to import them later); a later launch's sweep clears them.
            store.errorMessage = ImportWording.alreadyRunning
            return
        }
        if documents || store.items.isEmpty {
            start(urls, destination: .folder(documents ? folder : ""), store: store)
        } else {
            // A library ZIP into a library that has notebooks: ask where it goes.
            pendingSources = urls
            phase = .idle
        }
        showsSheet = true
    }

    /// Deletes Nib's own copies among `urls` (the system's Inbox copies of shared files, `LibraryStore.isInboxCopy`);
    /// called once nothing needs them: the run ended (its journal is gone, so no resume reads them) or the
    /// interrupted run was discarded. Files opened in place are never touched.
    private func removeInboxCopies(_ urls: [URL], store: LibraryStore) {
        let root = store.root
        let copies = urls.filter { LibraryStore.isInboxCopy($0, root: root) }
        guard !copies.isEmpty else { return }
        forgetReceived(Set(copies.map(Self.key)))
        Task.detached(priority: .utility) {
            for url in copies { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Inbox copies Nib was handed (`receive`), by resolved path, until they are deleted. The launch sweep only
    /// ever deletes paths listed here, so a file the person put in a folder named Inbox is never touched.
    static let receivedKey = "nib.import.receivedInboxCopies"

    private static func key(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    private func recordReceived(_ urls: [URL], root: StorageRoot) {
        let copies = urls.filter { LibraryStore.isInboxCopy($0, root: root) }.map(Self.key)
        guard !copies.isEmpty else { return }
        let defaults = UserDefaults.standard
        let listed = defaults.stringArray(forKey: Self.receivedKey) ?? []
        defaults.set(listed + copies.filter { !listed.contains($0) }, forKey: Self.receivedKey)
    }

    private func forgetReceived(_ paths: Set<String>) {
        let defaults = UserDefaults.standard
        guard let listed = defaults.stringArray(forKey: Self.receivedKey) else { return }
        defaults.set(listed.filter { !paths.contains($0) }, forKey: Self.receivedKey)
    }

    /// Launch: Inbox copies Nib received in an earlier launch (killed before its run ended, or refused while a run
    /// was busy) that nothing needs now: not the interrupted run's sources, not waiting for a destination, not
    /// gathered or being imported. Called only while no run is going.
    private func removeStaleInboxCopies(_ store: LibraryStore, keeping journal: LibraryImportJournal?) {
        let keep = Set((Self.sources(of: journal) + pendingSources + incoming + importingSingles).map(Self.key))
        let listed = UserDefaults.standard.stringArray(forKey: Self.receivedKey) ?? []
        let stale = listed.filter { !keep.contains($0) && LibraryStore.isInboxCopy(URL(filePath: $0), root: store.root) }
        guard !stale.isEmpty else { return }
        forgetReceived(Set(stale))
        Task.detached(priority: .utility) {
            for path in stale { try? FileManager.default.removeItem(atPath: path) }
        }
    }

    /// The sources a journal's bookmarks lead to (empty when none resolve).
    static func sources(of journal: LibraryImportJournal?) -> [URL] {
        guard let data = journal?.appData, let bookmarks = try? JSONDecoder().decode([Data].self, from: data) else { return [] }
        return bookmarks.compactMap { data in
            var stale = false
            return try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale)
        }
    }

    // MARK: Run

    /// Starts importing `sources` (picked files or folders, security scoped) into `destination`.
    func start(_ sources: [URL], destination: Destination, store: LibraryStore) {
        guard !isRunning else { return }
        pendingSources = []
        resumable = nil
        launch(sources: sources, destination: destination, journal: nil, store: store)
    }

    func resume(_ store: LibraryStore) {
        guard !isRunning, let journal = resumable else { return }
        resumable = nil
        let bookmarks = journal.appData.flatMap { try? JSONDecoder().decode([Data].self, from: $0) } ?? []
        var sources: [URL] = []
        for data in bookmarks {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) { sources.append(url) }
        }
        guard !sources.isEmpty, sources.count == bookmarks.count else {
            discardInterruptedRun(store)
            store.errorMessage = "The files of the interrupted import are no longer available. Choose them again to import the rest; notebooks already imported are skipped."
            return
        }
        launch(sources: sources, destination: .folder(journal.destination), journal: journal, store: store)
    }

    /// Cancel: the notebook being written is abandoned (nothing half-made appears); notebooks already imported stay.
    func cancel() {
        task?.cancel()
    }

    /// Back to the start page (after the report).
    func reset() {
        guard !isRunning else { return }
        phase = .idle
        progress = LibraryImportProgress()
    }

    private func launch(sources: [URL], destination: Destination, journal: LibraryImportJournal?, store: LibraryStore) {
        phase = .running
        progress = LibraryImportProgress()
        let root = store.root
        let journalURL = Self.journalURL(root)
        #if !targetEnvironment(macCatalyst)
        let background = ImportBackgroundTask()
        background.onExpire = { [weak self] in self?.cancel() }
        background.submit()
        self.background = background
        #endif
        let log = self.log
        LibraryLoadMeter.importStarted(sources: sources.count)
        let onProgress: @Sendable (LibraryImportProgress) -> Void = { [weak self] p in
            Task { @MainActor in self?.update(p) }
        }
        task = Task { [weak self] in
            let scoped = sources.map { $0.startAccessingSecurityScopedResource() }
            defer { for (url, ok) in zip(sources, scoped) where ok { url.stopAccessingSecurityScopedResource() } }
            // Bookmarks for Resume, made while the picked files are accessible.
            let appData = journal?.appData ?? Self.bookmarks(sources)
            let target: URL
            switch destination {
            case .folder(let path):
                target = path.isEmpty ? root.documents : root.documents.appending(path: path, directoryHint: .isDirectory)
            case .newFolder(let name):
                // Reused when it exists (a re-import lands next to the first one); made by the engine only
                // when a notebook lands in it.
                target = root.documents.appending(path: NameRules.sanitize(name), directoryHint: .isDirectory)
            }
            let io = PackageIO(label: ImportWording.Log.queueLabel, qos: .utility)
            // Sources in iCloud Drive or another provider download first (a coordinated read).
            let prepare: @Sendable (URL) async throws -> Void = { url in
                try await io.read(url, timeout: .seconds(3600)) { _ in }
            }
            let start = ContinuousClock.now
            // Detached (off the main actor) at utility: one core for minutes while the person keeps writing, so it
            // yields to the UI and to their notes (an iPad slowed by a whole-library import). Cancel
            // reaches it through the handler below.
            let work = Task.detached(priority: .utility) { () -> LibraryImportReport in
                for url in sources { try? await prepare(url) }
                let engine = ImportEngine.current
                let plan = engine.plan(sources)
                let request = LibraryImportRequest(
                    destination: target, library: root.documents,
                    staging: root.support.appending(path: "Staging", directoryHint: .isDirectory),
                    journal: journalURL, root: root, appData: appData)
                var report = await engine.run(plan, request: request, resuming: journal, progress: onProgress)
                for backup in plan.nibBackups {
                    report.refused.append(.init(name: backup.lastPathComponent,
                                                reason: "This is a Betternotes backup. Restore it in Settings > Storage > Manual Backup Documents."))
                }
                return report
            }
            let report = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            LibraryLoadMeter.importFinished(notebooks: report.notebooks.count, imported: report.imported.count,
                                            pages: report.pagesImported,
                                            seconds: LibraryPerf.milliseconds(since: start) / 1000, stopped: report.stop != nil)
            log.notice("\(ImportWording.Log.prefix, privacy: .public) notebooks=\(report.notebooks.count) imported=\(report.imported.count) skipped=\(report.skipped.count) refused=\(report.refusedNotebooks.count) pages=\(report.pagesImported) ms=\(LibraryPerf.milliseconds(since: start))")
            self?.finish(report, sources: sources, store: store)
        }
    }

    /// Security-scoped bookmarks of the sources (call while their access is open).
    nonisolated static func bookmarks(_ sources: [URL]) -> Data? {
        try? JSONEncoder().encode(sources.map { (try? $0.bookmarkData()) ?? Data() })
    }

    private func update(_ p: LibraryImportProgress) {
        guard isRunning else { return }
        progress = p
        #if !targetEnvironment(macCatalyst)
        background?.update(p)
        #endif
    }

    private func finish(_ report: LibraryImportReport, sources: [URL], store: LibraryStore) {
        task = nil
        phase = .finished(report)
        #if !targetEnvironment(macCatalyst)
        background?.finish(success: report.stop == nil)
        background = nil
        #endif
        removeInboxCopies(sources, store: store)
        #if DEBUG
        // `-NibLibraryImportExit [seconds]` (measurement runs through `simctl launch --console`): print the run's
        // metrics and quit, after `seconds` more on screen when given (to see what the library does after a big
        // import), so the launch returns when the run is done.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-NibLibraryImportExit") {
            print(ImportWording.Log.metricsLine + " notebooks=\(report.imported.count) pages=\(report.pagesImported) "
                  + ImportReportSections.metrics(report))
            let linger = i + 1 < args.count ? Double(args[i + 1]) ?? 0 : 0
            Task { @MainActor in
                if linger > 0 { try? await Task.sleep(for: .seconds(linger)) }
                print(ImportWording.Log.exitLine + " " + ImportReportSections.metrics(report))
                exit(0)
            }
        }
        #endif
        Task { await store.reload() }
        if pagesOnScreen == 0 {
            showsSheet = true
        }
    }
}

extension LibraryStore {
    /// Notebook documents picked with Import or opened in Nib: each becomes a notebook in `folder`. Notebooks
    /// that cannot be imported are named in the error alert with the reason.
    /// `includingExisting`: a file already imported (same bytes) returns the notebook in the library.
    func importLibrary(_ urls: [URL], in folder: String, includingExisting: Bool = false) async -> [URL] {
        let root = self.root
        let target = folderURL(folder)
        let io = PackageIO(label: ImportWording.Log.queueLabel)
        let report = await Task.detached(priority: .userInitiated) { () -> LibraryImportReport in
            let scoped = urls.map { $0.startAccessingSecurityScopedResource() }
            defer { for (url, ok) in zip(urls, scoped) where ok { url.stopAccessingSecurityScopedResource() } }
            for url in urls { try? await io.read(url, timeout: .seconds(600)) { _ in } }
            let engine = ImportEngine.current
            let request = LibraryImportRequest(
                destination: target, library: root.documents,
                staging: root.support.appending(path: "Staging", directoryHint: .isDirectory), root: root)
            return await engine.run(engine.plan(urls), request: request, resuming: nil, progress: { _ in })
        }.value
        if let refused = report.refusedNotebooks.first {
            errorMessage = "\u{201C}\(refused.name)\u{201D} could not be imported. \(refused.reason ?? "")"
        } else if let refused = report.refused.first {
            errorMessage = "\u{201C}\(refused.name)\u{201D} could not be imported. \(refused.reason)"
        }
        let notebooks = report.imported + (includingExisting ? report.skipped : [])
        return notebooks.compactMap { n in n.notebookPath.map { root.documents.appending(path: $0, directoryHint: .isDirectory) } }
    }
}

// MARK: Background continuation

#if !targetEnvironment(macCatalyst)
/// Keeps an import running when the user leaves Nib (`BGContinuedProcessingTask`, iPadOS 26): the system shows
/// its progress and may stop it, which cancels the run after the current notebook is abandoned; the next import
/// skips what is already in. If the system declines the request, the import runs while Nib is open.
@MainActor
final class ImportBackgroundTask {
    /// Matches `BGTaskSchedulerPermittedIdentifiers` in Config/Info.plist (`com.matyasrathonyi.nib.import.*`).
    static let prefix = "com.matyasrathonyi.nib.import"
    var onExpire: (() -> Void)?
    private var task: BGContinuedProcessingTask?
    private var latest = LibraryImportProgress()
    private var shownSubtitle: String?
    private var done = false
    private let log = Logger(subsystem: "com.matyasrathonyi.nib", category: "Import")

    func submit() {
        // A fresh identifier per run: registering one twice ends the app.
        let id = "\(Self.prefix).\(UUID().uuidString.prefix(8).lowercased())"
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                guard let self, !self.done else {
                    task.setTaskCompleted(success: true)
                    return
                }
                self.task = task
                task.expirationHandler = { [weak self] in
                    Task { @MainActor in self?.onExpire?() }
                }
                self.update(self.latest)
            }
        }
        guard registered else {
            log.info("\(ImportWording.Log.prefix, privacy: .public): background task not registered")
            return
        }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: ImportWording.backgroundTaskTitle,
                                                       subtitle: "Preparing\u{2026}")
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            log.info("\(ImportWording.Log.prefix, privacy: .public): background task not submitted (\(String(describing: error), privacy: .public))")
        }
    }

    func update(_ p: LibraryImportProgress) {
        latest = p
        guard let task else { return }
        task.progress.totalUnitCount = Int64(max(1, p.notebooksTotal) * 100)
        task.progress.completedUnitCount = Int64(p.fraction * Double(max(1, p.notebooksTotal) * 100))
        // The subtitle names notebooks: a call to the system only when that count changes, not on every page.
        let subtitle = "\(p.notebooksDone) of \(p.notebooksTotal) notebooks"
        guard subtitle != shownSubtitle else { return }
        shownSubtitle = subtitle
        task.updateTitle(ImportWording.backgroundTaskTitle, subtitle: subtitle)
    }

    func finish(success: Bool) {
        done = true
        task?.setTaskCompleted(success: success)
        task = nil
    }
}
#endif

// MARK: Views

/// The import sheet: the welcome page on first run, then the import page.
struct LibraryImportSheet: View {
    let store: LibraryStore
    @Bindable var center = LibraryImportCenter.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            LibraryImportView(store: store)
                .navigationTitle(ImportWording.importTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { close() }
                            .accessibilityIdentifier("libraryImport.close")
                    }
                }
        }
        .accessibilityIdentifier("libraryImport.sheet")
    }

    private func close() {
        if case .finished = center.phase { center.reset() }
        dismiss()
    }
}

/// Steps, source pickers, destination, progress, cancel and the report. Shown in the import sheet and pushed from
/// Settings.
struct LibraryImportView: View {
    let store: LibraryStore
    @Bindable var center = LibraryImportCenter.shared
    @State private var picking = false
    @State private var pickingFolder = false
    @State private var destination: LibraryImportCenter.Destination = .newFolder(Self.defaultFolder)

    static let defaultFolder = ImportWording.defaultFolder

    var body: some View {
        List {
            switch center.phase {
            case .idle: startSections
            case .running: progressSections
            case .finished(let report): ImportReportSections(report: report)
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: pickingFolder ? [.folder] : [.importNotebookDocument, .zip, .pdf],
                      allowsMultipleSelection: !pickingFolder) { result in
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            center.start(urls, destination: store.items.isEmpty ? .folder("") : destination, store: store)
        }
        .onAppear { center.pagesOnScreen += 1 }
        .onDisappear { center.pagesOnScreen -= 1 }
    }

    @ViewBuilder private var startSections: some View {
        if let journal = center.resumable {
            Section {
                Button("Resume Import") { center.resume(store) }
                    .accessibilityIdentifier("libraryImport.resume")
                Button("Discard", role: .destructive) { center.discardInterruptedRun(store) }
            } header: {
                Text("Interrupted Import")
            } footer: {
                Text("\(journal.report.notebooks.count) of \(journal.report.total) notebooks were done when the import stopped.")
            }
        }
        if !center.pendingSources.isEmpty {
            Section {
                Button("Import \(center.pendingSources.count == 1 ? center.pendingSources[0].lastPathComponent : "\(center.pendingSources.count) Files")") {
                    center.start(center.pendingSources, destination: destination, store: store)
                }
                .accessibilityIdentifier("libraryImport.importPending")
            }
        }
        Section {
            ForEach(ImportWording.backupSteps, id: \.self) { Text($0) }
        } header: {
            Text(ImportWording.backupStepsHeader)
        } footer: {
            if let footer = ImportWording.backupStepsFooter { Text(footer) }
        }
        if !store.items.isEmpty {
            Section {
                Picker("Import Into", selection: $destination) {
                    Text("Folder \u{201C}\(Self.defaultFolder)\u{201D}").tag(LibraryImportCenter.Destination.newFolder(Self.defaultFolder))
                    Text("Documents").tag(LibraryImportCenter.Destination.folder(""))
                    ForEach(store.folders, id: \.entry.relativePath) { folder in
                        Text(folder.entry.relativePath).tag(LibraryImportCenter.Destination.folder(folder.entry.relativePath))
                    }
                }
                .accessibilityIdentifier("libraryImport.destination")
            } footer: {
                Text(ImportWording.destinationFooter)
            }
        }
        Section {
            Button("Choose Backup File\u{2026}") {
                pickingFolder = false
                picking = true
            }
            .accessibilityIdentifier("libraryImport.chooseFile")
            Button("Choose Folder\u{2026}") {
                pickingFolder = true
                picking = true
            }
            .accessibilityIdentifier("libraryImport.chooseFolder")
        } footer: {
            Text(ImportWording.chooseFooter)
        }
    }

    @ViewBuilder private var progressSections: some View {
        let p = center.progress
        Section {
            VStack(alignment: .leading, spacing: 10) {
                // Notebooks arriving, decorative: the text below says it.
                InkStill("misc-import-arriving", accessibilityLabel: "")
                    .frame(maxWidth: .infinity)
                    .frame(height: 120)
                ProgressView(value: p.fraction)
                Text(p.notebooksTotal == 0 ? "Preparing\u{2026}" : "\(p.notebooksDone) of \(p.notebooksTotal) notebooks, \(p.pagesWritten) pages")
                    .font(.subheadline)
                    .monospacedDigit()
                if let name = p.currentName {
                    Text(p.currentPages > 0 ? "\(name), page \(p.currentPage) of \(p.currentPages)" : name)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("libraryImport.progress")
        } footer: {
            Text("You can keep using Betternotes. Notebooks appear in the library as they finish.")
        }
        Section {
            Button("Cancel Import", role: .destructive) { center.cancel() }
                .accessibilityIdentifier("libraryImport.cancel")
        } footer: {
            Text("Notebooks already imported stay in your library.")
        }
    }
}

/// The report: counts first, then each notebook that was not imported or lost something,
/// in plain words.
struct ImportReportSections: View {
    let report: LibraryImportReport

    #if DEBUG
    /// Run time and the process's peak memory footprint so far (which an import run drives), for
    /// `-NibLibraryImportExit`.
    static func metrics(_ report: LibraryImportReport) -> String {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let peak = kr == KERN_SUCCESS ? Double(info.ledger_phys_footprint_peak) / 1_048_576 : -1
        let seconds = report.finishedAt.map { $0.timeIntervalSince(report.startedAt) } ?? -1
        return String(format: "seconds=%.1f peakMB=%.0f", seconds, peak)
    }
    #endif

    var body: some View {
        Section {
            LabeledContent("Imported", value: "\(report.imported.count) notebook\(report.imported.count == 1 ? "" : "s"), \(report.pagesImported) page\(report.pagesImported == 1 ? "" : "s")")
                .accessibilityIdentifier("report.imported")
            if !report.skipped.isEmpty {
                LabeledContent("Already in Betternotes", value: "\(report.skipped.count) unchanged, skipped")
            }
            let updated = report.notebooks.filter { $0.status == .updatedCopy }.count
            if updated > 0 {
                LabeledContent("Changed Since Last Import", value: "\(updated) added as new copies")
            }
            if !report.refusedNotebooks.isEmpty || !report.refused.isEmpty {
                LabeledContent("Not Imported", value: "\(report.refusedNotebooks.count + report.refused.count)")
            }
        } header: {
            Text(headline)
        } footer: {
            Text(ImportWording.reportFooter)
        }
        if !report.refusedNotebooks.isEmpty || !report.refused.isEmpty {
            Section("Not Imported") {
                ForEach(report.refusedNotebooks) { n in
                    row(n.name, folder: n.folder, lines: [n.reason ?? "It could not be read."])
                }
                ForEach(report.refused, id: \.self) { r in
                    row(r.name, folder: "", lines: [r.reason])
                }
            }
        }
        let changed = report.imported.filter { !$0.lost.isEmpty }
        if !changed.isEmpty {
            Section {
                ForEach(changed) { n in
                    row(n.name, folder: n.folder,
                        lines: n.lost.sorted { $0.key < $1.key }.map { LibraryImportReport.describe($0.key, $0.value) })
                }
            } header: {
                Text("Imported Without Some Content")
            } footer: {
                Text("Betternotes cannot hold these yet. They are listed so nothing goes missing silently.")
            }
        }
    }

    private var headline: String {
        switch report.stop {
        case .cancelled: "Import Cancelled, \(report.notAttempted) Not Imported"
        case .outOfSpace(let needed, let available):
            "Stopped: Not Enough Space (\(FreeSpace.describe(available)) free, \(FreeSpace.describe(needed)) needed)"
        case nil: "Import Finished"
        }
    }

    private func row(_ name: String, folder: String, lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.body)
            if !folder.isEmpty {
                Text(folder).font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(lines, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
        }
        .padding(.vertical, 2)
    }
}
