import Foundation
import Testing
@testable import NibEditing

@Suite struct PhoneChromeTests {
    private let noInk = InkInputPolicy(allowsInk: false)

    @Test func theDefaultRowKeepsLassoTextAndImageAndFoldsTheRest() {
        let phone = PhoneChrome.row(noInk.filtered(ChromeLayout()))
        #expect(phone.toolsAtBottom)
        #expect(Array(phone.tools.prefix(2)) == [.text, .image])
        let folded = PhoneChrome.moreTools(phone)
        #expect(!folded.contains(.text) && !folded.contains(.image))
        #expect(Set(folded) == Set(phone.tools.dropFirst(2)))
        let slots = EditorToolbar.slots(layout: phone, overflow: PhoneChrome.overflow(phone), lastOverflow: nil,
                                        bar: PhoneChrome.barFolds)
        #expect(slots == [.item(.lasso), .divider, .item(.text), .item(.image), .moreTools])
    }

    @Test func textAndImageStayEvenWhenCustomizationHidThem() {
        let custom = ChromeLayout(tools: [.shapes, .stickyNote, .laser], accessories: [.timeKeeper])
        let phone = PhoneChrome.row(noInk.filtered(custom))
        #expect(phone.tools == [.text, .image, .shapes, .stickyNote, .laser])
        #expect(phone.accessories.isEmpty)
        #expect(PhoneChrome.moreTools(phone) == [.shapes, .stickyNote, .laser])
    }

    @Test func aRowWithOnlyTheKeptToolsStillOffersRecordAndAccessories() {
        let phone = PhoneChrome.row(ChromeLayout(tools: [.image, .text]))
        #expect(PhoneChrome.overflow(phone) == 0)
        let slots = EditorToolbar.slots(layout: phone, overflow: 0, lastOverflow: nil, bar: PhoneChrome.barFolds)
        #expect(slots == [.item(.lasso), .divider, .item(.text), .item(.image), .moreTools])
    }

    @Test func thePresentingLaserFoldsToo() {
        let phone = noInk.filtered(PhoneChrome.row(ChromeLayout()).presenting(true))
        #expect(PhoneChrome.moreTools(phone).last == .laser)
    }

    /// The row fits a 375 pt phone at its narrowest: Sidebar and Search left, Share and More right.
    @Test func theRowFitsThe375PointPhone() {
        let phone = PhoneChrome.row(noInk.filtered(ChromeLayout()))
        let slots = EditorToolbar.slots(layout: phone, overflow: PhoneChrome.overflow(phone), lastOverflow: nil,
                                        bar: PhoneChrome.barFolds)
        let available = EditorToolbar.available(row: 375, bar: PhoneChrome.barFolds.union([.share]))
            + EditorToolbar.pageButtonWidth + EditorToolbar.groupSpacing // Share stays in the bar
            - EditorToolbar.pageButtonWidth - EditorToolbar.groupSpacing // Editing Mode leaves it
        #expect(EditorToolbar.rowWidth(slots) <= available)
        #expect(!PhoneChrome.barFolds.contains(.search) && !PhoneChrome.barFolds.contains(.share))
    }

    @Test func theSwitcherShowsFromTwoTabs() {
        #expect(!PhoneChrome.switcherShown(tabCount: 1))
        #expect(PhoneChrome.switcherShown(tabCount: 2))
    }
}
