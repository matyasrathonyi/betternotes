import Testing
import NibEditing

@Suite struct TypeSelectTests {
    let titles = ["Mango", "apple", "Banana", "Cherry", "Kiwi", "\u{C9}clair"]

    @Test func prefixInNameOrderCaseAndAccentsIgnored() {
        #expect(TypeSelect.match("a", in: titles) == 1)
        #expect(TypeSelect.match("BAN", in: titles) == 2)
        #expect(TypeSelect.match("ec", in: titles) == 5)
        #expect(TypeSelect.match("m", in: titles) == 0)
    }

    @Test func noPrefixPicksTheNextNameOrTheLast() {
        // Nothing starts with "d": the next name after it (Finder).
        #expect(TypeSelect.match("d", in: titles) == 5)
        #expect(TypeSelect.match("zz", in: titles) == 0)
        #expect(TypeSelect.match("", in: titles) == nil)
        #expect(TypeSelect.match("a", in: []) == nil)
    }

    @Test func typedTextStartsOverAfterAPause() {
        var t = TypeSelect()
        #expect(t.add("b", at: 10) == "b")
        #expect(t.add("a", at: 10.4) == "ba")
        #expect(t.add("k", at: 11.6) == "k")
    }

    @Test func controlKeysAndALeadingSpaceAreNotTyped() {
        #expect(TypeSelect.accepts("a", continuing: false))
        #expect(!TypeSelect.accepts(" ", continuing: false))
        #expect(TypeSelect.accepts(" ", continuing: true))
        #expect(!TypeSelect.accepts("\r", continuing: true))
        #expect(!TypeSelect.accepts("\u{8}", continuing: true))
        #expect(!TypeSelect.accepts("\u{F700}", continuing: true))
        #expect(!TypeSelect.accepts("", continuing: true))
    }
}
