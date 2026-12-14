import Testing
@testable import NibPerf

@Suite struct EnergyGuardTests {
    private func counts(_ t: Double, ticks: [String: Int] = [:], running: [String: Int] = [:],
                        enabled: [String: Int] = [:], cont: [String: Int] = [:], timers: [String: Int] = [:],
                        frames: Int = 0, wakes: Int? = nil, inf: [String: Int] = [:]) -> EnergyCounts {
        EnergyCounts(time: t, ticks: ticks, running: running, updateEnabled: enabled, updateContinuous: cont,
                     timers: timers, inkFrames: frames, wakes: wakes, infinite: inf)
    }

    @Test func idleWithCommitLinksEnabledIsQuiet() {
        let a = counts(10, ticks: ["pageMotion": 240], enabled: ["inkCommit": 3], timers: ["mdCaret": 4], frames: 50, wakes: 100)
        let b = counts(70, ticks: ["pageMotion": 240], enabled: ["inkCommit": 3], timers: ["mdCaret": 124], frames: 50, wakes: 230)
        let w = EnergyWindow(from: a, to: b)
        #expect(w.isQuiet)
        #expect(w.seconds == 60)
        #expect(w.ticks.isEmpty)
        #expect(w.timers == ["mdCaret": 120])
        #expect(w.wakes == 130)
        #expect(w.updateEnabled == ["inkCommit": 3])
    }

    @Test func eachKindOfWakeIsNamed() {
        let a = counts(0, ticks: ["macTabRing": 10], frames: 5)
        let b = counts(5, ticks: ["macTabRing": 610, "tape": 0], running: ["macTabRing": 1, "squeeze": 1],
                       cont: ["inkCommit": 1], frames: 7, inf: ["InkAnimationView": 1])
        let w = EnergyWindow(from: a, to: b)
        #expect(!w.isQuiet)
        #expect(w.awake == [
            "display link macTabRing: 600 frames",
            "display link squeeze: 1 running",
            "update link inkCommit: 1 continuous",
            "ink: 2 frames",
            "animation InkAnimationView: 1 endless",
        ])
        #expect(w.ticks == ["macTabRing": 600])
    }

    @Test func wakesNeedBothEnds() {
        #expect(EnergyWindow(from: counts(0), to: counts(1, wakes: 5)).wakes == nil)
        #expect(EnergyWindow(from: counts(0, wakes: 3), to: counts(1, wakes: 5)).wakes == 2)
    }

    @Test func lineRoundTrips() {
        let c = counts(12.5, ticks: ["inkPacer": 3, "pageMotion": 9], running: ["inkPacer": 1], enabled: ["inkCommit": 2],
                       cont: ["inkCommit": 1], timers: ["audio": 4], frames: 40, wakes: 88, inf: ["UIView": 1])
        #expect(c.line.hasPrefix("ticks=12;running=1;cont=1;enabled=2;eframes=40;inf=1;wakes=88;timers=4;t=12.500;detail="))
        #expect(EnergyCounts(line: c.line) == c)
        let bare = counts(0.004)
        #expect(bare.line == "ticks=0;running=0;cont=0;enabled=0;eframes=0;inf=0;wakes=-1;timers=0;t=0.004;detail=")
        #expect(EnergyCounts(line: bare.line) == bare)
        #expect(EnergyCounts(line: "ticks=1") == nil)
        let generic = counts(1, inf: ["_UIHostingView<ModifiedContent<A, B>>": 2])
        #expect(EnergyCounts(line: generic.line)?.infinite == ["_UIHostingView<ModifiedContent<A_ B>>": 2])
    }

    @Test func fieldsCarryOnlyWhatIsThere() {
        let w = EnergyWindow(from: counts(0, frames: 1), to: counts(60, ticks: ["tabs": 5], frames: 1))
        let f = w.fields
        #expect(f["s"] as? Int == 60)
        #expect(f["inkFrames"] as? Int == 0)
        #expect(f["linkFrames"] as? [String: Int] == ["tabs": 5])
        #expect(f["wakes"] == nil)
        #expect(f["endlessAnimations"] == nil)
    }

    @Test func gateReportsOnlyAwakeAndUntouchedWindowsUpToTheCap() {
        var gate = EnergyReportGate(interval: 60, inputQuiet: 10, cap: 3)
        let quiet = EnergyWindow(from: counts(0), to: counts(60))
        let awake = EnergyWindow(from: counts(0), to: counts(60, cont: ["inkCommit": 1]))
        #expect(gate.decide(quiet, now: 60, lastInput: nil) == .skip)
        // Touched 4 s ago: the user is working, links are expected.
        #expect(gate.decide(awake, now: 60, lastInput: 56) == .skip)
        #expect(gate.decide(awake, now: 60, lastInput: 40) == .report)
        #expect(gate.decide(awake, now: 120, lastInput: nil) == .report)
        #expect(gate.decide(awake, now: 180, lastInput: nil) == .lastReport)
        #expect(gate.decide(awake, now: 240, lastInput: nil) == .skip)
        #expect(gate.sent == 3)
    }
}
