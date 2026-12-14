import Foundation
import Testing
@testable import NibMarkdown

/// Frontmatter as Obsidian's Properties: what is read, and that every edit changes only the bytes of what it edits.
@Suite struct MarkdownPropertiesTests {
    static let tour = """
    ---
    title: Syntax tour
    tags:
      - sample
      - demo
    created: 2026-12-08
    rating: 4
    done: false
    ---
    # Heading one

    """

    func fm(_ text: String) throws -> (MarkdownDocument, MDFrontmatter) {
        let doc = MarkdownDocument(text)
        return (doc, try #require(MDFrontmatter.of(doc)))
    }

    func applied(_ text: String, _ e: MDEdit?) throws -> String {
        let e = try #require(e)
        return String(decoding: e.applied(to: Array(text.utf16)), as: UTF16.self)
    }

    static let caret = NSRange(location: 0, length: 0)

    @Test func readsObsidiansTypes() throws {
        let (_, f) = try fm(Self.tour)
        #expect(f.valid)
        #expect(f.properties.map(\.key) == ["title", "tags", "created", "rating", "done"])
        #expect(f.properties.map { MDPropertyType.of($0) } == [.text, .tags, .date, .number, .checkbox])
        #expect(f.properties[1].items == ["sample", "demo"])
        #expect(f.properties[0].text == "Syntax tour")
        #expect(f.bodyStart == (Self.tour as NSString).range(of: "# Heading").location)
    }

    @Test func readsQuotesFlowListsCommentsAndComplexValues() throws {
        let text = """
        ---
        # a comment line
        title: "Quoted: \\"yes\\"" # trailing comment
        single: 'it''s'
        aliases: [One, "Two, three"]
        nested:
          a: 1
        block: |
          line one
        empty:
        time: 2026-12-08T10:30
        url: https://example.com/a#b
        ---
        body
        """
        let (_, f) = try fm(text)
        #expect(f.valid)
        let byKey = Dictionary(uniqueKeysWithValues: f.properties.map { ($0.key, $0) })
        #expect(byKey["title"]?.text == "Quoted: \"yes\"")
        #expect(byKey["single"]?.text == "it's")
        #expect(byKey["aliases"]?.items == ["One", "Two, three"])
        #expect(MDPropertyType.of(byKey["aliases"]!) == .aliases)
        if case .complex = byKey["nested"]?.value {} else { Issue.record("nested map is complex") }
        if case .complex = byKey["block"]?.value {} else { Issue.record("block scalar is complex") }
        #expect(byKey["empty"]?.value == .empty)
        #expect(MDPropertyType.of(byKey["time"]!) == .datetime)
        #expect(byKey["url"]?.text == "https://example.com/a#b")
    }

    @Test func aLineItCannotPlaceIsInvalid() throws {
        let (_, f) = try fm("---\njust words\n---\nbody")
        #expect(!f.valid)
        let (_, g) = try fm("---\n- loose item\n---\n")
        #expect(!g.valid)
    }

    @Test func vaultTypesOverride() throws {
        let types = MDPropertyType.vaultTypes(json: Data(#"{"types":{"rating":"text","when":"datetime","x":"weird"}}"#.utf8))
        #expect(types == ["rating": .text, "when": .datetime])
        let (_, f) = try fm(Self.tour)
        #expect(MDPropertyType.of(f.properties[3], types: types) == .text)
    }

    // MARK: Edits change only their own bytes

    @Test func setTextKeepsEverythingElse() throws {
        let text = "---\ntitle: Old  # keep me\nother: x\n---\nbody"
        let (doc, f) = try fm(text)
        let out = try applied(text, f.setValue(0, "New title", type: .text, units: doc.units, selection: Self.caret))
        #expect(out == "---\ntitle: New title  # keep me\nother: x\n---\nbody")
    }

    @Test func setTextKeepsItsQuotes() throws {
        let text = "---\na: \"one\"\nb: 'two'\n---\n"
        let (doc, f) = try fm(text)
        #expect(try applied(text, f.setValue(0, "say \"hi\"", type: .text, units: doc.units, selection: Self.caret))
                == "---\na: \"say \\\"hi\\\"\"\nb: 'two'\n---\n")
        #expect(try applied(text, f.setValue(1, "it's", type: .text, units: doc.units, selection: Self.caret))
                == "---\na: \"one\"\nb: 'it''s'\n---\n")
    }

    @Test func textThatWouldReadAsAnotherTypeIsQuoted() throws {
        let text = "---\na: x\n---\n"
        let (doc, f) = try fm(text)
        for (value, written) in [("123", "\"123\""), ("true", "\"true\""), ("2026-01-02", "\"2026-01-02\""), ("a: b", "\"a: b\""),
                                 ("#tag", "\"#tag\""), ("plain words", "plain words"), ("null", "\"null\"")] {
            #expect(try applied(text, f.setValue(0, value, type: .text, units: doc.units, selection: Self.caret))
                    == "---\na: \(written)\n---\n")
        }
        // A number stays plain.
        #expect(try applied(text, f.setValue(0, "42", type: .number, units: doc.units, selection: Self.caret)) == "---\na: 42\n---\n")
    }

    @Test func emptyValueGetsAValueAndBack() throws {
        let text = "---\na:\nb: x\n---\n"
        let (doc, f) = try fm(text)
        let filled = try applied(text, f.setValue(0, "v", type: .text, units: doc.units, selection: Self.caret))
        #expect(filled == "---\na: v\nb: x\n---\n")
        let (doc2, f2) = try fm(filled)
        #expect(try applied(filled, f2.setValue(0, "", type: .text, units: doc2.units, selection: Self.caret)) == text)
    }

    @Test func checkboxTogglesOneWord() throws {
        let (doc, f) = try fm(Self.tour)
        let out = try applied(Self.tour, f.setValue(4, "true", type: .checkbox, units: doc.units, selection: Self.caret))
        #expect(out == Self.tour.replacingOccurrences(of: "done: false", with: "done: true"))
    }

    @Test func listItemsAddAndRemoveByLine() throws {
        let (doc, f) = try fm(Self.tour)
        let added = try applied(Self.tour, f.setItems(1, ["sample", "demo", "new one"], type: .tags, units: doc.units,
                                                      lineEnding: "\n", selection: Self.caret))
        #expect(added == Self.tour.replacingOccurrences(of: "  - demo\n", with: "  - demo\n  - new one\n"))
        let removed = try applied(Self.tour, f.setItems(1, ["demo"], type: .tags, units: doc.units, lineEnding: "\n",
                                                        selection: Self.caret))
        #expect(removed == Self.tour.replacingOccurrences(of: "  - sample\n", with: ""))
        let first = try applied(Self.tour, f.setItems(1, ["zero", "sample", "demo"], type: .tags, units: doc.units,
                                                      lineEnding: "\n", selection: Self.caret))
        #expect(first == Self.tour.replacingOccurrences(of: "  - sample\n", with: "  - zero\n  - sample\n"))
        // Replace one item: its line goes, the new one takes its place.
        let swapped = try applied(Self.tour, f.setItems(1, ["sample", "other"], type: .tags, units: doc.units,
                                                        lineEnding: "\n", selection: Self.caret))
        #expect(swapped == Self.tour.replacingOccurrences(of: "  - demo\n", with: "  - other\n"))
        let none = try applied(Self.tour, f.setItems(1, [], type: .tags, units: doc.units, lineEnding: "\n", selection: Self.caret))
        #expect(none == Self.tour.replacingOccurrences(of: "tags:\n  - sample\n  - demo\n", with: "tags:\n"))
    }

    @Test func listItemsKeepTheirIndentStyleAndComments() throws {
        let text = "---\nalias:\n- One # first\n# between\n- Two\n---\n"
        let (doc, f) = try fm(text)
        let out = try applied(text, f.setItems(0, ["One", "Two", "Three"], type: .aliases, units: doc.units, lineEnding: "\n",
                                               selection: Self.caret))
        #expect(out == "---\nalias:\n- One # first\n# between\n- Two\n- Three\n---\n")
    }

    @Test func flowListsChangeInPlace() throws {
        let text = "---\ntags: [a,  \"b c\"] # c\n---\n"
        let (doc, f) = try fm(text)
        #expect(try applied(text, f.setItems(0, ["a", "b c", "d"], type: .tags, units: doc.units, lineEnding: "\n", selection: Self.caret))
                == "---\ntags: [a,  \"b c\", d] # c\n---\n")
        #expect(try applied(text, f.setItems(0, ["b c"], type: .tags, units: doc.units, lineEnding: "\n", selection: Self.caret))
                == "---\ntags: [\"b c\"] # c\n---\n")
        #expect(try applied(text, f.setItems(0, ["a"], type: .tags, units: doc.units, lineEnding: "\n", selection: Self.caret))
                == "---\ntags: [a] # c\n---\n")
        #expect(try applied(text, f.setItems(0, [], type: .tags, units: doc.units, lineEnding: "\n", selection: Self.caret))
                == "---\ntags: # c\n---\n")
    }

    @Test func scalarAndEmptyBecomeBlockLists() throws {
        let text = "---\naliases: Solo\ntags:\n---\n"
        let (doc, f) = try fm(text)
        #expect(try applied(text, f.setItems(0, ["Solo", "Duo"], type: .aliases, units: doc.units, lineEnding: "\n", selection: Self.caret))
                == "---\naliases:\n  - Solo\n  - Duo\ntags:\n---\n")
        #expect(try applied(text, f.setItems(1, ["x"], type: .tags, units: doc.units, lineEnding: "\n", selection: Self.caret))
                == "---\naliases: Solo\ntags:\n  - x\n---\n")
    }

    @Test func crlfStaysCRLF() throws {
        let text = "---\r\ntags:\r\n  - a\r\n---\r\nbody"
        let (doc, f) = try fm(text)
        #expect(try applied(text, f.setItems(0, ["a", "b"], type: .tags, units: doc.units, lineEnding: "\n", selection: Self.caret))
                == "---\r\ntags:\r\n  - a\r\n  - b\r\n---\r\nbody")
        #expect(try applied(text, f.add(key: "new", units: doc.units, lineEnding: "\n", selection: Self.caret))
                == "---\r\ntags:\r\n  - a\r\nnew:\r\n---\r\nbody")
    }

    @Test func renameAndRemove() throws {
        let (doc, f) = try fm(Self.tour)
        _ = doc
        #expect(try applied(Self.tour, f.rename(3, to: "score", selection: Self.caret))
                == Self.tour.replacingOccurrences(of: "rating: 4", with: "score: 4"))
        #expect(try applied(Self.tour, f.rename(3, to: "my: key", selection: Self.caret))
                == Self.tour.replacingOccurrences(of: "rating: 4", with: "\"my: key\": 4"))
        #expect(try applied(Self.tour, f.remove(1, selection: Self.caret))
                == Self.tour.replacingOccurrences(of: "tags:\n  - sample\n  - demo\n", with: ""))
        // A quoted key reads back.
        let renamed = try applied(Self.tour, f.rename(3, to: "my: key", selection: Self.caret))
        let (_, g) = try fm(renamed)
        #expect(g.properties[3].key == "my: key")
    }

    @Test func addAndCreate() throws {
        let (doc, f) = try fm(Self.tour)
        #expect(try applied(Self.tour, f.add(key: "status", value: "draft", units: doc.units, lineEnding: "\n", selection: Self.caret))
                == Self.tour.replacingOccurrences(of: "done: false\n", with: "done: false\nstatus: draft\n"))
        let plain = "Just text\n"
        let created = try #require(MDFrontmatter.create(key: "tags", lineEnding: "\n", selection: NSRange(location: 4, length: 0)))
        #expect(try applied(plain, created) == "---\ntags:\n---\nJust text\n")
        #expect(created.selection.location == 4 + 14)
        // Only blank lines inside: they give way to the new line.
        let blank = "---\n\n---\n"
        let (bd, bf) = try fm(blank)
        #expect(try applied(blank, bf.add(key: "aliases", units: bd.units, lineEnding: "\n", selection: Self.caret)) == "---\naliases:\n---\n")
    }

    /// Every edit, applied to the tour and parsed again, leaves the other properties' bytes exactly as they were.
    @Test func otherPropertiesUntouched() throws {
        let (doc, f) = try fm(Self.tour)
        let edits: [MDEdit?] = [
            f.setValue(0, "Renamed", type: .text, units: doc.units, selection: Self.caret),
            f.setValue(2, "2027-01-01", type: .date, units: doc.units, selection: Self.caret),
            f.setValue(3, "5", type: .number, units: doc.units, selection: Self.caret),
            f.setItems(1, ["x"], type: .tags, units: doc.units, lineEnding: "\n", selection: Self.caret),
        ]
        for (k, e) in edits.enumerated() {
            let out = try applied(Self.tour, e)
            let (_, g) = try fm(out)
            let edited = [0, 2, 3, 1][k]
            for i in f.properties.indices where i != edited {
                let a = (Self.tour as NSString).substring(with: f.properties[i].lines)
                let b = (out as NSString).substring(with: g.properties[i].lines)
                #expect(a == b)
            }
        }
    }

    // MARK: Live Preview

    @Test func caretStaysOutOfProperties() throws {
        let doc = MarkdownDocument("---\ntitle: x\n---\nbody")
        #expect(MarkdownProperties.liveSelection(doc, NSRange(location: 5, length: 0)) == NSRange(location: 17, length: 0))
        #expect(MarkdownProperties.liveSelection(doc, NSRange(location: 2, length: 18)) == NSRange(location: 17, length: 3))
        #expect(MarkdownProperties.liveSelection(doc, NSRange(location: 5, length: 0), source: true) == NSRange(location: 5, length: 0))
        // Invalid YAML is shown as source: the caret may go in.
        let bad = MarkdownDocument("---\nwords only\n---\nbody")
        #expect(MarkdownProperties.liveSelection(bad, NSRange(location: 5, length: 0)) == NSRange(location: 5, length: 0))
    }

    @Test func propertiesHideInLivePreviewOnly() throws {
        let doc = MarkdownDocument("---\ntitle: x\n---\nbody")
        let fmBlock = doc.blocks[0]
        let away = MarkdownStyler.runs(for: fmBlock, units: doc.units, selection: NSRange(location: 17, length: 0), mode: .livePreview)
        #expect(away.allSatisfy { $0.style.syntax == .hiddenLine })
        let inside = MarkdownStyler.runs(for: fmBlock, units: doc.units, selection: NSRange(location: 5, length: 0), mode: .livePreview)
        #expect(inside.allSatisfy { $0.style.syntax == .none })
        let source = MarkdownStyler.runs(for: fmBlock, units: doc.units, selection: nil, mode: .source)
        #expect(source.allSatisfy { $0.style.syntax == .none })
        #expect(MarkdownStyler.blocksToRestyle(doc, from: NSRange(location: 17, length: 0), to: NSRange(location: 5, length: 0)) == [0])
    }

    @Test func typingTheThirdDashOpensProperties() throws {
        let doc = MarkdownDocument("--")
        let e = try #require(MarkdownKeys.edit(.typed("-"), doc, selection: NSRange(location: 2, length: 0), rules: .note))
        #expect(String(decoding: e.applied(to: doc.units), as: UTF16.self) == "---\n\n---\n")
        #expect(e.selection == NSRange(location: 4, length: 0))
        #expect(e.opensProperties)
        // With text below: the closing line goes above it.
        let below = MarkdownDocument("--\nbody")
        let b = try #require(MarkdownKeys.edit(.typed("-"), below, selection: NSRange(location: 2, length: 0), rules: .note))
        #expect(String(decoding: b.applied(to: below.units), as: UTF16.self) == "---\n\n---\nbody")
        // Not on another line, not when frontmatter would form anyway.
        #expect(MarkdownKeys.edit(.typed("-"), MarkdownDocument("x\n--"), selection: NSRange(location: 4, length: 0), rules: .note) == nil)
        #expect(MarkdownProperties.opening("-", MarkdownDocument("--\na: b\n---\n"), selection: NSRange(location: 2, length: 0),
                                           lineEnding: "\n") == nil)
    }

    @Test func keySuggestions() {
        #expect(MDFrontmatter.keySuggestions("", known: ["status"], existing: ["tags"]) == ["aliases", "cssclasses", "status"])
        #expect(MDFrontmatter.keySuggestions("s", known: ["status"], existing: []) == ["status", "aliases", "cssclasses", "tags"])
        #expect(MDFrontmatter.keySuggestions("ta", known: [], existing: []) == ["tags"])
    }
}

/// Bugs found in earlier versions, each held by a test.
@Suite struct MarkdownPropertiesReviewTests {
    func fm(_ text: String) throws -> (MarkdownDocument, MDFrontmatter) {
        let doc = MarkdownDocument(text)
        return (doc, try #require(MDFrontmatter.of(doc)))
    }

    func applied(_ text: String, _ e: MDEdit?) throws -> String {
        String(decoding: try #require(e).applied(to: Array(text.utf16)), as: UTF16.self)
    }

    static let caret = NSRange(location: 0, length: 0)

    @Test func flowItemsWithCommasOrBracketsAreQuoted() throws {
        let text = "---\naliases: [Foo]\n---\n"
        let (doc, f) = try fm(text)
        let out = try applied(text, f.setItems(0, ["Foo", "Smith, John", "a]b"], type: .aliases, units: doc.units, lineEnding: "\n",
                                               selection: Self.caret))
        #expect(out == "---\naliases: [Foo, \"Smith, John\", \"a]b\"]\n---\n")
        let (_, g) = try fm(out)
        #expect(g.valid && g.properties[0].items == ["Foo", "Smith, John", "a]b"])
    }

    @Test func aQuoteInsideAPlainValueKeepsTheComment() throws {
        let text = "---\ntitle: Rock 'n roll # best\n---\n"
        let (doc, f) = try fm(text)
        #expect(f.properties[0].text == "Rock 'n roll")
        #expect(try applied(text, f.setValue(0, "Jazz", type: .text, units: doc.units, selection: Self.caret))
                == "---\ntitle: Jazz # best\n---\n")
    }

    @Test func writtenItemsStayAsWritten() throws {
        let text = "---\ntags: [a, \"#b\", '']\n---\n"
        let (doc, f) = try fm(text)
        #expect(f.properties[0].allItems == ["a", "#b", ""])
        // Removing `a` from the written list keeps `"#b"` and the empty item byte for byte.
        #expect(try applied(text, f.setItems(0, ["#b", ""], type: .tags, units: doc.units, lineEnding: "\n", selection: Self.caret))
                == "---\ntags: [\"#b\", '']\n---\n")
    }

    @Test func renameToAnExistingKeyIsRefused() throws {
        let (_, f) = try fm("---\ntitle: a\nname: b\n---\n")
        #expect(f.rename(1, to: "Title", selection: Self.caret) == nil)
    }

    @Test func aQuotedValueOverTwoLinesKeepsItsHashLine() throws {
        let text = "---\ntitle: \"a\n  # b\"\nnext: x\n---\n"
        let (_, f) = try fm(text)
        #expect(f.properties.map(\.key) == ["title", "next"])
        #expect(try applied(text, f.remove(0, selection: Self.caret)) == "---\nnext: x\n---\n")
    }

    @Test func blockScalarKeepsItsHashLines() throws {
        let text = "---\nnotes: |\n  text\n  # heading\nnext: x\n---\n"
        let (doc, f) = try fm(text)
        #expect(f.properties.map(\.key) == ["notes", "next"])
        _ = doc
        #expect(try applied(text, f.remove(0, selection: Self.caret)) == "---\nnext: x\n---\n")
    }
}
