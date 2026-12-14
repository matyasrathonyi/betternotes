import SwiftUI
import UIKit
import NibFormat
import NibRender

/// `Manage Notebook Templates`: the wide `Notebook Templates` modal with a round
/// Close, the `COVER` and `PAPER` previews, the `Cover` switch, Size and Color, and the template gallery
/// with `Edit`. Every change becomes the default for the next new notebook at once (no Save
/// button). The app menu opens it with `.notebookTemplatesSheet(isPresented:)`.
struct NotebookTemplatesView: View {
    enum Tab { case cover, paper }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var tab: Tab = .paper
    @State private var coverOn: Bool
    @State private var design: CoverCatalog.Design
    @State private var variant: CoverCatalog.Variant
    @State private var choice: PaperChoice
    @State private var paperColor: PaperCatalog.PaperColor
    @State private var size: Size
    @State private var imported: [ImportedTemplate] = []
    @State private var importError: String?
    @State private var edit = TemplateEditModel()

    init() {
        let d = NotebookTemplateDefaults.load()
        _coverOn = State(initialValue: d.coverOn)
        _design = State(initialValue: d.design)
        _variant = State(initialValue: d.variant)
        _choice = State(initialValue: .builtIn(d.style ?? PaperCatalog.defaultStyle))
        _paperColor = State(initialValue: d.color)
        _size = State(initialValue: d.size)
    }

    static func hostingController() -> UIViewController {
        let c = UIHostingController(rootView: NotebookTemplatesView())
        c.modalPresentationStyle = .formSheet
        c.preferredContentSize = CGSize(width: 712, height: 767)
        return c
    }

    private var selection: TemplateSelection {
        TemplateSelection(paper: choice, color: paperColor, size: size,
                          cover: coverOn ? design.cover(variant) : nil, coverChanged: true)
    }

    var body: some View {
        VStack(spacing: 0) {
            if edit.editing {
                TemplateEditHeader(edit: edit)
            } else {
                ZStack {
                    Text("Notebook Templates")
                        .font(.system(size: 17, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    HStack {
                        SheetCircleButton(kind: .cancel, identifier: "notebookTemplates.close") { dismiss() }
                            .accessibilityLabel("Close")
                            .macKeyboardShortcut(.cancelAction)
                        Spacer()
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 54)
                .padding(.top, 10)
            }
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
                        // The line at 392 pt, as in New Notebook.
                        TemplateDivider().padding(.top, 21).padding(.bottom, TemplateType.dividerBottom)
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
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
        .background(TemplateType.sheetColor)
        .frame(idealWidth: 712)
        .presentationSizing(.page.fitted(horizontal: true, vertical: false))
        .task {
            let d = NotebookTemplateDefaults.load()
            if d.customTemplateID != nil { choice = await d.paperChoice() }
        }
        .onChange(of: choice) { _, new in
            if let style = new.style { paperColor = style.color(preferring: paperColor) }
            save()
        }
        .onChange(of: paperColor) { save() }
        .onChange(of: size) { save() }
        .onChange(of: coverOn) { save() }
        .onChange(of: design) { save() }
        .onChange(of: variant) { save() }
        .alert("Can\u{2019}t Import Template", isPresented: Binding(get: { importError != nil },
                                                                 set: { if !$0 { importError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
    }

    private var previews: some View {
        HStack(alignment: .top, spacing: 0) {
            TemplatePreviewTile(caption: "COVER", name: coverOn ? design.name : "No Cover", selected: tab == .cover,
                                identifier: "notebookTemplates.tab.cover") { tab = .cover } art: {
                CoverChoiceArt(design: design, variant: variant, on: coverOn)
            }
            TemplatePreviewTile(caption: "PAPER", name: choice.name, selected: tab == .paper,
                                identifier: "notebookTemplates.tab.paper") { tab = .paper } art: {
                PaperChoiceArt(selection: selection)
            }
        }
    }

    private var settings: some View {
        // At Text Size Small the Cover card's top is level with the preview art, 54 pt under the
        // column's top, and 23 pt over the caption.
        VStack(alignment: .leading, spacing: 18) {
            Toggle("Cover", isOn: $coverOn)
                .font(.system(size: TemplateType.cardFont))
                .frame(height: TemplateType.cardRow)
                .padding(.horizontal, TemplateType.cardInset)
                .background(RoundedRectangle(cornerRadius: 22).fill(TemplateType.cardColor))
                .accessibilityIdentifier("notebookTemplates.coverToggle")
            TemplateSettingsCard(mode: tab == .paper ? .paper : .cover, size: $size, style: choice.style,
                                 paperColor: $paperColor, design: design, variant: $variant, coverOn: coverOn)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 54)
    }

    private func save() {
        var d = NotebookTemplateDefaults.load()
        d.record(coverOn: coverOn, design: design, variant: variant, paper: choice, color: paperColor, size: size)
        d.save()
    }
}

extension View {
    /// `Manage Notebook Templates` from the app menu.
    func notebookTemplatesSheet(isPresented: Binding<Bool>) -> some View {
        sheet(isPresented: isPresented) { NotebookTemplatesView() }
    }
}
