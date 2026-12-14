import NibShareInbox
import SwiftUI
import UIKit

/// Betternotes in the share sheet's app row (iPhone and iPad). One small sheet: what is being added, an
/// optional title, where it goes (the library or a folder; the last choice is remembered), Save and Cancel. Text and
/// links go to a Markdown note instead: an optional line to add above them and "Add to" (a new note in
/// the Inbox folder, or one of the library's Markdown notes; the last choice is remembered). Save
/// copies what the source app handed over into the App Group's share inbox (`ShareInbox`) and closes; Betternotes
/// imports it the next time it comes to the front. The extension never opens the library itself.
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: ShareSheet(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        model.finish = { [weak self] saved in
            guard let context = self?.extensionContext else { return }
            if saved {
                context.completeRequest(returningItems: nil)
            } else {
                context.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
            }
        }
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        Task { await model.load(items) }
    }
}

@Observable
final class ShareModel {
    enum Phase: Equatable {
        case loading, ready, saving
        case failed(String)
    }

    var phase = Phase.loading
    var title = ""
    var suggestedTitle = ""
    var summary = ""
    var isLink = false
    var folder = ""
    var folders: [String] = []
    /// Text and links: no files, so the share goes to a Markdown note.
    var isTextShare = false
    /// Text and links: the line typed above what was shared.
    var line = ""
    /// Text and links: the note to add to ("" for a new note in Inbox).
    var noteTarget = ""
    var notes: [ShareNoteChoice] = []
    /// Items that could not be added when others could.
    var note: String?
    @ObservationIgnored var finish: (Bool) -> Void = { _ in }
    @ObservationIgnored private var draft: ShareDraft?
    @ObservationIgnored private var result: ShareItemLoader.Result?
    @ObservationIgnored private let inbox = ShareInbox.shared

    func load(_ items: sending [NSExtensionItem]) async {
        guard let inbox, let draft = try? inbox.begin() else {
            phase = .failed("Betternotes can\u{2019}t receive items right now.")
            return
        }
        self.draft = draft
        folders = inbox.folders()
        let last = inbox.lastFolder ?? ""
        folder = folders.contains(last) ? last : ""
        notes = inbox.notes()
        let lastNote = inbox.lastNote ?? ""
        noteTarget = notes.contains { $0.path == lastNote } ? lastNote : ""
        let result = await ShareItemLoader(draft: draft).load(items)
        guard !result.isEmpty else {
            draft.discard()
            self.draft = nil
            phase = .failed((result.refused.first ?? .nothingToAdd).message)
            return
        }
        self.result = result
        summary = result.summary
        isLink = result.files.isEmpty && result.url != nil
        isTextShare = result.files.isEmpty
        suggestedTitle = result.suggestedTitle
        if let first = result.refused.first {
            note = result.refused.count == 1 ? first.message : "\(result.refused.count) items can\u{2019}t be added. \(first.message)"
        }
        if let leftOut = result.leftOut { note = [note, leftOut].compactMap { $0 }.joined(separator: " ") }
        phase = .ready
    }

    func save() {
        guard phase == .ready, let draft, let inbox, let result else { return }
        phase = .saving
        let typed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if isTextShare {
                let added = line.trimmingCharacters(in: .whitespacesAndNewlines)
                try draft.commit(ShareRecord(text: result.text, url: result.url, urlTitle: result.urlTitle,
                                             appendTo: noteTarget.isEmpty ? nil : noteTarget,
                                             line: added.isEmpty ? nil : added))
                self.draft = nil
                inbox.setLastNote(noteTarget.isEmpty ? nil : noteTarget)
            } else {
                try draft.nameFirstFile(typed)
                try draft.commit(ShareRecord(title: typed, text: result.text, url: result.url, urlTitle: result.urlTitle,
                                             folder: folder))
                self.draft = nil
                inbox.setLastFolder(folder)
            }
            ShareSavedSignal.post()
            finish(true)
        } catch let error as ShareError {
            phase = .failed(error.message)
        } catch {
            phase = .failed("Betternotes couldn\u{2019}t save this item.")
        }
    }

    func cancel() {
        draft?.discard()
        draft = nil
        finish(false)
    }
}

struct ShareSheet: View {
    @Bindable var model: ShareModel

    var body: some View {
        NavigationStack {
            Group {
                switch model.phase {
                case .loading:
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed(let message):
                    ContentUnavailableView {
                        Label("Can\u{2019}t Add", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message).accessibilityIdentifier("share.message")
                    }
                case .ready, .saving:
                    form
                }
            }
            .navigationTitle("Betternotes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.cancel() }.accessibilityIdentifier("share.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { model.save() }
                        .disabled(model.phase != .ready)
                        .accessibilityIdentifier("share.save")
                }
            }
        }
        .tint(Color(red: 0x11 / 255, green: 0x7B / 255, blue: 0xC5 / 255))
    }

    @ViewBuilder private var form: some View {
        if model.isTextShare { noteForm } else { fileForm }
    }

    /// Text and links: an optional line, then the note they go to.
    private var noteForm: some View {
        Form {
            Section {
                Label(model.summary, systemImage: icon)
                    .accessibilityIdentifier("share.summary")
                TextField("Add a line", text: $model.line, prompt: Text("Add a line (optional)"))
                    .accessibilityIdentifier("share.line")
            } footer: {
                if let note = model.note { Text(note) }
            }
            Section {
                Picker("Add to", selection: $model.noteTarget) {
                    Label("New Note in Inbox", systemImage: "square.and.pencil").tag("")
                    ForEach(model.notes, id: \.path) { choice in
                        Label {
                            VStack(alignment: .leading) {
                                Text(choice.title)
                                if !choice.folder.isEmpty {
                                    Text(choice.folder.split(separator: "/").joined(separator: " / "))
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        } icon: {
                            Image(systemName: "number")
                        }
                        .tag(choice.path)
                    }
                }
                .pickerStyle(.navigationLink)
                .accessibilityIdentifier("share.note")
            }
        }
    }

    private var fileForm: some View {
        Form {
            Section {
                Label(model.summary, systemImage: icon)
                    .accessibilityIdentifier("share.summary")
                TextField("Title", text: $model.title, prompt: Text(model.suggestedTitle))
                    .accessibilityIdentifier("share.title")
            } footer: {
                if let note = model.note { Text(note) }
            }
            Section {
                Picker("Save to", selection: $model.folder) {
                    Label("Library", systemImage: "books.vertical").tag("")
                    ForEach(model.folders, id: \.self) { path in
                        Label(path.split(separator: "/").joined(separator: " / "), systemImage: "folder").tag(path)
                    }
                }
                .pickerStyle(.navigationLink)
                .accessibilityIdentifier("share.folder")
            }
        }
    }

    private var icon: String {
        if model.isLink { return "link" }
        switch model.summary {
        case "Text": return "doc.text"
        case let s where s.contains("image"): return "photo.on.rectangle"
        default: return "doc"
        }
    }
}
