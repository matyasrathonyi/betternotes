import Foundation
import Testing
import NibImportModel
@testable import NibOnboarding

/// The onboarding summary (screen D): counts, the three end states, partial runs and the sections' rows.
struct ImportSummaryTests {
    private let en = Locale(identifier: "en_US")

    private func notebook(_ key: String, _ status: LibraryImportReport.Notebook.Status, pages: Int = 3,
                          lost: [String: Int] = [:], reason: String? = nil, folder: String = "") -> LibraryImportReport.Notebook {
        var n = LibraryImportReport.Notebook(key: key, name: "Notebook \(key)", folder: folder, status: status, reason: reason)
        n.pages = pages
        n.lost = lost
        n.notebookPath = status == .refused ? nil : "\(folder.isEmpty ? "" : folder + "/")Notebook \(key).nib"
        return n
    }

    private func report(_ notebooks: [LibraryImportReport.Notebook], total: Int? = nil,
                        refused: [LibraryImportReport.Refusal] = [], stop: LibraryImportReport.Stop? = nil) -> LibraryImportReport {
        var r = LibraryImportReport(startedAt: Date(timeIntervalSince1970: 0))
        r.notebooks = notebooks
        r.total = total ?? notebooks.count
        r.refused = refused
        r.stop = stop
        return r
    }

    @Test func everythingCameOver() {
        let s = ImportSummary(report: report((1...269).map { notebook("\($0)", .imported, pages: $0 == 1 ? 4_812 : 0) }),
                              locale: en)
        #expect(s.state == .allCameOver)
        #expect(s.title == "269 notebooks came over")
        #expect(s.body == ["4,812 pages. Folders, covers, page order and bookmarks are as you left them."])
        #expect(s.stopLine == nil)
        #expect(!s.canImportRest)
        #expect(s.sections.map(\.kind) == [.notInBackup])
        #expect(s.closingLine == "You can delete the backup file from Files now.")
    }

    @Test func oneNotebookIsSingular() {
        let s = ImportSummary(report: report([notebook("a", .imported, pages: 1)]), locale: en)
        #expect(s.title == "1 notebook came over")
        #expect(s.body.first == "1 page. Folders, covers, page order and bookmarks are as you left them.")
    }

    @Test func refusedNotebooksCountAgainstTheTotalAndAreListed() {
        let r = report([notebook("a", .imported), notebook("b", .refused, reason: "It was made by a newer app version.")],
                       refused: [.init(name: "Backup.nib.zip", reason: "This is a Betternotes backup.")])
        let s = ImportSummary(report: r, locale: en)
        #expect(s.state == .someWorthALook)
        #expect(s.title == "1 of 3 notebooks came over")
        let rows = s.section(.notImported)?.rows ?? []
        #expect(rows.map(\.name) == ["Notebook b", "Backup.nib.zip"])
        #expect(rows.map(\.detail) == ["It was made by a newer app version.", "This is a Betternotes backup."])
        // A refused notebook is not in the library: its row opens nothing.
        #expect(rows.allSatisfy { $0.notebookPath == nil })
    }

    @Test func worthALookRowsOpenTheirNotebook() {
        let r = report([notebook("a", .imported),
                        notebook("b", .imported, lost: ["shape.textBox": 2, "item.image": 1], folder: "School"),
                        notebook("c", .updatedCopy, lost: ["page.rotation": 1])])
        let s = ImportSummary(report: r, locale: en)
        #expect(s.state == .someWorthALook)
        #expect(s.title == "3 notebooks came over")
        let section = s.section(.worthALook)
        #expect(section?.rows.map(\.name) == ["Notebook b", "Notebook c"])
        #expect(section?.rows.first?.detail == "1 image, 2 text boxes")
        #expect(section?.rows.first?.folder == "School")
        #expect(section?.rows.first?.notebookPath == "School/Notebook b.nib")
        #expect(section?.rows.last?.notebookPath == "Notebook c.nib")
        #expect(s.sections.map(\.kind) == [.worthALook, .notInBackup])
    }

    @Test func sectionsKeepThePlanOrder() {
        let r = report([notebook("a", .imported, lost: ["page.rotation": 1]), notebook("b", .refused)])
        let s = ImportSummary(report: r, locale: en)
        #expect(s.sections.map(\.kind) == [.notImported, .worthALook, .notInBackup])
        #expect(s.section(.notImported)?.rows.first?.detail == "It could not be read.")
    }

    @Test func skippedAndUpdatedNotebooksAreHereAndSaidSo() {
        let r = report([notebook("a", .skippedUnchanged, lost: ["page.rotation": 1]), notebook("b", .skippedUnchanged),
                        notebook("c", .updatedCopy), notebook("d", .imported)])
        let s = ImportSummary(report: r, locale: en)
        #expect(s.here == 4)
        #expect(s.title == "4 notebooks came over")
        #expect(s.body.contains("2 of them were already in Betternotes and were left as they are."))
        #expect(s.body.contains("1 had changed since the last import and was added as a new copy."))
        // A notebook left as it was is not listed again for what an earlier run reported.
        #expect(s.section(.worthALook) == nil)
        #expect(s.state == .allCameOver)
    }

    @Test func cancelledRunOffersTheRest() {
        let r = report([notebook("a", .imported), notebook("b", .imported)], total: 10, stop: .cancelled)
        let s = ImportSummary(report: r, locale: en)
        #expect(s.ending == .cancelled)
        #expect(s.state == .stoppedEarly)
        #expect(s.title == "2 of 10 notebooks came over")
        #expect(s.notReached == 8)
        #expect(s.stopLine == "You stopped the import. 8 notebooks did not come over yet.")
        #expect(s.canImportRest)
        // The backup file is still needed for the rest.
        #expect(s.closingLine == nil)
    }

    @Test func cancelledAfterTheLastNotebookOffersNothingMore() {
        let s = ImportSummary(report: report([notebook("a", .imported)], total: 1, stop: .cancelled), locale: en)
        #expect(s.stopLine == "You stopped the import.")
        #expect(!s.canImportRest)
    }

    @Test func outOfSpaceSaysHowMuchIsNeeded() {
        let r = report([notebook("a", .imported)], total: 3, stop: .outOfSpace(needed: 2_000_000_000, available: 500_000_000))
        let s = ImportSummary(report: r, locale: en)
        #expect(s.state == .stoppedEarly)
        #expect(s.title == "1 of 3 notebooks came over")
        let line = s.stopLine ?? ""
        #expect(line.hasPrefix("The import stopped: this device is out of space."))
        #expect(line.contains("2") && line.contains("500"))
        #expect(s.canImportRest)
    }

    @Test func relaunchedInTheMiddle() {
        let r = report([notebook("a", .imported)], total: 5)
        let resumable = ImportSummary(report: r, ending: .interrupted(canResume: true), locale: en)
        #expect(resumable.state == .stoppedEarly)
        #expect(resumable.title == "1 of 5 notebooks came over")
        #expect(resumable.stopLine == "The import stopped when Betternotes closed. 4 notebooks did not come over yet; Import the Rest picks up where it stopped.")
        #expect(resumable.canImportRest)
        let gone = ImportSummary(report: r, ending: .interrupted(canResume: false), locale: en)
        #expect(gone.stopLine?.contains("no longer there") == true)
        #expect(gone.canImportRest)
    }

    @Test func failedRunsSayNothingCameOver() {
        let none = ImportSummary(report: report([]), locale: en)
        #expect(none.title == "No notebooks were found")
        #expect(none.closingLine == nil)
        let refused = ImportSummary(report: report([notebook("a", .refused, reason: "It is damaged.")]), locale: en)
        #expect(refused.title == "No notebooks came over")
        #expect(refused.body.isEmpty)
        #expect(refused.state == .someWorthALook)
        #expect(refused.closingLine == nil)
    }

    @Test func favoritesLeaveTheFixedSectionOnceMapped() {
        let r = report([notebook("a", .imported)])
        let names = { (s: ImportSummary) in s.section(.notInBackup)?.rows.map(\.name) ?? [] }
        #expect(names(ImportSummary(report: r, locale: en)) == ["Locked notebooks", "Pens and toolbar", "Favorites"])
        #expect(names(ImportSummary(report: r, favoritesMapped: true, locale: en)) == ["Locked notebooks", "Pens and toolbar"])
        // Pens found in the notes show above; the fixed line then names only the toolbar.
        #expect(names(ImportSummary(report: r, pensFound: true, locale: en)) == ["Locked notebooks", "Toolbar", "Favorites"])
    }

    @Test func rowIDsAreUniqueAcrossSections() {
        let r = report([notebook("a", .refused), notebook("b", .imported, lost: ["item.image": 1])],
                       refused: [.init(name: "x", reason: "y"), .init(name: "x", reason: "y")])
        let ids = ImportSummary(report: r, locale: en).sections.flatMap(\.rows).map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    /// Two lost kinds the importer names in the same words read as one phrase.
    @Test func lostKindsWithTheSameWordsAddUp() {
        #expect(ImportSummary.lostDetail(["page.links": 1, "text.unknownKind": 27]) == "28 other items")
        #expect(ImportSummary.lostDetail(["page.links": 1]) == "1 other item")
        #expect(ImportSummary.lostDetail(["stroke.containerMissingStacked": 456]) + ImportSummary.pagesDetail([2])
                == "456 strokes from boxes the backup leaves out (placed by Betternotes). Look at page 2.")
        #expect(ImportSummary.pagesDetail([2, 5, 9]) == ". Look at pages 2, 5 and 9.")
        #expect(ImportSummary.lostDetail(["stroke.containerMissingStacked": 1255, "stroke.stackScaledToFit": 1255])
                == "1255 strokes from boxes the backup leaves out (placed by Betternotes), 1255 of them scaled down to fit the page")
        #expect(ImportSummary.pagesDetail(nil) == "" && ImportSummary.pagesDetail([]) == "")
        // Different words stay separate, in the order of their first kind; synonyms of one phrase add up too.
        #expect(ImportSummary.lostDetail(["shape.textBox": 2, "text.richText": 1, "item.image": 1, "page.links": 3])
                == "1 image, 3 other items, 3 text boxes")
        #expect(ImportSummary.lostDetail(["audio.noAudio": 1, "audio.unknownFormat": 1]) == "2 audio recordings")
        #expect(ImportSummary.lostDetail(["page.links": 0]) == "")

        let s = ImportSummary(report: report([notebook("a", .imported, lost: ["page.links": 1, "text.unknownKind": 27])]),
                              locale: en)
        #expect(s.section(.worthALook)?.rows.map(\.detail) == ["28 other items"])
    }
}
