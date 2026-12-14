import Foundation
import Testing
@testable import NibEditing

@Suite struct InputStyleTests {
    @Test func onlyTheMacIsPointerFirstByDefault() {
        #expect(InputStyle.resolve(device: .mac, arguments: []) == .pointer)
        #expect(InputStyle.resolve(device: .pad, arguments: ["Nib"]) == .touch)
        #expect(InputStyle.resolve(device: .phone, arguments: ["Nib"]) == .touch)
        #expect(InputStyle.resolve(device: .pad, arguments: ["Nib", "-NibPointerFirst", "NO"]) == .touch)
        #expect(InputStyle.resolve(device: .pad, arguments: ["Nib", "-NibPointerFirst"]) == .touch)
        for value in ["YES", "yes", "1", "true"] {
            #expect(InputStyle.resolve(device: .pad, arguments: ["Nib", "-NibPointerFirst", value]) == .pointer)
        }
        #expect(InputStyle.resolve(device: .mac, arguments: ["-NibPointerFirst", "NO"]) == .pointer)
    }

    @Test func pointerMenusAreMacSized() {
        // 22 pt macOS menu rows at the 77 % scale of the iPad idiom.
        #expect(abs(InputStyle.pointer.menu.rowHeight * 0.77 - 22) < 1)
        #expect(InputStyle.touch.menu.rowHeight >= 44)
        #expect(InputStyle.pointer.menu.rowHeight < InputStyle.touch.menu.rowHeight)
        let m = MenuMetrics.pointer
        for metrics in [MenuMetrics.pointer, .touch] { #expect(metrics.selectionCorner == metrics.corner - metrics.inset) }
        #expect(m.height(sections: [(true, 2), (false, 1)]) == m.headerHeight + 3 * m.rowHeight + 2 * m.inset)
    }
}

@Suite struct CommandMenuModelTests {
    static let sections = [
        CommandMenuModel.Section(title: "BASIC", rows: [
            .init(title: "Paragraph", keywords: ["text"]),
            .init(title: "Heading 1", keywords: ["h1", "title"]),
            .init(title: "Heading 2", keywords: ["h2"]),
            .init(title: "Bullet List"),
            .init(title: "Table"),
        ]),
        CommandMenuModel.Section(title: "MEDIA", rows: [
            .init(title: "Image"),
            .init(title: "Video", enabled: false),
        ]),
        CommandMenuModel.Section(title: "INLINE", rows: [
            .init(title: "Inline Equation", keywords: ["math"]),
            .init(title: "Date"),
        ]),
    ]

    func titles(_ m: CommandMenuModel) -> [String] { m.flat.map { m.row($0).title } }

    @Test func emptyQueryShowsEverySectionAndSelectsTheFirstRow() {
        let m = CommandMenuModel(sections: Self.sections)
        #expect(m.showsHeaders)
        #expect(m.shown.count == 3)
        #expect(m.flat.count == 9)
        #expect(m.selected == .init(section: 0, row: 0))
    }

    @Test func typingFiltersBestMatchFirst() {
        var m = CommandMenuModel(sections: Self.sections)
        m.setQuery("h")
        #expect(titles(m) == ["Heading 1", "Heading 2"])
        #expect(!m.showsHeaders)
        m.setQuery("head")
        #expect(titles(m) == ["Heading 1", "Heading 2"])
        m.setQuery("heading2")
        #expect(titles(m) == ["Heading 2"])
        m.setQuery("h1")
        #expect(titles(m) == ["Heading 1"])
        m.setQuery("list")
        #expect(titles(m) == ["Bullet List"])
        m.setQuery("eq")
        #expect(titles(m) == ["Inline Equation"])
        m.setQuery("TAB")
        #expect(titles(m) == ["Table"])
        #expect(m.pick.map { m.row($0).title } == "Table")
        // A title prefix beats a word prefix: "i" puts Image before Inline Equation (both prefixes, menu order) and
        // before rows that only contain an i.
        m.setQuery("i")
        #expect(titles(m).prefix(2) == ["Image", "Inline Equation"])
    }

    @Test func noMatchIsEmpty() {
        var m = CommandMenuModel(sections: Self.sections)
        m.setQuery("zzz")
        #expect(m.isEmpty)
        #expect(m.selected == nil)
        #expect(m.pick == nil)
    }

    @Test func arrowsWrapAndSkipDisabledRows() {
        var m = CommandMenuModel(sections: Self.sections)
        m.move(-1)
        #expect(m.pick.map { m.row($0).title } == "Date")
        m.move(-1)
        #expect(m.pick.map { m.row($0).title } == "Inline Equation")
        m.move(-1)   // Video is disabled
        #expect(m.pick.map { m.row($0).title } == "Image")
        m.move(1)
        m.move(1)
        m.move(1)
        #expect(m.pick.map { m.row($0).title } == "Paragraph")
    }

    @Test func hoverSelectsEnabledShownRowsOnly() {
        var m = CommandMenuModel(sections: Self.sections)
        m.select(.init(section: 1, row: 1))   // Video, disabled
        #expect(m.selected == .init(section: 0, row: 0))
        m.select(.init(section: 2, row: 1))
        #expect(m.selected == .init(section: 2, row: 1))
        m.setQuery("head")
        m.select(.init(section: 2, row: 1))   // not shown
        #expect(m.pick.map { m.row($0).title } == "Heading 1")
    }

    @Test func aDisabledOnlyMatchSelectsNothing() {
        var m = CommandMenuModel(sections: Self.sections)
        m.setQuery("vid")
        #expect(titles(m) == ["Video"])
        #expect(m.pick == nil)
    }
}
