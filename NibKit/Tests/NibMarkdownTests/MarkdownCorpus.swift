import Foundation

/// Generated Markdown notes covering every construct a Markdown note reads,
/// plus the edge cases: CRLF, no final newline, tabs, emoji, right-to-left text, unclosed constructs.
enum MarkdownCorpus {
    static let constructs: [String] = [
        "---\ntitle: Sample\ntags: [a, b]\ndate: 2026-12-08\n---\n",
        "# Heading 1\n", "## Heading 2 ##\n", "###### Six\n", "#nospace is a tag\n",
        "Setext one\n===\n", "Setext two\n---\n",
        "Plain paragraph with **bold text**, *italic text*, ~~struck text~~, ==highlighted text== and `inline code` in one line.\n",
        "***bold italic*** and __under bold__ and _under em_ and snake_case_word.\n",
        "A [markdown link](https://example.org/a_(b)) and <https://example.org> and https://example.org/x.\n",
        "Wiki [[Note]], [[Note|alias]], [[Note#Heading]], [[Note#^block1]] and #tag #project/alpha #123.\n",
        "Embed ![[sample.png]] and ![alt](attachments/sample.png) and ![[Note#Heading]].\n",
        "> quote line one\n> quote **two**\n",
        "> [!note] Callout title\n> Callout body.\n",
        "> [!warning]- Folded\n> hidden\n",
        "- bullet one\n- bullet two\n\t- nested\n* star\n+ plus\n",
        "1. one\n2. two\n10) ten\n",
        "- [ ] open task\n- [x] done task\n\t- [ ] nested task\n",
        "| Name | Count | Notes |\n| :--- | ----: | :---: |\n| a | 1 | **x** |\n| b `|` | 2 | y |\n",
        "```swift\nlet x = \"**not bold**\"\n```\n",
        "~~~\ntilde fence\n~~~\n",
        "````\n```\nnested\n```\n````\n",
        "Inline math $e^{i\\pi}+1=0$ and $5 and $ not math.\n",
        "$$\nx^2 + y^2\n$$\n",
        "$$ inline block $$\n",
        "Footnote ref[^1] and inline ^[a note].\n",
        "[^1]: The footnote text.\n",
        "Text with %%hidden comment%% inside.\n",
        "%%\nmulti line\ncomment\n%%\n",
        "Paragraph with block id ^abc-123\n",
        "---\n", "***\n", "___\n",
        "Escaped \\*not em\\* and \\[not link\\].\n",
        "<div>html stays source</div>\n",
        "Emoji 😀👩‍👩‍👧 **bold 🎉** and RTL שלום **עולם** مرحبا.\n",
        "Tabs\tinside\ttext and trailing spaces   \n",
        "Unclosed **bold and `code and [link(\n",
        "\n\n",
    ]

    static func note(lines target: Int, seed: UInt64 = 1) -> String {
        var rng = SplitMix(seed: seed)
        var out = ""
        var lines = 0
        var first = true
        while lines < target {
            var c = constructs[Int(rng.next() % UInt64(constructs.count))]
            if c.hasPrefix("---\ntitle") && !first { c = "Not frontmatter here.\n" }
            if first { c = constructs[0] }
            first = false
            out += c
            out += "\n"
            lines += c.filter { $0 == "\n" }.count + 1
        }
        return out
    }

    /// Every construct once, plus the edge-case line-ending variants.
    static var hostile: [String] {
        let all = constructs.joined(separator: "\n")
        return [
            all,
            all.replacingOccurrences(of: "\n", with: "\r\n"),
            String(all.dropLast()),
            all.replacingOccurrences(of: "\n", with: "\r"),
            "\u{FEFF}" + all,
            "",
            "#",
            "```",
            "---",
            "- [",
        ]
    }
}

struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
