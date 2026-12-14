import NibMarkdown
import NibVault
import UIKit

/// The Mac: a wikilink to a note that does not exist yet keeps the link colour, its underline at 30 % (resolved links:
/// the full colour). Attributes only, and only once the vault's index is ready (before it, no link counts as
/// unresolved).
extension MarkdownNoteViewController {
    func installWikilinks() {
        NotificationCenter.default.addObserver(self, selector: #selector(vaultChangedForWikilinks(_:)),
                                               name: VaultLibrary.changed, object: nil)
    }

    /// The vault changed (a note made, renamed or deleted): wikilinks show whether they resolve now.
    @objc func vaultChangedForWikilinks(_ note: Notification) {
        guard styles.macInline, !loading, mode == .livePreview else { return }
        let blocks = document.blocks.indices.filter { i in document.blocks[i].tokens.contains { $0.kind == .wikilink } }
        guard !blocks.isEmpty else { return }
        restyle(blocks: blocks, selection: textView.selectedRange)
    }

    func layOutWikilinks(_ s: NSMutableAttributedString, blocks: some Sequence<Int>) {
        guard styles.macInline, mode == .livePreview else { return }
        var looked = false, vaultSource: (vault: VaultLibrary, source: String)?
        let u = document.units
        for i in blocks where i < document.blocks.count {
            let b = document.blocks[i]
            for t in b.tokens where t.kind == .wikilink {
                let r = NSRange(location: b.range.location + t.range.location, length: t.range.length)
                guard NSMaxRange(r) <= s.length, let target = VaultNote.wikilinkTarget(u, token: r), !target.isEmpty else { continue }
                if !looked {
                    // Once per pass: the vault of this note, when its index is ready.
                    looked = true
                    if let v = vault, v.isReady, let source = v.relativePath(of: file?.url ?? url) { vaultSource = (v, source) }
                }
                guard let vs = vaultSource else { return }
                if vs.vault.index.resolvePath(target, kind: .wikilink, from: vs.source) == nil {
                    s.addAttribute(.underlineColor, value: MarkdownAttributes.linkColor.withAlphaComponent(0.3), range: r)
                }
            }
        }
    }
}
