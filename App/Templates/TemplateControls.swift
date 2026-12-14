import SwiftUI
import NibFormat
import NibRender

// MARK: Preview tiles

/// `COVER` / `PAPER` preview: caption above, 136x176 art, name below; the selected one sits on a lighter
/// card with a blue underline (New Notebook sheet and the template sheet).
struct TemplatePreviewTile<Art: View>: View {
    let caption: String
    let name: String
    let selected: Bool
    let identifier: String
    let action: () -> Void
    @ViewBuilder let art: () -> Art

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                Text(caption)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(height: 20)
                art()
                    .frame(width: 136, height: 176)
                    .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
                    .padding(.top, 9.5)
                Text(name)
                    .font(.system(size: TemplateType.previewName))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
                    .padding(.top, 9.5)
            }
            // The caption and the art stay
            // where they were. The card is 160 x 253.5 pt, its top 2.5 pt higher
            // than before, corner 24 (was 249 tall, corner 19.5).
            .padding(.top, 10)
            .padding(.bottom, 11)
            .frame(width: 160)
            .background(RoundedRectangle(cornerRadius: 22.5)
                .fill(selected ? TemplateType.cardColor : Color.clear))
            .overlay(alignment: .bottom) {
                Capsule().fill(Color.nibAccent)
                    .frame(width: 52, height: 3)
                    .opacity(selected ? 1 : 0)
                    .offset(y: 3)
            }
            .padding(.top, 13.5)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(caption.capitalized), \(name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}

/// The page shown in a preview tile: built-in paper, an imported file, or the page's own paper.
struct PaperChoiceArt: View {
    let selection: TemplateSelection
    var assetRoot: URL?

    var body: some View {
        Group {
            switch selection.paper {
            case .imported(let t):
                ImportedTemplateThumbnail(template: t)
            case .existing(let p):
                PaperPreview(paper: p, pageSize: selection.size, assetRoot: assetRoot)
            case .builtIn:
                PaperThumbnail(paper: selection.previewPaper, pageSize: selection.size)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

/// A cover preview: the design in its variant, or a dashed outline when the cover is off.
struct CoverChoiceArt: View {
    let design: CoverCatalog.Design
    let variant: CoverCatalog.Variant
    let on: Bool

    var body: some View {
        if on {
            CoverDesignThumbnail(design: design, variant: variant)
                .clipShape(NotebookCover.shape(136))
                .overlay(CoverRim(variant: variant, shape: NotebookCover.shape(136)))
        } else {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
    }
}

// MARK: Settings card

/// The grouped card under `PAPER TEMPLATES` / `COVER TEMPLATES`: Size and Color rows opening popovers.
struct TemplateSettingsCard: View {
    enum Mode { case paper, cover }

    let mode: Mode
    @Binding var size: Size
    // Paper
    var style: PaperCatalog.Style?
    @Binding var paperColor: PaperCatalog.PaperColor
    // Cover
    var design: CoverCatalog.Design
    @Binding var variant: CoverCatalog.Variant
    var coverOn = true
    var showsSize = true

    @State private var showSize = false
    @State private var showColor = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(mode == .paper ? "PAPER TEMPLATES" : "COVER TEMPLATES")
                .font(.system(size: TemplateType.cardCaption))
                .foregroundStyle(.secondary)
                .padding(.horizontal, TemplateType.cardInset)
                .padding(.bottom, 8)
            VStack(spacing: 0) {
                if showsSize {
                    row("Size", identifier: "templates.size", presented: $showSize) {
                        Text(PaperCatalog.sizeLabel(size)).lineLimit(1)
                    } popover: {
                        // The height may shrink. With the keyboard up in landscape UIKit
                        // shrinks the popover to about 374 pt; a fixed 584 pt content was centred in it,
                        // 105 pt above its top, which took Custom Size's bar and its check out of reach.
                        SizePopover(size: $size)
                            .frame(width: TemplatePopoverMetrics.width)
                            .frame(minHeight: 0, idealHeight: TemplatePopoverMetrics.sizeHeight,
                                   maxHeight: TemplatePopoverMetrics.sizeHeight, alignment: .top)
                            // #1A1D1E behind #2A2D2E rows, on every pushed page too.
                            .presentationBackground(Color.nibSheet)
                            .presentationCompactAdaptation(.popover)
                    }
                    Divider().padding(.leading, TemplateType.cardInset)
                }
                row("Color", identifier: "templates.color", presented: $showColor) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(Color(rgba: mode == .paper ? paperColor.dot : variant.dot))
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                            .frame(width: 22, height: 22)
                        Text(mode == .paper ? paperColor.name : variant.name)
                    }
                } popover: {
                    Group {
                        if mode == .paper {
                            PaperColorPopover(style: style, pageSize: size, color: $paperColor) { showColor = false }
                        } else {
                            CoverColorPopover(design: design, variant: $variant) { showColor = false }
                        }
                    }
                    .frame(width: TemplatePopoverMetrics.width, height: TemplatePopoverMetrics.colorHeight)
                    // The colour menus are #2A2D2E in dark, lighter than the sheet.
                    .presentationBackground(Color.nibSheetRow)
                    .presentationCompactAdaptation(.popover)
                }
                .accessibilityValue(mode == .paper ? paperColor.name : variant.name)
                .disabled(mode == .cover && !coverOn)
            }
            .background(RoundedRectangle(cornerRadius: 22).fill(TemplateType.cardColor))
        }
    }

    /// A `Title   Value ⌄` row. Its popover hangs off the chevron, next to the tapped row: centred on the row, to the left of the chevron, never over the sheet title.
    private func row<Value: View, Popover: View>(_ title: String, identifier: String, presented: Binding<Bool>,
                                                 @ViewBuilder value: () -> Value,
                                                 @ViewBuilder popover: @escaping () -> Popover) -> some View {
        Button { presented.wrappedValue = true } label: {
            HStack(spacing: 10) {
                Text(title).foregroundStyle(.primary)
                Spacer(minLength: 12)
                value().foregroundStyle(.secondary)
                Image(systemName: "chevron.down")
                    .font(.system(size: 15, weight: .light))
                    .foregroundStyle(.secondary)
                    .popover(isPresented: presented, attachmentAnchor: .rect(.bounds), arrowEdge: .trailing,
                             content: popover)
            }
            .font(.system(size: TemplatePopoverMetrics.rowFont))
            .padding(.horizontal, TemplateType.cardInset)
            .frame(height: TemplateType.cardRow)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}

// MARK: Popover metrics

/// New Notebook popover geometry at 11 inch (2420 x 1668 px, 2x): every option popover is 390 pt
/// wide; the colour grids are 536 pt tall (86 to 621 pt down the screen; was 506), Language
/// 515 pt.
enum TemplatePopoverMetrics {
    static let width: CGFloat = 390
    /// 584, not 546, which slices `Learn more about the sizes.` in half; no text is
    /// cut off.
    static let sizeHeight: CGFloat = 584
    static let colorHeight: CGFloat = 536
    static let languageHeight: CGFloat = 515
    static let rowFont: CGFloat = TemplateType.cardFont
}

/// New Notebook and template sheet type and spacing, at 11 inch.
enum TemplateType {
    /// `Name`, `Language`, `Cover`, `Size`, `Color` rows: 15.5 pt on a 44 pt pitch, 17 pt text inset.
    static let cardFont: CGFloat = 15.5
    static let cardRow: CGFloat = 44
    static let cardInset: CGFloat = 17
    /// `PAPER TEMPLATES` over the Size and Color card.
    static let cardCaption: CGFloat = 11.5
    /// The name under the COVER and PAPER previews.
    static let previewName: CGFloat = 14.5
    /// `Paper Templates` / `Cover Templates`.
    static let galleryTitle: CGFloat = 19.5
    /// `Essentials`, `Writing Papers`... (and edit mode's row titles).
    static let rowTitle: CGFloat = 17.5
    /// A template's name under its thumbnail.
    static let tileName: CGFloat = 12
    /// Top section: previews 12 pt from the sheet edge, 26 pt to the card, card 16 pt from the edge.
    static let topLeading: CGFloat = 12
    /// The settings cards are 340 pt wide at x 605 (26 made 338 at 607).
    static let topGap: CGFloat = 24
    static let topTrailing: CGFloat = 16
    /// The sheet tones in dark: sheet #1A1D1E, cards and the
    /// selected preview #2A2D2E. Light keeps the system's grouped greys.
    static let sheetColor = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 26 / 255, green: 29 / 255, blue: 30 / 255, alpha: 1) : .secondarySystemGroupedBackground })
    static let cardColor = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 42 / 255, green: 45 / 255, blue: 46 / 255, alpha: 1) : .tertiarySystemGroupedBackground })
    /// The line under the top section is 392 pt down the screen in all three sheets, `Paper Templates` 29 pt
    /// under it (cap top).
    static let dividerBottom: CGFloat = 21.5
    /// The line itself: #4B4D50 in dark (a 1 px line), the system separator in light.
    static let dividerColor = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 75 / 255, green: 77 / 255, blue: 80 / 255, alpha: 1) : .separator })
}

/// The 1 px line under the template sheets' top section.
struct TemplateDivider: View {
    @Environment(\.displayScale) private var scale
    var body: some View {
        Rectangle().fill(TemplateType.dividerColor).frame(height: 1 / max(1, scale))
    }
}

// MARK: Size popover

/// Size popover: `Portrait` / `Landscape`, the named sizes with a check, `Custom >` pushing Custom Size.
struct SizePopover: View {
    @Binding var size: Size
    @Environment(\.dismiss) private var dismiss

    private var orientation: PaperCatalog.Orientation { .init(of: size) }
    private var current: PaperCatalog.PageSize? { PaperCatalog.pageSize(matching: size)?.0 }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(PaperCatalog.sizes) { s in
                        Button {
                            size = s.size(orientation)
                            dismiss()
                        } label: {
                            HStack {
                                Text(s.name).foregroundStyle(Color.primary)
                                Spacer()
                                if current == s {
                                    Image(systemName: "checkmark").foregroundStyle(Color.nibAccent)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(current == s ? .isSelected : [])
                        .accessibilityIdentifier("size.\(s.id)")
                    }
                    // A custom size is checked here with its dimensions, and
                    // applying one closes the whole popover (the Size row then reads it).
                    NavigationLink {
                        CustomSizeView(size: $size, onApplied: { dismiss() })
                    } label: {
                        HStack {
                            Text("Custom").foregroundStyle(Color.primary)
                            Spacer()
                            if current == nil {
                                Text("\(Int(size.w.rounded())) x \(Int(size.h.rounded()))")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                Image(systemName: "checkmark").foregroundStyle(Color.nibAccent)
                            }
                        }
                    }
                    .accessibilityAddTraits(current == nil ? .isSelected : [])
                    .accessibilityIdentifier("size.custom")
                }
                .listRowBackground(Color.nibSheetRow)
            }
            .listStyle(.insetGrouped)
            // The footer is pinned under the list, so the popover's bottom edge never
            // slices it; the rows scroll above it when the popover is short.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // `Learn more about the sizes.` under the list, `Learn more` in blue.
                HStack(spacing: 0) {
                    NavigationLink {
                        PageSizesInfoView()
                    } label: {
                        Text("Learn more").foregroundStyle(Color.nibAccentText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("size.learnMore")
                    Text(" about the sizes.").foregroundStyle(.secondary)
                }
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 36)
                .padding(.top, 8)
                .padding(.bottom, 16)
                .background(Color.nibSheet)
            }
            .nibPanelList()
            // The first row sits 16 pt lower.
            .safeAreaPadding(.top, 16)
            // Body rows (15 pt at Text Size Small) on a 50 pt pitch.
            .environment(\.defaultMinListRowHeight, PopoverMetrics.rowHeight)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Orientation", selection: Binding(get: { orientation }, set: { o in
                        if o != orientation { size = Size(w: size.h, h: size.w) }
                    })) {
                        ForEach(PaperCatalog.Orientation.allCases) { o in Text(o.name).tag(o) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 186)
                    .accessibilityIdentifier("size.orientation")
                }
            }
        }
    }
}

/// Custom Size: Width and Height in points, applied with the check button. One tap
/// on the check applies the size whatever has the keyboard; the fields use the full keyboard on its
/// numbers page (the iPad's floating number pad came up next to it, and a tap outside it was spent
/// closing it); values outside `PaperCatalog.customRange` are refused with a hint, not clamped.
struct CustomSizeView: View {
    @Binding var size: Size
    /// Runs after the size is applied (the Size popover closes).
    var onApplied: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var width = ""
    @State private var height = ""
    @FocusState private var focus: Field?

    enum Field: Hashable { case width, height }

    private static func number(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }

    private static func valid(_ value: Double?) -> Bool {
        guard let value, value.isFinite else { return false }
        return PaperCatalog.customRange.contains(value.rounded())
    }

    private var parsed: Size? {
        guard let w = Self.number(width), let h = Self.number(height), Self.valid(w), Self.valid(h) else { return nil }
        return PaperCatalog.customSize(width: w, height: h)
    }

    /// The hint under the fields when a value is out of range (empty fields say nothing).
    private var problem: String? {
        let range = PaperCatalog.customRange
        let bad = [("Width", width), ("Height", height)].first { !$0.1.isEmpty && !Self.valid(Self.number($0.1)) }
        guard let bad else { return nil }
        return "\(bad.0) must be between \(Int(range.lowerBound)) and \(Int(range.upperBound)) pt."
    }

    @Environment(\.createWhiteboard) private var createWhiteboard

    var body: some View {
        List {
            Section {
                field("Width", text: $width, field: .width, identifier: "customSize.width")
                field("Height", text: $height, field: .height, identifier: "customSize.height")
            } footer: {
                // The unit line, a gap, then the whiteboard pointer with its link.
                VStack(alignment: .leading, spacing: 18) {
                    if let problem {
                        Text(problem)
                            .foregroundStyle(Color.red)
                            .accessibilityIdentifier("customSize.problem")
                    } else {
                        Text("Values in points (pt).")
                    }
                    if let createWhiteboard {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Looking for an expansive limitless canvas?")
                            Button("Create a Whiteboard.", action: createWhiteboard)
                                .buttonStyle(.plain)
                                .foregroundStyle(Color.nibAccentText)
                                .accessibilityIdentifier("customSize.createWhiteboard")
                        }
                    }
                }
                .font(.footnote)
            }
            .listRowBackground(Color.nibSheetRow)
        }
        .listStyle(.insetGrouped)
        .nibPanelList()
        // Width sits 16 pt lower.
        .safeAreaPadding(.top, 16)
        .environment(\.defaultMinListRowHeight, PopoverMetrics.rowHeight)
        .navigationTitle("Custom Size")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(action: apply) {
                    ConfirmCheckLabel()
                }
                .confirmCheckStyle()
                .disabled(parsed == nil)
                .accessibilityLabel("Apply")
                .accessibilityIdentifier("customSize.apply")
            }
        }
        .onAppear {
            width = "\(Size.wholePoints(size.w))"
            height = "\(Size.wholePoints(size.h))"
        }
    }

    private func apply() {
        guard let parsed else { return }
        focus = nil
        size = parsed
        onApplied()
        dismiss()
    }

    /// `Width   455   (x)`: the value starts right after a fixed label column.
    private func field(_ title: String, text: Binding<String>, field: Field, identifier: String) -> some View {
        HStack(spacing: 0) {
            Text(title).frame(width: 52, alignment: .leading)
            TextField(title, text: text)
                .keyboardType(.numbersAndPunctuation)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($focus, equals: field)
                .submitLabel(field == .width ? .next : .done)
                .onSubmit {
                    if field == .width { focus = .height } else { apply() }
                }
                .accessibilityIdentifier(identifier)
            if !text.wrappedValue.isEmpty {
                Button { text.wrappedValue = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear \(title)")
            }
        }
    }
}

/// `Learn more about the sizes.`: what each named size is, in points and millimetres (offline).
struct PageSizesInfoView: View {
    var body: some View {
        List {
            Section {
                ForEach(PaperCatalog.sizes) { s in
                    HStack {
                        Text(s.name)
                        Spacer()
                        Text(Self.dimensions(s.portrait)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            } footer: {
                Text("Sizes are portrait; Landscape swaps width and height. Custom sizes go from \(Int(PaperCatalog.customRange.lowerBound)) to \(Int(PaperCatalog.customRange.upperBound)) pt on each side.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Sizes")
        .navigationBarTitleDisplayMode(.inline)
    }

    static func dimensions(_ size: Size) -> String {
        let mm = { (pt: Double) in Size.wholePoints(pt / 72 * 25.4) }
        return "\(Size.wholePoints(size.w)) x \(Size.wholePoints(size.h)) pt  (\(mm(size.w)) x \(mm(size.h)) mm)"
    }
}

extension EnvironmentValues {
    /// Set by the New Notebook sheet: Custom Size then shows `Create a Whiteboard.`.
    @Entry var createWhiteboard: (() -> Void)? = nil
}

// MARK: Colour popovers

/// A three-column grid of swatches with captions and a check on the selected one, under an `Edit` pill
/// and the title `Color`.
private struct SwatchGridPopover<Item: Identifiable & Equatable, Art: View, Footer: View>: View {
    let items: [Item]
    let selected: Item
    let name: (Item) -> String
    let identifier: (Item) -> String
    let pick: (Item) -> Void
    /// Items `Edit` can delete (custom paper colours); nil leaves `Edit` disabled.
    var deletable: ((Item) -> Bool)? = nil
    var delete: ((Item) -> Void)? = nil
    @ViewBuilder let art: (Item) -> Art
    @ViewBuilder let footer: () -> Footer
    @State private var editing = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(100), spacing: 28), count: 3), spacing: 30) {
                    ForEach(items) { item in
                        let removable = editing && (deletable?(item) ?? false)
                        Button {
                            if removable { delete?(item) } else if !editing { pick(item) }
                        } label: {
                            VStack(spacing: 14) {
                                art(item)
                                    .frame(width: 100, height: 129)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6)
                                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                                    .overlay(alignment: .bottom) {
                                        if item == selected && !editing { SelectedBadge().padding(.bottom, 8) }
                                    }
                                    .overlay(alignment: .topLeading) {
                                        if removable {
                                            Image(systemName: "minus.circle.fill")
                                                .symbolRenderingMode(.palette)
                                                .foregroundStyle(.white, .red)
                                                .font(.system(size: 24))
                                                .offset(x: -10, y: -10)
                                        }
                                    }
                                    .opacity(editing && !removable ? 0.4 : 1)
                                // The sheet's tile caption size (15 pt read larger than every
                                // other caption in the sheet).
                                Text(name(item)).font(.system(size: TemplateType.tileName)).foregroundStyle(.primary).lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(removable ? "Delete \(name(item))" : name(item))
                        .accessibilityAddTraits(item == selected ? .isSelected : [])
                        .accessibilityIdentifier(identifier(item))
                    }
                }
                .padding(.top, 16)
                footer().padding(.vertical, 24)
            }
            .navigationTitle("Color")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    let canEdit = deletable.map { d in items.contains(where: d) } ?? false
                    Button(editing ? "Done" : "Edit") { editing.toggle() }
                        .tint(Color.nibAccentText)
                        .disabled(!canEdit && !editing)
                        .accessibilityIdentifier("colorGrid.edit")
                }
            }
            .onChange(of: items.count) { if !(deletable.map { d in items.contains(where: d) } ?? false) { editing = false } }
        }
    }
}

/// Paper colour popover: the template's colour variants and the user's custom colours as small
/// pages, `Customize colors` below. Custom colours re-theme every template.
struct PaperColorPopover: View {
    let style: PaperCatalog.Style?
    let pageSize: Size
    @Binding var color: PaperCatalog.PaperColor
    let done: () -> Void
    private var custom = CustomPaperColors.shared

    init(style: PaperCatalog.Style?, pageSize: Size, color: Binding<PaperCatalog.PaperColor>,
         done: @escaping () -> Void) {
        self.style = style
        self.pageSize = pageSize
        _color = color
        self.done = done
    }

    var body: some View {
        let style = self.style ?? PaperCatalog.grid
        var items = style.colors + custom.colors
        if color.isCustom, !items.contains(color) { items.append(color) }
        return SwatchGridPopover(items: items, selected: color, name: \.name,
                                 identifier: { "paperColor.\($0.isCustom ? "custom-" + $0.name : $0.id)" },
                                 pick: { color = $0; done() },
                                 deletable: { c in custom.color(id: c.id) != nil },
                                 delete: { c in
                                     custom.remove(c)
                                     if c == color { color = style.colors.first ?? PaperCatalog.defaultColor }
                                 }) { c in
            PaperThumbnail(paper: PaperCatalog.paper(style, color: c), pageSize: pageSize)
        } footer: {
            NavigationLink {
                CustomPaperColorPage(style: style, pageSize: pageSize, base: color) { saved in
                    color = saved
                    done()
                }
            } label: {
                Label("Customize colors", nib: "paintpalette")
                    .font(.system(size: 17))
            }
            .accessibilityIdentifier("paperColor.customize")
        }
    }
}

/// Cover colour popover: every variant of the selected design.
struct CoverColorPopover: View {
    let design: CoverCatalog.Design
    @Binding var variant: CoverCatalog.Variant
    let done: () -> Void

    var body: some View {
        SwatchGridPopover(items: design.variants, selected: variant, name: \.name,
                          identifier: { "coverColor.\($0.id)" },
                          pick: { variant = $0; done() }) { v in
            CoverDesignThumbnail(design: design, variant: v)
                .overlay(CoverRim(variant: v, shape: RoundedRectangle(cornerRadius: 6)))
        } footer: {
            EmptyView()
        }
    }
}
