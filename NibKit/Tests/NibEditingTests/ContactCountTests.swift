import Testing
@testable import NibEditing

/// Finger and Pencil contacts overlap in either order, and a lift or cancel of one
/// must not end the hover shadow's suppression while the other is still down.
@Suite struct ContactCountTests {
    @Test func fingerThenPencilStaysDownUntilBothLift() {
        var c = ContactCount()
        let r1 = c.began(1); #expect(r1)          // finger
        let r2 = c.began(1); #expect(!r2)         // Pencil lands while the finger rests
        let r3 = c.lifted(1); #expect(!r3)        // finger lifts mid-stroke: still down
        #expect(c.isDown)
        let r4 = c.lifted(1); #expect(r4)         // Pencil lifts: contact ends
        #expect(!c.isDown)
    }

    @Test func pencilThenFingerStaysDownUntilBothLift() {
        var c = ContactCount()
        let r5 = c.began(1); #expect(r5)          // Pencil
        let r6 = c.began(1); #expect(!r6)         // a finger touches during the stroke
        let r7 = c.lifted(1); #expect(!r7)        // Pencil lifts first
        #expect(c.isDown)
        let r8 = c.lifted(1); #expect(r8)
    }

    @Test func cancellationLiftsAndResetEndsAContactStillCounted() {
        var c = ContactCount()
        let r9 = c.began(2); #expect(r9)
        let r10 = c.lifted(1); #expect(!r10)        // one cancelled
        let r11 = c.reset(); #expect(r11)           // UIKit resets the recogniser with one still counted
        #expect(!c.isDown)
        let r12 = c.reset(); #expect(!r12)
        let r13 = c.lifted(1); #expect(!r13)        // a stray lift after the reset changes nothing
        #expect(c.down == 0)
        let r14 = c.began(1); #expect(r14)          // the next contact starts again
    }
}
