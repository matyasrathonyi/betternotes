import Foundation
import Testing
@testable import NibEditing

@Suite struct NarrowFitTests {
    @Test func aBarThatFitsKeepsItsWidth() {
        #expect(ObjectBarFit.width(content: 383, host: 1194) == 383)
        #expect(ObjectBarFit.width(content: 351, host: 375) == 351)
    }

    /// The text formatting bar (383 pt) on a 375 pt phone: 12 pt clear of each edge, the rest scrolls.
    @Test func aBarWiderThanThePhoneStopsTwelvePointsFromEachEdge() {
        #expect(ObjectBarFit.width(content: 383, host: 375) == 351)
        #expect(ObjectBarFit.width(content: 524, host: 430) == 406)
    }

    @Test func aWindowWithNoRoomLeavesTheBarAlone() {
        #expect(ObjectBarFit.width(content: 200, host: 0) == 200)
    }

    /// The iPad's 536 pt sheet less 16 pt each side: three cards (or four in UI tests) in one row, as before.
    @Test func theIPadSheetKeepsOneRow() {
        #expect(ExportCardRows.rows(count: 3, width: 504) == [3])
        #expect(ExportCardRows.rows(count: 4, width: 504) == [4])
    }

    /// A 375 pt phone (343 pt of cards): three cards of 104 pt stay in a row; four wrap two by two.
    @Test func thePhoneKeepsThreeCardsInARowAndWrapsFour() {
        #expect(ExportCardRows.rows(count: 3, width: 343) == [3])
        #expect(ExportCardRows.rows(count: 4, width: 343) == [2, 2])
        #expect(ExportCardRows.rows(count: 4, width: 398) == [2, 2])
    }

    /// A 320 pt Split View window (288 pt of cards): two and one.
    @Test func theNarrowestWindowWrapsThreeIntoTwoAndOne() {
        #expect(ExportCardRows.rows(count: 3, width: 288) == [2, 1])
        #expect(ExportCardRows.rows(count: 1, width: 288) == [1])
        #expect(ExportCardRows.rows(count: 0, width: 288) == [])
    }

    /// Every card is at least the minimum width in the rows given, and no row holds more than fits.
    @Test func noCardIsNarrowerThanTheMinimum() {
        for count in 1...5 {
            for width in stride(from: 100.0, through: 900, by: 7) {
                let rows = ExportCardRows.rows(count: count, width: width)
                #expect(rows.reduce(0, +) == count)
                for n in rows where n > 1 {
                    let card = (width - Double(n - 1) * ExportCardRows.spacing) / Double(n)
                    #expect(card >= ExportCardRows.minimumWidth, "count \(count) width \(width) row \(n)")
                }
            }
        }
    }
}
