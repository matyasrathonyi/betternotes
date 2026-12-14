import CoreGraphics
import Foundation
import NibFormat
import NibRender
import Testing

@Suite struct PaperCatalogTests {
    @Test func sizesMatchTheSizePopover() {
        #expect(PaperCatalog.sizes.map(\.name) == ["Betternotes Standard", "A3", "A4", "A5", "A6", "A7 (iPhone)", "Letter",
                                                    "Tabloid"])
        #expect(PaperCatalog.defaultSize.portrait == Size(w: 455, h: 588))
        #expect(PaperCatalog.tabloid.portrait == Size(w: 792, h: 1224))
        // Every named size is portrait when stored.
        for s in PaperCatalog.sizes { #expect(s.portrait.w < s.portrait.h) }
    }

    @Test func customSizesClampToTheAllowedRange() {
        #expect(PaperCatalog.customSize(width: 100, height: 9000) == Size(w: 200, h: 5000))
        #expect(PaperCatalog.customSize(width: 455.4, height: 588.6) == Size(w: 455, h: 589))
        #expect(PaperCatalog.customSize(width: .nan, height: 300) == Size(w: 200, h: 300))
    }

    @Test func sizeLabelsNameKnownSizesAndOrientation() {
        #expect(PaperCatalog.sizeLabel(Size(w: 455, h: 588)) == "Betternotes Standard, Portrait")
        #expect(PaperCatalog.sizeLabel(PaperCatalog.a4.size(.landscape)) == "A4, Landscape")
        #expect(PaperCatalog.sizeLabel(Size(w: 500, h: 700)) == "Custom, 500 x 700 pt")
        #expect(PaperCatalog.Orientation(of: Size(w: 800, h: 600)) == .landscape)
    }

    @Test func groupsHaveTheReferenceNamesAndOrder() {
        #expect(PaperCatalog.groups.map(\.name) == ["Everyday", "Notes", "Common", "Planner", "Graph Papers", "Music", "Enclosed"])
        #expect(PaperCatalog.essentials.styles.map(\.name)
                == ["Blank", "Dotted Paper", "Ruled Narrow", "Squared Paper", "Ruled Wide"])
        #expect(PaperCatalog.writingPapers.styles.map(\.name)
                == ["Cornell", "Legal", "Single Column Mix", "Single Column", "Three Column"])
        #expect(Set(PaperCatalog.styles.map(\.id)).count == PaperCatalog.styles.count)
        #expect(PaperCatalog.grid.extraColorCount == 1)
        #expect(PaperCatalog.ruledWide.extraColorCount == 2)
        #expect(PaperCatalog.blank.extraColorCount == 0)
    }

    @Test func coloursIncludeSpaceBlackAndMapLegacyValues() {
        #expect(PaperCatalog.allColors.prefix(4).map(\.name) == ["Yellow", "White", "Black", "Space black"])
        #expect(PaperCatalog.color(for: RGBA(hex: "#FBF7E9FF")) == PaperCatalog.yellow)
        #expect(PaperCatalog.color(for: RGBA(hex: "#2B2B2DFF")) == PaperCatalog.black)
        #expect(PaperCatalog.color(for: PaperCatalog.spaceBlack.paper) == PaperCatalog.spaceBlack)
        #expect(PaperCatalog.color(for: RGBA(hex: "#123456FF")) == nil)
        #expect(PaperCatalog.black.isDark && PaperCatalog.spaceBlack.isDark && !PaperCatalog.yellow.isDark)
        #expect(PaperCatalog.blank.color(preferring: PaperCatalog.spaceBlack) == PaperCatalog.yellow)
        #expect(PaperCatalog.grid.color(preferring: PaperCatalog.spaceBlack) == PaperCatalog.spaceBlack)
    }

    @Test func styleOfStoredPaperRoundTrips() {
        for style in PaperCatalog.styles {
            let paper = PaperCatalog.paper(style, color: PaperCatalog.white)
            #expect(PaperCatalog.style(of: paper) == style)
        }
        #expect(PaperCatalog.style(of: .pdf(asset: "a", pageIndex: 0)) == nil)
    }
}

@Suite struct WritingPaperGeometryTests {
    let size = Size(w: 455, h: 588)

    func geometry(_ style: PaperCatalog.Style) -> PaperGeometry {
        PaperGeometry(paper: PaperCatalog.paper(style, color: PaperCatalog.white), pageSize: size)
    }

    @Test func legalHasAnAccentMarginLine() {
        let g = geometry(PaperCatalog.legal)
        let accent = g.segments.filter { $0.role == .accent }
        #expect(accent.count == 1)
        #expect(accent[0].isVertical && accent[0].start.x == (455 * 0.14).rounded())
        #expect(g.ruleYs.count > 15)
    }

    @Test func columnPapersHaveHeaderAndInsets() {
        let styles: [PaperCatalog.Style] = [PaperCatalog.singleColumn, PaperCatalog.singleColumnMix,
                                            PaperCatalog.threeColumn]
        let inset: CGFloat = (455 * 0.07).rounded()
        for style in styles {
            let g = geometry(style)
            let header = g.segments.first { s in s.role == PaperGeometry.Segment.Role.structure && s.isHorizontal }!
            #expect(header.start.y == CGFloat(style.spacing * 3))
            for s in g.segments {
                let inside = s.start.x >= inset - 0.001 && s.end.x <= 455 - inset + 0.001 && s.end.y <= 588
                #expect(inside)
            }
        }
        let three = geometry(PaperCatalog.threeColumn)
        #expect(three.segments.filter { $0.role == .structure && $0.isVertical }.count == 2)
        let mix = geometry(PaperCatalog.singleColumnMix)
        #expect(mix.ruleXs.count > 5)
        #expect(mix.segments.filter { $0.role == .structure && $0.isHorizontal }.count == 2)
    }

    @Test func accentLineUsesTheAccentColour() throws {
        let paper = Paper.template(.legal, spacing: 24, margin: 50, rgba: .white, lineRGBA: .white,
                                   accentRGBA: RGBA(hex: "#FF0000FF")!)
        let image = try #require(PaperRenderer.makeImage(paper, pageSize: size, pixelWidth: 455))
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        var bytes = [UInt8](repeating: 0, count: 4)
        bytes.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: -50, y: -(image.height - 1 - 300), width: image.width, height: image.height))
        }
        #expect(bytes[0] > 200 && bytes[1] < 120)
    }
}

@Suite struct CoverCatalogTests {
    @Test func defaultIsJunctionMetro() {
        #expect(CoverCatalog.defaultDesign == CoverCatalog.junction)
        #expect(CoverCatalog.defaultVariant == CoverCatalog.metro)
        #expect(CoverCatalog.defaultDesign.variants[0] == CoverCatalog.metro)
    }

    @Test func storedCoversResolveAndFallBack() {
        let midnight = CoverCatalog.bow.variant(id: "midnight")
        let cover = CoverCatalog.bow.cover(midnight)
        #expect(cover.kind == .color && cover.rgba == midnight.base)
        let resolved = CoverCatalog.resolve(cover)
        #expect(resolved?.0 == CoverCatalog.bow && resolved?.1 == midnight)
        // A flat colour, image or no cover is not a design.
        #expect(CoverCatalog.resolve(.color(.white)) == nil)
        #expect(CoverCatalog.resolve(.image(asset: "a.png")) == nil)
        #expect(CoverCatalog.resolve(nil) == nil)
    }

    @Test func everyVariantRenders() throws {
        for design in CoverCatalog.designs {
            for v in design.variants {
                let image = try #require(CoverRenderer.makeImage(design, variant: v, pixelWidth: 40, pixelHeight: 52))
                #expect(image.width == 40)
            }
        }
    }
}
