import SwiftUI
import NibFormat
import NibRender

/// Custom paper colours: a name, a background and a foreground (line) colour that
/// re-theme any built-in template. Every template is drawn in code, so a custom colour works on all
/// of them. Kept in UserDefaults, per user, never in a library;
/// a page stores only the resulting `rgba` and `lineRGBA` (FORMAT.md section 3), so nothing new is
/// written into notebooks.
@MainActor @Observable
final class CustomPaperColors {
    static let shared = CustomPaperColors()

    private(set) var colors: [PaperCatalog.PaperColor] = []
    /// Recently picked colours for the History segment, newest first.
    private(set) var history: [RGBA] = []
    /// The Presets segment of the background and foreground pickers: the built-in set until the user
    /// adds (`+`) or removes (Edit) one.
    private(set) var presets: [RGBA] = PaperColorPickerPage.defaultPresets

    private let defaults: UserDefaults
    private static let key = "customPaperColors" + DebugIsolation.suffix
    private static let historyKey = "customPaperColorHistory" + DebugIsolation.suffix
    private static let presetsKey = "customPaperColorPresets" + DebugIsolation.suffix
    static let historyLimit = 15

    private struct Stored: Codable {
        var id: String
        var name: String
        var paper: RGBA
        var line: RGBA
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let stored = try? JSONDecoder().decode([Stored].self, from: data) {
            colors = stored.map { PaperCatalog.PaperColor(id: $0.id, name: $0.name, paper: $0.paper, line: $0.line) }
        }
        if let data = defaults.data(forKey: Self.historyKey),
           let h = try? JSONDecoder().decode([RGBA].self, from: data) {
            history = h
        }
        if let data = defaults.data(forKey: Self.presetsKey),
           let p = try? JSONDecoder().decode([RGBA].self, from: data) {
            presets = p
        }
    }

    /// `+` under the presets: keeps the current colour as a preset (once).
    func addPreset(_ rgba: RGBA) {
        guard !presets.contains(rgba) else { return }
        presets.append(rgba)
        savePresets()
    }

    /// Edit: removes a preset.
    func removePreset(_ rgba: RGBA) {
        presets.removeAll { $0 == rgba }
        savePresets()
    }

    private func savePresets() {
        if let data = try? JSONEncoder().encode(presets) { defaults.set(data, forKey: Self.presetsKey) }
    }

    /// Saves a new custom colour and returns it. An empty name becomes `Untitled`.
    @discardableResult
    func add(name: String, paper: RGBA, line: RGBA) -> PaperCatalog.PaperColor {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let c = PaperCatalog.PaperColor(id: PaperCatalog.PaperColor.customPrefix + UUID().uuidString,
                                        name: trimmed.isEmpty ? "Untitled" : trimmed, paper: paper, line: line)
        colors.append(c)
        save()
        return c
    }

    func remove(_ color: PaperCatalog.PaperColor) {
        colors.removeAll { $0.id == color.id }
        save()
    }

    func remember(_ rgba: RGBA) {
        history.removeAll { $0 == rgba }
        history.insert(rgba, at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
        if let data = try? JSONEncoder().encode(history) { defaults.set(data, forKey: Self.historyKey) }
    }

    func color(id: String) -> PaperCatalog.PaperColor? { colors.first { $0.id == id } }

    /// The colour a stored page paper uses: a built-in one, a saved custom one with the same two
    /// colours, or an unsaved `Custom` colour made from the page itself (a page from another device).
    func resolve(paper: RGBA?, line: RGBA?) -> PaperCatalog.PaperColor? {
        if let c = PaperCatalog.color(for: paper) { return c }
        guard let paper else { return nil }
        if let c = colors.first(where: { $0.paper == paper && (line == nil || $0.line == line) }) { return c }
        return PaperCatalog.PaperColor(id: PaperCatalog.PaperColor.customPrefix + "page", name: "Custom",
                                       paper: paper, line: line ?? PaperRenderer.defaultLineColor)
    }

    private func save() {
        let stored = colors.map { Stored(id: $0.id, name: $0.name, paper: $0.paper, line: $0.line) }
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: Self.key) }
    }
}

// MARK: Custom color page

/// `Customize colors` > `Custom color`: preview, Name, Background Color and Foreground Color, and the
/// blue check that saves the colour and picks it.
struct CustomPaperColorPage: View {
    let style: PaperCatalog.Style
    let pageSize: Size
    let base: PaperCatalog.PaperColor
    let save: (PaperCatalog.PaperColor) -> Void

    @State private var name = ""
    @State private var background: RGBA
    @State private var foreground: RGBA

    init(style: PaperCatalog.Style, pageSize: Size, base: PaperCatalog.PaperColor,
         save: @escaping (PaperCatalog.PaperColor) -> Void) {
        self.style = style
        self.pageSize = pageSize
        self.base = base
        self.save = save
        _background = State(initialValue: base.paper)
        _foreground = State(initialValue: base.line)
    }

    private var preview: PaperCatalog.PaperColor {
        PaperCatalog.PaperColor(id: PaperCatalog.PaperColor.customPrefix + "preview", name: name,
                                paper: background, line: foreground)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                PaperThumbnail(paper: PaperCatalog.paper(style, color: preview), pageSize: pageSize)
                    .frame(width: 103, height: 133)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                    // A 103 x 133 pt preview 81 pt under the panel's top edge.
                    .padding(.top, 35)
                    .accessibilityLabel("Preview")
                HStack(spacing: 16) {
                    Text("Name")
                    TextField("Untitled", text: $name)
                        .accessibilityIdentifier("customColor.name")
                }
                .font(.system(size: 17))
                .padding(.horizontal, 18)
                .frame(height: 56)
                .background(Capsule().fill(Color.nibSheetRow))
                VStack(spacing: 0) {
                    colorRow("Background Color", color: $background, id: "customColor.background")
                    Divider().padding(.leading, 18)
                    colorRow("Foreground Color", color: $foreground, id: "customColor.foreground")
                }
                .background(RoundedRectangle(cornerRadius: 22).fill(Color.nibSheetRow))
            }
            .padding(.horizontal, 18)
        }
        // The page is the sheet's #1A1D1E, its rows #2A2D2E (was a mid-grey slab).
        .background(Color.nibSheet.ignoresSafeArea())
        .navigationTitle("Custom color")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    save(CustomPaperColors.shared.add(name: name, paper: background, line: foreground))
                } label: {
                    ConfirmCheckLabel()
                }
                .confirmCheckStyle()
                .accessibilityLabel("Done")
                .accessibilityIdentifier("customColor.done")
            }
        }
    }

    private func colorRow(_ title: String, color: Binding<RGBA>, id: String) -> some View {
        NavigationLink {
            PaperColorPickerPage(title: title, color: color)
        } label: {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                Circle().fill(Color(rgba: color.wrappedValue))
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                    .frame(width: 30, height: 30)
                    .accessibilityHidden(true)
                Image(systemName: "chevron.right").fontWeight(.light).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .font(.system(size: 17))
            .padding(.horizontal, 18)
            .frame(height: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(PaperColorPickerPage.spokenName(color.wrappedValue))
        .accessibilityIdentifier(id)
    }
}

// MARK: Colour picker page

/// `Background Color` / `Foreground Color`: `Presets`, `Custom` (a hue and shade grid and a hex
/// field) and `History`, with native controls. Presets end with `+`
/// (keep the current colour) and the title bar has `Edit` (remove presets).
struct PaperColorPickerPage: View {
    let title: String
    @Binding var color: RGBA
    @State private var tab = 0
    @State private var hex = ""
    @State private var editing = false
    private var store: CustomPaperColors { .shared }

    /// Five neutrals, then the creams; the first cream is Nib's
    /// Yellow paper so the default shows its check.
    static let defaultPresets: [RGBA] = [
        "#FDFDFD", "#F1F1F1", "#CACDCE", "#535657", "#292929",
        "#F8F6EB", "#DCD1BE", "#CABAA1", "#B49E7F",
    ].compactMap { RGBA(hex: $0) }

    /// 23 pt swatches on a 48 pt pitch, 30.5 pt under the segments.
    enum Metrics {
        static let swatch: CGFloat = 23
        static let pitch: CGFloat = 48
        static let underSegments: CGFloat = 30.5
    }

    var body: some View {
        VStack(spacing: Metrics.underSegments) {
            Picker("", selection: $tab) {
                Text("Presets").tag(0)
                Text("Custom").tag(1)
                Text("History").tag(2)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("paperColorPicker.tabs")
            switch tab {
            case 0: swatches(store.presets, presets: true)
            case 1: custom
            default:
                if store.history.isEmpty {
                    Text("No recent colors").foregroundStyle(.secondary).padding(.top, 40)
                } else {
                    swatches(store.history, presets: false)
                }
            }
            Spacer(minLength: 0)
        }
        // Segments 90 pt and the first swatch row 147 pt under the panel's top.
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 18)
        // This page is dark (26, 29, 30) inside the lighter colour popover.
        .background(Color.nibSheet.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if tab == 0 {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(editing ? "Done" : "Edit") { withAnimation(NibMotion.curve(NibMotion.panel)) { editing.toggle() } }
                        .tint(Color.nibAccentText)
                        .accessibilityIdentifier("paperColorPicker.edit")
                }
            }
        }
        .onChange(of: tab) { if tab != 0 { editing = false } }
        .onAppear { hex = String(color.hex.dropFirst().prefix(6)) }
    }

    private func pick(_ c: RGBA) {
        color = c
        hex = String(c.hex.dropFirst().prefix(6))
        store.remember(c)
    }

    private func swatches(_ items: [RGBA], presets: Bool) -> some View {
        let gap = Metrics.pitch - Metrics.swatch
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(Metrics.swatch), spacing: gap), count: 5),
                         spacing: gap) {
            ForEach(items, id: \.hex) { c in
                Button {
                    if editing && presets { withAnimation(NibMotion.curve(NibMotion.panel)) { store.removePreset(c) } } else { pick(c) }
                } label: {
                    // A 1 pt ring at 30%, so the darkest presets (and the
                    // minus badge on them in Edit) stay visible on the dark page; 0.5 pt at 15% vanished.
                    Circle().fill(Color(rgba: c))
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.3), lineWidth: 1))
                        .overlay {
                            if c == color && !editing {
                                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(PaperCatalog.PaperColor(id: "", name: "", paper: c, line: c).isDark
                                                     ? Color.white : Color.black.opacity(0.6))
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if editing && presets {
                                Image(systemName: "minus.circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .red)
                                    .font(.system(size: 13))
                                    .offset(x: 5, y: -5)
                            }
                        }
                        .frame(width: Metrics.swatch, height: Metrics.swatch)
                        .frame(width: Metrics.pitch, height: Metrics.pitch)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(width: Metrics.swatch, height: Metrics.swatch)
                .accessibilityLabel(editing && presets ? "Remove \(Self.spokenName(c))" : Self.spokenName(c))
                .accessibilityAddTraits(c == color ? .isSelected : [])
            }
            if presets && !editing {
                Button { withAnimation(NibMotion.curve(NibMotion.panel)) { store.addPreset(color) } } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 9, weight: .light))
                        .foregroundStyle(.secondary)
                        .frame(width: 21.5, height: 21.5)
                        .overlay(Circle().strokeBorder(Color(white: 0.58), style: StrokeStyle(lineWidth: 1, dash: [2, 1.5])))
                        .frame(width: Metrics.pitch, height: Metrics.pitch)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(width: Metrics.swatch, height: Metrics.swatch)
                .accessibilityLabel("Add Current Color to Presets")
                .accessibilityIdentifier("paperColorPicker.addPreset")
            }
        }
    }

    /// 12 hues by 8 shades (light to dark), the first column greys.
    private var custom: some View {
        VStack(spacing: 16) {
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(0..<8, id: \.self) { row in
                    GridRow {
                        ForEach(0..<12, id: \.self) { col in
                            let c = Self.gridColor(row: row, col: col)
                            Rectangle().fill(Color(rgba: c))
                                .frame(width: 28, height: 28)
                                .overlay { if c == color { Rectangle().strokeBorder(Color.primary, lineWidth: 2) } }
                                .contentShape(Rectangle())
                                .onTapGesture { pick(c) }
                                .accessibilityElement()
                                .accessibilityLabel(Self.spokenName(c))
                                .accessibilityAddTraits(c == color ? [.isButton, .isSelected] : .isButton)
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            HStack {
                Text("Hex Color #").foregroundStyle(.secondary)
                TextField("FFFFFF", text: $hex)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .onSubmit { if let c = RGBA(hex: "#" + hex), hex.count == 6 { pick(c) } }
                    .accessibilityIdentifier("paperColorPicker.hex")
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(.tertiarySystemGroupedBackground)))
        }
    }

    /// A spoken name for VoiceOver: lightness and hue words (`Light Blue`, `Dark Grey`, `Cream`).
    static func spokenName(_ c: RGBA) -> String {
        guard let comps = c.components else { return c.hex }
        let ui = UIColor(red: comps.red, green: comps.green, blue: comps.blue, alpha: 1)
        var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0
        ui.getHue(&h, saturation: &sat, brightness: &b, alpha: nil)
        if sat < 0.12 {
            switch b {
            case 0.97...: return "White"
            case 0.8...: return "Light Grey"
            case 0.45...: return "Grey"
            case 0.15...: return "Dark Grey"
            default: return "Black"
            }
        }
        let hues = ["Red", "Orange", "Yellow", "Green", "Green", "Teal", "Blue", "Blue", "Purple", "Pink", "Red"]
        var hue = hues[min(hues.count - 1, Int(h * CGFloat(hues.count - 1) + 0.5))]
        if (hue == "Yellow" || hue == "Orange") && sat < 0.3 && b > 0.8 { return "Cream" }
        if hue == "Orange" && b < 0.75 { hue = "Brown" }
        let shade = b < 0.45 ? "Dark " : (sat < 0.35 ? "Light " : "")
        return shade + hue
    }

    static func gridColor(row: Int, col: Int) -> RGBA {
        if col == 0 {
            let v = 1 - Double(row) / 7
            return RGBA(red: v, green: v, blue: v)
        }
        let hue = Double(col - 1) / 11
        // Rows 0 to 3 lighten towards white (paper tints), 4 to 7 deepen.
        let saturation = row < 4 ? 0.12 + Double(row) * 0.18 : 0.75
        let brightness = row < 4 ? 1.0 : 1.0 - Double(row - 3) * 0.17
        let ui = UIColor(hue: hue, saturation: saturation, brightness: brightness, alpha: 1)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: nil)
        return RGBA(red: Double(r), green: Double(g), blue: Double(b))
    }
}
