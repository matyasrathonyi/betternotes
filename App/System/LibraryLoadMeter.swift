import Foundation
import UIKit

/// Field counts of the library work that runs while a library imports or uploads to iCloud.
///
/// A field log of a whole-library import that slowed the iPad had no import, reload or
/// memory records, so what loaded the app could only be guessed. Now:
/// - `libraryLoad`, once per minute that had any: metadata batches read (count, main-thread ms total and max, items
///   and not-yet-uploaded items in the last one) and library reloads (count, ms total and max), plus the footprint;
///   `batchesHidden`, `reloadsHidden`: those while no window showed the library; `skipped`: batches left unread then.
/// - `importRun` at the start and the end of a library import (sources; notebooks, pages, seconds, stop).
/// - `memoryWarning` and `thermal` when they happen, with the footprint.
/// Counts and times only: no names or paths.
@MainActor
enum LibraryLoadMeter {
    private struct Window {
        var batches = 0, batchMs = 0.0, batchMaxMs = 0.0, items = 0, notUploaded = 0
        var reloads = 0, reloadMs = 0.0, reloadMaxMs = 0.0
        /// Listing reads and rescans while no window showed the library, and batches left unread then (battery:
        /// under an editor the listing is read about every 30 s, not per batch).
        var batchesHidden = 0, skipped = 0, reloadsHidden = 0
        var isEmpty: Bool { batches == 0 && reloads == 0 && skipped == 0 }
    }

    private static var window = Window()
    private static var flush: Task<Void, Never>?
    private static var started = false

    /// Memory warnings and thermal changes, once per process.
    static func start() {
        guard !started else { return }
        started = true
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            FieldPerf.emit("memoryWarning", ["footprintMB": footprintMB()])
        }
        center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil) { _ in
            FieldPerf.emit("thermal", ["state": ProcessInfo.processInfo.thermalState.rawValue, "footprintMB": footprintMB()])
        }
    }

    static func batch(ms: Double, items: Int, notUploaded: Int, shown: Bool) {
        window.batches += 1
        if !shown { window.batchesHidden += 1 }
        LibraryPerf.report("listing.read", ms: ms, detail: "shown=\(shown ? 1 : 0) items=\(items)")
        window.batchMs += ms
        window.batchMaxMs = max(window.batchMaxMs, ms)
        window.items = items
        window.notUploaded = notUploaded
        armFlush()
    }

    /// A metadata batch left unread while the library was hidden.
    static func skipped() {
        window.skipped += 1
        LibraryPerf.report("listing.skip", ms: 0)
        armFlush()
    }

    static func reload(ms: Double, hidden: Bool) {
        window.reloads += 1
        if hidden { window.reloadsHidden += 1 }
        window.reloadMs += ms
        window.reloadMaxMs = max(window.reloadMaxMs, ms)
        armFlush()
    }

    static func importStarted(sources: Int) {
        FieldPerf.emit("importRun", ["phase": "start", "sources": sources, "footprintMB": footprintMB()])
    }

    static func importFinished(notebooks: Int, imported: Int, pages: Int, seconds: Double, stopped: Bool) {
        FieldPerf.emit("importRun", ["phase": "end", "notebooks": notebooks, "imported": imported, "pages": pages,
                                     "seconds": (seconds * 10).rounded() / 10, "stopped": stopped ? 1 : 0,
                                     "footprintMB": footprintMB()])
    }

    private static func armFlush() {
        guard flush == nil else { return }
        flush = Task { @MainActor in
            try? await Task.sleep(for: .seconds(60))
            flush = nil
            let w = window
            window = Window()
            guard !w.isEmpty else { return }
            func r(_ v: Double) -> Int { Int(v.rounded()) }
            FieldPerf.emit("libraryLoad", ["batches": w.batches, "batchMs": r(w.batchMs), "batchMaxMs": r(w.batchMaxMs),
                                           "items": w.items, "notUploaded": w.notUploaded,
                                           "reloads": w.reloads, "reloadMs": r(w.reloadMs), "reloadMaxMs": r(w.reloadMaxMs),
                                           "batchesHidden": w.batchesHidden, "skipped": w.skipped,
                                           "reloadsHidden": w.reloadsHidden,
                                           "footprintMB": footprintMB()])
        }
    }

    nonisolated static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return r == KERN_SUCCESS ? (Double(info.phys_footprint) / 1_048_576).rounded() : -1
    }
}
