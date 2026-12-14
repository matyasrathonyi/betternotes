import Foundation
import Testing
@testable import NibMarkdown

/// Edit > Transformations in a Markdown note change the text, never a link's target.
@Suite struct MarkdownCaseChangeTests {
    private func upper(_ s: String) -> String { MarkdownCaseChange.apply(s) { $0.uppercased() } }

    @Test func plainTextChangesWhole() {
        #expect(upper("hello world\nsecond line") == "HELLO WORLD\nSECOND LINE")
        #expect(MarkdownCaseChange.apply("one two") { $0.capitalized } == "One Two")
    }

    @Test func linkTargetsKeepTheirCase() {
        #expect(upper("see [the docs](https://Example.com/Path \"Title\") now")
                == "SEE [THE DOCS](https://Example.com/Path \"Title\") NOW")
        #expect(upper("![a picture](Attachments/Photo.png)") == "![A PICTURE](Attachments/Photo.png)")
        #expect(upper("mail <mailto:Ann@Example.com> or https://Site.org/Page.") == "MAIL <mailto:Ann@Example.com> OR https://Site.org/Page.")
        #expect(upper("[[Meeting Notes|the notes]] and [[Plain]]") == "[[Meeting Notes|THE NOTES]] AND [[PLAIN]]")
    }

    @Test func twoLinksAndTextBetween() {
        #expect(upper("[a](x/One.md) b [c](y/Two.md) d") == "[A](x/One.md) B [C](y/Two.md) D")
    }
}
