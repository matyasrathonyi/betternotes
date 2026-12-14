import SwiftUI
import UniformTypeIdentifiers
import NibFormat
import NibRender

/// Gallery metrics (points): 118x153 tiles at a 142 pitch, a 124x161 dashed
/// Import tile, a 24 pt check badge at the tile's lower centre, 20 pt side inset.
enum TemplateGalleryMetrics {
    static let tile = CGSize(width: 118, height: 153)
    static let importTile = CGSize(width: 124, height: 161)
    /// 20.5, so five tiles fill the 712 pt sheet with the same 20 pt margin on both
    /// sides (at 24 the fifth tile ended 6 pt from the right edge and the row looked off-centre).
    static let spacing: CGFloat = 20.5
    static let inset: CGFloat = 20
    static let badge: CGFloat = 24
    /// The template tile's check: a 28 pt disc inside its 1.5 pt ring.
    static let tileBadge: CGFloat = 31
    static let corner: CGFloat = 6
    /// Covers: the selection ring is 3 pt wide, 3 pt outside the tile, corner 11.
    static let ringWidth: CGFloat = 3
    static let ringGap: CGFloat = 3
    static let ringCorner: CGFloat = 11
}

/// `Paper Templates` / `Cover Templates` heading with the `Edit` link at the right. Edit mode
/// replaces the sheet header (`TemplateEditHeader`) and hides this heading.
struct TemplateGalleryHeading: View {
    let title: String
    var edit: TemplateEditModel? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: TemplateType.galleryTitle, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button("Edit") { edit?.editing = true }
                .font(.system(size: 17))
                .tint(Color.nibAccentText)
                .disabled(edit == nil)
                .accessibilityIdentifier("templates.edit")
        }
        .frame(minHeight: 28)
        .padding(.horizontal, TemplateGalleryMetrics.inset)
    }
}

/// Rename alert target shared by both galleries.
private struct RenameTarget: Identifiable {
    enum Kind { case paperRow(String), paper(String), template(UUID), newGroup, coverRow(String), cover(String) }
    let id = UUID()
    let kind: Kind
    let title: String
}

/// The paper template gallery: one heading per group and a horizontally scrolling row of templates,
/// each with its caption and colour dots, the selected one with a check badge, the user's own
/// templates of that row, and an Import tile that saves a new one. In edit mode
/// rows and templates are selected, renamed, reordered and deleted.
struct PaperTemplateGallery: View {
    @Binding var choice: PaperChoice
    let color: PaperCatalog.PaperColor
    let pageSize: Size
    /// Templates imported this session (kept for callers; imports are saved to the template library).
    @Binding var imported: [ImportedTemplate]
    let edit: TemplateEditModel
    var onImportError: (String) -> Void = { _ in }

    @State private var library = TemplateLibrary.shared
    @State private var importingInto: String?
    @State private var loaded: [UUID: ImportedTemplate] = [:]
    @State private var renaming: RenameTarget?
    @State private var renameText = ""

    private var editing: Bool { edit.editing }

    var body: some View {
        let rows = library.paperRows
        VStack(alignment: .leading, spacing: 0) {
            if !editing {
                TemplateGalleryHeading(title: "Paper Templates", edit: edit)
                    .padding(.bottom, 18)
            }
            ForEach(rows) { r in row(r, in: rows) }
            if editing {
                Button {
                    renameText = ""
                    renaming = RenameTarget(kind: .newGroup, title: "New Group")
                } label: {
                    Label("Create New Group", nib: "folder.badge.plus")
                }
                .padding(.horizontal, TemplateGalleryMetrics.inset)
                .accessibilityIdentifier("templates.newGroup")
            }
        }
        .task(id: library.revision) { await loadCustom() }
        .fileImporter(isPresented: Binding(get: { importingInto != nil }, set: { if !$0 { importingInto = nil } }),
                      allowedContentTypes: [.image, .pdf, .nibTemplate]) { result in
            let group = importingInto ?? PaperCatalog.essentials.id
            guard case .success(let url) = result else { return }
            Task {
                do {
                    let t = url.pathExtension.lowercased() == NibTemplateFile.fileExtension
                        ? try await ImportedTemplate.loadTemplateFile(from: url).0
                        : try await ImportedTemplate.load(from: url)
                    imported.append(t)
                    loaded[t.id] = t
                    choice = .imported(t)
                    try await library.add(t, to: group)
                } catch {
                    onImportError(error.localizedDescription)
                }
            }
        }
        .alert(edit.count == 1 ? "Delete Template?" : "Delete \(edit.count) Templates?",
               isPresented: Binding(get: { edit.confirmDelete }, set: { edit.confirmDelete = $0 })) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { deleteSelected() }
        } message: {
            Text("Built-in templates come back with Settings > Help > Restore Default Templates.")
        }
        .renameAlert($renaming, text: $renameText) { apply($0) }
    }

    private func row(_ r: TemplateLibrary.PaperRow, in rows: [TemplateLibrary.PaperRow]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if editing {
                let ids = Set(r.styles.map(\.id)), customIDs = Set(r.custom.map(\.id))
                let all = !(ids.isEmpty && customIDs.isEmpty) && ids.isSubset(of: edit.papers) && customIDs.isSubset(of: edit.custom)
                EditRowHeading(name: r.name, identifier: r.id, selected: all) {
                    if all { edit.papers.subtract(ids); edit.custom.subtract(customIDs) }
                    else { edit.papers.formUnion(ids); edit.custom.formUnion(customIDs) }
                } rename: {
                    renameText = r.name
                    renaming = RenameTarget(kind: .paperRow(r.id), title: "Rename Group")
                }
                EditableTemplateRow(id: r.id, name: r.name, move: library.movePaperRow) { offset in
                    let ids = rows.map(\.id)
                    guard let i = ids.firstIndex(of: r.id), ids.indices.contains(i + offset) else { return }
                    library.movePaperRow(r.id, to: ids[i + offset])
                } content: {
                    tiles(r)
                }
                .padding(.bottom, 26)
            } else {
                GroupHeading(name: r.name)
                ScrollView(.horizontal, showsIndicators: false) {
                    tiles(r)
                        .padding(.horizontal, TemplateGalleryMetrics.inset)
                        .padding(.bottom, 4)
                }
                .scrollClipDisabled()
                .padding(.bottom, 26)
            }
        }
    }

    private func tiles(_ r: TemplateLibrary.PaperRow) -> some View {
        LazyHStack(alignment: .top, spacing: TemplateGalleryMetrics.spacing) {
            ForEach(r.styles) { style in paperTile(style) }
            ForEach(r.custom) { t in customTile(t) }
            if !editing { ImportTemplateTile { importingInto = r.id } }
        }
    }

    private func paperTile(_ style: PaperCatalog.Style) -> some View {
        let selected = choice.style == style
        let shownColor = style.color(preferring: color)
        let name = library.paperName(style)
        return TemplateTile(name: name, selected: !editing && selected, identifier: "newNotebook.template.\(style.id)",
                            accessibilityValue: "\(style.colors.count) colors",
                            editSelected: editing ? edit.papers.contains(style.id) : nil,
                            onRename: {
                                renameText = name
                                renaming = RenameTarget(kind: .paper(style.id), title: "Rename Template")
                            }) {
            if editing { edit.papers.formSymmetricDifference([style.id]) } else { choice = .builtIn(style) }
        } art: {
            PaperThumbnail(paper: PaperCatalog.paper(style, color: shownColor), pageSize: pageSize)
        } footer: {
            ColorDots(colors: style.colors.prefix(PaperCatalog.dotCount).map(\.dot), extra: style.extraColorCount)
        }
    }

    @ViewBuilder private func customTile(_ t: TemplateLibrary.Template) -> some View {
        let it = loaded[t.id]
        let selected: Bool = if case .imported(let c) = choice { c.id == t.id } else { false }
        TemplateTile(name: t.name, selected: !editing && selected, identifier: "template.custom.\(t.name)",
                     accessibilityValue: "Imported", editSelected: editing ? edit.custom.contains(t.id) : nil,
                     onRename: {
                         renameText = t.name
                         renaming = RenameTarget(kind: .template(t.id), title: "Rename Template")
                     }) {
            if editing {
                edit.custom.formSymmetricDifference([t.id])
            } else if let it {
                choice = .imported(it)
            }
        } art: {
            if let it { ImportedTemplateThumbnail(template: it) } else { Color(.secondarySystemFill) }
        } footer: {
            Text(PaperCatalog.sizeLabel(t.pageSize ?? pageSize).components(separatedBy: ",")[0].uppercased())
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func loadCustom() async {
        for t in library.groups.flatMap(\.templates) where loaded[t.id] == nil {
            if let it = await library.load(t) { loaded[t.id] = it }
        }
    }

    private func deleteSelected() {
        let custom = edit.custom, builtIn = edit.papers
        // A deleted template that is the current choice falls back to the default template.
        if case .imported(let c) = choice, custom.contains(c.id) { choice = .builtIn(PaperCatalog.defaultStyle) }
        if let s = choice.style, builtIn.contains(s.id) {
            choice = .builtIn(library.builtInPaperGroups.flatMap(\.styles).first { !builtIn.contains($0.id) }
                              ?? PaperCatalog.defaultStyle)
        }
        library.delete(custom: custom, builtIn: builtIn)
        edit.editing = false
    }

    private func apply(_ r: RenameTarget) {
        switch r.kind {
        case .paperRow(let id): library.renameGroup(id, to: renameText)
        case .paper(let id): library.rename(key: TemplateLibrary.NameKey.paper(id), to: renameText)
        case .template(let id): library.rename(id, to: renameText)
        case .newGroup: library.createGroup(named: renameText)
        case .coverRow, .cover: break
        }
    }
}

private extension View {
    func renameAlert(_ target: Binding<RenameTarget?>, text: Binding<String>,
                     save: @escaping (RenameTarget) -> Void) -> some View {
        alert(target.wrappedValue?.title ?? "", isPresented: Binding(get: { target.wrappedValue != nil },
                                                                    set: { if !$0 { target.wrappedValue = nil } }),
              presenting: target.wrappedValue) { t in
            TextField("Name", text: text)
                .accessibilityIdentifier("templates.renameField")
            Button("Cancel", role: .cancel) {}
            Button("Save") { save(t) }
        }
    }
}

/// The cover gallery: groups of designs, each tile showing the chosen variant of the selected design
/// (the first variant otherwise), with up to four colour dots and `+N`. The selected tile has an accent
/// ring around it, not a badge on the art. Edit mode deletes designs
/// (Restore Default Templates brings them back), renames rows and designs and reorders rows.
struct CoverTemplateGallery: View {
    @Binding var design: CoverCatalog.Design
    @Binding var variant: CoverCatalog.Variant
    @Binding var coverOn: Bool
    let edit: TemplateEditModel

    @State private var library = TemplateLibrary.shared
    @State private var renaming: RenameTarget?
    @State private var renameText = ""

    private var editing: Bool { edit.editing }

    var body: some View {
        let groups = library.coverGroups
        VStack(alignment: .leading, spacing: 0) {
            if !editing {
                TemplateGalleryHeading(title: "Cover Templates", edit: edit)
                    .padding(.bottom, 18)
            }
            ForEach(groups) { group in
                if editing {
                    let ids = Set(group.designs.map(\.id))
                    let all = ids.isSubset(of: edit.covers)
                    EditRowHeading(name: group.name, identifier: group.id, selected: all) {
                        if all { edit.covers.subtract(ids) } else { edit.covers.formUnion(ids) }
                    } rename: {
                        renameText = group.name
                        renaming = RenameTarget(kind: .coverRow(group.id), title: "Rename Group")
                    }
                    EditableTemplateRow(id: group.id, name: group.name, move: library.moveCoverRow) { offset in
                        let ids = groups.map(\.id)
                        guard let i = ids.firstIndex(of: group.id), ids.indices.contains(i + offset) else { return }
                        library.moveCoverRow(group.id, to: ids[i + offset])
                    } content: {
                        tiles(group)
                    }
                    .padding(.bottom, 26)
                } else {
                    GroupHeading(name: group.name)
                    ScrollView(.horizontal, showsIndicators: false) {
                        tiles(group)
                            .padding(.horizontal, TemplateGalleryMetrics.inset)
                            .padding(.bottom, 4)
                    }
                    .scrollClipDisabled()
                    .padding(.bottom, 26)
                }
            }
        }
        .alert(edit.count == 1 ? "Delete Cover?" : "Delete \(edit.count) Covers?",
               isPresented: Binding(get: { edit.confirmDelete }, set: { edit.confirmDelete = $0 })) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { deleteSelected() }
        } message: {
            Text("Built-in covers come back with Settings > Help > Restore Default Templates.")
        }
        .renameAlert($renaming, text: $renameText) { r in
            switch r.kind {
            case .coverRow(let id): library.rename(key: TemplateLibrary.NameKey.coverGroup(id), to: renameText)
            case .cover(let id): library.rename(key: TemplateLibrary.NameKey.cover(id), to: renameText)
            default: break
            }
        }
    }

    private func tiles(_ group: CoverCatalog.Group) -> some View {
        LazyHStack(alignment: .top, spacing: TemplateGalleryMetrics.spacing) {
            ForEach(group.designs) { d in coverTile(d) }
        }
    }

    private func coverTile(_ d: CoverCatalog.Design) -> some View {
        let selected = coverOn && d == design
        let shown = d == design ? variant : d.variants[0]
        let name = library.coverName(d)
        return TemplateTile(name: name, selected: !editing && selected, identifier: "template.cover.\(d.id)",
                            accessibilityValue: "\(d.variants.count) colors",
                            editSelected: editing ? edit.covers.contains(d.id) : nil,
                            onRename: {
                                renameText = name
                                renaming = RenameTarget(kind: .cover(d.id), title: "Rename Cover")
                            }, ringSelection: true) {
            if editing { edit.covers.formSymmetricDifference([d.id]); return }
            if d != design { variant = d.variants[0] }
            design = d
            coverOn = true
        } art: {
            CoverDesignThumbnail(design: d, variant: shown)
                .overlay(CoverRim(variant: shown, shape: RoundedRectangle(cornerRadius: TemplateGalleryMetrics.corner)))
        } footer: {
            ColorDots(colors: d.variants.prefix(CoverCatalog.dotCount).map(\.dot), extra: d.extraVariantCount)
        }
    }

    private func deleteSelected() {
        let ids = edit.covers
        library.hideCovers(ids)
        // The chosen design, if deleted, falls back to the first design still shown.
        if ids.contains(design.id), let first = library.coverGroups.first?.designs.first {
            design = first
            variant = first.variants[0]
        }
        edit.editing = false
    }
}

private struct GroupHeading: View {
    let name: String
    var body: some View {
        Text(name)
            .font(.system(size: TemplateType.rowTitle, weight: .semibold))
            .padding(.horizontal, TemplateGalleryMetrics.inset)
            .padding(.bottom, 22)
            .accessibilityAddTraits(.isHeader)
    }
}

/// One template: thumbnail, caption, footer (dots or a size line), check badge when selected.
struct TemplateTile<Art: View, Footer: View>: View {
    let name: String
    let selected: Bool
    let identifier: String
    var accessibilityValue = ""
    /// Edit mode: nil outside it, else whether this tile is selected for Delete.
    var editSelected: Bool? = nil
    /// Edit mode's pencil after the name.
    var onRename: (() -> Void)? = nil
    /// Covers: selection is a 3 pt accent ring 3 pt outside the tile instead of the check
    /// badge on the art.
    var ringSelection = false
    let action: () -> Void
    @ViewBuilder let art: () -> Art
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        if editSelected != nil, let onRename {
            // Edit mode: the pencil is its own button, so the caption sits outside the tile's button.
            VStack(spacing: 0) {
                Button(action: action) { thumbnail.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .macHoverHighlight(corner: 8)
                    .accessibilityLabel(name)
                    .accessibilityValue(accessibilityValue)
                    .accessibilityAddTraits(editSelected == true ? [.isSelected] : [])
                    .accessibilityIdentifier(identifier)
                EditTileCaption(name: name, rename: onRename).padding(.top, 18)
                footer().frame(height: 14).padding(.top, 10)
            }
            .frame(width: TemplateGalleryMetrics.tile.width + 16)
            .padding(.horizontal, -8)
        } else {
            Button(action: action) {
                VStack(spacing: 0) {
                    thumbnail
                    Text(name)
                        .font(.system(size: TemplateType.tileName))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .padding(.top, 18)
                    footer()
                        .frame(height: 14)
                        .padding(.top, 10)
                }
                .frame(width: TemplateGalleryMetrics.tile.width + 16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .macHoverHighlight(vertical: 6)
            .padding(.horizontal, -8)
            .accessibilityLabel(name)
            .accessibilityValue(accessibilityValue)
            .accessibilityAddTraits(selected || editSelected == true ? [.isSelected] : [])
            .accessibilityIdentifier(identifier)
        }
    }

    private var thumbnail: some View {
        art()
            .frame(width: TemplateGalleryMetrics.tile.width, height: TemplateGalleryMetrics.tile.height)
            .clipShape(RoundedRectangle(cornerRadius: TemplateGalleryMetrics.corner))
            .overlay(RoundedRectangle(cornerRadius: TemplateGalleryMetrics.corner)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
            .overlay(alignment: .bottom) {
                // A 28 pt blue disc centred 8.25 pt above the tile's
                // bottom edge, so it overhangs the edge (Nib drew 21 pt, 20 pt above it).
                if selected && !ringSelection {
                    SelectedBadge(size: TemplateGalleryMetrics.tileBadge).offset(y: TemplateGalleryMetrics.tileBadge / 2 - 8.25)
                }
            }
            .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
            .overlay {
                if selected && ringSelection {
                    RoundedRectangle(cornerRadius: TemplateGalleryMetrics.ringCorner)
                        .strokeBorder(Color.nibAccent, lineWidth: TemplateGalleryMetrics.ringWidth)
                        .padding(-(TemplateGalleryMetrics.ringWidth + TemplateGalleryMetrics.ringGap))
                        .allowsHitTesting(false)
                }
            }
            // The select circle sits centred on the thumbnail's bottom edge.
            .overlay(alignment: .bottom) {
                if let editSelected {
                    EditSelectCircle(on: editSelected).offset(y: TemplateEditModel.Metrics.circle / 2)
                }
            }
    }
}

/// The blue check badge on the selected template or colour.
struct SelectedBadge: View {
    var size: CGFloat = TemplateGalleryMetrics.badge

    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 11 * size / TemplateGalleryMetrics.badge, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(Color.nibAccent))
            .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
            .accessibilityHidden(true)
    }
}

extension PaperCatalog.PaperColor {
    /// The dot shown for this colour: cream paper is too close to white at dot size, so it gets a
    /// slightly deeper tone: Yellow's dot is (238, 238, 192).
    var dot: RGBA { id == PaperCatalog.yellow.id ? RGBA(hex: "#EEEEC0FF")! : paper }
}

/// Up to a few colour dots and a `+N` count.
struct ColorDots: View {
    let colors: [RGBA]
    let extra: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(colors.enumerated()), id: \.offset) { _, c in
                Circle().fill(Color(rgba: c))
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.28), lineWidth: 0.5))
                    .frame(width: 11, height: 11)
            }
            if extra > 0 {
                Text("+\(extra)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 1)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The dashed blue `Import` tile at the end of a template row.
struct ImportTemplateTile: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: "plus").font(.system(size: 16, weight: .light))
                Text("Import").font(.system(size: 15))
            }
            .foregroundStyle(Color.nibAccentText)
            .frame(width: TemplateGalleryMetrics.importTile.width, height: TemplateGalleryMetrics.importTile.height)
            .overlay(RoundedRectangle(cornerRadius: TemplateGalleryMetrics.corner)
                .strokeBorder(Color.nibAccent, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, -4)
        .accessibilityLabel("Import")
        .accessibilityHint("Use an image or a PDF from Files as the template")
        .accessibilityIdentifier("template.import")
    }
}
