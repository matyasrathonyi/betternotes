import NibImportWording
import SwiftUI
import UIKit
import os
import NibEditing
import NibFormat
import NibImportModel
import NibStore

/// "Pens you wrote with" (onboarding). An imported backup holds no pen settings, so when an import
/// finishes Nib reads the imported notebooks' stored pages (read only, off the main thread, after the import is
/// done so it never slows it), finds the pens used most (`PensFromNotes`, the rule is written there) and adds them
/// to the saved pen styles of the pen popover.
///
/// - Added once: the first finished import that finds pens adds them; later imports only offer them (`add()`, the
///   summary's button). Styles the user saved are never changed, moved or replaced, and pens near one of theirs are
///   skipped (`ToolState.addingImportedPens`).
/// - Open editors and whiteboards hold the tool state in memory and save it on every tool change, so a write to the
///   store alone would be lost: they register with `follow(_:)` and take the added styles at once.
/// - The summary screen shows the result through `PensYouWroteWithModel` and `PensYouWroteWithSection`.
@MainActor @Observable
final class ImportedPens {
    static let shared = ImportedPens()

    enum Status: Equatable {
        /// No finished import in this run of the app, and no earlier result.
        case idle
        /// Reading the imported notebooks.
        case reading
        /// Read: `result` holds the pens (possibly none).
        case ready
    }

    /// The pens found by the last finished import, and which of them went into the saved styles.
    struct Result: Codable, Equatable {
        struct Pen: Codable, Equatable, Identifiable {
            var style: SavedPenStyle
            /// Share of the counted ink, 0...1.
            var share: Double
            var id: UUID { style.id }
        }
        /// The import's start (`LibraryImportReport.startedAt`): one result per run.
        var importStartedAt: Date
        var pens: [Pen]
        /// Ids of the pens that were added to the saved styles (the others were already there or had no room).
        var added: [UUID] = []
        var addedAt: Date?
        /// Pen strokes and pages read.
        var penStrokes = 0
        var pages = 0
    }

    private(set) var status: Status = .idle
    private(set) var result: Result?

    @ObservationIgnored private var watching = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let log = Logger(subsystem: "com.matyasrathonyi.nib", category: "ImportedPens")
    @ObservationIgnored private let holders = NSHashTable<AnyObject>.weakObjects()

    /// Pages read at most per import (spread over the notebooks by their page counts): enough to find the pens of a
    /// large library in a few seconds of background work.
    nonisolated static let pageBudget = 2000

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.resultKey),
           let saved = try? JSONDecoder().decode(Result.self, from: data) {
            result = saved
            status = .ready
        }
    }

    // MARK: Keys

    /// The tool state the styles go into (the editor's; a test library's own under `-NibStartPenType`).
    nonisolated static var toolStateKey: String { EditorTestHooks.toolStateKey }
    /// Set once pens from an import were added to that tool state: later imports only offer theirs.
    nonisolated static var addedOnceKey: String { toolStateKey + ".importedPensAdded" }
    nonisolated static var resultKey: String { toolStateKey + ".importedPensResult" }

    // MARK: Watching the import

    /// Starts following the import centre (idempotent). A finished run is read once.
    func watch(_ store: LibraryStore) {
        guard !watching else { return }
        watching = true
        observe(store)
    }

    private func observe(_ store: LibraryStore) {
        let center = LibraryImportCenter.shared
        withObservationTracking {
            _ = center.phase
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.observe(store)
            }
        }
        if case .finished(let report) = center.phase { importFinished(report, root: store.root) }
    }

    /// Reads the notebooks `report` imported (once per run) and, the first time pens are found, adds them.
    func importFinished(_ report: LibraryImportReport, root: StorageRoot) {
        guard result?.importStartedAt != report.startedAt, status != .reading else { return }
        let notebooks = report.imported.compactMap { n -> (url: URL, pages: Int)? in
            n.notebookPath.map { (root.documents.appending(path: $0, directoryHint: .isDirectory), n.pages) }
        }
        guard !notebooks.isEmpty else { return }
        status = .reading
        let started = report.startedAt
        let clock = ContinuousClock.now
        task = Task.detached(priority: .utility) {
            let read = Self.read(notebooks)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.finishReading(read, importStartedAt: started, ms: (ContinuousClock.now - clock).milliseconds)
            }
        }
    }

    /// The pens of `notebooks`, read from their stored pages. Never on the main thread.
    nonisolated static func read(_ notebooks: [(url: URL, pages: Int)]) -> (pens: [PensFromNotes.Pen], tally: PensFromNotes.Tally) {
        let total = notebooks.reduce(0) { $0 + max($1.pages, 1) }
        var tally = PensFromNotes.Tally()
        for n in notebooks {
            if Task.isCancelled { break }
            let limit = total > pageBudget ? max(1, pageBudget * max(n.pages, 1) / total) : nil
            tally.add(PensFromNotes.tally(notebook: n.url, pageLimit: limit))
        }
        return (PensFromNotes.pens(from: tally), tally)
    }

    private func finishReading(_ read: (pens: [PensFromNotes.Pen], tally: PensFromNotes.Tally), importStartedAt: Date,
                               ms: Double) {
        task = nil
        var r = Result(importStartedAt: importStartedAt,
                       pens: read.pens.map { Result.Pen(style: $0.style, share: $0.share) },
                       penStrokes: read.tally.penStrokes, pages: read.tally.pages)
        log.info("pens: \(read.pens.count) from \(read.tally.penStrokes) pen strokes on \(read.tally.pages) pages (\(read.tally.unreadablePages) unreadable) in \(Int(ms)) ms")
        result = r
        status = .ready
        if !r.pens.isEmpty, !UserDefaults.standard.bool(forKey: Self.addedOnceKey) {
            add()
            r = result ?? r
        }
        save()
    }

    // MARK: Adding

    /// Whether `add()` would add something now: pens found, not added yet.
    var canAdd: Bool {
        guard let result, result.addedAt == nil, !result.pens.isEmpty else { return false }
        return !Self.loadTools().addingImportedPens(result.pens.map(\.style)).added.isEmpty
    }

    /// Adds the last result's pens to the saved pen styles (the first time by itself, later when the user asks).
    func add() {
        guard var r = result, r.addedAt == nil, !r.pens.isEmpty else { return }
        let store = ToolStateStore(key: Self.toolStateKey)
        let (next, added) = Self.loadTools().addingImportedPens(r.pens.map(\.style))
        store.save(next)
        UserDefaults.standard.set(true, forKey: Self.addedOnceKey)
        r.added = added.map(\.id)
        r.addedAt = Date()
        result = r
        save()
        for case let holder as any SavedPenStylesHolder in holders.allObjects {
            holder.apply(holder.tools.mergingSavedPenStyles(added))
        }
        log.info("pens added: \(added.count) of \(r.pens.count)")
    }

    /// The saved tool state. A first launch that never opened an editor has none: it gets the editor's own
    /// first-launch rule (Pencil Only from the system setting) before anything is saved, as the editor would.
    static func loadTools() -> ToolState {
        let store = ToolStateStore(key: toolStateKey)
        var t = store.load()
        #if !targetEnvironment(macCatalyst)
        if UserDefaults.standard.data(forKey: store.key) == nil {
            t.fingerDraws = !UIPencilInteraction.prefersPencilOnlyDrawing
        }
        #endif
        return t
    }

    private func save() {
        guard let result, let data = try? JSONEncoder().encode(result) else { return }
        UserDefaults.standard.set(data, forKey: Self.resultKey)
    }

    // MARK: Open editors

    /// An editor or whiteboard holding the tool state in memory: added styles reach it at once.
    func follow(_ holder: any SavedPenStylesHolder) {
        holders.add(holder)
    }
}

/// A screen that holds `ToolState` in memory and saves it on every change (the editor, the whiteboard).
@MainActor protocol SavedPenStylesHolder: AnyObject {
    var tools: ToolState { get }
    func apply(_ state: ToolState)
}

extension EditorViewController: SavedPenStylesHolder {}
extension WhiteboardViewController: SavedPenStylesHolder {}

private extension Duration {
    var milliseconds: Double { Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15 }
}

// MARK: The summary's slot

/// What the summary screen shows in its "Pens you wrote with" slot. This is the minimal contract: the summary places
/// `PensYouWroteWithSection(model:)` in the slot, or reads this model and draws its own rows. `isShown` false: the slot shows nothing (no pens found, or no import read yet).
@MainActor @Observable
final class PensYouWroteWithModel {
    struct Row: Identifiable, Equatable {
        let id: UUID
        let style: SavedPenStyle
        /// "Black Ball Pen, 0.45 mm, Solid": the colour leads, since rows often differ only in colour, and the width
        /// is the real one to a hundredth of a millimetre (`ImportedPenLabel`).
        let label: String
        /// "41% of your writing".
        let share: String
        let added: Bool
    }

    private let pens: ImportedPens

    init(pens: ImportedPens = .shared) {
        self.pens = pens
    }

    let title = "Pens you wrote with"

    var isReading: Bool { pens.status == .reading }
    var isShown: Bool { isReading || !(pens.result?.pens.isEmpty ?? true) }

    var rows: [Row] {
        guard let r = pens.result else { return [] }
        let labels = ImportedPenLabel.labels(r.pens.map(\.style))
        return zip(r.pens, labels).map { p, label in
            Row(id: p.id, style: p.style, label: label,
                share: "\(max(1, Int((p.share * 100).rounded())))% of your writing", added: r.added.contains(p.id))
        }
    }

    /// The line under the rows.
    var note: String {
        if isReading { return "Looking at your notes for the pens you used." }
        guard let r = pens.result else { return "" }
        if r.addedAt != nil {
            return r.added.isEmpty
                ? "These are already in Saved Styles in the pen options."
                : ImportWording.pensAddedNote
        }
        return ImportWording.pensFoundNote
    }

    var canAdd: Bool { pens.canAdd }
    func add() { pens.add() }

    /// The pen's sample stroke, drawn by Nib Ink as the pen popover's tiles draw it.
    func image(_ row: Row) -> UIImage? {
        SavedStylePreview.image(row.style, in: ImportedPens.loadTools())
    }
}

/// The slot's rows for a `List` or `Form`: one row per pen (its sample stroke, name and share), a note, and Add to
/// Saved Styles when the pens were not added. System list rows and a plain system button only.
struct PensYouWroteWithSection: View {
    @State var model: PensYouWroteWithModel

    init(model: PensYouWroteWithModel = PensYouWroteWithModel()) {
        _model = State(initialValue: model)
    }

    var body: some View {
        if model.isShown {
            Section {
                if model.isReading {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Finding your pens")
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityIdentifier("pens.reading")
                }
                ForEach(Array(model.rows.enumerated()), id: \.element.id) { i, row in
                    HStack(spacing: 12) {
                        sample(row)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.label)
                            Text(row.share)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if row.added {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                                .accessibilityLabel("In Saved Styles")
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("pens.row.\(i)")
                }
                if model.canAdd {
                    Button("Add to Saved Styles") { model.add() }
                        .accessibilityIdentifier("pens.add")
                }
            } header: {
                Text(model.title)
            } footer: {
                Text(model.note)
            }
        }
    }

    /// The sample stroke on the white card the pen popover's tiles use (dark and light inks both show).
    private func sample(_ row: PensYouWroteWithModel.Row) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return ZStack {
            shape.fill(Color.white)
            if let image = model.image(row) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(4)
            }
        }
        .frame(width: 66, height: 30)
        .overlay(shape.strokeBorder(Color(uiColor: .separator), lineWidth: 0.5))
        .accessibilityHidden(true)
    }
}
