import Foundation
import NibFormat

/// Word count for text documents: words, characters, and characters
/// without spaces. Words follow Unicode word segmentation (`NSString.enumerateSubstrings(.byWords)`, ICU), so
/// Hungarian accents stay inside words and Chinese or Japanese text without spaces is split into dictionary words;
/// characters are what a reader sees as one (grapheme clusters). Paragraph breaks are not characters.
public struct TextCounts: Sendable, Hashable {
    public var words: Int
    public var characters: Int
    public var charactersWithoutSpaces: Int

    public init(words: Int = 0, characters: Int = 0, charactersWithoutSpaces: Int = 0) {
        self.words = words
        self.characters = characters
        self.charactersWithoutSpaces = charactersWithoutSpaces
    }

    public static let zero = TextCounts()

    public static func + (a: TextCounts, b: TextCounts) -> TextCounts {
        TextCounts(words: a.words + b.words, characters: a.characters + b.characters,
                   charactersWithoutSpaces: a.charactersWithoutSpaces + b.charactersWithoutSpaces)
    }
}

public enum TextCount {
    /// One piece of text (a paragraph, a cell, a selection).
    public static func count(_ text: String) -> TextCounts {
        guard !text.isEmpty else { return .zero }
        let ns = text as NSString
        var words = 0
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byWords, .substringNotRequired]) { _, _, _, _ in
            words += 1
        }
        var characters = 0, visible = 0
        for ch in text where !ch.isNewline {
            characters += 1
            if !ch.isWhitespace { visible += 1 }
        }
        return TextCounts(words: words, characters: characters, charactersWithoutSpaces: visible)
    }

    /// The whole document: every block's text, table cells and column lines. Images (their alt text), dividers and
    /// tables of contents count nothing.
    public static func count(_ doc: TextDocument) -> TextCounts {
        doc.blocks.reduce(.zero) { $0 + count($1) }
    }

    public static func count(_ block: TextBlock) -> TextCounts {
        switch block.type {
        case .table: (block.rows ?? []).joined().reduce(.zero) { $0 + count($1) }
        case .columns: (block.columns ?? []).joined().reduce(.zero) { $0 + count($1.text) }
        default: block.type.isAtomic ? .zero : count(block.text)
        }
    }
}
