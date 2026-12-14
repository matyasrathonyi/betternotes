import SwiftUI
import UIKit
import NibFormat
import NibSearch
import NibStore
import NibRender
import NibEditing

/// Grid cell. No long-press menu: a long press lifts the item for a drag; every item action is in the title
/// chevron menu.: a 180 x 267 cell, the cover
/// (at most 126 x 158) or folder (138 x 115) bottom-aligned in a 169 pt box, the favourite star
/// 44 x 44 at the cover's top right, the title (13 pt, centred; cap height 9 pt) with a small chevron that opens
/// the document menu, the date (10 pt) under it. Select mode hides the star and puts a 32 pt
/// selection circle at the lower centre of the cover.
struct LibraryGridCell: View {
    let store: LibraryStore
    let item: LibraryItem
    let actions: ItemActions
    let selecting: Bool
    let selected: Bool
    /// Search results: the title's matched words are highlighted.
    var highlight: SearchQuery? = nil
    /// The Mac: selected by a click (Finder), outside select mode.
    var pointerSelected = false
    let onTap: () -> Void
    /// The Mac: a click on the cover (false) or the title (true) with its modifier keys, in place of `onTap`
    /// (a click selects, a double click opens). Nil: tap opens, as on the iPad.
    var onClick: ((UIKeyModifierFlags, Bool) -> Void)? = nil
    @State private var dropTargeted = false
    @State private var hovering = false
    /// The Mac's Finder-style state (rename in place); nil on the iPad and iPhone.
    @Environment(LibraryPointerState.self) private var pointer: LibraryPointerState?
    /// 180 pt; narrower on an iPhone in portrait (`libraryCellWidth`, two columns at 375 pt).
    @Environment(\.libraryCellWidth) private var cellWidth
    /// The library's tile size (View > Zoom In and Zoom Out, `LibraryTileSize`): the art and its box scale, the title
    /// and date do not.
    @Environment(\.libraryTileScale) private var tile

    static let width: CGFloat = 180
    static let height: CGFloat = 267
    static let artHeight: CGFloat = 169
    static let coverMax = CGSize(width: 126, height: 158)
    static let landscapeCoverMax = CGSize(width: 170, height: 158)
    static let folderSize = CGSize(width: 138, height: 115)
    /// Art box to title (was 21).
    static let titleGap: CGFloat = 23

    var coverSize: CGSize {
        let s = item.info?.firstPageSize ?? .letter
        let aspect = s.h > 0 ? CGFloat(s.w / s.h) : 612.0 / 792.0
        let box = aspect > 1 ? Self.landscapeCoverMax : Self.coverMax
        let w = min(box.width, box.height * aspect) * tile
        return CGSize(width: w, height: w / aspect)
    }

    var artSize: CGSize {
        item.isFolder ? CGSize(width: Self.folderSize.width * tile, height: Self.folderSize.height * tile) : coverSize
    }
    /// The art box (the covers stand on its bottom edge).
    private var artHeight: CGFloat { Self.artHeight * tile }

    var body: some View {
        let _ = FrameMonitor.count("cell")
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                // A tap gesture rather than a Button: on Mac Catalyst a Button takes the mouse drag
                // as a click, so `draggable` never starts.
                artwork.frame(width: artSize.width, height: artSize.height)
                    .background {
                        PointerHighlight(selected: pointerSelected, hovering: hovering, corner: 8,
                                         focused: PointerSelectionLook.focused(pointer)).padding(-7)
                    }
                    .overlay {
                        if dropTargeted {
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(Color.nibAccent, lineWidth: 3)
                                .padding(-6)
                        }
                    }
                    .contentShape(Rectangle())
                    .pointerClick(onClick.map { click in { click($0, false) } }, else: onTap)
                    .pointerHover($hovering, enabled: onClick != nil)
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction(.default, onTap)
                .libraryDragAndDrop(item: item, actions: actions, enabled: !selecting, targeted: $dropTargeted)
                .pointerItemMenu(item: item, actions: actions, enabled: !selecting)
                .accessibilityLabel(item.title)
                .accessibilityValue(itemAccessibilityValue(item))
                .accessibilityHint(selecting ? "Selects the item" : (item.isFolder ? "Opens the folder" : "Opens the notebook"))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(itemIdentifier(item))

                if selecting {
                    SelectionBadge(selected: selected)
                        .padding(.bottom, item.isFolder ? 30 : 17)
                        .allowsHitTesting(false)
                } else {
                    // Folders take a star too, on the folder's front.
                    FavoriteStar(store: store, item: item)
                        .offset(y: item.isFolder ? 10 : -5)
                        .frame(width: artSize.width, height: artSize.height, alignment: .topTrailing)
                }
            }
            .frame(width: cellWidth, height: artHeight, alignment: .bottom)

            Group {
                if let pointer, pointer.renaming == item.id {
                    // The Mac: the name is edited in place, as in Finder.
                    InlineRenameField(item: item, font: .systemFont(ofSize: 13), alignment: .center,
                                      handOff: { pointer.takeKeyboard() }) { name in
                        pointer.finishRename(item, name: name, actions: actions)
                    }
                    .frame(width: cellWidth - 4, height: 20)
                    .padding(.top, -3)
                } else if let onClick {
                    pointerTitle(onClick)
                } else {
                    // The arrow points at the middle of the cover's edge, not
                    // at the title, so the menu sits high (its top 32 pt under the screen's top).
                    DocumentMenuButton(item: item, actions: actions, arrowEdge: .leading, anchor: menuAnchor) {
                        titleLabel
                    }
                    .allowsHitTesting(!selecting)
                    .accessibilityLabel("\(item.title), options")
                    .accessibilityIdentifier("\(itemIdentifier(item)).menu")
                }
            }
            // The title's cap top 28 pt under a portrait cover (was 2 pt high).
            .padding(.top, Self.titleGap)

            HStack(spacing: 4) {
                CloudStateIcon(entry: item.entry)
                Text(LibraryDate.string(item.modified))
            }
                .font(.system(size: 10))
                .foregroundStyle(Color.nibSecondaryText) // 4.5:1 text contrast
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                // The date's cap top 17.5 pt under the title's (was 15).
                .padding(.top, 2.5)
                .accessibilityHidden(true)
                .accessibilityIdentifier("\(itemIdentifier(item)).date")
            Spacer(minLength: 0)
        }
        .frame(width: cellWidth, height: Self.height - Self.artHeight + artHeight, alignment: .top)
    }

    /// The cover's rect in the title label's coordinates: the label is `width - 4` wide, centred,
    /// `titleGap` under the art box, and the art sits at the box's bottom, centred.
    private var menuAnchor: CGRect {
        let art = artSize
        return CGRect(x: (cellWidth - art.width) / 2 - 2, y: -Self.titleGap - art.height, width: art.width, height: art.height)
    }

    private var titleLabel: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            titleText
                .font(.system(size: 13))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.tail)
            // The chevron is 6 x 3.5 pt (9 pt semibold drew 8 x 4.5).
            Image(systemName: "chevron.down")
                .font(.system(size: 7, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .foregroundStyle(.primary)
        .frame(maxWidth: cellWidth - 4)
        .contentShape(Rectangle())
    }

    /// The Mac: the title selects (a click on the selected item's title renames it, as in Finder) and only the chevron
    /// opens the item's menu. A selected title sits on an accent capsule.
    private func pointerTitle(_ onClick: @escaping (UIKeyModifierFlags, Bool) -> Void) -> some View {
        HStack(alignment: .center, spacing: 2) {
            titleText
                .font(.system(size: 13))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.tail)
                .foregroundStyle(pointerSelected && titleFocused ? Color.white : Color.primary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background {
                    if pointerSelected {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(titleFocused ? Color.nibAccent : PointerSelectionLook.unfocusedTitle)
                    }
                }
                .contentShape(Rectangle())
                .gesture(PointerClick { onClick($0, true) })
                .accessibilityAddTraits(.isButton)
            DocumentMenuButton(item: item, actions: actions, arrowEdge: .leading, anchor: menuAnchor) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    // Hover: an 18 pt circle on the chevron, as the open tab's menu chevron.
                    .pointerHoverFill(Circle(), size: CGSize(width: HoverShape.Size.closeCircle, height: HoverShape.Size.closeCircle))
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("\(item.title), options")
            .accessibilityIdentifier("\(itemIdentifier(item)).menu")
        }
        .frame(maxWidth: cellWidth - 4)
        .padding(.top, -2)
    }

    /// The selected title's capsule is the accent while the page has the keys (and always outside the tree).
    private var titleFocused: Bool { PointerSelectionLook.focused(pointer) ?? true }

    private var titleText: Text {
        if let match = highlight?.match(item.title) { return Text(highlighted(match)) }
        return Text(item.title)
    }

    @ViewBuilder private var artwork: some View {
        if item.isFolder {
            FolderGlyph(rgba: item.folderColor, icon: item.folderIcon)
        } else {
            LibraryCover(title: item.title, info: item.info, url: item.url, size: coverSize)
        }
    }
}

/// List row: rows 84 tall across the content, a small cover,
/// the title (15 pt) and date (11 pt) from x 80, then the 44 x 44 menu chevron and star at the
/// right; folders add a disclosure chevron. Hairlines between rows.
struct LibraryListRow: View {
    let store: LibraryStore
    let item: LibraryItem
    let actions: ItemActions
    let selecting: Bool
    let selected: Bool
    /// The Mac: selected by a click (Finder), outside select mode.
    var pointerSelected = false
    let onTap: () -> Void
    /// The Mac: a click with its modifier keys in place of `onTap` (a click selects, a double click opens), and
    /// whether it landed on the title (a click on the selected item's title renames it, as in Finder).
    var onClick: ((UIKeyModifierFlags, Bool) -> Void)? = nil
    @State private var dropTargeted = false
    @State private var hovering = false
    /// The Mac: where the title is in the row, to tell a click on it.
    @State private var titleFrame: CGRect = .zero
    /// The Mac's Finder-style state (rename in place); nil on the iPad and iPhone.
    @Environment(LibraryPointerState.self) private var pointer: LibraryPointerState?

    static let height: CGFloat = 84
    private static let rowSpace = "libraryListRow"

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                ZStack(alignment: .bottom) {
                    if item.isFolder {
                        // As wide as a portrait cover (42 pt) and centred in the same
                        // 56 pt box, so folder and document thumbnails line up.
                        FolderGlyph(rgba: item.folderColor, icon: item.folderIcon).frame(width: 46, height: 38)
                            .padding(.bottom, 8)
                    } else {
                        LibraryCover(title: item.title, info: item.info, url: item.url,
                                     size: LibraryCover.size(for: item.info, fitting: CGSize(width: 42, height: 54)),
                                     showsTitle: false)
                            .frame(width: 42, height: 54)
                    }
                    if selecting {
                        SelectionBadge(selected: selected, size: 24).padding(.bottom, 4)
                    }
                }
                .frame(width: 56, height: 60)
                // The thumbnail's top 11 pt under the row's top (was 15.5).
                .padding(.bottom, 9)
                .padding(.leading, 3)
                VStack(alignment: .leading, spacing: 4) {
                    // Title cap height 9.5 pt (13 pt medium), date 10 pt.
                    if let pointer, pointer.renaming == item.id {
                        // The Mac: the name is edited in place, as in Finder.
                        InlineRenameField(item: item, font: .systemFont(ofSize: 13, weight: .medium), alignment: .natural,
                                          handOff: { pointer.takeKeyboard() }) { name in
                            pointer.finishRename(item, name: name, actions: actions)
                        }
                        .frame(maxWidth: 360, minHeight: 20, maxHeight: 20)
                        .padding(.leading, -4)
                    } else {
                        Text(item.title)
                            .font(PhoneCompanion.library ? .body.weight(.medium) : .system(size: 13, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(PhoneCompanion.library ? 3 : 1)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.rowSpace)) } action: {
                                if onClick != nil { titleFrame = $0 }
                            }
                    }
                    HStack(spacing: 4) {
                        CloudStateIcon(entry: item.entry)
                        Text(LibraryDate.string(item.modified))
                    }
                        // The phone companion reads at the phone's text sizes and follows Dynamic Type.
                        .font(PhoneCompanion.library ? .footnote : .system(size: 10))
                        .foregroundStyle(Color.nibSecondaryText)
                }
                .padding(.leading, 21)
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .coordinateSpace(.named(Self.rowSpace))
            .pointerClick(at: onClick.map { click in { flags, point in
                click(flags, titleFrame.insetBy(dx: -4, dy: -3).contains(point))
            } }, else: onTap)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, onTap)
            .libraryDragAndDrop(item: item, actions: actions, enabled: !selecting, targeted: $dropTargeted)
            .pointerItemMenu(item: item, actions: actions, enabled: !selecting)
            .accessibilityLabel(item.title)
            .accessibilityValue(itemAccessibilityValue(item))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier(itemIdentifier(item))

            if !selecting {
                DocumentMenuButton(item: item, actions: actions, arrowEdge: .trailing) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("\(item.title), options")
                .accessibilityIdentifier("\(itemIdentifier(item)).menu")

                // Folders have the star too, then a disclosure chevron.
                FavoriteStar(store: store, item: item, outlined: true)
            }
            // A fixed 22 pt slot on every row (an empty Group would collapse to nothing).
            Color.clear
                .frame(width: 22, height: 44)
                .overlay(alignment: .trailing) {
                    if item.isFolder && !selecting {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                            // Inside the row's margin, clear of the separator's end.
                            .padding(.trailing, 6)
                            .accessibilityHidden(true)
                    }
                }
        }
        .modifier(ListRowHeight(height: Self.height))
        .background(RoundedRectangle(cornerRadius: 10)
            .fill(dropTargeted ? Color.nibAccent.opacity(0.15) : Color.clear))
        .background {
            PointerHighlight(selected: pointerSelected, hovering: hovering, corner: 10,
                             focused: PointerSelectionLook.focused(pointer))
        }
        .pointerHover($hovering, enabled: onClick != nil)
    }
}

/// A list row's height: fixed, or on the phone companion (`PhoneCompanion.library`) at least that and taller when
/// Dynamic Type needs it.
private struct ListRowHeight: ViewModifier {
    let height: CGFloat
    func body(content: Content) -> some View {
        if PhoneCompanion.library {
            content.frame(minHeight: height)
        } else {
            content.frame(height: height)
        }
    }
}

/// The Mac's hover and selection behind a tile's cover or a list row (Finder's grey rounded highlight): selected a
/// clear accent tint, hovered a faint fill. Nothing on the iPad and iPhone (never selected or hovered there).
struct PointerHighlight: View {
    let selected: Bool
    let hovering: Bool
    let corner: CGFloat
    /// The Mac library tree (`PointerSelectionLook`): true while the page has the keys (the tint gets an accent
    /// ring), false while they are elsewhere (Finder's grey). Nil: the accent tint alone.
    var focused: Bool? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        shape.fill(fill)
            .overlay {
                if selected, focused == true { shape.strokeBorder(Color.nibAccent, lineWidth: 2) }
            }
            .allowsHitTesting(false)
            // Hover fades on the rule set's timing (`HoverShape`); selection changes at once.
            .animation(.easeOut(duration: hovering ? HoverShape.fadeIn : HoverShape.fadeOut), value: hovering)
    }

    private var fill: Color {
        if selected { return focused == false ? PointerSelectionLook.unfocusedFill : Color.nibAccent.opacity(0.22) }
        return hovering ? Color(uiColor: PointerChrome.hoverFillRow) : Color.clear
    }
}

/// The Mac library tree's selection (Finder): accent while the page has the keys, grey while the sidebar or anything
/// else has them, so the pane with the keys reads at a glance. Today's library keeps the accent tint alone.
enum PointerSelectionLook {
    static let unfocusedFill = Color.primary.opacity(0.13)
    static let unfocusedTitle = Color.primary.opacity(0.16)

    /// Nil outside the tree; else whether the page has the keys (its rename field counts).
    @MainActor static func focused(_ pointer: LibraryPointerState?) -> Bool? {
        guard MacLibraryTree.isOn, let pointer else { return nil }
        return pointer.hasKeys || pointer.renaming != nil
    }
}

extension View {
    /// The Mac: `click` with the modifier keys held, in place of the iPad's tap. Nil: `tap`.
    @ViewBuilder func pointerClick(_ click: ((UIKeyModifierFlags) -> Void)?, else tap: @escaping () -> Void) -> some View {
        if let click {
            gesture(PointerClick(action: click))
        } else {
            onTapGesture(perform: tap)
        }
    }

    /// `pointerClick` with where the click landed, in the view's own space.
    @ViewBuilder func pointerClick(at click: ((UIKeyModifierFlags, CGPoint) -> Void)?, else tap: @escaping () -> Void) -> some View {
        if let click {
            gesture(PointerClickAt(action: click))
        } else {
            onTapGesture(perform: tap)
        }
    }

    /// Tracks the pointer over the view (the Mac only).
    @ViewBuilder func pointerHover(_ hovering: Binding<Bool>, enabled: Bool) -> some View {
        if enabled {
            onHover { hovering.wrappedValue = $0 }
        } else {
            self
        }
    }
}

/// "Notebook, Today at 9:41 AM": the kind and the date VoiceOver reads after the title.
func itemAccessibilityValue(_ item: LibraryItem) -> String {
    let kind = item.isFolder ? "Folder" : (item.info?.locked == true ? "Locked Notebook" : "Notebook")
    let date = LibraryDate.string(item.modified)
    let cloud = CloudStateIcon.description(item.entry).map { ", \($0)" } ?? ""
    return (date.isEmpty ? kind : "\(kind), \(date)") + cloud
}

extension View {
    /// Items drag by their path relative to Documents; folders take drops of other items (moved
    /// into them).
    @ViewBuilder
    func libraryDragAndDrop(item: LibraryItem, actions: ItemActions, enabled: Bool,
                            targeted: Binding<Bool>) -> some View {
        if !enabled {
            self
        } else if LibraryFinder.isOn {
            // Mac: the same path, and a PDF for Finder (`LibraryFinder`).
            // A folder also takes files from Finder, which import into it (`LibraryFinder.dropOnFolder`).
            if item.isFolder {
                onDrag { LibraryFinder.dragProvider(for: item) }
                    .onDrop(of: LibraryFinder.dropTypes, delegate: LibraryDropDelegate(targeted: targeted) { providers in
                        LibraryFinder.dropOnFolder(providers, folder: item.entry.relativePath, actions: actions)
                    })
            } else {
                onDrag { LibraryFinder.dragProvider(for: item) }
            }
        } else if item.isFolder {
            draggable(item.entry.relativePath)
                .dropDestination(for: String.self) { paths, _ in
                    actions.drop(paths, item.entry.relativePath)
                } isTargeted: { targeted.wrappedValue = $0 }
        } else {
            draggable(item.entry.relativePath)
        }
    }
}

struct FavoriteStar: View {
    /// The favourite star: #D65746.
    static let favoriteRed = Color(red: 214 / 255, green: 87 / 255, blue: 70 / 255)
    /// The off star is solid #999999 on the cover, about 15.5 pt across (was grey at 75%).
    static let offGrey = Color(red: 153 / 255, green: 153 / 255, blue: 153 / 255)

    /// On a pale Route cover ground the off star is darker (#6E6E73, about 4.5:1 on the grounds; #999999
    /// measured 2.3 to 2.7:1 there). Dark Route grounds, page covers and flat covers keep `offGrey`.
    static let offGreyOnPale = Color(red: 110 / 255, green: 110 / 255, blue: 115 / 255)

    let store: LibraryStore
    let item: LibraryItem
    var outlined = false

    private var offColor: Color {
        guard let cover = item.info?.cover, let (_, variant) = CoverCatalog.resolve(cover), !variant.isDark,
              item.info?.coverHasMarks != true, item.info?.locked != true else { return Self.offGrey }
        return Self.offGreyOnPale
    }

    var body: some View {
        let on = store.isFavorite(item)
        Button { store.toggleFavorite(item) } label: {
            Image(nib: on || !outlined ? "star.fill" : "star")
                // The list star is 21 x 20 pt (20 pt drew 19 x 18).
                .font(.system(size: outlined ? 22 : 18, weight: .regular))
                .foregroundStyle(on ? Self.favoriteRed : (outlined ? Color.primary : offColor))
                .background {
                    // A flat dark copy instead of a blurred shadow (no offscreen pass while scrolling).
                    if !outlined {
                        Image(nib: "star.fill")
                            .font(.system(size: 20, weight: .regular))
                            .foregroundStyle(Color.black.opacity(0.22))
                    }
                }
                .frame(width: 44, height: 44)
                // Hover (the Mac): a dark translucent disc with a light rim behind the star, which reads on any cover
                // (a tint in the app's appearance vanished on white covers in dark mode).
                .pointerHoverOnArt(Circle(), size: CGSize(width: 30, height: 30))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(on ? "Remove from Favorites" : "Add to Favorites")
        .accessibilityLabel(on ? "Remove \(item.title) from Favorites" : "Add \(item.title) to Favorites")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("\(itemIdentifier(item)).favorite")
    }
}

/// The selection circle: a hollow white ring over a faint veil; selected, a filled
/// accent disc with a white ring and a white check.
struct SelectionBadge: View {
    let selected: Bool
    var size: CGFloat = 32

    var body: some View {
        ZStack {
            if selected {
                // A blue disc with a white ring and a white check.
                Circle().fill(Color.nibAccent)
                Circle().strokeBorder(Color.white, lineWidth: size * 0.06)
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.45, weight: .bold))
                    .foregroundStyle(.white)
            } else {
                // A hollow ring over a faint light veil,
                // lighter than the dark disc Nib had; the shadow keeps the ring on white covers.
                Circle().fill(Color(white: 0.55).opacity(0.3))
                Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: size * 0.05)
                    .shadow(color: .black.opacity(0.35), radius: 1.5)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// iCloud state next to an item's date: not downloaded yet (downloads when opened), downloading,
/// a download error, versions from two devices that Nib will keep both of, then this device's
/// changes not in iCloud yet (uploading or waiting) and a failed upload.
struct CloudStateIcon: View {
    let entry: LibraryEntry

    static func description(_ entry: LibraryEntry) -> String? {
        guard entry.kind == .notebook else { return nil }
        if entry.hasConflicts { return "Versions from two devices" }
        switch entry.downloadState {
        case .notDownloaded: return "In iCloud, not downloaded"
        case .downloading: return "Downloading"
        case .error: return "Download failed"
        case .current, .stale: break
        }
        switch entry.shownUploadState {
        case .uploading: return "Uploading"
        case .waiting: return "Waiting to upload"
        case .error: return "Upload failed"
        case .uploaded, nil: return nil
        }
    }

    var body: some View {
        if let symbol {
            Image(systemName: symbol)
                .foregroundStyle(isProblem ? Color.orange : Color.secondary)
                .accessibilityIdentifier(identifier)
        }
    }

    private var isProblem: Bool {
        entry.hasConflicts || entry.downloadState == .error
            || (entry.downloadState != .downloading && entry.downloadState != .notDownloaded && entry.shownUploadState == .error)
    }

    private var identifier: String {
        switch entry.downloadState {
        case .current, .stale:
            if !entry.hasConflicts, let up = entry.shownUploadState, up != .uploaded { return "item.cloud.upload.\(up)" }
            return "item.cloud.\(entry.downloadState)"
        default: return "item.cloud.\(entry.downloadState)"
        }
    }

    private var symbol: String? {
        guard entry.kind == .notebook else { return nil }
        if entry.hasConflicts { return "exclamationmark.icloud" }
        switch entry.downloadState {
        case .notDownloaded: return "icloud.and.arrow.down"
        case .downloading: return "arrow.down.circle.dotted"
        case .error: return "exclamationmark.icloud"
        case .current, .stale: break
        }
        switch entry.shownUploadState {
        case .uploading, .waiting: return "icloud.and.arrow.up"
        case .error: return "exclamationmark.icloud"
        case .uploaded, nil: return nil
        }
    }
}
