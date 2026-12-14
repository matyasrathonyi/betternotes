import SwiftUI
import NibFormat
import NibRender

/// The template sheet the editor opens for `Change Template` (More panel) and `More from Templates...`
/// (Add Page): a 712 pt sheet with `Cover` | `Paper` at the top, the preview, Size and Color, then the
/// gallery. Apply hands back a `TemplateSelection`; the caller stores it (`makePaper(in:)` copies an
/// imported file into the package first).
///
/// ```swift
/// let sheet = TemplateSheet(paper: page.paper, size: page.size, cover: manifest.cover) { selection in
///     Task {
///         let paper = try await selection.makePaper(in: package)
///         ... setPaper(paper), resize to selection.pageSize, and setCover(selection.cover) if selection.coverChanged
///     }
/// }
/// present(UIHostingController(rootView: sheet), animated: true)   // or TemplateSheet.hostingController(...)
/// ```
struct TemplateSheet: View {
    enum Tab: String { case cover, paper }

    let showsCover: Bool
    let assetRoot: URL?
    let onApply: (TemplateSelection) -> Void
    let onCancel: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var tab: Tab = .paper
    @State private var choice: PaperChoice
    @State private var color: PaperCatalog.PaperColor
    @State private var size: Size
    @State private var imported: [ImportedTemplate] = []
    @State private var design: CoverCatalog.Design
    @State private var variant: CoverCatalog.Variant
    @State private var coverOn: Bool
    @State private var coverTouched = false
    @State private var importError: String?
    @State private var edit = TemplateEditModel()

    /// - Parameters:
    ///   - paper, size: the current page's paper and size (the starting selection).
    ///   - cover: the notebook's cover, for the Cover tab; `showsCover: false` hides the tab.
    ///   - assetRoot: the package folder, so a PDF or image page previews correctly.
    ///   - startsOnCover: open on the Cover tab (Change Template on the cover page).
    init(paper: Paper, size: Size, cover: Cover?, showsCover: Bool = true, startsOnCover: Bool = false,
         assetRoot: URL? = nil, onCancel: @escaping () -> Void = {}, onApply: @escaping (TemplateSelection) -> Void) {
        _tab = State(initialValue: showsCover && startsOnCover ? .cover : .paper)
        self.showsCover = showsCover
        self.assetRoot = assetRoot
        self.onApply = onApply
        self.onCancel = onCancel
        let choice = PaperChoice(paper: paper)
        _choice = State(initialValue: choice)
        let stored = CustomPaperColors.shared.resolve(paper: paper.rgba, line: paper.lineRGBA) ?? PaperCatalog.defaultColor
        _color = State(initialValue: choice.style?.color(preferring: stored) ?? stored)
        _size = State(initialValue: size)
        let resolved = CoverCatalog.resolve(cover)
        let design = resolved?.0 ?? CoverCatalog.defaultDesign
        _design = State(initialValue: design)
        _variant = State(initialValue: resolved?.1 ?? design.variants[0])
        _coverOn = State(initialValue: cover != nil)
    }

    private var selection: TemplateSelection {
        TemplateSelection(paper: choice, color: color, size: size,
                          cover: coverOn ? design.cover(variant) : nil, coverChanged: coverTouched)
    }

    var body: some View {
        VStack(spacing: 0) {
            if edit.editing { TemplateEditHeader(edit: edit) } else { header }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !edit.editing {
                        HStack(alignment: .top, spacing: 30) {
                            if tab == .paper {
                                TemplatePreviewTile(caption: "PAPER", name: choice.name, selected: false,
                                                    identifier: "templateSheet.preview") {} art: {
                                    PaperChoiceArt(selection: selection, assetRoot: assetRoot)
                                }
                            } else {
                                TemplatePreviewTile(caption: "COVER", name: coverOn ? design.name : "No Cover",
                                                    selected: false, identifier: "templateSheet.preview") {} art: {
                                    CoverChoiceArt(design: design, variant: variant, on: coverOn)
                                }
                            }
                            VStack(alignment: .leading, spacing: 16) {
                                if tab == .cover {
                                    Toggle("Cover", isOn: Binding(get: { coverOn }, set: { coverOn = $0; coverTouched = true }))
                                        .font(.system(size: 17))
                                        .padding(.horizontal, 26)
                                        .frame(height: 50)
                                        .background(RoundedRectangle(cornerRadius: 22)
                                            .fill(TemplateType.cardColor))
                                        .accessibilityIdentifier("templateSheet.coverToggle")
                                }
                                TemplateSettingsCard(mode: tab == .paper ? .paper : .cover, size: $size,
                                                     style: choice.style, paperColor: $color, design: design,
                                                     variant: Binding(get: { variant },
                                                                      set: { variant = $0; coverTouched = true }),
                                                     coverOn: coverOn, showsSize: tab == .paper)
                            }
                            // The Size and Color card centred on the preview art (was 50).
                            .padding(.top, tab == .paper ? 87 : 36)
                        }
                        .padding(.horizontal, TemplateGalleryMetrics.inset)
                        .padding(.top, 8)

                        TemplateDivider().padding(.top, 23).padding(.bottom, TemplateType.dividerBottom)
                    }

                    if tab == .paper {
                        PaperTemplateGallery(choice: $choice, color: color, pageSize: size, imported: $imported,
                                             edit: edit, onImportError: { importError = $0 })
                    } else {
                        CoverTemplateGallery(design: Binding(get: { design }, set: { design = $0; coverTouched = true }),
                                             variant: Binding(get: { variant }, set: { variant = $0; coverTouched = true }),
                                             coverOn: Binding(get: { coverOn }, set: { coverOn = $0; coverTouched = true }),
                                             edit: edit)
                    }
                }
                .padding(.bottom, 30)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
        .background(TemplateType.sheetColor)
        .frame(idealWidth: 712, idealHeight: 766)
        .presentationSizing(.page.fitted(horizontal: true, vertical: false))
        .onChange(of: choice) { _, new in
            if let style = new.style { color = style.color(preferring: color) }
        }
        .alert("Can\u{2019}t Import Template", isPresented: Binding(get: { importError != nil },
                                                                 set: { if !$0 { importError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
    }

    private var header: some View {
        ZStack {
            if showsCover {
                Picker("Template", selection: $tab) {
                    Text("Cover").tag(Tab.cover)
                    Text("Paper").tag(Tab.paper)
                }
                .pickerStyle(.segmented)
                .frame(width: 140)
                .accessibilityIdentifier("templateSheet.tab")
            }
            HStack {
                SheetCircleButton(kind: .cancel, identifier: "templateSheet.cancel") {
                    onCancel()
                    dismiss()
                }
                Spacer()
                SheetCircleButton(kind: .confirm, identifier: "templateSheet.apply") {
                    onApply(selection)
                    dismiss()
                }
            }
        }
        // 44 pt circles 12 pt in from the sides, centred 33 pt under the sheet top; the
        // header keeps its 64 pt so the preview card stays at 127 pt.
        .padding(.horizontal, 12)
        .frame(height: 44)
        .padding(.top, 11)
        .padding(.bottom, 9)
    }
}

extension TemplateSheet {
    /// A hosting controller for UIKit callers: a 712 pt form sheet, the same width as New Notebook
    /// (a UIKit page sheet ignores the SwiftUI sizing and grows to the page width).
    static func hostingController(paper: Paper, size: Size, cover: Cover?, showsCover: Bool = true,
                                  startsOnCover: Bool = false, assetRoot: URL? = nil,
                                  onApply: @escaping (TemplateSelection) -> Void) -> UIViewController {
        let host = UIHostingController(rootView: TemplateSheet(paper: paper, size: size, cover: cover,
                                                               showsCover: showsCover, startsOnCover: startsOnCover,
                                                               assetRoot: assetRoot, onApply: onApply))
        host.modalPresentationStyle = .formSheet
        host.preferredContentSize = CGSize(width: 712, height: 766)
        return host
    }
}

/// The round Cancel (grey, X) and Done (pale blue, white check) buttons of Nib's sheet
/// headers: 44 pt circles (88 px at 2x; were 36 pt).
/// A sheet's close button in its bar (`ToolbarItem(placement: .cancellationAction)`). The Mac: SwiftUI's `dismiss()`
/// from a sheet's bar ran but the sheet stayed (until the app lost focus; Escape closed it at once), so it closes the
/// sheet in front as Escape does, by UIKit's dismissal, which SwiftUI follows. Elsewhere the circle and `action`.
struct SheetBarCloseButton: View {
    let identifier: String
    let action: () -> Void

    var body: some View {
        if InputStyleMode.isPointerFirst {
            Button { if !Self.closeFrontSheet() { action() } } label: { Image(barIcon: "xmark") }
                .accessibilityLabel("Close")
                .accessibilityIdentifier(identifier)
        } else {
            SheetCircleButton(kind: .cancel, identifier: identifier, action: action)
                .accessibilityLabel("Close")
        }
    }

    /// Dismisses the front-most presented controller of the key window; false when nothing is presented.
    static func closeFrontSheet() -> Bool {
        guard let window = MacMenu.keyWindowScene()?.keyWindow ?? UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return false }
        var top = window.rootViewController?.presentedViewController
        while let next = top?.presentedViewController { top = next }
        guard let top, let presenter = top.presentingViewController else { return false }
        presenter.dismiss(animated: true)
        return true
    }
}

struct SheetCircleButton: View {
    enum Kind { case cancel, confirm }
    let kind: Kind
    let identifier: String
    var enabled = true
    let action: () -> Void

    /// The cancel disc is #414445 on the #1A1D1E sheet (tertiarySystemFill drew it at #303234).
    static let cancelFill = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 65 / 255, green: 68 / 255, blue: 69 / 255, alpha: 1) : .tertiarySystemFill })

    var body: some View {
        Button(action: action) {
            Image(systemName: kind == .cancel ? "xmark" : "checkmark")
                .font(.system(size: 17, weight: kind == .cancel ? .medium : .semibold))
                .foregroundStyle(kind == .cancel ? Color.primary : Color.white)
                .frame(width: 44, height: 44)
                .background(Circle().fill(kind == .cancel ? Self.cancelFill : Color.nibConfirm))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityLabel(kind == .cancel ? "Cancel" : "Done")
        .accessibilityIdentifier(identifier)
    }
}
