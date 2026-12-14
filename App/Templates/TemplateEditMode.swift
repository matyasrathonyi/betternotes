import SwiftUI
import NibRender

/// Template edit mode, shared by New Notebook, Notebook Templates and the template sheet.
/// `Edit` turns the whole sheet into an editor: the sheet header becomes a check,
/// `N templates selected` and a `Delete` pill; the cover/paper previews and their settings go away;
/// every row gets a select circle, its name with a rename pencil and a reorder handle; every template a
/// select circle on its bottom edge and a rename pencil after its name.
@MainActor @Observable
final class TemplateEditModel {
    var editing = false {
        didSet { if !editing { papers = []; custom = []; covers = []; confirmDelete = false } }
    }
    /// Built-in paper style ids, the user's template ids and cover design ids marked for Delete.
    var papers: Set<String> = []
    var custom: Set<UUID> = []
    var covers: Set<String> = []
    /// Set by the header's Delete; the gallery shows the confirmation and deletes.
    var confirmDelete = false

    var count: Int { papers.count + custom.count + covers.count }

    /// Edit mode geometry (11 inch, 2x).
    enum Metrics {
        /// Select circles of rows and templates: 32 pt, 2 pt ring.
        static let circle: CGFloat = 32
        static let ring: CGFloat = 2
        /// Row title after its circle.
        static let titleGap: CGFloat = 10
        /// Rows stop 39 pt before the sheet edge; the handle is centred 27 pt from it.
        static let rowTrailing: CGFloat = 39
        static let handleWidth: CGFloat = 24
        static let fade: CGFloat = 22
        /// `Delete` pill: 76 x 43 pt; the check is 44 pt.
        static let deleteSize = CGSize(width: 76, height: 43)
        static let check: CGFloat = 44
    }
}

/// The sheet header in edit mode: the round blue check (leave edit mode), `N templates selected`, then
/// `Share` for one of the user's own templates and the `Delete` pill.
struct TemplateEditHeader: View {
    let edit: TemplateEditModel
    @State private var library = TemplateLibrary.shared

    private var shareItem: TemplateShareItem? {
        guard edit.papers.isEmpty, edit.covers.isEmpty, edit.custom.count == 1, let id = edit.custom.first else { return nil }
        return library.shareItem(for: id)
    }

    var body: some View {
        ZStack {
            Text(edit.count == 1 ? "1 template selected" : "\(edit.count) templates selected")
                .font(.system(size: 17, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("templates.selectedCount")
            HStack(spacing: 10) {
                Button { edit.editing = false } label: {
                    Image(systemName: "checkmark")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: TemplateEditModel.Metrics.check, height: TemplateEditModel.Metrics.check)
                        .background(Circle().fill(Color.nibAccent))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                // Mac: Return or Escape ends edit mode (the sheet's Close is hidden while it edits).
                .macKeyboardShortcut(.defaultAction)
                .background {
                    if SettingsMac.isOn {
                        Button("Done") { edit.editing = false }
                            .keyboardShortcut(.cancelAction)
                            .opacity(0)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityLabel("Done")
                .accessibilityIdentifier("templates.editDone")
                Spacer()
                if let shareItem {
                    ShareLink(item: shareItem, preview: SharePreview(shareItem.template.name)) {
                        pill("Share", enabled: true, destructive: false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("templates.share")
                }
                Button { edit.confirmDelete = true } label: {
                    pill("Delete", enabled: edit.count > 0, destructive: true)
                }
                .buttonStyle(.plain)
                .disabled(edit.count == 0)
                .accessibilityIdentifier("templates.delete")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
        .padding(.top, 10)
    }

    private func pill(_ title: String, enabled: Bool, destructive: Bool) -> some View {
        Text(title)
            .font(.system(size: 17))
            .foregroundStyle(enabled ? (destructive ? Color.red : Color.nibAccentText) : Color.secondary)
            .frame(minWidth: TemplateEditModel.Metrics.deleteSize.width, minHeight: TemplateEditModel.Metrics.deleteSize.height)
            .padding(.horizontal, 4)
            .background(Capsule().fill(Color(.tertiarySystemFill)))
            // A hairline rim, so the disabled
            // Delete still reads as a button, not a flat dark smudge.
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
            .contentShape(Capsule())
    }
}

/// The select circle of edit mode: a translucent grey disc in a 2 pt ring, or a blue check when on.
struct EditSelectCircle: View {
    let on: Bool

    var body: some View {
        let d = TemplateEditModel.Metrics.circle
        ZStack {
            if on {
                Circle().fill(Color.nibAccent)
                Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                Circle().strokeBorder(.white, lineWidth: TemplateEditModel.Metrics.ring)
            } else {
                Circle().fill(Color(white: 0.5).opacity(0.18))
                Circle().strokeBorder(Color(red: 80 / 255, green: 82 / 255, blue: 85 / 255),
                                      lineWidth: TemplateEditModel.Metrics.ring)
            }
        }
        .frame(width: d, height: d)
        .accessibilityHidden(true)
    }
}

/// A row title in edit mode: select circle (the whole row), the name, a rename pencil.
struct EditRowHeading: View {
    let name: String
    let identifier: String
    let selected: Bool
    let toggle: () -> Void
    let rename: () -> Void

    var body: some View {
        HStack(spacing: TemplateEditModel.Metrics.titleGap) {
            Button(action: toggle) { EditSelectCircle(on: selected) }
                .buttonStyle(.plain)
                .accessibilityLabel("Select \(name)")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("templates.group.select.\(identifier)")
            Text(name)
                .font(.system(size: TemplateType.rowTitle, weight: .semibold))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Button(action: rename) {
                Image(nib: "character.cursor.ibeam").font(.system(size: 16))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .accessibilityLabel("Rename \(name)")
            .accessibilityIdentifier("templates.group.rename.\(identifier)")
        }
        .padding(.horizontal, TemplateGalleryMetrics.inset)
        .padding(.bottom, 24)
    }
}

/// One gallery row in edit mode: the templates scroll under a fade that stops before the reorder
/// handle; dragging the handle onto another row moves this row there.
struct EditableTemplateRow<Content: View>: View {
    let id: String
    let name: String
    let move: (_ id: String, _ target: String) -> Void
    let moveBy: (_ offset: Int) -> Void
    @ViewBuilder let content: () -> Content
    @State private var targeted = false

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                content()
                    .padding(.horizontal, TemplateGalleryMetrics.inset)
                    .padding(.bottom, 4)
            }
            .mask(HStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: TemplateEditModel.Metrics.fade)
            })
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 17, weight: .light))
                .foregroundStyle(.secondary)
                .frame(width: TemplateEditModel.Metrics.handleWidth, height: 60)
                .contentShape(Rectangle())
                .padding(.trailing, TemplateEditModel.Metrics.rowTrailing - TemplateEditModel.Metrics.handleWidth - 3)
                .draggable(TemplateRowDrag.payload(id)) {
                    Text(name).font(.system(size: 17, weight: .semibold)).padding(8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(.tertiarySystemBackground)))
                }
                .accessibilityLabel("Reorder \(name)")
                .accessibilityIdentifier("templates.group.reorder.\(id)")
                .accessibilityAction(named: "Move Up") { moveBy(-1) }
                .accessibilityAction(named: "Move Down") { moveBy(1) }
        }
        .padding(.top, -6)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.nibAccent.opacity(targeted ? 0.12 : 0)))
        .dropDestination(for: String.self) { items, _ in
            guard let dragged = items.first.flatMap(TemplateRowDrag.id(from:)), dragged != id else { return false }
            move(dragged, id)
            return true
        } isTargeted: { targeted = $0 }
    }
}

/// What a reorder handle drags: the row id behind a prefix, so text dropped from elsewhere is ignored.
enum TemplateRowDrag {
    static let prefix = "nib-template-row:"
    static func payload(_ id: String) -> String { prefix + id }
    static func id(from payload: String) -> String? {
        payload.hasPrefix(prefix) ? String(payload.dropFirst(prefix.count)) : nil
    }
}

/// The name and rename pencil under a template in edit mode.
struct EditTileCaption: View {
    let name: String
    let rename: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(name).font(.system(size: TemplateType.tileName)).foregroundStyle(.primary).lineLimit(1)
            Button(action: rename) { Image(nib: "character.cursor.ibeam").font(.system(size: 12)) }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .accessibilityLabel("Rename \(name)")
        }
    }
}
