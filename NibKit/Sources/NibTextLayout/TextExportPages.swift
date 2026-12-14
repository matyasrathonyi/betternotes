import Foundation
import NibFormat

extension TextDocument {
    /// The blocks the editor shows: a collapsed toggle hides the blocks after it with a larger `indent`, as the editor
    /// does (`TextDocumentViewController.collapsedChildren`). Page view and PDF export paginate this.
    public var shown: TextDocument {
        var out = self
        var open: [Int] = []   // indents of the collapsed toggles still in force
        out.blocks = blocks.filter { b in
            while let last = open.last, last >= b.indent { open.removeLast() }
            let hidden = !open.isEmpty
            if !hidden, b.type == .toggle, b.collapsed == true { open.append(b.indent) }
            return !hidden
        }
        // The empty line the editor keeps after a last page break (where the caret goes) is not a page of its own:
        // the page view does not show it as one (its trailing empty paragraph has no characters).
        if let breakIndex = out.blocks.lastIndex(where: { $0.type == .pageBreak }),
           out.blocks[(breakIndex + 1)...].allSatisfy({ !$0.type.isAtomic && $0.text.isEmpty && $0.type != .title }) {
            out.blocks.removeSubrange((breakIndex + 1)...)
        }
        return out
    }
}

/// The pages PDF export writes: the same pagination as the page view (`.wholeBlocks`, `.pageView` style, the document's
/// page setup), so the PDF shows the page view's pages one for one, headers, footers and page numbers included. A
/// block taller than a page splits by lines, as on screen. `splitLines` breaks inside paragraphs too (orphan and widow
/// control), for denser print; it no longer matches the page view.
public enum TextExportPages {
    public static func paginate(_ doc: TextDocument, assets: TextAssets = .none, splitLines: Bool = false) -> PaginatedText {
        let shown = doc.shown
        return TextPaginator.paginate(shown, setup: PageSetup(doc.page), mode: splitLines ? .splitLines : .wholeBlocks,
                                      style: .pageView, assets: assets)
    }

    public static func pdf(_ doc: TextDocument, assets: TextAssets = .none, title: String? = nil, splitLines: Bool = false) -> Data {
        TextPageRenderer.pdf(paginate(doc, assets: assets, splitLines: splitLines), assets: assets, title: title)
    }
}
