import SwiftUI
import NibMarkdown
import NibStore

/// An item's tags, from its menu's Tags... row: the tags it carries, each with a remove button, and a
/// field that adds one, with the library's other tags offered as you type (Return adds what was typed; a click on an
/// offered tag adds it). Keyboard first on the Mac: the field has the keys when the sheet opens, Return adds, Escape closes.
/// Markdown notes write the change into the note's frontmatter `tags` list; a tag written in the note's text shows
/// with "In the text" and no remove button (the text is the person's own; LibraryStore+Tags.swift).
struct TagSheet: View {
    let store: LibraryStore
    let item: LibraryItem
    /// Runs once the sheet is gone (the editor gives the keys back to its text).
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""
    @State private var message: String?
    @State private var busy = false
    @FocusState private var fieldFocused: Bool

    private var current: [String] { store.tags(of: item) }

    /// The library's tags not on the item, matching what is typed (by prefix of the tag or of a nested part), most
    /// used first.
    private var suggestions: [(name: String, count: Int)] {
        let have = Set(current.map(MarkdownTags.fold))
        let query = MarkdownTags.fold(typed.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#")))
        return store.tagCounts
            .filter { !have.contains(MarkdownTags.fold($0.name)) }
            .filter { t in
                guard !query.isEmpty else { return true }
                let f = MarkdownTags.fold(t.name)
                return f.hasPrefix(query) || f.split(separator: "/").contains { $0.hasPrefix(query) }
            }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .prefix(8)
            .map { $0 }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Add a Tag", text: $typed)
                        .focused($fieldFocused)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(addTyped)
                        .submitLabel(.done)
                        .accessibilityIdentifier("tags.field")
                    ForEach(suggestions, id: \.name) { s in
                        Button { add(s.name) } label: {
                            HStack {
                                Label("#" + s.name, systemImage: "plus")
                                Spacer()
                                Text("\(s.count)").foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                        .accessibilityIdentifier("tags.suggestion.\(s.name)")
                    }
                } footer: {
                    if let message {
                        Text(message).accessibilityIdentifier("tags.message")
                    }
                }
                Section(item.title) {
                    if current.isEmpty {
                        Text("No Tags").foregroundStyle(.secondary).accessibilityIdentifier("tags.none")
                    }
                    ForEach(current, id: \.self) { tag in
                        HStack {
                            Text("#" + tag)
                            Spacer()
                            if store.tagIsOnlyInText(tag, of: item) {
                                Text("In the text").foregroundStyle(.secondary)
                            } else {
                                Button { remove(tag) } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Remove #\(tag)")
                                .accessibilityIdentifier("tags.remove.\(tag)")
                            }
                        }
                        .accessibilityIdentifier("tags.tag.\(tag)")
                    }
                }
            }
            .navigationTitle("Tags")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("tags.done")
                }
            }
        }
        // A sheet's size on the Mac and the iPad; the phone's sheet takes the screen it has (a minimum height pushed the
        // title and Done above the screen in landscape with the keyboard up).
        .frame(minWidth: PhoneLayout.isOn ? nil : 360, idealWidth: PhoneLayout.isOn ? nil : 400,
               minHeight: PhoneLayout.isOn ? nil : 380, idealHeight: PhoneLayout.isOn ? nil : 460)
        .onAppear { fieldFocused = true }
        .onDisappear { onClose?() }
        .accessibilityIdentifier("tags.sheet")
    }

    /// Return: the first suggestion when what is typed names it only partly, else what was typed.
    private func addTyped() {
        let text = typed.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        let exact = suggestions.first { MarkdownTags.fold($0.name) == MarkdownTags.fold(MarkdownTags.normalized(text) ?? text) }
        add(exact?.name ?? text)
    }

    private func add(_ tag: String) {
        // One change at a time; the field keeps the keys (disabling the form took them away).
        guard !busy else { return }
        busy = true
        Task {
            message = await store.addTag(tag, to: item)
            busy = false
            if message == nil { typed = "" }
            fieldFocused = true
        }
    }

    private func remove(_ tag: String) {
        guard !busy else { return }
        busy = true
        Task {
            message = await store.removeTag(tag, from: item)
            busy = false
            fieldFocused = true
        }
    }
}
