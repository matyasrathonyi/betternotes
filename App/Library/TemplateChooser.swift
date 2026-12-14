import SwiftUI
import NibStore

/// What New from Template makes: a built-in or a user template, as a Markdown Note or a Document.
struct TemplateChoice {
    enum Source {
        case builtIn(NoteTemplates.BuiltIn)
        case user(NoteTemplates.UserTemplate)
    }
    let source: Source
    let asDocument: Bool

    /// Runs after the chooser's sheet is gone (the editor cannot be presented while it closes).
    @MainActor
    func create(store: LibraryStore, in folder: String, seam: EditorSeam) async {
        switch source {
        case .builtIn(let t): await store.create(from: t, asDocument: asDocument, in: folder, seam: seam)
        case .user(let t): await store.create(from: t, asDocument: asDocument, in: folder, seam: seam)
        }
    }
}

/// New from Template: the built-in templates and the files in the library's
/// `Templates` folder, made as a Markdown Note or a Document. Picking one closes the sheet; the library makes the note
/// in `onDismiss` (`picked`).
struct TemplateChooser: View {
    let store: LibraryStore
    @Binding var picked: TemplateChoice?
    @AppStorage("NibTemplateKindDocument") private var asDocument = false
    @State private var user: [NoteTemplates.UserTemplate] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Kind", selection: $asDocument) {
                        Text("Markdown Note").tag(false)
                        Text("Document").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityIdentifier("templates.kind")
                }
                Section("Built In") {
                    ForEach(NoteTemplates.builtInsShown(besides: user), id: \.name) { t in
                        row(t.name, symbol: "doc.text", id: "templates.builtIn.\(t.name)") {
                            pick(.builtIn(t))
                        }
                    }
                }
                let mine = user.filter { asDocument || $0.isMarkdown }
                Section {
                    ForEach(mine, id: \.url) { t in
                        row(t.name, symbol: t.isMarkdown ? "doc.plaintext" : "doc.richtext", id: "templates.user.\(t.name)") {
                            pick(.user(t))
                        }
                    }
                } header: {
                    Text("Your Templates")
                } footer: {
                    Text("Save as Template in a note\u{2019}s menu adds it here. Your templates are files in the \u{201C}\(NoteTemplates.folderName)\u{201D} folder of your library.")
                }
            }
            .navigationTitle("New from Template")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(role: .close) { dismiss() } label: { Label("Cancel", systemImage: "xmark") }
                        .accessibilityIdentifier("templates.cancel")
                }
            }
        }
        .presentationSizing(.form)
        .accessibilityIdentifier("templates.sheet")
        .onAppear { user = store.userTemplates() }
    }

    private func row(_ title: String, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func pick(_ source: TemplateChoice.Source) {
        picked = TemplateChoice(source: source, asDocument: asDocument)
        dismiss()
    }
}
