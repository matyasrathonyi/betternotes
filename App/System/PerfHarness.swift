import Foundation
import UIKit
import NibFormat
import NibPerf
import NibStore
import NibInk
import NibStroke

/// The app side of the performance harness (DEBUG only; every entry point is a no-op in Release).
///
/// Launch arguments:
/// - `-NibFixture <preset>` with `-NibStorageRoot <name>`: wipes that test library and writes a
///   fixture (`smoke`, `library-200`, `library-500`, `notebook-300`, `pdf-900`, `pdf-500`;
///   `NibPerf/FixtureGenerator.swift`) with synthetic Nib Ink (`.nibink` pages), before the library loads.
/// - `-NibPerfLog`: records `Perf` timings, logs `[NibPerf] library.shown <ms>` (process start to the
///   first library frame) and prints the timing table 8 s after launch and when the app goes to the
///   background. Read it in the device console or Console.app.
/// Signposts (`com.matyasrathonyi.nib`, category `perf`) are always emitted; Instruments shows them.
@MainActor
enum PerfHarness {
    static var arguments: [String] { ProcessInfo.processInfo.arguments }

    static func value(_ name: String) -> String? {
        guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    /// From `NibApp.init`.
    static func start() {
        // Settings > Troubleshooting > Debug Mode (any build): record timings for the diagnostic report.
        if DebugMode.isEnabled { Perf.isRecording = true }
        #if DEBUG
        guard arguments.contains("-NibPerfLog") else { return }
        Perf.isRecording = true
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated { PerfHarness.printReport() }
        }
        Task {
            try? await Task.sleep(for: .seconds(8))
            printReport()
        }
        #endif
    }

    private static var libraryShownOnce = false

    /// The library's first frame (StorageGate shows it).
    static func libraryShown() {
        #if DEBUG
        guard !libraryShownOnce else { return }
        libraryShownOnce = true
        PerfRunText.register()
        PerfRunNav.register()
        PerfRun.start()
        if let ms = Perf.mark("library.shown"), Perf.isRecording {
            NSLog("[NibPerf] library.shown %.1f ms since process start", ms)
        }
        #endif
    }

    static func printReport() {
        #if DEBUG
        NSLog("[NibPerf] report\n%@", Perf.report())
        #endif
    }

    /// From `StorageSession.start()` for a forced local root, before the `LibraryStore` exists.
    static func generateFixtureIfRequested(_ root: StorageRoot?) async {
        #if DEBUG
        guard let root, let name = value("-NibFixture") else { return }
        guard let spec = FixtureSpec.preset(name) else {
            NSLog("[NibPerf] unknown fixture \(name); presets: \(FixtureSpec.presets.map(\.name).joined(separator: ", "))")
            return
        }
        let fm = FileManager.default
        for url in [root.documents, root.support, root.trash] { try? fm.removeItem(at: url) }
        try? root.prepareLocalFolders()
        do {
            let report = try await Task.detached(priority: .userInitiated) {
                try await FixtureGenerator.generate(spec, root: root, ink: syntheticInk,
                                                    createdBy: CreatedBy(app: "Nib fixtures"))
            }.value
            NSLog("[NibPerf] fixture \(name): \(report)")
        } catch {
            NSLog("[NibPerf] fixture \(name) failed: \(error)")
        }
        #endif
    }

    /// Handwriting-like ink: rows of wavy ball pen strokes (Nib Ink engine strokes, stored as the page's `.nibink`
    /// file), deterministic for a seed.
    nonisolated static let syntheticInk: FixtureInk = { seed, count, size in
        var rng = SeededRandom(seed: seed)
        func unit() -> Double { Double(rng.next() % 10_000) / 10_000 }
        let color = InkColor(r: 0.12, g: 0.12, b: 0.14)
        let radius = 1.1
        var strokes: [EngineStroke] = []
        strokes.reserveCapacity(count)
        let margin = 36.0, line = 26.0
        var x = margin, y = margin + line * 2
        for _ in 0..<count {
            let width = 30 + unit() * 70
            if x + width > size.w - margin { x = margin; y += line }
            if y > size.h - margin { y = margin + line * 2 }
            var points: [StrokePoint] = []
            let n = 18
            for i in 0..<n {
                let t = Double(i) / Double(n - 1)
                points.append(StrokePoint(x: x + width * t, y: y - abs(sin(t * .pi * (2 + unit() * 2))) * 9,
                                          t: Double(i) * 0.008, r: radius, force: 1))
            }
            strokes.append(EngineStroke(tool: .ballPen, color: color, width: 2 * radius / BallPen.widthFactor,
                                        points: points))
            x += width + 10
        }
        let encoded = PageInk.encode(engine: strokes, createdAt: Date(timeIntervalSince1970: 1_790_000_000))
        return (encoded.data, PageInk.contentVersion)
    }
}
