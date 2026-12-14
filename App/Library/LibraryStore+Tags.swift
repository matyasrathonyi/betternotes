import Foundation
import NibMarkdown
import NibStore
import NibVault

/// Tags across the library. Two homes, one meaning:
/// - Markdown notes keep their tags in the note, as Obsidian reads them (frontmatter `tags` and inline `#tags`). The
///   library reads them from its Markdown index (`VaultLibrary`); adding or removing one from the library writes only
///   the frontmatter `tags` list (`MarkdownTags`), and an inline `#tag` is never edited.
/// - Every other kind (notebook, whiteboard, Document, Hybrid Document, PDF, study set) keeps its tags in the synced
///   favourites files beside Recently Deleted (`FavoritesLog.tags`), keyed by manifest id, so they follow renames and
///   moves and reach the other devices; per tag the later change wins.
/// Folders carry no tags. Tags compare case folded, and `a` covers `a/b`.
extension LibraryStore {
    /// The key a package's tags are kept under; nil for folders and Markdown notes (which keep their own).
    func tagKey(_ item: LibraryItem) -> FavoriteKey? {
        guard !item.isFolder, !item.entry.isMarkdown else { return nil }
        return item.notebookID.map(FavoriteKey.document)
    }

    /// Whether the item can carry tags: a document whose manifest was read, or a Markdown note.
    func canTag(_ item: LibraryItem) -> Bool { item.entry.isMarkdown || tagKey(item) != nil }

    /// The item's tags, without `#`, one per spelling that folds the same.
    func tags(of item: LibraryItem) -> [String] {
        if item.isFolder { return [] }
        if item.entry.isMarkdown { return noteTags[item.entry.relativePath] ?? [] }
        return tagKey(item).flatMap { packageTags[$0] } ?? []
    }

    /// Every tag in the library with the number of items that carry it (case folded,
    /// a nested tag counting for each level). Items in the Trash are not counted.
    var tagCounts: [(name: String, count: Int)] {
        TagCounts.count(items.lazy.filter { !$0.isFolder }.map { self.tags(of: $0) }.filter { !$0.isEmpty })
    }

    /// `tagCounts` for lists that need identity (the iPad's sidebar).
    var tagRows: [TagRow] { tagCounts.map { TagRow(name: $0.name, count: $0.count) } }

    /// The items carrying `tag` or a tag nested below it.
    func items(tagged tag: String) -> [LibraryItem] {
        items.filter { item in !item.isFolder && tags(of: item).contains { MarkdownTags.matches($0, filter: tag) } }
    }

    /// A Markdown note's tag that is written only in its text (no frontmatter entry): the library leaves it there.
    func tagIsOnlyInText(_ tag: String, of item: LibraryItem) -> Bool {
        guard item.entry.isMarkdown, let note = VaultLibrary.library(root).index.notes[item.entry.relativePath] else { return false }
        let key = MarkdownTags.fold(tag)
        let hits = note.tags.filter { MarkdownTags.fold($0.name) == key }
        return !hits.isEmpty && hits.allSatisfy { $0.location != nil }
    }

    // MARK: Markdown notes

    /// Follows the library's Markdown index (`VaultLibrary.changed`): each note's tags, by library path.
    func observeNoteTags() {
        let vault = VaultLibrary.library(root)
        noteTagsObserver = NotificationCenter.default.addObserver(forName: VaultLibrary.changed, object: vault, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshNoteTags() }
        }
        refreshNoteTags()
    }

    func refreshNoteTags() {
        let index = VaultLibrary.library(root).index
        var next: [String: [String]] = [:]
        for (path, note) in index.notes where !note.tags.isEmpty {
            var seen = Set<String>()
            let names = note.tags.map(\.name).filter { seen.insert(MarkdownTags.fold($0)).inserted }
            if !names.isEmpty { next[path] = names }
        }
        if next != noteTags { noteTags = next }
    }

    // MARK: Kind switches

    /// A document switched kind in place (`followKindSwitch`): its tags go with it. Between packages the synced marks
    /// move (`FavoritesBook.replace`); to a Markdown note they are written into the note's frontmatter and leave the
    /// synced file; from a Markdown note its tags (frontmatter and inline, read before the switch) become the new
    /// package's marks.
    func followKindSwitchTags(from old: FavoriteKey, to new: FavoriteKey) {
        switch (old.path, new.path) {
        case (nil, let notePath?):
            let tags = favoritesBook.tags(old)
            guard !tags.isEmpty else { return }
            for tag in tags { favoritesBook.setTag(tag, on: false, for: old) }
            favoritesChanged()
            let url = root.documents.appending(path: notePath, directoryHint: .notDirectory)
            Task {
                do {
                    let written = try await MarkdownNotes.rewrite(url, io: io) { text in
                        try tags.reduce(text) { try MarkdownTags.adding($1, to: $0) }
                    }
                    VaultLibrary.library(root).noteSaved(url, text: written.text)
                    refreshNoteTags()
                } catch {
                    errorMessage = "The note\u{2019}s tags (\(tags.map { "#" + $0 }.joined(separator: " "))) could not be written into it."
                }
            }
        case (let notePath?, nil):
            let tags = noteTags[notePath] ?? []
            var changed = false
            for tag in tags { changed = favoritesBook.setTag(tag, on: true, for: new) || changed }
            if changed { favoritesChanged() }
        default:
            break // package to package: `FavoritesBook.replace` moved them with the star
        }
    }

    // MARK: Changing

    /// Adds `typed` (made into a tag Obsidian reads, `MarkdownTags.normalized`) to the item. Returns why it could not,
    /// for the tag sheet to show; nil when it was added (or was there already).
    func addTag(_ typed: String, to item: LibraryItem) async -> String? {
        guard let tag = MarkdownTags.normalized(typed) else {
            return "A tag needs a letter, and can hold letters, numbers, - , _ and /."
        }
        return await setTag(tag, on: true, for: item)
    }

    /// Removes `tag` (every spelling of it) from the item. A Markdown note that also has the tag written in its text
    /// keeps it there (the text is the person's own; `MarkdownTags.Removal`): the sheet says so.
    func removeTag(_ tag: String, from item: LibraryItem) async -> String? {
        await setTag(tag, on: false, for: item)
    }

    private func setTag(_ tag: String, on: Bool, for item: LibraryItem) async -> String? {
        if item.entry.isMarkdown {
            let url = item.url
            let inline = SendableBox(false), removed = SendableBox(false)
            do {
                let written = try await MarkdownNotes.rewrite(url, io: io) { text in
                    if on { return try MarkdownTags.adding(tag, to: text) }
                    let removal = try MarkdownTags.removing(tag, from: text)
                    inline.value = removal.stillInline
                    removed.value = removal.removed
                    return removal.text
                }
                // The note's tags count at once, before the next scan.
                VaultLibrary.library(root).noteSaved(url, text: written.text)
                refreshNoteTags()
                if inline.value {
                    return "\u{201C}#\(tag)\u{201D} is written in the note\u{2019}s text, so the note keeps it. Remove it there."
                }
                if !on, !removed.value {
                    return "\u{201C}#\(tag)\u{201D} is not in the note\u{2019}s tags list, so nothing was changed. Edit it in the note."
                }
                return nil
            } catch MarkdownTags.EditError.frontmatterNotEditable {
                return "The note\u{2019}s properties are written in a way Betternotes does not change. Edit its tags in the note."
            } catch MarkdownTags.EditError.invalidTag {
                return "A tag needs a letter, and can hold letters, numbers, - , _ and /."
            } catch MarkdownNotes.AppendError.notText {
                return "This note is not plain text, so its tags cannot be changed."
            } catch {
                return "The tag could not be saved. \(error.localizedDescription)"
            }
        }
        guard let key = tagKey(item) else { return "This item cannot be tagged." }
        if favoritesBook.setTag(tag, on: on, for: key) { favoritesChanged() }
        return nil
    }
}

/// One tag and its number of items.
struct TagRow: Identifiable, Hashable {
    let name: String
    let count: Int
    var id: String { name }
}

/// A value the note's coordinated write reports back (the write's closure runs on the file queue).
private nonisolated final class SendableBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
