import Foundation
import os
import Synchronization
import NibPerf

/// Page speed measurements on top of `Perf` (NibPerf): signposts in subsystem
/// `com.matyasrathonyi.nib`, category `perf`; durations go into `Perf.record` so the `-NibPerfLog`
/// report lists them; in DEBUG with `-NibPerfLog` each event is also appended to
/// `<tmp>/nib-perf.log` (read it from the simulator's app container) and NSLog.
nonisolated enum PagePerfLog {
    static let signposter = OSSignposter(subsystem: Perf.subsystem, category: "perf")
    #if DEBUG
    static let isEnabled = ProcessInfo.processInfo.arguments.contains("-NibPerfLog")
    #else
    static let isEnabled = false
    #endif
    static var fileURL: URL { FileManager.default.temporaryDirectory.appending(path: "nib-perf.log") }

    private struct OpenState: Sendable {
        var start: CFAbsoluteTime?
        var title = ""
    }
    private static let open = Mutex(OpenState())

    /// A notebook started opening: the first paper tile drawn afterwards reports `first page drawn`.
    static func openStarted(_ title: String) {
        open.withLock { $0 = OpenState(start: CFAbsoluteTimeGetCurrent(), title: title) }
    }

    /// Called by every paper tile draw (off the main thread); reports only the first after an open.
    static func tileDrawn() {
        guard isEnabled else { return }
        let done = open.withLock { state -> (Double, String)? in
            guard let start = state.start else { return nil }
            state.start = nil
            return ((CFAbsoluteTimeGetCurrent() - start) * 1000, state.title)
        }
        if let (ms, title) = done {
            event("open", String(format: "%@: first page drawn %.0f ms, %@", title, ms, memory()), ms: ms, as: "editor.firstPageDrawn")
        }
    }

    /// `ms` (with its report name `key`) also goes into `Perf`'s table.
    static func event(_ name: String, _ detail: String, ms: Double? = nil, as key: String? = nil) {
        signposter.emitEvent("perf", "\(name, privacy: .public) \(detail, privacy: .public)")
        if let ms { Perf.record(key ?? name, ms) }
        guard isEnabled else { return }
        let line = "[NibPerf] \(name): \(detail)\n"
        NSLog("%@", line)
        if let data = line.data(using: .utf8) {
            if let h = try? FileHandle(forWritingTo: fileURL) {
                h.seekToEndOfFile()
                h.write(data)
                try? h.close()
            } else {
                try? data.write(to: fileURL)
            }
        }
    }

    /// Resident memory of the app, for the log.
    static func memory() -> String {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return "memory ?" }
        return String(format: "footprint %.0f MB", Double(info.phys_footprint) / 1_048_576)
    }
}
