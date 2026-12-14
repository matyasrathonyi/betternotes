import CoreGraphics
import Foundation
import Testing
@testable import NibEditing

@Suite struct MacTabOrderTests {
    typealias S = MacTabOrder.Stop

    /// The library as the Mac draws it: sidebar list, the bar's Search and More, the control row (filter, + New,
    /// view), the items (owning their area, with an item's own menu button inside it).
    static let library: [S] = [
        S(region: 1, frame: CGRect(x: 306, y: 155, width: 55, height: 44)),   // 0 filter
        S(region: 1, frame: CGRect(x: 1119, y: 45, width: 36, height: 36)),   // 1 More
        S(region: 1, frame: CGRect(x: 286, y: 207, width: 883, height: 881), ownsArea: true), // 2 items
        S(region: 0, frame: CGRect(x: 0, y: 0, width: 286, height: 832)),     // 3 sidebar
        S(region: 1, frame: CGRect(x: 1062, y: 45, width: 40, height: 36)),   // 4 Search
        S(region: 1, frame: CGRect(x: 956, y: 155, width: 92, height: 44)),   // 5 + New
        S(region: 1, frame: CGRect(x: 1052, y: 155, width: 44, height: 44)),  // 6 view
        S(region: 1, frame: CGRect(x: 420, y: 450, width: 20, height: 20)),   // 7 an item's menu button
    ]

    @Test func sidebarThenBarThenControlRowThenItems() {
        #expect(MacTabOrder.order(Self.library) == [3, 4, 1, 0, 5, 6, 2])
    }

    @Test func stopsWithinTheToleranceAreOneRow() {
        // A 36 pt and a 44 pt button on one bar: centres 4 pt apart read left to right.
        let stops = [S(region: 1, frame: CGRect(x: 200, y: 87, width: 46, height: 44)),
                     S(region: 1, frame: CGRect(x: 100, y: 91, width: 36, height: 36)),
                     S(region: 1, frame: CGRect(x: 0, y: 140, width: 36, height: 36))]
        #expect(MacTabOrder.order(stops) == [1, 0, 2])
    }

    @Test func stepWrapsBothWays() {
        #expect(MacTabOrder.step(count: 3, from: nil, forward: true) == 0)
        #expect(MacTabOrder.step(count: 3, from: nil, forward: false) == 2)
        #expect(MacTabOrder.step(count: 3, from: 2, forward: true) == 0)
        #expect(MacTabOrder.step(count: 3, from: 0, forward: false) == 2)
        #expect(MacTabOrder.step(count: 3, from: 7, forward: true) == 0)
        #expect(MacTabOrder.step(count: 0, from: nil, forward: true) == nil)
    }
}
