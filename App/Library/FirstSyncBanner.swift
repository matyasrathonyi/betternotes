import SwiftUI
import NibEditing
import NibStore

/// The library's first sync from iCloud on this device: one tracker per library, shared by every
/// window and tab, fed from the iCloud listing the library already has (`LibraryMonitor`: gather state and each item's
/// download state). Read-only: it never asks iCloud for anything. The rules are `FirstSyncProgress` (NibKit).
///
/// It runs only when the library opened in iCloud mode with no saved listing (`LibraryStore.publishCatalog`): a first
/// open on this device, or a new device on an existing library. Once hidden it stays hidden for the process.
///
/// DEBUG `-NibSimulateFirstSync <N>` runs `FirstSyncSimulation` instead of the listing, on any library;
/// `-NibSimulateFirstSyncPace <x>` stretches its timeline, `-NibSimulateFirstSyncAt <seconds>` holds it at that time
/// (captures).
@MainActor @Observable
final class FirstSyncTracker {
    private(set) var phase: FirstSyncProgress.Phase = .finding(found: 0)

    @ObservationIgnored private var progress = FirstSyncProgress()
    @ObservationIgnored private var task: Task<Void, Never>?

    private enum Source {
        case monitor(LibraryMonitor)
        case simulation(FirstSyncSimulation, holdAt: TimeInterval?)
    }

    private init(source: Source) {
        let start = ContinuousClock.now
        let seconds: @Sendable () -> TimeInterval = {
            let d = ContinuousClock.now - start
            return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
        }
        switch source {
        case .monitor(let monitor):
            task = Task { [weak self] in
                while let self, !Task.isCancelled {
                    self.apply(gather: monitor.gather, counts: .of(monitor.entries), now: seconds())
                    guard self.progress.needsTick else { return }
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        case .simulation(let sim, let holdAt):
            if let holdAt {
                var t = 0.0
                while t <= holdAt {
                    let s = sim.state(at: t)
                    apply(gather: s.gather, counts: s.counts, now: t)
                    t += 0.25
                }
                return
            }
            task = Task { [weak self] in
                while let self, !Task.isCancelled {
                    let t = seconds()
                    let s = sim.state(at: t)
                    self.apply(gather: s.gather, counts: s.counts, now: t)
                    guard self.progress.needsTick else { return }
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
        }
    }

    private func apply(gather: GatherState, counts: FirstSyncProgress.Counts, now: TimeInterval) {
        let next = progress.update(gather: gather, counts: counts, now: now)
        if next != phase { phase = next }
    }

    /// The tracker for a library that just opened, or nil when there is no first sync to show.
    /// `savedListing`: the library had a saved listing on this device; `realICloud`: not `-NibFakeICloud`.
    static func make(monitor: LibraryMonitor?, savedListing: Bool, realICloud: Bool) -> FirstSyncTracker? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let n = LaunchArguments.value("-NibSimulateFirstSync", in: args).flatMap(Int.init) {
            let pace = LaunchArguments.value("-NibSimulateFirstSyncPace", in: args).flatMap(Double.init) ?? 1
            let hold = LaunchArguments.value("-NibSimulateFirstSyncAt", in: args).flatMap(Double.init)
            return FirstSyncTracker(source: .simulation(FirstSyncSimulation(count: n, pace: pace), holdAt: hold))
        }
        #endif
        guard let monitor, !savedListing, realICloud else { return nil }
        return FirstSyncTracker(source: .monitor(monitor))
    }
}

/// The slim bar at the top of the library while the first sync runs: one line of what is happening and a system
/// progress bar in the accent, determinate once the total is known. Not a button and never in the way: the library
/// below it works as usual. Same shape as the import banner (`ImportBanner`).
struct FirstSyncBanner: View {
    let store: LibraryStore

    var body: some View {
        let phase = store.firstSync?.phase ?? .hidden
        VStack(spacing: 0) {
            if phase != .hidden {
                bar(phase)
                    .transition(.opacity)
            }
        }
        .animation(UIAccessibility.isReduceMotionEnabled ? nil : .easeOut(duration: NibMotion.panel), value: phase == .hidden)
    }

    private func bar(_ phase: FirstSyncProgress.Phase) -> some View {
        HStack(spacing: 12) {
            Image(systemName: phase.fraction == 1 ? "checkmark.icloud" : "icloud.and.arrow.down")
                .fontWeight(.light)
                .foregroundStyle(.secondary)
                .fixedSize()
                .frame(minWidth: 22)
            VStack(alignment: .leading, spacing: 7) {
                Text(phase.text)
                    .font(.subheadline)
                    .lineLimit(4)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: false, vertical: true)
                SyncBar(fraction: phase.fraction)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: ImportBanner.height)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(phase.text)
        .accessibilityValue(phase.testValue)
        .accessibilityIdentifier("library.firstSync")
    }
}

/// A slim bar in the accent: filled to `fraction`, or, while the total is unknown (nil), a short segment that sweeps
/// across the track (still, in the middle, with Reduce Motion). Drawn rather than the system bar so the determinate and
/// indeterminate states look alike on iPad, iPhone and Mac.
private struct SyncBar: View {
    let fraction: Double?
    static let height: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color(uiColor: .tertiarySystemFill))
                if let fraction {
                    Capsule().fill(Color.nibAccent)
                        .frame(width: max(Self.height, w * fraction))
                        .animation(.easeOut(duration: 0.35), value: fraction)
                } else if UIAccessibility.isReduceMotionEnabled {
                    Capsule().fill(Color.nibAccent).frame(width: w * 0.3).offset(x: w * 0.35)
                } else {
                    TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                        let period = 1.6
                        let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
                        let segment = w * 0.3
                        Capsule().fill(Color.nibAccent)
                            .frame(width: segment)
                            .offset(x: -segment + (w + segment) * t)
                    }
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: Self.height)
        .accessibilityHidden(true)
    }
}
