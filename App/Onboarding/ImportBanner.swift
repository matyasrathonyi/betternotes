import SwiftUI
import NibImportModel

/// Onboarding: the slim banner in the library's top safe-area inset while a notebook import
/// runs ("Bringing your notes: 12 of 269", a system progress bar, a small ink scribble drawn again and again), and,
/// once an onboarding run has ended and its summary was not opened yet, the offer to see what came over.
///
/// A tap during the run opens the importer's progress sheet (current notebook, Cancel Import); a tap on the offer opens
/// the import summary through `ImportSummaryCenter`. The bar has one fixed height in both states, so nothing below it moves
/// when its text changes. It also carries `LibraryArrival`'s observer, so the library reloads per finished notebook
/// wherever a library page is on screen.
struct ImportBanner: View {
    let store: LibraryStore
    private var importer: LibraryImportCenter { .shared }
    private var onboarding: OnboardingCenter { .shared }
    private var arrival: LibraryArrival { .shared }

    static let height: CGFloat = 56

    enum State: Equatable {
        case running(done: Int, total: Int, fraction: Double)
        case finished(imported: Int)
    }

    /// nil: no banner.
    var state: State? {
        switch importer.phase {
        case .idle:
            return offeredReport.map { .finished(imported: $0.imported.count) }
        case .running:
            let p = importer.progress
            return .running(done: p.notebooksDone, total: p.notebooksTotal, fraction: p.fraction)
        case .finished:
            guard let report = offeredReport else { return nil }
            return .finished(imported: report.imported.count)
        }
    }

    /// The ended onboarding run whose summary was not opened yet.
    private var offeredReport: LibraryImportReport? {
        guard onboarding.stage == .summaryReady else { return nil }
        let report: LibraryImportReport?
        if case .finished(let r) = importer.phase { report = r } else { report = onboarding.finishedReport }
        guard let report, !ImportSummaryCenter.shared.hasOpened(report) else { return nil }
        return report
    }

    var body: some View {
        let state = self.state
        VStack(spacing: 0) {
            if let state {
                bar(state)
                    .transition(.opacity)
            }
        }
        .animation(UIAccessibility.isReduceMotionEnabled ? nil : .easeOut(duration: NibMotion.panel), value: state == nil)
        .onChange(of: importer.isRunning, initial: true) { _, running in arrival.runChanged(running, store: store) }
        .onChange(of: importer.progress.notebooksDone) { _, done in arrival.notebooksDone(done, store: store) }
        .onChange(of: store.items.count) { _, count in arrival.listed(count) }
    }

    private func bar(_ state: State) -> some View {
        Button { tap(state) } label: {
            HStack(spacing: 0) {
                // InkAnimation keeps the drawing at least 16 pt inside its bounds: the full bar height, no own padding.
                if let asset = OnboardingDrawing.importBanner.asset {
                    InkAnimation(asset, palette: .lineWash(asset), repeats: isRunning(state), accessibilityLabel: "")
                        .frame(width: 96, height: Self.height)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 7) {
                    Text(Self.title(state))
                        .font(.subheadline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    if case .running(_, _, let fraction) = state {
                        ProgressView(value: fraction)
                            .tint(Color.nibAccent)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .fontWeight(.light)
                    .foregroundStyle(.tertiary)
            }
            .padding(.trailing, 14)
            .frame(height: Self.height)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Self.title(state))
        .accessibilityValue(accessibilityValue(state))
        .accessibilityHint(isRunning(state) ? "Shows the import's progress." : "Shows what came over.")
        .accessibilityIdentifier("import.banner")
    }

    private func isRunning(_ state: State) -> Bool {
        if case .running = state { true } else { false }
    }

    static func title(_ state: State) -> String {
        switch state {
        case .running(let done, let total, _):
            total > 0 ? "Bringing your notes: \(done) of \(total)" : "Getting your backup ready"
        case .finished(let imported):
            switch imported {
            case 0: "The import has ended. See what happened."
            case 1: "1 notebook is here. See what came over."
            default: "\(imported) notebooks are here. See what came over."
            }
        }
    }

    /// For UI tests: the state, and how many items were listed while the run was going.
    private func accessibilityValue(_ state: State) -> String {
        switch state {
        case .running: "running, listed \(arrival.listedDuringRun)"
        case .finished: "finished"
        }
    }

    private func tap(_ state: State) {
        switch state {
        case .running: onboarding.showImportProgress()
        case .finished: if let report = offeredReport { ImportSummaryCenter.shared.present(report) }
        }
    }
}
