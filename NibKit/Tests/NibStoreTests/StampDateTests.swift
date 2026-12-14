import Foundation
import Testing
@testable import NibStore

/// Release QA C1: `Stamp.date` reads a snapshot folder's `yyyyMMdd-HHmmss` (SnapshotStore's listing). Its check took
/// any Unicode numeral (`Character.isNumber`), and `Int(...)!` then trapped on a name with non-ASCII digits.
@Suite struct StampDateTests {
    @Test func aStampReadsBackAsItsDate() {
        let date = Date(timeIntervalSince1970: 1_795_000_000)
        #expect(Stamp.date(Substring(Stamp.string(date))) == date)
    }

    @Test func nonASCIIDigitsAreNotADate() {
        // Full-width, Arabic-Indic and Devanagari digits: each `isNumber`, none parsed by `Int`.
        for name in ["２０２６１１１８-０９２３２２", "٢٠٢٦١١١٨-٠٩٢٣٢٢", "२०२६१११८-०९२३२२", "2026111８-092322"] {
            #expect(Stamp.date(Substring(name)) == nil, "\(name)")
        }
    }

    @Test func otherNamesAreNotADate() {
        for name in ["", "20261118-0923", "20261118_092322", "2026111x-092322", "²0261118-092322"] {
            #expect(Stamp.date(Substring(name)) == nil, "\(name)")
        }
    }
}
