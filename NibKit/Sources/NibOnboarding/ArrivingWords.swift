import Foundation
import NibImportModel

/// Screen C's title and line. While the import runs: "Your notes are on their way"
/// with the live count. Once it has ended the screen stops saying the notes are on their way:
/// - finished: the arrival words, "269 notebooks are here" and "See what came over." ("10 of 11" when some
///   were refused), the line the library's banner shows at the same moment;
/// - cancelled or out of space: "The import stopped" with the summary's stop line;
/// - nothing came over (a run that failed at its start goes back to screen B; this is what C shows meanwhile):
///   "The import has ended" with the summary's reason.
public struct ArrivingWords: Equatable, Sendable {
    public var title: String
    public var message: String
    /// The run has ended: C's main button offers the summary.
    public var ended: Bool
    /// The share of the shelf drawn: real progress while running, the share that came over once ended, never less
    /// than `headStart` while running or once something came over.
    public var drawnFraction: Double

    public static let runningTitle = "Your notes are on their way"

    /// The shelf drawing (`onboarding-arriving`) shows one of its ten books per tenth of progress. At 0 it was a bare
    /// shelf line until the first tenth came over; the shelf and the first three books now show whole on the screen's
    /// first frame (screen C passes this as the drawing's `atOnce`, `InkPlayback`), and the fourth onwards draw in
    /// with progress as before (book k at k tenths).
    public static let headStart = 0.3

    /// A run in progress. `allowsInk` false (a device without ink input: iPhone, Mac) leaves out "You can start
    /// writing now.": there is nothing to write with there.
    public init(progress: LibraryImportProgress, locale: Locale = .current, allowsInk: Bool = true) {
        func count(_ n: Int) -> String { n.formatted(.number.locale(locale)) }
        title = Self.runningTitle
        let p = progress
        let line = p.notebooksTotal > 0
            ? "\(count(p.notebooksDone)) of \(count(p.notebooksTotal)) \(p.notebooksTotal == 1 ? "notebook" : "notebooks")"
            : "Getting your backup ready"
        message = allowsInk
            ? "\(line). You can start writing now. Notebooks appear in your library as they finish."
            : "\(line). Notebooks appear in your library as they finish."
        ended = false
        drawnFraction = max(p.fraction, Self.headStart)
    }

    /// A run that has ended with `report`.
    public init(ended report: LibraryImportReport, locale: Locale = .current) {
        let summary = ImportSummary(report: report, locale: locale)
        func count(_ n: Int) -> String { n.formatted(.number.locale(locale)) }
        let here = summary.here, offered = summary.offered
        ended = true
        // Nothing came over: the shelf empties. Otherwise the books already shown stay (no snap back on the end).
        drawnFraction = here > 0 && offered > 0 ? max(min(1, Double(here) / Double(offered)), Self.headStart) : 0
        let inLibrary = here == 1 ? "1 notebook is in your library." : "\(count(here)) notebooks are in your library."
        switch summary.ending {
        case .finished where here > 0:
            let verb = here == 1 && here == offered ? "is" : "are"
            title = here == offered
                ? "\(count(here)) \(here == 1 ? "notebook" : "notebooks") \(verb) here"
                : "\(count(here)) of \(count(offered)) \(offered == 1 ? "notebook" : "notebooks") are here"
            message = "See what came over."
        case .finished:
            title = "The import has ended"
            message = (summary.body.first.map { $0 + " " } ?? "No notebooks came over. ") + "See what happened."
        case .cancelled, .outOfSpace, .interrupted:
            title = "The import stopped"
            let stop = summary.stopLine ?? "The import stopped."
            message = here > 0 ? "\(stop) \(inLibrary)" : stop
        }
    }
}
