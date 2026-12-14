import Foundation
import Testing
import NibImportModel
@testable import NibOnboarding

/// Screen C's words: running, then the ended state for finished, cancelled, out-of-space and failed runs.
struct ArrivingWordsTests {
    private let en = Locale(identifier: "en_US")

    private func report(imported: Int, refused: Int = 0, total: Int? = nil,
                        stop: LibraryImportReport.Stop? = nil) -> LibraryImportReport {
        var r = LibraryImportReport(startedAt: Date(timeIntervalSince1970: 0))
        r.notebooks = (0..<imported).map { i in
            var n = LibraryImportReport.Notebook(key: "i\(i)", name: "N\(i)", folder: "", status: .imported, reason: nil)
            n.pages = 2
            return n
        } + (0..<refused).map { i in
            LibraryImportReport.Notebook(key: "r\(i)", name: "R\(i)", folder: "", status: .refused, reason: "Unreadable.")
        }
        r.total = total ?? (imported + refused)
        r.stop = stop
        return r
    }

    @Test func runningKeepsTheLiveCount() {
        var p = LibraryImportProgress()
        p.notebooksDone = 12
        p.notebooksTotal = 269
        let w = ArrivingWords(progress: p, locale: en)
        #expect(w.title == "Your notes are on their way")
        #expect(w.message == "12 of 269 notebooks. You can start writing now. Notebooks appear in your library as they finish.")
        #expect(!w.ended)
        #expect(ArrivingWords(progress: LibraryImportProgress(), locale: en).message.hasPrefix("Getting your backup ready."))
    }

    @Test func withoutInkTheLineDoesNotOfferWriting() {
        var p = LibraryImportProgress()
        p.notebooksDone = 12
        p.notebooksTotal = 269
        let w = ArrivingWords(progress: p, locale: en, allowsInk: false)
        #expect(w.message == "12 of 269 notebooks. Notebooks appear in your library as they finish.")
        #expect(w.title == "Your notes are on their way")
    }

    @Test func shelfStartsWithThreeBooks() {
        var p = LibraryImportProgress()
        #expect(ArrivingWords(progress: p, locale: en).drawnFraction == ArrivingWords.headStart)
        p.notebooksTotal = 100
        p.notebooksDone = 5
        #expect(ArrivingWords(progress: p, locale: en).drawnFraction == ArrivingWords.headStart)
        p.notebooksDone = 55
        let later = ArrivingWords(progress: p, locale: en).drawnFraction
        #expect(later == max(p.fraction, ArrivingWords.headStart) && later > ArrivingWords.headStart)
        // One of ten came over: the three books shown while running stay.
        #expect(ArrivingWords(ended: report(imported: 1, total: 10, stop: .cancelled), locale: en).drawnFraction
                == ArrivingWords.headStart)
    }

    @Test func finishedSaysTheNotesAreHere() {
        let all = ArrivingWords(ended: report(imported: 269), locale: en)
        #expect(all.ended)
        #expect(all.title == "269 notebooks are here")
        #expect(all.message == "See what came over.")
        #expect(all.drawnFraction == 1)
        #expect(ArrivingWords(ended: report(imported: 1), locale: en).title == "1 notebook is here")
        let some = ArrivingWords(ended: report(imported: 10, refused: 1), locale: en)
        #expect(some.title == "10 of 11 notebooks are here")
        #expect(some.title != ArrivingWords.runningTitle)
    }

    @Test func cancelledAndOutOfSpaceSayTheImportStopped() {
        let cancelled = ArrivingWords(ended: report(imported: 4, total: 10, stop: .cancelled), locale: en)
        #expect(cancelled.title == "The import stopped")
        #expect(cancelled.message == "You stopped the import. 6 notebooks did not come over yet. 4 notebooks are in your library.")
        #expect(abs(cancelled.drawnFraction - 0.4) < 1e-9)
        let none = ArrivingWords(ended: report(imported: 0, total: 10, stop: .cancelled), locale: en)
        #expect(none.title == "The import stopped")
        #expect(!none.message.contains("in your library"))
        let space = ArrivingWords(ended: report(imported: 1, total: 3, stop: .outOfSpace(needed: 2_000_000_000, available: 1)),
                                  locale: en)
        #expect(space.title == "The import stopped")
        #expect(space.message.hasPrefix("The import stopped: this device is out of space."))
        #expect(space.message.hasSuffix("1 notebook is in your library."))
    }

    @Test func failedRunSaysItEnded() {
        let empty = ArrivingWords(ended: report(imported: 0), locale: en)
        #expect(empty.title == "The import has ended")
        #expect(empty.message.hasPrefix("Betternotes found nothing it could read in that backup."))
        #expect(empty.message.hasSuffix("See what happened."))
        let refused = ArrivingWords(ended: report(imported: 0, refused: 2), locale: en)
        #expect(refused.title == "The import has ended")
        #expect(refused.message == "No notebooks came over. See what happened.")
        #expect(refused.drawnFraction == 0)
    }
}
