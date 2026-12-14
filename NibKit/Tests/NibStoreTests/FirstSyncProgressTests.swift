import Foundation
import Testing
@testable import NibStore

// The first-sync progress model. Pure: counts, phases, the finish rule, the simulation timeline.

private func entry(_ name: String, _ state: DownloadState, kind: LibraryEntry.Kind = .notebook) -> LibraryEntry {
    LibraryEntry(id: URL(filePath: "/d/\(name)"), kind: kind, displayName: name, relativePath: name, parentPath: "",
                 downloadState: state, hasConflicts: false, modified: nil)
}

@Suite struct FirstSyncProgressTests {
    typealias Counts = FirstSyncProgress.Counts

    @Test func countsSkipFoldersAndSortDownloadStates() {
        let c = Counts.of([entry("a", .current), entry("b", .stale), entry("c", .downloading), entry("d", .notDownloaded),
                           entry("e", .error), entry("F", .current, kind: .folder)])
        #expect(c == Counts(items: 5, onDevice: 2, downloading: 1))
    }

    @Test func gatheringIsIndeterminateWithTheCountSoFar() {
        var p = FirstSyncProgress()
        #expect(p.update(gather: .gathering, counts: Counts(), now: 0) == .finding(found: 0))
        let phase = p.update(gather: .gathering, counts: Counts(items: 34), now: 1)
        #expect(phase == .finding(found: 34))
        #expect(phase.fraction == nil)
        #expect(phase.text == "Syncing your library from iCloud, 34 items so far")
        #expect(p.update(gather: .timedOut, counts: Counts(items: 40), now: 16) == .finding(found: 40))
    }

    @Test func downloadsAreDeterminateOverEveryListedItem() {
        var p = FirstSyncProgress()
        p.update(gather: .gathering, counts: Counts(items: 120), now: 0)
        let phase = p.update(gather: .gathered, counts: Counts(items: 120, onDevice: 30, downloading: 4), now: 1)
        #expect(phase == .downloading(done: 30, total: 120))
        #expect(phase.fraction == 0.25)
        #expect(phase.text == "Downloading your library, 30 of 120 items")
    }

    @Test func finishesOnlyAfterTheListingAndDownloadsSettleThenHides() {
        var p = FirstSyncProgress(growthSettle: 5, downloadSettle: 2, emptyGrace: 20, finishedShown: 2.5)
        p.update(gather: .gathering, counts: Counts(items: 10), now: 0)
        p.update(gather: .gathered, counts: Counts(items: 10, onDevice: 9, downloading: 1), now: 6)
        // Downloads ended a second ago: the bar holds.
        #expect(p.update(gather: .gathered, counts: Counts(items: 10, onDevice: 10), now: 7) == .downloading(done: 10, total: 10))
        #expect(p.update(gather: .gathered, counts: Counts(items: 10, onDevice: 10), now: 8.1) == .finished(total: 10))
        #expect(p.update(gather: .gathered, counts: Counts(items: 10, onDevice: 10), now: 10) == .finished(total: 10))
        #expect(p.update(gather: .gathered, counts: Counts(items: 10, onDevice: 10), now: 10.7) == .hidden)
        // Hidden for good, even if something downloads later (opening a notebook).
        #expect(p.update(gather: .gathered, counts: Counts(items: 11, onDevice: 10, downloading: 1), now: 30) == .hidden)
        #expect(!p.needsTick)
    }

    @Test func aGrowingListingKeepsFindingAfterTheGather() {
        var p = FirstSyncProgress(growthSettle: 5)
        p.update(gather: .gathered, counts: Counts(items: 3), now: 0)
        #expect(p.update(gather: .gathered, counts: Counts(items: 8), now: 2) == .finding(found: 8))
        #expect(p.update(gather: .gathered, counts: Counts(items: 8), now: 6.9) == .finding(found: 8))
        #expect(p.update(gather: .gathered, counts: Counts(items: 8), now: 7.1) == .finished(total: 8))
    }

    @Test func itemsIcloudDoesNotDownloadDoNotHoldTheBar() {
        // iPad and iPhone: listed, not downloaded, nothing downloading. The listing is the sync.
        var p = FirstSyncProgress(growthSettle: 5)
        p.update(gather: .gathering, counts: Counts(items: 50), now: 0)
        #expect(p.update(gather: .gathered, counts: Counts(items: 50), now: 1) == .finding(found: 50))
        #expect(p.update(gather: .gathered, counts: Counts(items: 50), now: 5.1) == .finished(total: 50))
    }

    @Test func anEmptyGatherWaitsForTheListingThenHidesWithoutAFinishedLine() {
        var p = FirstSyncProgress(growthSettle: 5, emptyGrace: 20)
        p.update(gather: .gathered, counts: Counts(), now: 0)
        #expect(p.update(gather: .gathered, counts: Counts(), now: 19) == .finding(found: 0))
        #expect(p.update(gather: .gathered, counts: Counts(), now: 20.1) == .hidden)
    }

    @Test func anEmptyGatherThatThenFillsShowsTheArrivals() {
        var p = FirstSyncProgress(growthSettle: 5, emptyGrace: 20)
        p.update(gather: .gathered, counts: Counts(), now: 0)
        #expect(p.update(gather: .gathered, counts: Counts(items: 12), now: 4) == .finding(found: 12))
        #expect(p.update(gather: .gathered, counts: Counts(items: 12, downloading: 2), now: 5) == .downloading(done: 0, total: 12))
    }

    @Test func fractionNeverPassesOne() {
        #expect(FirstSyncProgress.Phase.downloading(done: 0, total: 0).fraction == 0)
        #expect(FirstSyncProgress.Phase.downloading(done: 5, total: 4).fraction == 1)
        #expect(FirstSyncProgress.Phase.finding(found: 1).text == "Syncing your library from iCloud, 1 item so far")
    }

    @Test func simulationRunsThroughEveryPhaseOfTheModel() {
        let sim = FirstSyncSimulation(count: 120, pace: 1)
        var p = FirstSyncProgress()
        var seen: [String] = []
        var t = 0.0
        while t < 20 {
            let s = sim.state(at: t)
            let phase = p.update(gather: s.gather, counts: s.counts, now: t)
            let kind = String(phase.testValue.split(separator: " ").first ?? "")
            if seen.last != kind { seen.append(kind) }
            t += 0.25
        }
        #expect(seen == ["finding", "downloading", "finished", "hidden"])
        #expect(sim.state(at: 2.5).counts == Counts(items: 120, onDevice: 0, downloading: 4))
        #expect(sim.state(at: 6).counts.onDevice == 60)
        #expect(sim.state(at: 9).counts == Counts(items: 120, onDevice: 120, downloading: 0))
        // Pace stretches the timeline.
        #expect(FirstSyncSimulation(count: 120, pace: 3).state(at: 7.5).counts.onDevice == 0)
    }
}
