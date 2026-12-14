import SwiftUI
import NibEditing
import NibFormat

/// The notebook's handwriting language (New Notebook > Language). Saved in the manifest's
/// notebook defaults as `recognitionLanguage` (`"auto"` or a BCP 47 code); readers that do not know
/// the key keep it as an unknown field. Handwriting recognition reads it per notebook and falls
/// back to Settings > Language when it is missing.
extension NotebookDefaults {
    static let recognitionLanguageKey = "recognitionLanguage"

    var recognitionLanguage: String? {
        get {
            if case .string(let code)? = extra[Self.recognitionLanguageKey] { return code }
            return nil
        }
        set { extra[Self.recognitionLanguageKey] = newValue.map(JSONValue.string) }
    }
}

/// `Language   Auto Detect ⌄`: a row of the New Notebook card that opens the Language popover.
struct NotebookLanguageRow: View {
    @Binding var language: String
    @State private var showsList = false

    var body: some View {
        Button { showsList = true } label: {
            HStack(spacing: 10) {
                Text("Language").foregroundStyle(.primary)
                Spacer(minLength: 12)
                Text(RecognitionLanguage.title(language)).foregroundStyle(.secondary).lineLimit(1)
                // Language opens below its chevron (arrow up), over the right of the sheet.
                Image(systemName: "chevron.down")
                    .font(.system(size: 15, weight: .light))
                    .foregroundStyle(.secondary)
                    .popover(isPresented: $showsList, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
                        LanguagePopover(language: $language) { showsList = false }
                            .frame(width: TemplatePopoverMetrics.width, height: TemplatePopoverMetrics.languageHeight)
                            .presentationBackground(Color(.systemGroupedBackground))
                            .presentationCompactAdaptation(.popover)
                    }
            }
            .frame(height: TemplateType.cardRow)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("newNotebook.language")
        .accessibilityValue(RecognitionLanguage.title(language))
    }
}

/// The Language popover: `Auto Detect`, then the languages iPadOS reads handwriting in, each in its
/// own name, with a check on the chosen one.
struct LanguagePopover: View {
    @Binding var language: String
    let close: () -> Void
    @State private var languages: [String] = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    choice(RecognitionLanguage.autoDetect)
                    ForEach(languages, id: \.self) { choice($0) }
                }
            }
            .listStyle(.insetGrouped)
            .environment(\.defaultMinListRowHeight, PopoverMetrics.rowHeight)
            .navigationTitle("Language")
            .navigationBarTitleDisplayMode(.inline)
        }
        .task { languages = await InstalledLanguagesView.supportedLanguages() }
    }

    private func choice(_ code: String) -> some View {
        Button {
            language = code
            close()
        } label: {
            HStack {
                Text(RecognitionLanguage.title(code)).foregroundStyle(Color.primary)
                Spacer()
                if code == language {
                    Image(systemName: "checkmark").foregroundStyle(Color.nibAccent).fontWeight(.semibold)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(code == language ? .isSelected : [])
        .accessibilityIdentifier("language.\(code)")
    }
}
