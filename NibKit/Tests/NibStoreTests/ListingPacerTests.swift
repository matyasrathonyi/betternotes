import Foundation
import Testing
@testable import NibStore

/// The iCloud listing while no window shows the library.
@Suite struct ListingPacerTests {
    let t0 = ContinuousClock.now
    func at(_ s: Double) -> ContinuousClock.Instant { t0 + .milliseconds(Int(s * 1000)) }

    @Test func shownLibraryReadsEveryBatch() {
        var p = ListingPacer()
        #expect(p.batch(.ownOnly, now: at(0)) == .read)
        #expect(p.batch(.outside, now: at(1)) == .read)
        #expect(!p.isStale)
    }

    @Test func oldBehaviourReadsEveryBatchWhileHidden() {
        var p = ListingPacer(pausesWhileHidden: false)
        #expect(p.setLibraryShown(false) == .none)
        #expect(!p.isPaused)
        #expect(p.batch(.ownOnly, now: at(0)) == .read)
    }

    @Test func ownSavesWhileHiddenAreReadOnceAfterTheInterval() {
        var p = ListingPacer()
        _ = p.setLibraryShown(false)
        #expect(p.batch(.ownOnly, now: at(0)) == .wait(until: at(30)))
        #expect(p.batch(.ownOnly, now: at(12)) == .wait(until: at(30)))
        #expect(p.due(now: at(29.9)) == .wait(until: at(30)))
        #expect(p.due(now: at(30)) == .read)
        p.didRead(now: at(30))
        #expect(!p.isStale && p.due(now: at(31)) == .none)
        // The next unread batch starts a new interval.
        #expect(p.batch(.ownOnly, now: at(31)) == .wait(until: at(61)))
    }

    @Test func outsideChangesWhileHiddenAreReadWithinSeconds() {
        var p = ListingPacer()
        _ = p.setLibraryShown(false)
        p.didRead(now: at(0))
        // Another device's change one second after a read: read 5 s after that read.
        #expect(p.batch(.outside, now: at(1)) == .wait(until: at(5)))
        #expect(p.due(now: at(5)) == .read)
        p.didRead(now: at(5))
        // Long after the last read: at once.
        #expect(p.batch(.outside, now: at(20)) == .read)
        p.didRead(now: at(20))
        // Own saves first, then an outside change: the earlier deadline wins.
        #expect(p.batch(.ownOnly, now: at(21)) == .wait(until: at(51)))
        #expect(p.batch(.outside, now: at(22)) == .wait(until: at(25)))
        // No read yet at all (launch under an editor): at once.
        var q = ListingPacer()
        _ = q.setLibraryShown(false)
        #expect(q.batch(.outside, now: at(0)) == .read)
    }

    @Test func showingTheLibraryOrCatchingUpReadsAStaleListingAtOnce() {
        var p = ListingPacer()
        _ = p.setLibraryShown(false)
        #expect(p.catchUp() == .none)
        #expect(p.setLibraryShown(true) == .none) // nothing stale: no read
        _ = p.setLibraryShown(false)
        _ = p.batch(.ownOnly, now: at(0))
        #expect(p.catchUp() == .read)
        #expect(p.setLibraryShown(true) == .read)
        p.didRead(now: at(3))
        #expect(p.catchUp() == .none)
        #expect(p.due(now: at(40)) == .none)
    }

    @Test func libraryShownIfAnyWindowShowsIt() {
        #expect(ListingPacer.libraryShown(votes: []))
        #expect(!ListingPacer.libraryShown(votes: [false]))
        #expect(ListingPacer.libraryShown(votes: [false, true]))
        #expect(!ListingPacer.libraryShown(votes: [false, false]))
    }

    @Test func batchesThatOnlyTouchOpenDocumentsAreOwn() {
        let open: Set<String> = [ClosingPackages.key(URL(filePath: "/var/m/Documents/A.nibnote/"))]
        let listed = open.union([ClosingPackages.key(URL(filePath: "/var/m/Documents/B.nibnote/"))])
        let a = URL(filePath: "/private/var/m/Documents/A.nibnote/") // the query's spelling of the same package
        let b = URL(filePath: "/var/m/Documents/B.nibnote/")
        func kind(_ added: Int, _ removed: Int, _ changed: [URL?]?, listed: Set<String> = listed) -> ListingPacer.Batch {
            ListingPacer.classify(added: added, removed: removed, changed: changed, openHere: open, listed: listed)
        }
        #expect(kind(0, 0, [a]) == .ownOnly)
        #expect(kind(0, 0, [a, b]) == .outside)
        #expect(kind(1, 0, [a]) == .outside)
        #expect(kind(0, 1, [a]) == .outside)
        #expect(kind(0, 0, [a, nil]) == .outside)
        #expect(kind(0, 0, nil) == .outside)
        #expect(kind(0, 0, []) == .outside)
        // The open notebook renamed on another device: its new path is open here (the package followed) but not listed.
        #expect(kind(0, 0, [a], listed: [ClosingPackages.key(b)]) == .outside)
    }

    /// The field case (launch 7): writing for ten minutes under the editor, about 37 batches a minute that only touch
    /// the open notebook. Old: 37 reads a minute. New: about 2 (one each 30 s).
    @Test func tenMinutesOfWritingUnderTheEditor() {
        func reads(pauses: Bool) -> Int {
            var p = ListingPacer(pausesWhileHidden: pauses)
            _ = p.setLibraryShown(false)
            var count = 0
            var timer: ContinuousClock.Instant?
            var t = 0.0
            while t < 600 {
                // A due catch-up timer fires before the next batch.
                if let due = timer, due <= at(t) {
                    timer = nil
                    if p.due(now: due) == .read { count += 1; p.didRead(now: due) }
                }
                switch p.batch(.ownOnly, now: at(t)) {
                case .read: count += 1; p.didRead(now: at(t))
                case .wait(let until): timer = timer.map { min($0, until) } ?? until
                case .none: break
                }
                t += 60.0 / 37
            }
            if let due = timer, due <= at(600), p.due(now: due) == .read { count += 1 }
            return count
        }
        let old = reads(pauses: false), new = reads(pauses: true)
        print("NIBLISTING writing600s readsOld=\(old) readsNew=\(new)")
        #expect(old == 370)
        #expect(new >= 18 && new <= 20)
    }
}

/// Own saves change only the dates of open documents: no rescan at once.
@MainActor @Suite struct ListingChangeTests {
    static func entry(_ name: String, modified: Double, upload: UploadState? = nil, conflicts: Bool = false) -> LibraryEntry {
        LibraryEntry(id: URL(filePath: "/L/Documents/\(name).nibnote/"), kind: .notebook, displayName: name,
                     relativePath: "\(name).nibnote", parentPath: "", downloadState: .current, hasConflicts: conflicts,
                     modified: Date(timeIntervalSince1970: modified), uploadState: upload)
    }

    let open: Set<String> = [ClosingPackages.key(URL(filePath: "/L/Documents/A.nibnote/"))]

    @Test func ownDatesOnly() {
        let before = [Self.entry("A", modified: 1), Self.entry("B", modified: 1)]
        let saved = [Self.entry("A", modified: 2, upload: .uploading), Self.entry("B", modified: 1)]
        #expect(LibraryListing.change(from: before, to: saved, openHere: { open }) == .ownDates)
        // Without the open set (old behaviour) or with nothing open, every date change rescans.
        #expect(LibraryListing.change(from: before, to: saved) == .rescan)
        #expect(LibraryListing.change(from: before, to: saved, openHere: { [] }) == .rescan)
        // Another notebook's date, a conflict on the open one, an added item: rescan.
        #expect(LibraryListing.change(from: before, to: [Self.entry("A", modified: 1), Self.entry("B", modified: 2)],
                                      openHere: { open }) == .rescan)
        #expect(LibraryListing.change(from: before, to: [Self.entry("A", modified: 2, conflicts: true), Self.entry("B", modified: 1)],
                                      openHere: { open }) == .rescan)
        #expect(LibraryListing.change(from: before, to: before + [Self.entry("C", modified: 1)], openHere: { open }) == .rescan)
        // Upload states alone: nothing.
        #expect(LibraryListing.change(from: before, to: [Self.entry("A", modified: 1, upload: .uploaded), Self.entry("B", modified: 1)],
                                      openHere: { open }) == .none)
    }

    @Test func monitorBumpsOwnDatesInsteadOfStructure() {
        let m = LibraryMonitor()
        m.openHere = { [open] in open }
        m.publish([Self.entry("A", modified: 1), Self.entry("B", modified: 1)])
        #expect(m.structureRevision == 1 && m.ownDatesRevision == 0)
        m.publish([Self.entry("A", modified: 2), Self.entry("B", modified: 1)])
        #expect(m.structureRevision == 1 && m.ownDatesRevision == 1)
        m.publish([Self.entry("A", modified: 2), Self.entry("B", modified: 3)])
        #expect(m.structureRevision == 2 && m.ownDatesRevision == 1)
        // Old behaviour: no open set, a date is structure.
        let old = LibraryMonitor()
        old.publish([Self.entry("A", modified: 1)])
        old.publish([Self.entry("A", modified: 2)])
        #expect(old.structureRevision == 2 && old.ownDatesRevision == 0)
    }
}
