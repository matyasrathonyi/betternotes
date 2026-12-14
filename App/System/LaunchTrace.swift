import Foundation

/// Launch milestones (app side): each logs `[NibPerf] launch.<step> <ms> ms` since process
/// start (DEBUG always, Release with `-NibPerfLog`) and emits a signpost. With the library's
/// `launch.firstTask` and `launch.toLibrary` they split cold launch into pre-main, app setup, storage
/// and library.
enum LaunchTrace {
    nonisolated(unsafe) private static var seen: Set<String> = []

    static func mark(_ step: StaticString) {
        let name = String(describing: step)
        guard !seen.contains(name), let ms = LibraryPerf.msSinceProcessStart() else { return }
        seen.insert(name)
        LibraryPerf.signposter.emitEvent(step)
        LibraryPerf.report(step, ms: ms)
        FieldPerf.launchMark(name.replacingOccurrences(of: "launch.", with: ""), ms: ms)
    }
}
