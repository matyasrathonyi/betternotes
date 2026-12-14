import SwiftUI
import NibEditing
import NibFormat
import NibRender
import NibStore

/// New Notebook sheet: Cancel and Done round buttons around the title, the
/// `COVER` and `PAPER` previews with the Name field and Cover switch beside them, the Size and Color card,
/// then the cover or paper template gallery for the selected preview.
struct NewNotebookSheet: View {
    enum Tab: String { case cover, paper }

    let store: LibraryStore
    let folder: String
    /// Done: the notebook being made (its URL, nil when it failed). The sheet closes at once; the presenter opens the
    /// notebook when both the sheet is gone and the package is made, so the two overlap instead of running in turn.
    let onCreating: (Task<URL?, Never>) -> Void
    /// Custom Size's `Create a Whiteboard.`: the presenter makes and opens it once this sheet is gone.
    let onWhiteboard: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var tab: Tab = .paper
    @State private var name = ""
    @State private var coverOn = true
    @State private var design = CoverCatalog.defaultDesign
    @State private var variant = CoverCatalog.defaultDesign.variants[0]
    @State private var choice = PaperChoice.builtIn(PaperCatalog.defaultStyle)
    @State private var paperColor = PaperCatalog.defaultColor
    @State private var size = PaperCatalog.defaultSize.portrait
    @State private var imported: [ImportedTemplate] = []
    @State private var importError: String?
    @State private var creating = false
    /// Template edit mode replaces the header and hides the top section.
    @State private var edit = TemplateEditModel()
    /// Handwriting language of the new notebook; starts at Settings > Language's default.
    @State private var language = EditorPreferences.current.defaultRecognitionLanguage

    static let placeholderTitle = "Untitled Notebook"
    /// DEBUG scene step `newnotebook:done`: Done with the sheet's current choices.
    static let debugDone = Notification.Name("NibDebugNewNotebookDone")
    /// DEBUG scene step `newnotebook:sheet`: the library shows the sheet as + New > Notebook does.
    static let debugShow = Notification.Name("NibDebugNewNotebookShow")

    /// Starts from the remembered defaults: the last notebook's choices, or Manage Notebook
    /// Templates. A saved custom template is restored by `.task` once its file is mapped.
    init(store: LibraryStore, folder: String, onWhiteboard: @escaping () -> Void = {},
         onCreating: @escaping (Task<URL?, Never>) -> Void) {
        self.store = store
        self.folder = folder
        self.onWhiteboard = onWhiteboard
        self.onCreating = onCreating
        let d = NotebookTemplateDefaults.load()
        _coverOn = State(initialValue: d.coverOn)
        _design = State(initialValue: d.design)
        _variant = State(initialValue: d.variant)
        _choice = State(initialValue: .builtIn(d.style ?? PaperCatalog.defaultStyle))
        _paperColor = State(initialValue: d.color)
        _size = State(initialValue: d.size)
    }

    private var selection: TemplateSelection {
        TemplateSelection(paper: choice, color: paperColor, size: size,
                          cover: coverOn ? design.cover(variant) : nil, coverChanged: true)
    }

    var body: some View {
        VStack(spacing: 0) {
            if edit.editing { TemplateEditHeader(edit: edit) } else { header }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if edit.editing {
                        Spacer().frame(height: 8)
                    } else {
                        if sizeClass == .compact {
                            VStack(spacing: 20) { previews; settings }
                                .padding(.horizontal, TemplateGalleryMetrics.inset)
                        } else {
                            HStack(alignment: .top, spacing: TemplateType.topGap) { previews; settings }
                                .padding(.leading, TemplateType.topLeading)
                                .padding(.trailing, TemplateType.topTrailing)
                        }
                        TemplateDivider().padding(.top, 17.5).padding(.bottom, TemplateType.dividerBottom)
                    }
                    if tab == .paper {
                        PaperTemplateGallery(choice: $choice, color: paperColor, pageSize: size, imported: $imported,
                                             edit: edit, onImportError: { importError = $0 })
                    } else {
                        CoverTemplateGallery(design: $design, variant: $variant, coverOn: $coverOn, edit: edit)
                    }
                }
                .padding(.top, 10)
                .padding(.bottom, 30)
            }
            // The bottom row also fades out above the sheet's rounded corners instead
            // of being cut by them.
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        }
        .background(TemplateType.sheetColor)
        // The Mac: the sheet holds the keyboard (the library page under it kept it) and Return creates the notebook;
        // the Name field takes the keyboard as usual (its Return submits, below).
        .background {
            if SettingsMac.isOn {
                MacKeyCatcher(keys: [.return]) { _ in if !creating && !edit.editing { create() } }.accessibilityHidden(true)
            }
        }
        // The sheet is 712 pt wide; compact width gets a full-height sheet. The Mac: a sheet of Mac size
        // (about 550 x 520 Mac points) over the window instead of a page sheet as tall as the window.
        .sheetIdealSize(width: 712, height: SettingsMac.isOn ? 680 : nil)
        .modifier(NewNotebookSizing())
        .interactiveDismissDisabled(creating)
        .environment(\.createWhiteboard, { createWhiteboard() })
        .onReceive(NotificationCenter.default.publisher(for: Self.debugDone)) { _ in
            #if DEBUG
            create()
            #endif
        }
        .task {
            let d = NotebookTemplateDefaults.load()
            if d.customTemplateID != nil { choice = await d.paperChoice() }
        }
        .onChange(of: choice) { _, new in
            if let style = new.style { paperColor = style.color(preferring: paperColor) }
        }
        .alert("Can\u{2019}t Import Template", isPresented: Binding(get: { importError != nil },
                                                                 set: { if !$0 { importError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
    }

    // MARK: Header

    private var header: some View {
        ZStack {
            Text("New Notebook")
                .font(.system(size: 17, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            HStack {
                SheetCircleButton(kind: .cancel, identifier: "newNotebook.cancel") { dismiss() }
                    .macKeyboardShortcut(.cancelAction)
                    .macHelp("Cancel (Esc)")
                Spacer()
                SheetCircleButton(kind: .confirm, identifier: "newNotebook.create", enabled: !creating) { create() }
                    .accessibilityLabel("Create")
                    .macHelp("Create (Return)")
            }
        }
        // 44 pt circles 12 pt in from the sides, centred 33 pt under the sheet top; the
        // header keeps its 64 pt so the preview card stays at 127 pt.
        .padding(.horizontal, 12)
        .frame(height: 44)
        .padding(.top, 11)
        .padding(.bottom, 9)
    }

    // MARK: Top section

    private var previews: some View {
        HStack(alignment: .top, spacing: 0) {
            TemplatePreviewTile(caption: "COVER", name: coverOn ? design.name : "No Cover", selected: tab == .cover,
                                identifier: "newNotebook.tab.cover") {
                tab = .cover
            } art: {
                CoverChoiceArt(design: design, variant: variant, on: coverOn)
            }
            TemplatePreviewTile(caption: "PAPER", name: choice.name, selected: tab == .paper,
                                identifier: "newNotebook.tab.paper") {
                tab = .paper
            } art: {
                PaperChoiceArt(selection: selection)
            }
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    Text("Name")
                    TextField(Self.placeholderTitle, text: $name)
                        .submitLabel(.done)
                        .onSubmit { if SettingsMac.isOn && !creating { create() } }
                        .accessibilityIdentifier("newNotebook.name")
                }
                .frame(height: TemplateType.cardRow)
                Divider()
                NotebookLanguageRow(language: $language)
                Divider()
                Toggle("Cover", isOn: $coverOn)
                    .frame(height: TemplateType.cardRow)
                    .accessibilityIdentifier("newNotebook.coverToggle")
            }
            .font(.system(size: TemplateType.cardFont))
            .padding(.horizontal, TemplateType.cardInset)
            .background(RoundedRectangle(cornerRadius: 22).fill(TemplateType.cardColor))

            TemplateSettingsCard(mode: tab == .paper ? .paper : .cover, size: $size, style: choice.style,
                                 paperColor: $paperColor, design: design, variant: $variant, coverOn: coverOn)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 11)
    }

    // MARK: Create

    /// Custom Size's `Create a Whiteboard.`: closes the sheet; the presenter makes and opens a whiteboard in the same
    /// folder (`createWhiteboard`) as soon as the sheet is gone, instead of after a fixed 350 ms.
    private func createWhiteboard() {
        guard !creating else { return }
        creating = true
        onWhiteboard()
        dismissAtOnce()
    }

    private func create() {
        guard !creating else { return }
        creating = true
        let title = name
        let selection = self.selection
        var remembered = NotebookTemplateDefaults.load()
        remembered.record(coverOn: coverOn, design: design, variant: variant, paper: selection.paper,
                          color: paperColor, size: size)
        remembered.save()
        // Timing log: from the Create button's touch-down (`TapClock`), as Quick Note from its row's.
        let touch = TapClock.take()
        if case .imported = selection.paper {
            FieldPerf.beginCreate("template", opens: true, touch: touch)
        } else {
            FieldPerf.beginCreate("notebook", opens: true, touch: touch)
        }
        let made = Self.make(store: store, folder: folder, title: title, selection: selection, language: language)
        #if DEBUG
        if LibraryStore.createWaitsOld {
            // Old order (paired before/after runs): the sheet stays up until the notebook is made.
            Task {
                _ = await made.value
                onCreating(made)
                dismiss()
            }
            return
        }
        #endif
        onCreating(made)
        dismissAtOnce()
    }

    /// The choices the sheet opens with: the remembered defaults, a saved custom template included, and
    /// Settings > Language's handwriting language. The onboarding start page's New notebook makes its notebook from
    /// these without showing the sheet, as Done on an untouched sheet would.
    static func remembered() async -> (selection: TemplateSelection, language: String) {
        let d = NotebookTemplateDefaults.load()
        let choice: PaperChoice = d.customTemplateID != nil
            ? await d.paperChoice() : .builtIn(d.style ?? PaperCatalog.defaultStyle)
        let selection = TemplateSelection(paper: choice, color: d.color, size: d.size,
                                          cover: d.coverOn ? d.design.cover(d.variant) : nil, coverChanged: true)
        return (selection, EditorPreferences.current.defaultRecognitionLanguage)
    }

    /// Makes the notebook Done asks for in `folder` (an imported template's file is copied in before the editor
    /// opens). Shared by the sheet and the onboarding start page's New notebook.
    static func make(store: LibraryStore, folder: String, title: String, selection: TemplateSelection,
                     language: String) -> Task<URL?, Never> {
        let paper: Paper
        if case .imported(let t) = selection.paper {
            paper = t.paper(background: .white)
        } else {
            paper = selection.builtInPaper ?? .blank
        }
        var defaults = NotebookDefaults(pageSize: selection.pageSize, paper: paper)
        defaults.recognitionLanguage = language
        return Task { @MainActor () -> URL? in
            let url = await store.createNotebook(title: title, cover: selection.cover, defaults: defaults, in: folder)
            if let url, case .imported(let t) = selection.paper {
                // The manifest already points at the content-addressed asset path; copy the file in (before the
                // editor opens, which draws the paper from it).
                do {
                    let package = try await NotebookPackage.open(url)
                    _ = try await package.importAsset(t.data, ext: t.ext)
                    _ = try await package.close()
                    FieldPerf.mark("templateAsset")
                } catch {
                    // The sheet is gone by now: the library's alert says it.
                    store.errorMessage = "Can\u{2019}t import the template: \(error.localizedDescription)"
                }
            }
            return url
        }
    }

    /// Done and `Create a Whiteboard.`: the sheet goes without its closing slide (about 550 ms) so the
    /// new document's editor rises straight away. Cancel and swipe-down keep the system animation.
    private func dismissAtOnce() {
        // The name field's keyboard goes in the same frame as the sheet: an animated keyboard dismissal held the
        // sheet on screen (benchmark: the first change about 475 ms after the confirm tap with the keyboard up).
        #if DEBUG
        let keyboardOld = LibraryStore.createCutOld
        #else
        let keyboardOld = false
        #endif
        if !keyboardOld {
            UIView.performWithoutAnimation {
                _ = UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        }
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { dismiss() }
        SheetRelease.dismissing()
    }
}

/// The sheet's size: a page sheet fitted to its width on the iPad, a sheet fitted to its ideal size on the Mac.
private struct NewNotebookSizing: ViewModifier {
    func body(content: Content) -> some View {
        if SettingsMac.isOn {
            content.presentationSizing(.fitted)
        } else {
            content.presentationSizing(.page.fitted(horizontal: true, vertical: false))
        }
    }
}
