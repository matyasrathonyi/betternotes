import SwiftUI
import NibEditing

/// Settings on the Mac (pointer first, `InputStyleMode`): Mac density, hover, and lists edited with the pointer
/// instead of edit mode. The iPad and the iPhone keep the touch sizes and edit mode (every helper here returns the
/// view unchanged there).
///
/// Sizes are in iPad points (the Mac app is the scaled iPad idiom, 77 %): a 36 pt row draws 28 Mac points, the
/// height of a row in macOS System Settings; 13 pt text stays the system body size.
@MainActor
enum SettingsMac {
    static var isOn: Bool { InputStyleMode.isPointerFirst }

    /// A page's row height: 50 pt rows (54 with icons) become 36 (39).
    static func rowHeight(_ touch: CGFloat) -> CGFloat { isOn ? (touch * 0.72).rounded() : touch }

    /// Room between two cards when a page leaves it to the system (about 35 pt there; macOS keeps about 20).
    static let sectionSpacing: CGFloat = 22

    /// Sidebar rows: 28 Mac points, as macOS's source lists.
    static let sidebarRowHeight: CGFloat = 36
    /// The chosen and hovered sidebar row's pill on the Mac: a source list's small radius, not the card's.
    static let sidebarPillRadius: CGFloat = 8

    /// The Mac's switch is smaller than the iPad's: the iPad switch at 80 % (25 pt high in a 36 pt row).
    static let switchScale: CGFloat = 0.8

    /// iOS 26 pads every list row about 13.5 pt above and below, which alone made 52 pt rows: the shared row
    /// pieces give back this much of it on the Mac (a row's own insets are a row trait their content cannot set).
    static let rowTrim: CGFloat = 8

    /// The window in front, in app points, less a margin: a fitted sheet takes its ideal size even past the window's
    /// edge, so on the Mac its ideal size stays inside this (the window can be as small as 700 x 500 Mac points).
    static func sheetLimit() -> CGSize? {
        guard isOn, let scene = MacMenu.keyWindowScene() else { return nil }
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size
        guard size.width > 0, size.height > 0 else { return nil }
        return CGSize(width: size.width - 48, height: size.height - 64)
    }
}

extension View {
    /// Mac: the row's content gives back part of the list's row padding (`SettingsMac.rowTrim`).
    @ViewBuilder func settingsMacRowTrim() -> some View {
        if SettingsMac.isOn { padding(.vertical, -SettingsMac.rowTrim) } else { self }
    }
}

// MARK: Hover

/// A row the pointer can click (a link, a choice, a menu): the shared hover tint (`PointerChrome.hoverFill`) over
/// the card under the pointer, as macOS lists do.
private struct SettingsRowHover: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        if SettingsMac.isOn {
            content
                .onHover { inside in
                    withAnimation(.easeOut(duration: inside ? HoverShape.fadeIn : HoverShape.fadeOut)) { hovering = inside }
                }
                .listRowBackground(hovering ? Color(uiColor: .secondarySystemGroupedBackground)
                    .overlay(Color(uiColor: PointerChrome.hoverFillRow)) : nil)
        } else {
            content
        }
    }
}

extension View {
    /// Mac: the row lightens under the pointer (`SettingsRowHover`).
    func settingsRowHover() -> some View { modifier(SettingsRowHover()) }
}

// MARK: Switches

/// Mac: the switch at macOS size (`SettingsMac.switchScale`), still the app's green switch.
struct SettingsMacToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer(minLength: 8)
            Toggle("", isOn: configuration.$isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .scaleEffect(SettingsMac.switchScale)
                .frame(width: 51 * SettingsMac.switchScale, height: 31 * SettingsMac.switchScale)
        }
        .settingsMacRowTrim()
        // The Tab ring (`MacTabRing`): Space or Return flips the switch.
        .macTabStop(cornerRadius: 10, wholeRow: true, activate: { configuration.isOn.toggle() })
    }
}

extension View {
    /// Mac: every switch under this view at macOS size.
    @ViewBuilder func settingsMacSwitches() -> some View {
        if SettingsMac.isOn { toggleStyle(SettingsMacToggleStyle()) } else { self }
    }
}

// MARK: Editing lists with the pointer

/// An editable row's right-click: the app's own menu (`PointerMenu`), with its enabled commands also as accessibility
/// actions (the system's context menu was reachable without the pointer), or the system's context menu.
private struct EditableRowMenu<Items: View>: ViewModifier {
    let useOwn: Bool
    let id: String?
    let items: [PointerMenuItem]
    @ViewBuilder let system: () -> Items

    private var commands: [(title: String, run: () -> Void)] {
        items.compactMap { item in
            guard item.enabled, case .action(let run) = item.kind else { return nil }
            return (item.title, run)
        }
    }

    func body(content: Content) -> some View {
        if useOwn {
            let commands = commands
            content
                .pointerContextMenu(id: id) { items }
                .accessibilityActions {
                    ForEach(commands.indices, id: \.self) { i in
                        Button(commands[i].title, action: commands[i].run)
                    }
                }
        } else {
            content.contextMenu { system() }
        }
    }
}

/// A row of a list the person orders and trims (Toolbar Customization, Writing Tools, Installed Languages). The
/// iPad edits these in edit mode (drag handles, red minus). The Mac has no edit mode: rows drag with the pointer,
/// a minus button shows on the hovered row, and a right-click menu has Move Up, Move Down and the remove action
/// (also reachable without the pointer: the context menu opens from the keyboard).
struct SettingsEditableRow: ViewModifier {
    let index: Int
    let count: Int
    var canMove = true
    let canRemove: Bool
    let removeTitle: String
    let move: (_ from: IndexSet, _ to: Int) -> Void
    let remove: () -> Void
    var identifier: String?
    @State private var hovering = false

    /// The right-click menu's rows in the app's own Mac menu (`PointerMenu`).
    private var pointerItems: [PointerMenuItem] {
        var rows: [PointerMenuItem] = []
        if canMove {
            rows.append(.action("Move Up", icon: "arrow.up", enabled: index > 0) { move(IndexSet(integer: index), index - 1) })
            rows.append(.action("Move Down", icon: "arrow.down", enabled: index < count - 1) {
                move(IndexSet(integer: index), index + 2)
            })
        }
        let removal: [PointerMenuItem] = [.action(removeTitle, icon: "minus.circle", destructive: true, enabled: canRemove,
                                                  remove)]
        return PointerMenuItem.sections([(nil, rows), (nil, removal)])
    }

    func body(content: Content) -> some View {
        if SettingsMac.isOn {
            HStack(spacing: 8) {
                content
                Spacer(minLength: 8)
                Button(action: remove) {
                    Image(systemName: "minus.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color(uiColor: .systemRed))
                        .font(.system(size: 17))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .opacity(hovering && canRemove ? 1 : 0)
                // Revealed on hover: it keeps its place and fades on the rule set's timing (rule 13).
                .animation(.easeOut(duration: hovering ? HoverShape.fadeIn : HoverShape.fadeOut), value: hovering)
                .disabled(!canRemove)
                .help(removeTitle)
                .accessibilityLabel(removeTitle)
                .accessibilityIdentifier(identifier.map { "\($0).remove" } ?? "row.remove")
            }
            .settingsMacRowTrim()
            .onHover { hovering = $0 }
            .modifier(EditableRowMenu(useOwn: PointerMenu.isOn, id: identifier.map { "\($0).menu" }, items: pointerItems) {
                if canMove {
                    Button("Move Up", systemImage: "arrow.up") { move(IndexSet(integer: index), index - 1) }
                        .disabled(index == 0)
                    Button("Move Down", systemImage: "arrow.down") { move(IndexSet(integer: index), index + 2) }
                        .disabled(index >= count - 1)
                    Divider()
                }
                Button(removeTitle, systemImage: "minus.circle", role: .destructive, action: remove)
                    .disabled(!canRemove)
            })
        } else {
            content
        }
    }
}

extension View {
    /// Mac: pointer editing for a row of an ordered list (`SettingsEditableRow`); the iPad keeps edit mode.
    func settingsEditableRow(index: Int, count: Int, canMove: Bool = true, canRemove: Bool, removeTitle: String,
                             identifier: String? = nil, move: @escaping (IndexSet, Int) -> Void,
                             remove: @escaping () -> Void) -> some View {
        modifier(SettingsEditableRow(index: index, count: count, canMove: canMove, canRemove: canRemove,
                                     removeTitle: removeTitle, move: move, remove: remove, identifier: identifier))
    }

    /// The edit mode of an ordered list: always on for the iPad's handles and minus buttons, off on the Mac, whose
    /// rows drag and remove with the pointer (`settingsEditableRow`).
    func settingsListEditing() -> some View {
        environment(\.editMode, .constant(SettingsMac.isOn ? .inactive : .active))
    }
}

// MARK: Closing from the keyboard

extension View {
    /// Mac: Escape closes the sheet (as the Mac's Cancel). Command-W closes it through the menu bar (`MacMenu`).
    @ViewBuilder func settingsEscapeCloses(unless inWindow: Bool = false, _ close: @escaping () -> Void) -> some View {
        if SettingsMac.isOn && !inWindow {
            background {
                Button("Close", action: close)
                    .keyboardShortcut(.cancelAction)
                    .opacity(0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        } else {
            self
        }
    }
}

// MARK: Default and cancel buttons

extension View {
    /// Mac: a sheet's key equivalent (Return for the default button, Escape for Cancel); the iPad keeps none, as
    /// before (its hardware keyboard users have the sheet's own buttons).
    @ViewBuilder func macKeyboardShortcut(_ shortcut: KeyboardShortcut) -> some View {
        if SettingsMac.isOn { keyboardShortcut(shortcut) } else { self }
    }

    /// A sheet's ideal size; on the Mac kept inside the window in front (`SettingsMac.sheetLimit`).
    func sheetIdealSize(width: CGFloat, height: CGFloat?) -> some View {
        let limit = SettingsMac.sheetLimit()
        return frame(idealWidth: limit.map { min(width, $0.width) } ?? width,
                     idealHeight: height.map { h in limit.map { min(h, $0.height) } ?? h })
    }

    /// A tooltip on the Mac only (the iPad keeps none where it had none).
    @ViewBuilder func macHelp(_ text: String) -> some View {
        if SettingsMac.isOn { help(text) } else { self }
    }
}

// MARK: Hover on tiles and cards

/// Mac: a rounded tint behind a tile or card under the pointer (`PointerChrome.hoverFill`, as the UIKit chrome).
private struct MacHoverHighlight: ViewModifier {
    let corner: CGFloat
    let vertical: CGFloat
    @State private var hovering = false

    func body(content: Content) -> some View {
        if SettingsMac.isOn {
            content
                .background {
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .fill(hovering ? Color(uiColor: PointerChrome.hoverFillRow) : Color.clear)
                        .padding(.vertical, -vertical)
                }
                .onHover { inside in
                    withAnimation(.easeOut(duration: inside ? HoverShape.fadeIn : HoverShape.fadeOut)) { hovering = inside }
                }
        } else {
            content
        }
    }
}

extension View {
    /// Mac: the tile or card tints under the pointer, `vertical` points beyond its frame above and below.
    func macHoverHighlight(corner: CGFloat = 12, vertical: CGFloat = 0) -> some View {
        modifier(MacHoverHighlight(corner: corner, vertical: vertical))
    }
}
