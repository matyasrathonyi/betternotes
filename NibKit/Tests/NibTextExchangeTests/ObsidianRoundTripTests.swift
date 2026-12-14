import Foundation
import NibFormat
@testable import NibTextExchange
import Testing

/// Obsidian-flavoured notes through Markdown -> document -> Markdown (ObsidianSyntax.swift). The corpus is generated
/// here from every Obsidian-flavoured construct; nothing is downloaded.
@Suite struct ObsidianRoundTripTests {
    /// SplitMix64: the same corpus on every run.
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// A generated note and the pieces of it that must come back byte for byte.
    struct Note {
        var text: String
        var exact: [String]
        var frontmatter: String?
    }

    /// Inline constructs: (source, kept byte for byte).
    static let inline: [String] = [
        "[[Note A]]", "[[Note B|shown name]]", "[[Note C#Heading two]]", "[[Note D#^block1]]", "![[image one.png]]",
        "![[Note E#Section]]", "#idea", "#project/alpha", "#to-do_list", "[^1]", "^[an inline footnote]",
        "%%a hidden comment%%", "%% spaced **comment** %%", "==highlighted words==", "$e^{i\\pi}+1=0$", "$a_1 * b_2$",
        "[[Note_with_underscores]]", "[[weird *stars* name]]",
    ]

    static let plainWords = ["alpha", "beta", "gamma", "delta", "the", "note", "costs $5 and $10", "a == b", "snake_case",
                             "C# code", "issue #12", "**bold**", "*italic*", "~~struck~~", "`code [[x]] ==y==`",
                             "[a link](https://example.com/a#b)"]

    static func sentence(_ rng: inout Seeded, exact: inout [String]) -> String {
        var words: [String] = []
        for _ in 0..<Int.random(in: 4...9, using: &rng) {
            if Int.random(in: 0..<3, using: &rng) == 0 {
                let c = inline.randomElement(using: &rng)!
                words.append(c)
                exact.append(c)
            } else {
                words.append(plainWords.randomElement(using: &rng)!)
            }
        }
        return words.joined(separator: " ")
    }

    static func note(_ seed: UInt64) -> Note {
        var rng = Seeded(state: seed)
        var exact: [String] = []
        var parts: [String] = []
        var frontmatter: String?
        if Bool.random(using: &rng) {
            let fm = "title: Note \(seed)\ntags: [sample, \"quoted: yes\"]\naliases:\n  - Other \(seed)\ncreated: 2026-12-08\ncssclasses: []"
            frontmatter = fm
            parts.append("---\n" + fm + "\n---")
        }
        if Bool.random(using: &rng) { parts.append("# Heading of \(seed)") }
        for _ in 0..<Int.random(in: 4...9, using: &rng) {
            switch Int.random(in: 0..<12, using: &rng) {
            case 0:
                parts.append("## Section " + sentence(&rng, exact: &exact))
            case 1:
                let items = (0..<3).map { _ in "- " + sentence(&rng, exact: &exact) }
                parts.append(items.joined(separator: "\n"))
            case 2:
                let a = sentence(&rng, exact: &exact), b = sentence(&rng, exact: &exact)
                parts.append("- [ ] \(a)\n- [x] \(b)")
                exact += ["- [ ] \(a)", "- [x] \(b)"]
            case 3:
                let callout = "> [!note] Callout \(seed)\n> First line with **bold** and [[Link]]\n>\n> Last line #tag"
                parts.append(callout)
                exact.append(callout)
            case 4:
                let callout = "> [!warning]- Folded title\n> Hidden body $x$ ==mark=="
                parts.append(callout)
                exact.append(callout)
            case 5:
                parts.append("$$\n\\sum_{i=1}^{n} i = \\frac{n(n+1)}{2}\n$$")
                exact.append("$$\n\\sum_{i=1}^{n} i = \\frac{n(n+1)}{2}\n$$")
            case 6:
                let comment = "%%\nA comment block\nover [[three]] lines\n%%"
                parts.append(comment)
                exact.append(comment)
            case 7:
                parts.append("[^1]: The footnote text with [[a link]].")
                exact += ["[^1]: The footnote text with [[a link]]."]
            case 8:
                let table = "| Name | Link |\n| --- | --- |\n| one | [[Note\\|alias]] |\n| two | #tag ==hi== |"
                parts.append(table)
                exact += ["[[Note\\|alias]]", "#tag", "==hi=="]
            case 9:
                let code = "```swift\nlet a = \"[[not a link]] ==not== $x$\"\n```"
                parts.append(code)
                exact.append(code)
            case 10:
                parts.append("1. " + sentence(&rng, exact: &exact) + "\n2. " + sentence(&rng, exact: &exact))
            default:
                parts.append(sentence(&rng, exact: &exact))
            }
        }
        return Note(text: parts.joined(separator: "\n\n") + "\n", exact: exact, frontmatter: frontmatter)
    }

    static let corpus: [UInt64] = Array(1...60)

    static func roundTrip(_ markdown: String) -> String {
        MarkdownExport.markdown(from: MarkdownImport.document(from: markdown, fallbackTitle: ""))
    }

    struct Shape: Equatable {
        var type: TextBlockType
        var text: String
        var runs: [TextRun]
        var indent: Int
        var checked: Bool?
        var language: String?
        var rows: [[String]]?
    }

    static func shapes(_ markdown: String) -> [Shape] {
        MarkdownImport.document(from: markdown, fallbackTitle: "").blocks.map {
            Shape(type: $0.type, text: $0.text, runs: $0.runs, indent: $0.indent, checked: $0.checked, language: $0.language,
                  rows: $0.rows)
        }
    }

    @Test(arguments: corpus)
    func keptSyntaxComesBackByteForByte(_ seed: UInt64) {
        let note = Self.note(seed)
        let out = Self.roundTrip(note.text)
        for piece in note.exact {
            #expect(out.contains(piece), "seed \(seed): lost \(piece.debugDescription)\n--- in\n\(note.text)\n--- out\n\(out)")
        }
        if let fm = note.frontmatter {
            #expect(out.hasPrefix("---\n" + fm + "\n---\n"), "seed \(seed): frontmatter\n\(out)")
        }
        for broken in ["\\[\\[", "\\#", "\\[^", "\\$e", "\\=\\=", "%%\\"] {
            #expect(!out.contains(broken), "seed \(seed): escaped \(broken)\n\(out)")
        }
    }

    @Test(arguments: corpus)
    func secondRoundTripChangesNothing(_ seed: UInt64) {
        let once = Self.roundTrip(Self.note(seed).text)
        #expect(Self.roundTrip(once) == once, "seed \(seed)")
        #expect(Self.shapes(once) == Self.shapes(Self.note(seed).text), "seed \(seed)")
    }

    @Test func constructsMapToTheEditor() {
        let md = """
        ---
        title: x
        ---

        # Title

        Text ==marked **bold**== and $x^2$ then [[Link|alias]] #tag.

        $$
        a^2 + b^2
        $$

        > [!tip] Head
        > body

        - [ ] open
        - [x] done
        """
        let doc = MarkdownImport.document(from: md, fallbackTitle: "")
        let types = doc.blocks.map(\.type)
        #expect(types == [.title, .code, .paragraph, .equation, .quote, .check, .check])
        #expect(doc.blocks[1].language == ObsidianSyntax.frontmatterLanguage)
        #expect(doc.blocks[1].text == "title: x")
        let p = doc.blocks[2]
        #expect(p.text == "Text marked bold and x^2 then [[Link|alias]] #tag.")
        let segs = InlineSegments.segments(text: p.text, runs: p.runs)
        #expect(segs.first { $0.text == "marked " }?.style.highlight == ObsidianSyntax.highlight)
        #expect(segs.first { $0.text == "bold" }?.style.highlight == ObsidianSyntax.highlight)
        #expect(segs.first { $0.text == "bold" }?.style.bold == true)
        #expect(segs.first { $0.text == "x^2" }?.style.equation == true)
        #expect(doc.blocks[3].text == "a^2 + b^2")
        #expect(doc.blocks[4].text == "[!tip] Head\nbody")
        #expect(doc.blocks[5].checked == false && doc.blocks[6].checked == true)

        let out = MarkdownExport.markdown(from: doc)
        #expect(out.hasPrefix("---\ntitle: x\n---\n\n# Title\n"))
        #expect(out.contains("Text ==marked **bold**== and $x^2$ then [[Link|alias]] #tag."))
        #expect(out.contains("$$\na^2 + b^2\n$$"))
        #expect(out.contains("> [!tip] Head\n> body"))
        #expect(out.contains("- [ ] open\n- [x] done"))
    }

    @Test func notMathNotHighlightNotTags() {
        let md = "Costs $5 and $10. a == b == c. C# and issue #12 and url https://x.y/#frag. `$code$` stays."
        let doc = MarkdownImport.document(from: md, fallbackTitle: "")
        let p = doc.blocks[1]
        #expect(p.text == "Costs $5 and $10. a == b == c. C# and issue #12 and url https://x.y/#frag. $code$ stays.")
        let segs = InlineSegments.segments(text: p.text, runs: p.runs)
        #expect(!segs.contains { $0.style.equation || $0.style.highlight != nil })
    }

    @Test func unclosedAndOddInputsStayText() {
        let cases: [(String, String)] = [
            ("[[open", "[[open"), ("==open", "==open"), ("$open", "$open"), ("%%open", "%%open"),
            ("> [!note", "[!note"), ("---\ntitle: no end", "title: no end"), ("[^ not]", "[^ not]"),
            ("$$\nno end", "no end"), ("\u{F0000} private use", "\u{F0000} private use"), ("==`a==`b", "==a==b"),
        ]
        for (md, expected) in cases {
            let doc = MarkdownImport.document(from: md, fallbackTitle: "")
            let text = doc.blocks.map(\.text).joined(separator: "\n")
            #expect(!text.unicodeScalars.contains { ObsidianSyntax.isToken($0) && $0.value != 0xF0000 }, "\(md)")
            #expect(text.contains(expected), "\(md) -> \(text)")
        }
    }

    /// Openings without closings, many of them on one line or one per line: the reader stays near linear.
    @Test(arguments: ["[[", "![[", "==a", "$a", "%%", "[^a", "`", "#t "])
    func hostileOpeningsStayFast(_ opening: String) {
        let line = String(repeating: opening + " ", count: 200_000)
        let lines = String(repeating: "$$\n%%\n", count: 50_000)
        let clock = ContinuousClock()
        let start = clock.now
        _ = ObsidianSyntax.protect(line)
        _ = ObsidianSyntax.protect(lines)
        let took = clock.now - start
        #expect(took < .seconds(20), "\(opening): \(took)")
    }

    // MARK: Word

    @Test func wordFromAnObsidianNote() throws {
        let folder = try TextConversionTests.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "Obsidian note.md")
        let md = """
        ---
        title: secret-frontmatter-value
        ---

        # Obsidian note

        Text ==marked== and $x^2$ and [[Link|alias]] #tag [^1] %%comment%%.

        > [!note] Callout title
        > Callout body

        - [ ] open task
        - [x] done task

        [^1]: The footnote.
        """
        try Data(md.utf8).write(to: url)
        let docx = try TextConversion.word(fromMarkdownAt: url).data
        let xml = try TextConversionTests.documentXML(docx)
        #expect(!xml.contains("secret-frontmatter-value"))
        #expect(xml.contains("[[Link|alias]]"))
        #expect(xml.contains("#tag"))
        #expect(xml.contains("<w:highlight") || xml.contains("<w:shd"))
        #expect(xml.contains("Callout title"))
        #expect(!xml.contains("\\["))
        let numbering = String(decoding: try DocxExportTests.parts(docx)["word/numbering.xml"] ?? Data(), as: UTF8.self)
        #expect(numbering.contains("\u{2610}") && numbering.contains("\u{2612}"))
        #if os(macOS)
        if FileManager.default.isExecutableFile(atPath: "/usr/bin/textutil") {
            let saved = folder.appending(path: "out.docx")
            try docx.write(to: saved)
            let txt = try DocxExportTests.textutil(saved, to: "txt")
            for line in ["Obsidian note", "[[Link|alias]]", "Callout body", "open task", "The footnote."] {
                #expect(txt.contains(line), "\(line)")
            }
            #expect(!txt.contains("secret-frontmatter-value"))
        }
        #endif
    }
}
