import Testing
import NibInkFile
import NibStroke
@testable import NibEditing

/// The card side editor's stored ink (`CardSideInk`): the pen draws on a side only
/// once its ink file was read, and Done never puts strokes in place of a file it did not read.
@Suite struct CardSideInkTests {
    /// The editor's steps on one side: the pen draws only when the side takes ink.
    private struct Side {
        var ink: CardSideInk
        var shown = NibDrawing()

        mutating func draw(_ stroke: EngineStroke) {
            guard ink.takesInk else { return }
            shown.append(stroke)
        }

        mutating func readEnded(_ number: Int, _ stored: NibDrawing?) {
            guard ink.finishRead(number, readable: stored != nil), let stored else { return }
            var merged = stored
            merged.append(contentsOf: shown)
            shown = merged
        }

        var done: CardSideInk.Save { ink.save(shown) }
    }

    private static func stroke(_ y: Double) -> EngineStroke {
        var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: InkColor(r: 0, g: 0, b: 0), width: 4))
        b.add((0...30).map { InkSample(x: 20 + Double($0) * 4, y: y, t: Double($0) / 240) })
        return b.finish()!
    }

    /// The strokes Done stores (nil when it keeps or removes the file).
    private static func strokes(_ save: CardSideInk.Save) -> [EngineStroke]? {
        if case .store(let d) = save { return d.strokes }
        return nil
    }

    private static let stored = NibDrawing(strokes: [stroke(40), stroke(80)])

    /// The fault: a stroke drawn while the side's file was still being read, then Done before the read ended, stored
    /// the new stroke alone as the side's ink (the stored handwriting was gone from the card).
    @Test func doneWhileTheStoredInkLoadsKeepsTheFile() {
        var side = Side(ink: CardSideInk(hasStoredInk: true))
        _ = side.ink.startRead()
        #expect(!side.ink.takesInk, "the pen drew on a side whose ink was not read yet")
        side.draw(Self.stroke(120))
        #expect(side.done == .keep, "Done replaced the side's unread ink file: \(side.done)")
    }

    /// A stroke drawn while loading, then a file that cannot be read: neither may be dropped, so the pen must not
    /// draw before the read ends, and the file stays.
    @Test func aReadThatFailsAfterDrawingKeepsTheFile() {
        var side = Side(ink: CardSideInk(hasStoredInk: true))
        let n = side.ink.startRead()
        side.draw(Self.stroke(120))
        side.readEnded(n, nil)
        #expect(side.ink.phase == .unreadable)
        #expect(side.shown.isEmpty, "strokes were drawn that Done cannot keep with the unread file")
        #expect(side.done == .keep)
    }

    /// A side whose file could not be read takes no ink, and Done keeps its file even if ink were shown.
    @Test func anUnreadableSideNeverReplacesItsFile() {
        var side = Side(ink: CardSideInk(hasStoredInk: true))
        side.readEnded(side.ink.startRead(), nil)
        #expect(!side.ink.takesInk)
        side.draw(Self.stroke(120))
        #expect(side.done == .keep)
        #expect(side.ink.save(NibDrawing(strokes: [Self.stroke(120)])) == .keep,
                "Done stored new ink in place of a file Nib could not read")
    }

    /// Read first, then drawn: Done stores the stored strokes and the new one, in that order.
    @Test func inkDrawnAfterTheReadIsStoredWithTheStoredInk() {
        var side = Side(ink: CardSideInk(hasStoredInk: true))
        side.readEnded(side.ink.startRead(), Self.stored)
        #expect(side.ink.phase == .ready && side.ink.takesInk)
        let new = Self.stroke(120)
        side.draw(new)
        #expect(Self.strokes(side.done) == Self.stored.strokes + [new])
    }

    /// A read side whose strokes were all erased has no ink.
    @Test func aReadSideErasedToNothingRemovesItsInk() {
        var side = Side(ink: CardSideInk(hasStoredInk: true))
        side.readEnded(side.ink.startRead(), Self.stored)
        side.shown = NibDrawing()
        #expect(side.done == .remove)
    }

    /// Clear Side while the file is read: the side takes ink at once, the late read is dropped (the cleared ink does
    /// not come back) and Done stores only what was drawn after the clear.
    @Test func clearSideDuringTheReadDropsTheLateRead() {
        var side = Side(ink: CardSideInk(hasStoredInk: true))
        let n = side.ink.startRead()
        side.ink.clear()
        #expect(side.ink.takesInk)
        #expect(side.done == .remove)
        let new = Self.stroke(120)
        side.draw(new)
        side.readEnded(n, Self.stored)
        #expect(side.ink.phase == .none)
        #expect(Self.strokes(side.done) == [new])
    }

    /// A late failed read after a clear does not mark the side unreadable.
    @Test func aStaleFailedReadIsDropped() {
        var ink = CardSideInk(hasStoredInk: true)
        let n = ink.startRead()
        ink.clear()
        let applied = ink.finishRead(n, readable: false)
        #expect(!applied)
        #expect(ink.phase == .none && ink.takesInk)
    }

    /// A side with no file draws at once; with nothing drawn Done gives it no ink.
    @Test func aSideWithoutStoredInkDrawsAtOnce() {
        var side = Side(ink: CardSideInk(hasStoredInk: false))
        #expect(side.ink.phase == .none && side.ink.takesInk)
        #expect(side.done == .remove)
        side.draw(Self.stroke(120))
        #expect(side.shown.strokes.count == 1)
    }
}
