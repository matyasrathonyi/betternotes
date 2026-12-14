import Foundation

/// Edit > Transformations in a Markdown note (the Mac: Make Upper Case, Make Lower Case, Capitalize): the case changes
/// in the text people read, never in a link's target, which Live Preview hides and which may be case sensitive. Kept
/// as they are: an inline link's or image's destination (`](...)`), an autolink (`<https://...>`), a bare URL and an
/// internal link's target when the link shows an alias (`[[Target|alias]]`).
public enum MarkdownCaseChange {
    public static func apply(_ text: String, _ change: (String) -> String) -> String {
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        var kept: [NSRange] = []
        for pattern in keptPatterns {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in re.matches(in: text, range: all) where match.range(at: 1).location != NSNotFound {
                kept.append(match.range(at: 1))
            }
        }
        guard !kept.isEmpty else { return change(text) }
        kept.sort { $0.location < $1.location }
        var out = ""
        var at = 0
        for range in kept {
            let end = NSMaxRange(range)
            guard end > at else { continue }
            let start = max(range.location, at)
            if start > at { out += change(ns.substring(with: NSRange(location: at, length: start - at))) }
            out += ns.substring(with: NSRange(location: start, length: end - start))
            at = end
        }
        if at < ns.length { out += change(ns.substring(from: at)) }
        return out
    }

    /// Group 1 of each is kept.
    private static let keptPatterns = [
        #"\]\(([^)\n]*)\)"#,
        #"<([A-Za-z][A-Za-z0-9+.\-]*:[^>\s]*)>"#,
        #"\b([A-Za-z][A-Za-z0-9+.\-]*://[^\s<>()\[\]]+)"#,
        #"\[\[([^\]|\n]*)\|"#,
    ]
}
