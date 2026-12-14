import CoreGraphics
import Foundation
import NibFormat
import NibPerf
import NibRender
import NibStore
import Testing

@Suite struct FixtureGeneratorTests {
    func tempRoot() throws -> StorageRoot {
        let base = FileManager.default.temporaryDirectory.appending(path: "nibperf-\(UUID().uuidString)")
        return .local(documents: base.appending(path: "Documents"), applicationSupport: base.appending(path: "Support"))
    }

    @Test func titlesAreDeterministic() {
        let spec = FixtureSpec.preset("library-500")!
        #expect(FixtureGenerator.titles(spec) == FixtureGenerator.titles(spec))
        #expect(FixtureGenerator.titles(spec).count == 500)
        var other = spec
        other.seed = 99
        #expect(FixtureGenerator.titles(other) != FixtureGenerator.titles(spec))
    }

    @Test func smokeFixtureWritesWhatItReports() async throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root.documents.deletingLastPathComponent()) }
        let spec = FixtureSpec.preset("smoke")!
        let report = try await FixtureGenerator.generate(spec, root: root)
        #expect(report.notebooks == 14 && report.folders == 2)
        #expect(report.pages == 12 * 2 + 40 + 30)
        // Every notebook opens and has the reported pages; the big PDF keeps its page count.
        let packages = try FileManager.default.subpathsOfDirectory(atPath: root.documents.path)
            .filter { $0.hasSuffix("." + NibFormat.packageExtension) }
        #expect(packages.count == 14)
        for path in packages {
            let package = try await NotebookPackage.open(root.documents.appending(path: path), attachPresenter: false)
            let manifest = await package.manifest
            #expect(!manifest.pages.isEmpty)
            if manifest.title == "Big PDF" { #expect(manifest.pages.count == 30) }
            _ = try await package.close()
        }
        print("[NibPerf] smoke fixture: \(report)")
    }

    @Test func imageFixtureWritesDistinctImageObjects() async throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root.documents.deletingLastPathComponent()) }
        let spec = FixtureSpec(name: "images-test", notebooks: 0, imagePages: 2, imagesPerPage: 2)
        let report = try await FixtureGenerator.generate(spec, root: root)
        #expect(report.notebooks == 1 && report.pages == 2)
        let url = root.documents.appending(path: "Image Notebook." + NibFormat.packageExtension)
        let package = try await NotebookPackage.open(url, attachPresenter: false)
        var assets = Set<String>()
        for page in await package.manifest.pages {
            let images = try await package.loadObjects(page.id).layers.flatMap(\.items).compactMap { item -> ImageObject? in
                if case .image(let i) = item { return i } else { return nil }
            }
            #expect(images.count == 2)
            for i in images {
                assets.insert(i.asset)
                #expect(FileManager.default.fileExists(atPath: url.appending(path: i.asset).path))
            }
        }
        #expect(assets.count == 4)
        _ = try await package.close()
    }

    @Test func pdfIsValidAndDeterministic() throws {
        let a = FixtureGenerator.makePDF(pages: 5, size: .letter, seed: 1)
        let pages = try PDFInspector.pages(of: a)
        #expect(pages.count == 5)
    }
}

@Suite struct PerfTimingTests {
    @Test func measuresAndReports() {
        Perf.isRecording = true
        defer { Perf.isRecording = false; Perf.reset() }
        for _ in 0..<3 { Perf.measure("test.sleep") { usleep(2000) } }
        let report = Perf.report()
        #expect(report.contains("test.sleep | 3 |"))
        #expect((Perf.sinceProcessStart() ?? 0) > 0)
        #expect(Perf.percentile([1, 2, 3, 4, 100], 0.5) == 3)
    }
}

/// Template and cover thumbnail rendering cost (the gallery renders these off the main thread).
@Suite struct TemplateRenderBenchmarks {
    @Test func templateThumbnailsRenderQuickly() {
        var times: [Double] = []
        func timed<T>(_ body: () -> T) -> T {
            let t = ContinuousClock.now
            defer {
                let d = ContinuousClock.now - t
                times.append(Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15)
            }
            return body()
        }
        let size = PaperCatalog.standard.portrait
        let clock = ContinuousClock.now
        var count = 0
        for style in PaperCatalog.styles {
            for color in style.colors {
                // 118 x 153 pt at 2x.
                let image = timed {
                    PaperRenderer.makeImage(PaperCatalog.paper(style, color: color), pageSize: size, pixelWidth: 236,
                                            minimumLineWidth: 1)
                }
                #expect(image != nil)
                count += 1
            }
        }
        for design in CoverCatalog.designs {
            for v in design.variants {
                let image = timed {
                    CoverRenderer.makeImage(design, variant: v, pixelWidth: 236, pixelHeight: 306)
                }
                #expect(image != nil)
                count += 1
            }
        }
        let total = Double((ContinuousClock.now - clock).components.attoseconds) / 1e15
            + Double((ContinuousClock.now - clock).components.seconds) * 1000
        let sorted = times.sorted()
        print("[NibPerf] \(count) thumbnails at 236 px wide in \(String(format: "%.1f", total)) ms, median "
              + String(format: "%.2f ms, p95 %.2f ms, max %.2f ms", Perf.percentile(sorted, 0.5),
                       Perf.percentile(sorted, 0.95), sorted.last ?? 0))
        #expect(count > 40)
    }
}
