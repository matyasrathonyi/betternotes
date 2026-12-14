import CoreText
import Foundation
import NibFormat
@testable import NibTextLayout
import Testing

/// The named paragraph styles (`TextNamedStyles`): one table for the editor and the paginator.
@Suite struct NamedStyleTests {
    @Test func theStylesAreGoogleDocsListInOrder() {
        #expect(TextNamedStyles.all.map(\.name) == ["Normal text", "Title", "Subtitle", "Heading 1", "Heading 2", "Heading 3"])
        #expect(TextNamedStyles.all.map(\.type) == [.paragraph, .title, .subtitle, .heading1, .heading2, .heading3])
        #expect(TextNamedStyles.all.compactMap(\.shortcut) == ["0", "1", "2", "3"])
        #expect(TextNamedStyles.name(for: .bullet) == "Bulleted list")
        #expect(TextNamedStyles.name(for: .other("x")) == "Normal text")
    }

    @Test func thePaginatorTakesEachStylesLook() {
        let style = TextLayoutStyle.editor
        for named in TextNamedStyles.all {
            #expect(style.size(for: named.type) == named.size)
            #expect(style.isBold(named.type) == named.bold)
            #expect(style.spacing(for: named.type).before == named.spaceBefore)
            #expect(style.spacing(for: named.type).after == named.spaceAfter)
        }
        #expect(style.isSecondary(.subtitle))
        #expect(!style.isSecondary(.title))
        #expect(style.keepsWithNext(.subtitle))
    }

    @Test func aSubtitleAndASecondTitleLayOutInTheirStyle() {
        let doc = TextSamples.cells()
        let result = TextPaginator.paginate(doc, setup: .a4, mode: .splitLines)
        let blocks = result.layout.blocks
        let subtitle = blocks.first { $0.type == .subtitle }!
        let second = blocks.filter { $0.type == .title }.dropFirst().first!
        #expect(subtitle.unitHeights.first! < second.unitHeights.first!)
        #expect(second.spacingAfter == 11)
    }

    @Test func subtitleRoundTripsAndOlderNamesStay() throws {
        let block = TextBlock(id: "S", type: .subtitle, text: "Sub")
        let back = try JSONDecoder().decode(TextBlock.self, from: JSONEncoder().encode(block))
        #expect(back.type == .subtitle)
        #expect(TextBlockType(rawValue: "subtitle") == .subtitle)
    }
}
