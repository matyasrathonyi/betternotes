import NibImportWording
import SwiftUI
import os
import NibImportModel
import NibEditing

/// Onboarding: notebooks of a notebook import arrive in the library one by one. The importer
/// only reloads the library when a run ends, so this reloads it each time the finished count rises (watching
/// `LibraryImportCenter` from here; the importer is unchanged), and the grid fades and scales the new tiles in.
/// Also resumes, without asking, a run that was cut off during onboarding.
@MainActor @Observable
final class LibraryArrival {
    static let shared = LibraryArrival()

    /// New tiles fade and scale in: while a run is going and for a moment after (the last reload follows its end).
    private(set) var animatesInserts = false
    /// Library items that were listed while the run was still going (the banner reports it to UI tests).
    private(set) var listedDuringRun = 0

    @ObservationIgnored private var running = false
    @ObservationIgnored private var baseline = 0
    @ObservationIgnored private var lastDone = 0
    @ObservationIgnored private var reloading = false
    @ObservationIgnored private var reloadAgain = false
    @ObservationIgnored private var settle: Task<Void, Never>?
    @ObservationIgnored private let log = Logger(subsystem: "com.matyasrathonyi.nib", category: "Onboarding")

    /// How long new tiles keep animating after a run ends.
    static let settleTime: Duration = .seconds(2)

    /// The grid's insert transition: fade and a slight scale, over `NibMotion.panel`; with Reduce Motion tiles just
    /// appear (the animation is nil).
    static let tileTransition: AnyTransition = .opacity.combined(with: .scale(scale: 0.92))

    var tileAnimation: Animation? {
        guard animatesInserts, !UIAccessibility.isReduceMotionEnabled else { return nil }
        return NibMotion.curve(NibMotion.panel)
    }

    // MARK: The run (ImportBanner's observer calls these; every call is idempotent across windows and tabs)

    func runChanged(_ isRunning: Bool, store: LibraryStore) {
        guard isRunning != running else { return }
        running = isRunning
        settle?.cancel()
        if isRunning {
            baseline = store.items.count
            lastDone = 0
            listedDuringRun = 0
            animatesInserts = true
        } else {
            settle = Task { [weak self] in
                try? await Task.sleep(for: Self.settleTime)
                guard !Task.isCancelled else { return }
                self?.animatesInserts = false
            }
        }
    }

    /// The finished count rose: list the new notebook. One reload at a time, at most one every
    /// `minimumReloadGap`; finishes that arrive meanwhile are picked up by the next one (a debounce would starve
    /// while notebooks finish quickly). Each reload walks the whole library, so back to back they were one full
    /// rescan per notebook, about 269 for a library of 269 notebooks.
    func notebooksDone(_ done: Int, store: LibraryStore) {
        guard running, done > lastDone else { return }
        lastDone = done
        guard !reloading else { reloadAgain = true; return }
        reloading = true
        Task {
            repeat {
                reloadAgain = false
                if let last = lastReload {
                    let wait = Self.minimumReloadGap - (ContinuousClock.now - last)
                    if wait > .zero { try? await Task.sleep(for: wait) }
                }
                lastReload = ContinuousClock.now
                await store.reload()
            } while reloadAgain
            reloading = false
        }
    }

    static let minimumReloadGap: Duration = .seconds(2)
    @ObservationIgnored private var lastReload: ContinuousClock.Instant?

    func listed(_ count: Int) {
        guard running else { return }
        listedDuringRun = max(listedDuringRun, count - baseline)
    }

    // MARK: Interrupted runs

    /// Launch, after `OnboardingCenter.begin`: during onboarding a run Nib was closed in the middle of continues
    /// without a question (the importer's resume page stays for the Settings route). When its backup file is gone,
    /// the summary opens as a partial one that says so; with the cover up, screen B says it instead.
    func resumeInterruptedRun(_ store: LibraryStore) {
        let importer = LibraryImportCenter.shared
        let onboarding = OnboardingCenter.shared
        guard let journal = importer.resumable, !importer.isRunning, onboarding.stage != .done else { return }
        if Self.sourcesReachable(journal) {
            log.notice("resuming an interrupted import")
            importer.resume(store)
        } else {
            log.notice("interrupted import, backup file gone")
            importer.discardInterruptedRun(store)
            importer.showsSheet = false
            onboarding.interruptedRunLost(journal)
        }
    }

    /// The journal's bookmarks still resolve to every source (the importer's own resume does the same check).
    static func sourcesReachable(_ journal: LibraryImportJournal) -> Bool {
        guard let data = journal.appData, let bookmarks = try? JSONDecoder().decode([Data].self, from: data),
              !bookmarks.isEmpty else { return false }
        return bookmarks.allSatisfy { data in
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) else { return false }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return FileManager.default.fileExists(atPath: url.path)
        }
    }
}

extension View {
    /// The library grid's side of the import: new tiles animate in while an import brings them (`count` is the number of
    /// items the page shows). Outside a run the transaction is left as it comes, so the store's own animated listing
    /// changes (`LibraryStore.reload(animated:)`) still animate; `animation(nil, value:)` turned them off.
    func libraryArrival(count: Int) -> some View {
        transaction(value: count) { t in
            if let animation = LibraryArrival.shared.tileAnimation { t.animation = animation }
        }
    }
}

/// Onboarding screen F: the top of an empty library. Nib Ink draws a fresh page with a pen resting on it
/// and writes a few wordless lines, once per appearance (a still with Reduce Motion), above the usual text, with a
/// quiet row that opens the guide (screen B).
struct EmptyLibraryState: View {
    private var importing: Bool { LibraryImportCenter.shared.isRunning }

    var body: some View {
        VStack(spacing: 0) {
            if let asset = OnboardingDrawing.emptyLibrary.asset {
                // The library sits in the window under the onboarding cover, so a drawing made with it played
                // there unseen and was finished when Start fresh took the cover away (iPad). It is made
                // when the cover starts to go, and draws in as the library comes into view; its slot is reserved.
                Group {
                    if OnboardingCenter.shared.isCoverShown {
                        Color.clear
                    } else {
                        InkAnimation(asset, palette: .lineWash(asset),
                                     accessibilityLabel: "A page of handwriting in ink, a pen resting on it.")
                            .accessibilityIdentifier("onboarding.visual.\(OnboardingDrawing.emptyLibrary.rawValue)")
                    }
                }
                .frame(width: 280, height: 190)
                .padding(.bottom, 24)
            }
            Text("No Documents Yet")
                .font(.title2.weight(.bold))
                .padding(.bottom, 8)
            // What to make first on this device, named as New names it (`HelpGuide`).
            Text(HelpGuide.emptyLibraryMessage(InkInputMode.device))
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                OnboardingCenter.shared.bringNotes()
            } label: {
                Label(ImportWording.importTitle, systemImage: "square.and.arrow.down")
                    .font(.body)
            }
            .buttonStyle(.borderless)
            .tint(Color.nibAccentText)
            .frame(minHeight: 44)
            .padding(.top, 12)
            .opacity(importing ? 0 : 1)
            .disabled(importing)
            .accessibilityHidden(importing)
            .accessibilityIdentifier("library.empty.import")
        }
        .padding(.horizontal, 24)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.empty")
    }
}
