import NibImportWording
import SwiftUI
import NibImportModel
import NibOnboarding

// Onboarding screen D: what came over in the import. A sheet with the count, a tally written
// by Nib Ink, a stop line for a run that ended early, then "Not imported", "Worth a look" (each row opens its
// notebook), "Pens you wrote with" (`PensYouWroteWithSection`) and the fixed "not in a backup" section. The words and
// sections come from `ImportSummary` (NibKit/Sources/NibOnboarding); the importer is read, never changed.

/// Shows the summary sheet. Screen C's main button and the library banner call `present`; the sheet itself
/// hangs off `RootView` (`importSummarySheet`).
@MainActor @Observable
final class ImportSummaryCenter {
    static let shared = ImportSummaryCenter()

    struct Shown: Identifiable {
        let id = UUID()
        let report: LibraryImportReport
        let ending: ImportSummary.Ending?
    }

    /// The summary on screen (nil: none).
    var shown: Shown?
    /// Runs whose summary was opened, by the run's start time (the banner shows its offer until then).
    private(set) var openedRun: Date? = UserDefaults.standard.object(forKey: ImportSummaryCenter.openedKey) as? Date
    /// Called each time a summary opens (onboarding sets its stage to done).
    @ObservationIgnored var onOpened: (() -> Void)?
    /// What a tap asked for, done once the sheet is gone (two presentations at once fail in UIKit).
    @ObservationIgnored fileprivate var afterDismiss: AfterDismiss?

    static let openedKey = "nib.onboarding.summaryOpenedRun"

    enum AfterDismiss {
        case open(notebookPath: String)
        case importRest
    }

    /// The summary of a run the importer reports (`LibraryImportCenter.phase` `.finished`).
    func present(_ report: LibraryImportReport, ending: ImportSummary.Ending? = nil) {
        shown = Shown(report: report, ending: ending)
    }

    /// The summary of the finished run, if there is one. Returns false when the importer has none.
    @discardableResult
    func presentLatest() -> Bool {
        guard case .finished(let report) = LibraryImportCenter.shared.phase else { return false }
        present(report)
        return true
    }

    /// A run Nib was closed in the middle of (the run journal). `canResume`: its backup file is still reachable.
    func presentInterrupted(_ journal: LibraryImportJournal, canResume: Bool) {
        present(journal.report, ending: .interrupted(canResume: canResume))
    }

    /// The run's summary has been opened once.
    func hasOpened(_ report: LibraryImportReport) -> Bool { openedRun == report.startedAt }

    fileprivate func opened(_ report: LibraryImportReport) {
        openedRun = report.startedAt
        UserDefaults.standard.set(report.startedAt, forKey: Self.openedKey)
        onOpened?()
    }
}

extension View {
    /// The summary sheet, presented by `ImportSummaryCenter`. Once per window, on the root.
    func importSummarySheet(store: LibraryStore, seam: EditorSeam) -> some View {
        modifier(ImportSummaryPresenter(store: store, seam: seam))
    }
}

private struct ImportSummaryPresenter: ViewModifier {
    let store: LibraryStore
    let seam: EditorSeam
    @Bindable private var center = ImportSummaryCenter.shared

    func body(content: Content) -> some View {
        content
            .sheet(item: $center.shown, onDismiss: afterDismiss) { shown in
                SummaryScreen(report: shown.report, ending: shown.ending)
                    .tint(Color.nibAccent)
                    .presentationSizing(.form)
            }
            #if DEBUG
            .modifier(SummaryDebugHooks())
            #endif
    }

    private func afterDismiss() {
        guard let action = center.afterDismiss else { return }
        center.afterDismiss = nil
        switch action {
        case .open(let path):
            store.open(url: store.root.documents.appending(path: path, directoryHint: .isDirectory), in: seam)
        case .importRest:
            let importer = LibraryImportCenter.shared
            guard !importer.isRunning else { return }
            if importer.resumable != nil {
                importer.resume(store)
            } else {
                // The import page: choose the backup again; notebooks already here are skipped.
                importer.reset()
                importer.showsSheet = true
            }
        }
    }
}

/// The sheet's content.
struct SummaryScreen: View {
    /// The tally drawing.
    static let tallyAsset = OnboardingDrawing.summary.asset ?? "onboarding-tally"

    let report: LibraryImportReport
    let ending: ImportSummary.Ending?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @State private var counted: Double = 0

    /// Pens were found in the imported notes: the fixed section stops telling the person to set pens up.
    private var summary: ImportSummary {
        ImportSummary(report: report, ending: ending, pensFound: !(ImportedPens.shared.result?.pens.isEmpty ?? true))
    }

    var body: some View {
        let summary = self.summary
        NavigationStack {
            List {
                Section {
                    header(summary)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
                ForEach(summary.sections) { section in
                    // The pens slot: shows itself only while pens are being read or were found.
                    if section.kind == .notInBackup { PensYouWroteWithSection() }
                    Section {
                        ForEach(Array(section.rows.enumerated()), id: \.element.id) { index, row in
                            rowView(row, id: "summary.\(section.kind.rawValue).\(index)")
                        }
                    } header: {
                        Text(section.title)
                    } footer: {
                        if let footer = section.footer { Text(footer) }
                    }
                }
                if let closing = summary.closingLine {
                    Section {} footer: {
                        Text(closing).frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(.compact)
            .safeAreaBar(edge: .bottom) { buttons(summary) }
            .toolbar(.hidden, for: .navigationBar)
        }
        .accessibilityIdentifier("summary.sheet")
        .task {
            ImportSummaryCenter.shared.opened(report)
        }
    }

    // MARK: Header

    private func header(_ summary: ImportSummary) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            let visual = HStack(alignment: .center, spacing: 16) {
                InkAnimation(Self.tallyAsset, palette: .lineWash(Self.tallyAsset),
                             accessibilityLabel: "A tally of the notebooks that came over, closed with a tick.")
                    .frame(maxWidth: .infinity)
                    .frame(height: horizontalSize == .compact ? 140 : 180)
                CountingText(value: counted)
                    .font(.system(size: horizontalSize == .compact ? 52 : 64, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color.nibAccent)
                    .accessibilityHidden(true)
                    // Compact width (a narrow window): the count takes only its digits' width, so the tally is not
                    // squeezed to a sliver beside it.
                    .frame(minWidth: horizontalSize == .compact ? nil : 120, alignment: .trailing)
            }
            visual
            VStack(alignment: .leading, spacing: 8) {
                Text(summary.title)
                    .font(.title2.bold())
                    .accessibilityIdentifier("summary.title")
                    .accessibilityAddTraits(.isHeader)
                if let stop = summary.stopLine {
                    Label(stop, systemImage: "pause.circle")
                        .font(.body)
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("summary.stop")
                }
                ForEach(summary.body, id: \.self) { line in
                    Text(line).font(.body).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 4)
        .onAppear {
            let target = Double(summary.here)
            if reduceMotion {
                counted = target
            } else {
                counted = 0
                withAnimation(.easeOut(duration: 0.6)) { counted = target }
            }
        }
    }

    // MARK: Rows

    @ViewBuilder private func rowView(_ row: ImportSummary.Row, id: String) -> some View {
        let label = VStack(alignment: .leading, spacing: 3) {
            Text(row.name).font(.body).foregroundStyle(.primary)
            if !row.folder.isEmpty {
                Text(row.folder).font(.footnote).foregroundStyle(.secondary)
            }
            Text(row.detail).font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        if let path = row.notebookPath {
            Button {
                ImportSummaryCenter.shared.afterDismiss = .open(notebookPath: path)
                dismiss()
            } label: {
                HStack(spacing: 12) {
                    label.frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(id)
            .accessibilityHint("Opens the notebook.")
        } else {
            label
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(id)
        }
    }

    // MARK: Buttons

    private func buttons(_ summary: ImportSummary) -> some View {
        VStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                Text("Done").frame(maxWidth: 360)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("summary.done")
            if summary.canImportRest {
                Button {
                    ImportSummaryCenter.shared.afterDismiss = .importRest
                    dismiss()
                } label: {
                    Text("Import the Rest").frame(maxWidth: 360)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("summary.importRest")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 16)
    }
}

/// A whole number that counts up when its value is animated (the summary's count, 0.6 s).
private struct CountingText: View, Animatable {
    var value: Double
    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        Text(Int(value.rounded()), format: .number)
    }
}

#if DEBUG
/// DEBUG launch arguments for UI tests and screenshots:
/// - `-NibImportSummary on`: when an import finishes, its summary opens instead of the import sheet's report.
/// - `-NibImportSummary sample|cancelled|space|interrupted|gone|empty`: a made-up report at launch (no notebooks
///   behind it; its rows open nothing that exists).
private struct SummaryDebugHooks: ViewModifier {
    @State private var importer = LibraryImportCenter.shared
    private static let mode: String? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibImportSummary"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }()

    private var finished: LibraryImportReport? {
        if case .finished(let report) = importer.phase { report } else { nil }
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: finished) { _, report in
                guard Self.mode == "on", let report else { return }
                importer.showsSheet = false
                Task {
                    try? await Task.sleep(for: .milliseconds(700))
                    ImportSummaryCenter.shared.present(report)
                }
            }
            .task {
                guard let mode = Self.mode, mode != "on" else { return }
                try? await Task.sleep(for: .milliseconds(500))
                let (report, ending) = Self.sample(mode)
                ImportSummaryCenter.shared.present(report, ending: ending)
            }
    }

    /// The importer's types have no public initialisers: the sample is decoded as the run journal would be.
    private static func sample(_ mode: String) -> (LibraryImportReport, ImportSummary.Ending?) {
        func notebook(_ i: Int, _ status: String, lost: [String: Int] = [:], reason: String? = nil) -> [String: Any] {
            var n: [String: Any] = ["key": "sample-\(i)", "name": "Sample notebook \(i)",
                                    "folder": i % 3 == 0 ? "Sample folder" : "", "status": status,
                                    "pages": 12 + i, "strokes": 0, "lost": lost, "seconds": 0]
            if let reason { n["reason"] = reason }
            if status != "refused" { n["notebookPath"] = "Sample notebook \(i).nib" }
            return n
        }
        var notebooks: [[String: Any]] = []
        if mode != "empty" {
            notebooks = (1...24).map { i in
                switch i {
                case 3: notebook(i, "imported", lost: ["shape.textBox": 2, "item.image": 1])
                case 7: notebook(i, "imported", lost: ["page.rotation": 1])
                case 11: notebook(i, "refused", reason: ImportWording.sampleNewerVersion)
                default: notebook(i, "imported")
                }
            }
        }
        var json: [String: Any] = ["startedAt": Date().timeIntervalSinceReferenceDate, "notebooks": notebooks,
                                   "refused": [] as [Any], "total": mode == "empty" ? 0 : 24]
        var ending: ImportSummary.Ending?
        switch mode {
        case "cancelled": json["total"] = 40; json["stop"] = ["cancelled": [String: Any]()]
        case "space": json["total"] = 40; json["stop"] = ["outOfSpace": ["needed": 2_400_000_000, "available": 310_000_000]]
        case "interrupted": json["total"] = 40; ending = .interrupted(canResume: true)
        case "gone": json["total"] = 40; ending = .interrupted(canResume: false)
        default: break
        }
        let data = (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
        let report = (try? JSONDecoder().decode(LibraryImportReport.self, from: data)) ?? LibraryImportReport(startedAt: Date())
        return (report, ending)
    }
}

#endif
