import Foundation
import Testing
@testable import NibFormat

@Suite struct NibFormatConstantsTests {
    @Test func packageExtensionIsStable() {
        #expect(NibFormat.packageExtension == "nibnote")
        #expect(NibFormat.formatName == "nib.notebook")
        #expect(PageObjects.formatName == "nib.page.objects")
    }
}

/// Decodes JSON text as a generic value, for whole-document comparisons.
func json(_ text: String) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

func json(_ data: Data) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: data)
}

let fullManifest = """
{
  "format": "nib.notebook",
  "formatVersion": 3,
  "minReaderFormatVersion": 3,
  "id": "6F1C2D9E-0000-4000-8000-000000000000",
  "title": "Biology",
  "createdAt": "2026-11-06T21:00:00Z",
  "modifiedAt": "2026-11-06T21:30:00Z",
  "createdBy": { "app": "Nib", "appVersion": "0.1.0", "os": "iPadOS 26.1" },
  "cover": { "kind": "color", "rgba": "#2E5E4EFF" },
  "defaults": { "pageSize": { "w": 612, "h": 792 },
                "paper": { "kind": "template", "template": "lined", "spacing": 24, "rgba": "#FFFFFFFF", "lineRGBA": "#C9D3E0FF", "margin": 72 } },
  "pages": [
    { "id": "A1B2C3D4-0000-4000-8000-000000000001", "size": { "w": 612, "h": 792 },
      "paper": { "kind": "template", "template": "grid", "spacing": 20, "rgba": "#FFFFFFFF", "lineRGBA": "#D9D9D9FF" },
      "ink": "ink/A1B2C3D4-0000-4000-8000-000000000001.nibink", "inked": true, "inkContentVersion": 1,
      "objects": "objects/A1B2C3D4-0000-4000-8000-000000000001.json" },
    { "id": "C3D4E5F6-0000-4000-8000-000000000002", "size": { "w": 595.28, "h": 841.89 },
      "paper": { "kind": "pdf", "asset": "assets/9f86d0.pdf", "pageIndex": 3, "box": "crop" },
      "ink": "ink/C3D4E5F6-0000-4000-8000-000000000002.nibink", "inked": false },
    { "id": "D4", "size": { "w": 612, "h": 792 }, "paper": { "kind": "blank", "rgba": "#FFFFFFFF" },
      "ink": "ink/D4.nibink", "inked": true, "origin": "recovered" }
  ]
}
"""

@Suite struct ManifestCodingTests {
    @Test func roundTripIsExact() throws {
        let m = try NibJSON.decode(Manifest.self, from: Data(fullManifest.utf8))
        #expect(m.title == "Biology")
        #expect(m.pages.count == 3)
        #expect(m.pages[0].inked == true)
        #expect(m.pages[0].objects == "objects/A1B2C3D4-0000-4000-8000-000000000001.json")
        #expect(m.pages[1].paper.kind == .pdf)
        #expect(m.pages[1].paper.pageIndex == 3)
        #expect(m.pages[2].origin == .recovered)
        #expect(m.defaults.paper.template == .lined)
        #expect(m.cover?.rgba?.hex == "#2E5E4EFF")

        let encoded = try NibJSON.encode(m)
        #expect(try json(encoded) == json(fullManifest))
        #expect(try NibJSON.decode(Manifest.self, from: encoded) == m)
    }

    @Test func newManifestRoundTrips() throws {
        var m = Manifest(title: "New")
        m.pages = [m.makePage(), m.makePage(paper: .template(.dotted, spacing: 18)), m.makePage(paper: .blank, size: .a4)]
        let back = try NibJSON.decode(Manifest.self, from: NibJSON.encode(m))
        #expect(back == m)
        #expect(back.pages[0].ink == "ink/\(back.pages[0].id.rawValue).nibink")
        #expect(back.pages[2].size == .a4)
    }

    @Test func unknownFieldsArePreservedAtEveryLevel() throws {
        var doc = try json(fullManifest)
        guard case .object(var top) = doc,
              case .array(var pages) = top["pages"], case .object(var page0) = pages[0],
              case .object(var paper0) = page0["paper"], case .object(var cover) = top["cover"],
              case .object(var defaults) = top["defaults"], case .object(var createdBy) = top["createdBy"]
        else { Issue.record("fixture shape"); return }
        top["recordings"] = .array([.object(["id": .string("r1"), "duration": .number(12.5)])])
        page0["futurePageField"] = .object(["nested": .bool(true)])
        paper0["futurePaperField"] = .string("x")
        cover["gradient"] = .array([.string("#FF0000FF"), .string("#0000FFFF")])
        defaults["orientation"] = .string("landscape")
        createdBy["device"] = .string("iPad")
        page0["paper"] = .object(paper0)
        pages[0] = .object(page0)
        top["pages"] = .array(pages)
        top["cover"] = .object(cover)
        top["defaults"] = .object(defaults)
        top["createdBy"] = .object(createdBy)
        doc = .object(top)

        let data = try JSONEncoder().encode(doc)
        var m = try NibJSON.decode(Manifest.self, from: data)
        #expect(m.extra["recordings"] != nil)
        #expect(m.pages[0].extra["futurePageField"] == .object(["nested": .bool(true)]))
        // Editing a known field keeps every unknown one.
        m.title = "Renamed"
        let back = try json(NibJSON.encode(m))
        guard case .object(var expected) = doc else { return }
        expected["title"] = .string("Renamed")
        #expect(back == .object(expected))
    }

    @Test func unknownEnumValuesSurvive() throws {
        let text = """
        { "format": "nib.notebook", "id": "x", "title": "t", "createdAt": "2026-11-06T21:00:00Z",
          "cover": { "kind": "fabric", "pattern": "linen" },
          "pages": [ { "id": "p", "paper": { "kind": "music", "template": "staves" }, "origin": "imported" } ] }
        """
        let m = try NibJSON.decode(Manifest.self, from: Data(text.utf8))
        #expect(m.cover?.kind == .other("fabric"))
        #expect(m.pages[0].paper.kind == .other("music"))
        #expect(m.pages[0].paper.template == .other("staves"))
        #expect(m.pages[0].origin == .other("imported"))
        let back = try json(NibJSON.encode(m))
        #expect(back["cover"] == .object(["kind": .string("fabric"), "pattern": .string("linen")]))
        guard case .array(let pages) = back["pages"] else { Issue.record("pages"); return }
        #expect(pages[0]["origin"] == .string("imported"))
    }

    @Test func inkedDefaultsToFalseWhenAbsent() throws {
        let text = """
        { "format": "nib.notebook", "id": "x", "title": "t", "createdAt": "2026-11-06T21:00:00Z",
          "pages": [ { "id": "p" } ] }
        """
        let m = try NibJSON.decode(Manifest.self, from: Data(text.utf8))
        #expect(m.pages[0].inked == false)
        #expect(m.pages[0].ink == "ink/p.nibink")
        #expect(m.pages[0].origin == nil)
        #expect(m.pages[0].objects == nil)
    }

    /// Format version 3 (Nib's own ink file, no converter): a page entry that names a `.pkdrawing` (written before
    /// version 3) is read as the page's `.nibink`, not inked, without the PencilKit content version and checksum, so
    /// the page is blank and writable and the old file is never read. Fails before: the entry kept its `.pkdrawing`,
    /// `inked: true` and content version 4, so the old file was read as the page.
    @Test func legacyPencilKitPageIsReadAsABlankNibInkPage() throws {
        let text = """
        { "format": "nib.notebook", "formatVersion": 2, "minReaderFormatVersion": 0, "id": "x", "title": "t",
          "createdAt": "2026-11-06T21:00:00Z",
          "pages": [ { "id": "p", "ink": "ink/p.pkdrawing", "inked": true, "inkContentVersion": 4,
                       "inkSHA256": "abc", "objects": "objects/p.json" },
                     { "id": "q.conflict-0badf00d", "ink": "ink/q.conflict-0badf00d.pkdrawing", "inked": true },
                     { "id": "n", "ink": "ink/n.nibink", "inked": true, "inkContentVersion": 1 } ] }
        """
        let m = try NibJSON.decode(Manifest.self, from: Data(text.utf8))
        #expect(m.pages[0].ink == "ink/p.nibink")
        #expect(m.pages[0].inked == false && m.pages[0].inkContentVersion == nil && m.pages[0].inkSHA256 == nil)
        #expect(m.pages[0].objects == "objects/p.json")
        #expect(m.pages[1].ink == "ink/q.conflict-0badf00d.nibink" && m.pages[1].inked == false)
        #expect(m.pages[2].ink == "ink/n.nibink" && m.pages[2].inked && m.pages[2].inkContentVersion == 1)
        // Read and written as version 3 from here on: a version 2 reader opens it read-only.
        #expect(m.formatVersion == 3 && m.minReaderFormatVersion == 3)
        let back = try json(NibJSON.encode(m))
        #expect(back["formatVersion"] == .number(3) && back["minReaderFormatVersion"] == .number(3))
        #expect(try NibJSON.decode(Manifest.self, from: NibJSON.encode(m)) == m)
        #expect(Page.nibInkPath(forLegacy: "ink/p.nibink") == nil)
    }

    @Test func fractionalSecondDatesDecode() throws {
        let text = """
        { "format": "nib.notebook", "id": "x", "title": "t", "createdAt": "2026-11-06T21:00:00.250Z", "pages": [] }
        """
        let m = try NibJSON.decode(Manifest.self, from: Data(text.utf8))
        #expect(m.createdAt.timeIntervalSince1970.truncatingRemainder(dividingBy: 1) == 0.25)
    }

    @Test func missingRequiredFieldFails() {
        let text = #"{ "format": "nib.notebook", "title": "t", "pages": [] }"#
        #expect(throws: DecodingError.self) { try NibJSON.decode(Manifest.self, from: Data(text.utf8)) }
    }
}

@Suite struct VersionGateTests {
    func manifest(format: String = "nib.notebook", version: Int, minReader: Int) throws -> Manifest {
        let text = """
        { "format": "\(format)", "formatVersion": \(version), "minReaderFormatVersion": \(minReader),
          "id": "x", "title": "t", "createdAt": "2026-11-06T21:00:00Z", "pages": [] }
        """
        return try NibJSON.decode(Manifest.self, from: Data(text.utf8))
    }

    @Test func currentVersionIsWritable() throws {
        #expect(try manifest(version: 0, minReader: 0).access() == .readWrite)
    }

    @Test func newerWriterWithOldMinReaderIsWritable() throws {
        // Additive changes bump formatVersion only; old readers keep and rewrite the new fields.
        #expect(try manifest(version: 3, minReader: 0).access() == .readWrite)
    }

    @Test func newerMinReaderIsReadOnly() throws {
        // Nib's own ink file: this build reads and writes version 3.
        let access = try manifest(version: 5, minReader: 4).access()
        #expect(access == .readOnly(.newerFormat(required: 4, supported: NibFormat.currentVersion)))
        #expect(access.isReadOnly)
        #expect(try manifest(version: 4, minReader: 3).access(readerVersion: 3) == .readWrite)
        #expect(try manifest(version: 3, minReader: 2).access() == .readWrite)
        #expect(try manifest(version: 1, minReader: 1).access() == .readWrite)
    }

    @Test func unknownFormatIsReadOnly() throws {
        #expect(try manifest(format: "other.app", version: 0, minReader: 0).access() == .readOnly(.unknownFormat("other.app")))
    }

    @Test func objectsGate() throws {
        var o = PageObjects.empty(pageId: PageID("p"))
        #expect(o.access() == .readWrite)
        o.minReaderFormatVersion = 5
        #expect(o.access() == .readOnly(.newerFormat(required: 5, supported: PageObjects.currentVersion)))
    }
}

@Suite struct RGBATests {
    @Test func parsesAndNormalises() throws {
        let c = try #require(RGBA(hex: "#2e5e4e"))
        #expect(c.hex == "#2E5E4EFF")
        let comps = try #require(c.components)
        #expect(abs(comps.red - 46.0 / 255) < 1e-9)
        #expect(comps.alpha == 1)
        #expect(RGBA(red: 1, green: 0, blue: 0.5, alpha: 0).hex == "#FF008000")
    }

    @Test func rejectsBadHexButKeepsItInFiles() throws {
        #expect(RGBA(hex: "red") == nil)
        #expect(RGBA(hex: "#12345") == nil)
        #expect(RGBA(hex: "#GG0000FF") == nil)
        let decoded = try JSONDecoder().decode([RGBA].self, from: Data(#"["oklch(0.7 0.1 30)"]"#.utf8))
        #expect(decoded[0].hex == "oklch(0.7 0.1 30)")
        #expect(decoded[0].isValid == false)
        #expect(String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self) == #"["oklch(0.7 0.1 30)"]"#)
    }
}

@Suite struct PaperFormatCompatibilityTests {
    @Test func oldPaperAndCoverJSONStillDecode() throws {
        let old = ##"{"kind":"template","template":"lined","spacing":24,"rgba":"#FFFFFFFF","lineRGBA":"#C9D3E0FF","margin":72}"##
        let paper = try JSONDecoder().decode(Paper.self, from: Data(old.utf8))
        #expect(paper.template == .lined && paper.accentRGBA == nil && paper.extra.isEmpty)
        let cover = try JSONDecoder().decode(Cover.self, from: Data(##"{"kind":"color","rgba":"#2E5E4EFF"}"##.utf8))
        #expect(cover.design == nil && cover.variant == nil && cover.rgba == RGBA(hex: "#2E5E4EFF"))
    }

    @Test func newTemplatesAndCoverDesignRoundTrip() throws {
        for t in [Paper.Template.legal, .singleColumn, .singleColumnMix, .threeColumn] {
            let p = Paper.template(t, spacing: 20, accentRGBA: RGBA(hex: "#E59A9AFF"))
            let back = try JSONDecoder().decode(Paper.self, from: JSONEncoder().encode(p))
            #expect(back == p)
            #expect(Paper.Template(rawValue: t.rawValue) == t)
        }
        let c = Cover.design("journey", variant: "navy", rgba: RGBA(hex: "#1E2240FF")!)
        let data = try JSONEncoder().encode(c)
        #expect(try JSONDecoder().decode(Cover.self, from: data) == c)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"design\":\"journey\"") && text.contains("\"variant\":\"navy\""))
    }
}
