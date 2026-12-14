import CoreGraphics
import Foundation
import NibFormat
import NibRender
import Testing

@Suite struct PaperGeometryTests {
    @Test func linedSpacingIsExact() {
        let paper = Paper.template(.lined, spacing: 20)
        let g = PaperGeometry(paper: paper, pageSize: .letter)
        let ys = g.ruleYs
        #expect(ys.first == 60)
        #expect(ys.count > 30)
        for (a, b) in zip(ys, ys.dropFirst()) { #expect(abs((b - a) - 20) < 0.0001) }
        #expect(ys.last! <= 792 - 10)
        #expect(g.ruleXs.isEmpty)
        #expect(g.dots.isEmpty)
    }

    @Test func linedMarginAddsOneStructureLine() {
        let g = PaperGeometry(paper: .template(.lined, spacing: 24, margin: 72), pageSize: .letter)
        let structure = g.segments.filter { $0.role == .structure }
        #expect(structure.count == 1)
        #expect(structure[0].isVertical && structure[0].start.x == 72)
    }

    @Test func gridIsCenteredBothWays() {
        let g = PaperGeometry(paper: .template(.grid, spacing: 20), pageSize: .a4)
        let xs = g.ruleXs
        let ys = g.ruleYs
        for (a, b) in zip(xs, xs.dropFirst()) { #expect(abs((b - a) - 20) < 0.0001) }
        for (a, b) in zip(ys, ys.dropFirst()) { #expect(abs((b - a) - 20) < 0.0001) }
        // Same leftover on both edges.
        #expect(abs(xs.first! - (595.28 - xs.last!)) < 0.0001)
        #expect(abs(ys.first! - (841.89 - ys.last!)) < 0.0001)
    }

    @Test func dotsSitOnGridIntersections() {
        let size = Size.letter
        let dotted = PaperGeometry(paper: .template(.dotted, spacing: 20), pageSize: size)
        let grid = PaperGeometry(paper: .template(.grid, spacing: 20), pageSize: size)
        #expect(dotted.segments.isEmpty)
        #expect(dotted.dots.count == grid.ruleXs.count * grid.ruleYs.count)
        #expect(dotted.dots.first == CGPoint(x: grid.ruleXs.first!, y: grid.ruleYs.first!))
    }

    @Test func cornellHasHeaderCueAndSummary() {
        let g = PaperGeometry(paper: .template(.cornell, spacing: 24), pageSize: .letter)
        let structure = g.segments.filter { $0.role == .structure }
        #expect(structure.count == 3)
        let cue = structure.first { $0.isVertical }!
        #expect(abs(cue.start.x - (612 * 0.3).rounded()) < 0.0001)
        let summaryY = (792 - 792 * 0.2).rounded()
        #expect(structure.contains { $0.isHorizontal && $0.start.y == summaryY })
        #expect(g.ruleYs.allSatisfy { $0 > 72 && $0 < summaryY })
    }

    @Test func blankAndNonTemplatePapersHaveNoLines() {
        for paper in [Paper.blank, .template(.blank), .pdf(asset: "assets/x.pdf", pageIndex: 0),
                      Paper(kind: .template, template: .other("music"))] {
            let g = PaperGeometry(paper: paper, pageSize: .letter)
            #expect(g.segments.isEmpty && g.dots.isEmpty)
        }
    }

    @Test func catalogPapersMatchTheirStyles() {
        for style in PaperCatalog.styles {
            let paper = PaperCatalog.paper(style, color: PaperCatalog.yellow)
            #expect(paper.rgba == PaperCatalog.yellow.paper)
            if style.template == .blank {
                #expect(paper.kind == .blank)
            } else {
                #expect(paper.template == style.template)
                #expect(paper.spacing == style.spacing)
                #expect(paper.lineRGBA == PaperCatalog.yellow.line)
            }
        }
        let landscape = PaperCatalog.a4.size(.landscape)
        #expect(landscape.w == Size.a4.h && landscape.h == Size.a4.w)
    }
}

@Suite struct PaperRendererTests {
    /// RGBA bytes of one pixel, row 0 at the top.
    func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        var bytes = [UInt8](repeating: 0, count: 4)
        bytes.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            // Draw the image so that pixel (x, y) from the top lands on the single pixel.
            ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        }
        return bytes
    }

    /// A cover page draws the cover: a flat cover fills the page with its colour, a designed
    /// cover draws its design (not the plain paper colour everywhere).
    @Test func coverPaperDrawsTheCover() throws {
        let flat = try #require(PaperRenderer.makeImage(.cover(.color(RGBA(hex: "#204060FF")!)), pageSize: .letter, pixelWidth: 61))
        #expect(Array(pixel(flat, 30, 40).prefix(3)) == [0x20, 0x40, 0x60])
        let design = CoverCatalog.junction
        let cover = design.cover(design.variants[0])
        let image = try #require(PaperRenderer.makeImage(.cover(cover), pageSize: .letter, pixelWidth: 120))
        var colors = Set<[UInt8]>()
        for y in stride(from: 2, to: image.height, by: 7) { for x in stride(from: 2, to: 120, by: 7) { colors.insert(pixel(image, x, y)) } }
        #expect(colors.count > 1, "a designed cover is more than one colour")
    }

    @Test func rendersEveryCatalogPaperWithoutCrashing() {
        for style in PaperCatalog.styles {
            for color in style.colors {
                for size in PaperCatalog.sizes {
                    for orientation in PaperCatalog.Orientation.allCases {
                        let image = PaperRenderer.makeImage(PaperCatalog.paper(style, color: color),
                                                            pageSize: size.size(orientation), pixelWidth: 120,
                                                            minimumLineWidth: 0.5)
                        #expect(image != nil)
                    }
                }
            }
        }
    }

    @Test func linesLandWhereTheGeometrySays() throws {
        // One pixel per point, so geometry positions are pixel rows.
        let paper = Paper.template(.lined, spacing: 20, rgba: .white, lineRGBA: .black)
        let image = try #require(PaperRenderer.makeImage(paper, pageSize: .letter, pixelWidth: 612))
        #expect(image.height == 792)
        let firstLine = Int(PaperGeometry(paper: paper, pageSize: .letter).ruleYs[0])
        // A 0.75 pt line centered on y = 60 covers part of row 59 and row 60.
        let onLine = pixel(image, 300, firstLine)[0] < 200 || pixel(image, 300, firstLine - 1)[0] < 200
        #expect(onLine)
        // Halfway between two lines is paper.
        #expect(pixel(image, 300, firstLine + 10) == [255, 255, 255, 255])
        // Header band above the first line is paper.
        #expect(pixel(image, 300, 20) == [255, 255, 255, 255])
    }

    @Test func darkPaperFillsTheBackground() throws {
        let paper = PaperCatalog.paper(PaperCatalog.blank, color: PaperCatalog.dark)
        let image = try #require(PaperRenderer.makeImage(paper, pageSize: .a4, pixelWidth: 100))
        let p = pixel(image, 50, 50)
        #expect(p == [0x2C, 0x2C, 0x2E, 0xFF])
    }

    @Test func drawFitsAndCentersInsideRect() throws {
        // A wide rect: the page is pillarboxed and nothing is drawn outside its centered frame.
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try #require(CGContext(data: nil, width: 400, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.translateBy(x: 0, y: 100)
        ctx.scaleBy(x: 1, y: -1)
        PaperRenderer.draw(PaperCatalog.paper(PaperCatalog.blank, color: PaperCatalog.dark), pageSize: .letter,
                           in: ctx, rect: CGRect(x: 0, y: 0, width: 400, height: 100))
        let image = try #require(ctx.makeImage())
        #expect(pixel(image, 5, 50)[3] == 0)
        #expect(pixel(image, 200, 50)[3] == 255)
        #expect(pixel(image, 395, 50)[3] == 0)
    }
}
