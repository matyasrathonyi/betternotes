import SwiftUI
import WidgetKit
import NibWidgetData
import NibInk
import NibStroke

/// Home Screen and Lock Screen widgets: `New Notebook`; `Favorites` lists the four most recent
/// favorites with New Notebook and Search. Each tap is a `nib://` link the app's `SystemRequests` handles.
/// The only library data the
/// widget sees is the small Favorites summary the app writes to the App Group container
/// (`WidgetFavorites`: titles and cover colours, never page content, never locked notebooks).
@main
struct NibWidgetBundle: WidgetBundle {
    var body: some Widget {
        NewNotebookWidget()
        NibActionsWidget()
        QuickNoteControl()
    }
}

/// Quick Note in Control Center, on the Lock Screen and on the Action button: opens Betternotes on a new
/// Markdown note in Inbox with the keyboard up (`NewQuickNoteIntent`, which runs in the app).
struct QuickNoteControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.matyasrathonyi.nib.control.quickNote") {
            ControlWidgetButton(action: NewQuickNoteIntent()) {
                Label("Quick Note", systemImage: "square.and.pencil")
            }
        }
        .displayName("Quick Note")
        .description("A new note in Betternotes, ready to type.")
    }
}

struct StaticEntry: TimelineEntry {
    let date: Date
}

/// One entry, never refreshed: New Notebook is a button, not data.
struct StaticProvider: TimelineProvider {
    func placeholder(in context: Context) -> StaticEntry { StaticEntry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (StaticEntry) -> Void) {
        completion(StaticEntry(date: .now))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<StaticEntry>) -> Void) {
        completion(Timeline(entries: [StaticEntry(date: .now)], policy: .never))
    }
}

enum NibLink {
    static let newNotebook = URL(string: "nib://new-notebook")!
    static let newDocument = URL(string: "nib://new-document")!
    static let search = URL(string: "nib://search")!
    static let favorites = URL(string: "nib://favorites")!

    static func open(id: String) -> URL {
        var c = URLComponents()
        c.scheme = "nib"
        c.host = "open"
        c.queryItems = [URLQueryItem(name: "id", value: id)]
        return c.url ?? favorites
    }
}

/// What the New widget makes: a Document on the iPhone, which cannot write ink; a notebook on the
/// iPad, as before. The widget's kind string stays, so widgets already placed keep working and follow.
enum WidgetNew {
    static var makesDocument: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    static var title: String { makesDocument ? "New Document" : "New Notebook" }
    static var url: URL { makesDocument ? NibLink.newDocument : NibLink.newNotebook }
}

struct NewNotebookWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.matyasrathonyi.nib.widget.newNotebook", provider: StaticProvider()) { _ in
            NewNotebookView()
        }
        .configurationDisplayName(WidgetNew.title)
        .description(WidgetNew.makesDocument ? "Start a new document in Betternotes." : "Start a new notebook in Betternotes.")
        .supportedFamilies([.systemSmall, .accessoryCircular])
    }
}

struct NewNotebookView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if family == .accessoryCircular {
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: "square.and.pencil").font(.title2)
                }
                .accessibilityLabel(WidgetNew.title)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 30, weight: .medium))
                        .foregroundStyle(.tint)
                    Spacer(minLength: 0)
                    Text(WidgetNew.title).font(.headline)
                    Text("Betternotes").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .widgetURL(WidgetNew.url)
        .containerBackground(for: .widget) { Color(.systemBackground) }
    }
}

struct FavoritesEntry: TimelineEntry {
    let date: Date
    let favorites: [WidgetFavorites.Item]
}

/// Reads the summary the app writes to the App Group container. The app reloads the timeline when its
/// favorites change, so the widget never refreshes on its own.
struct FavoritesProvider: TimelineProvider {
    static let sample: [WidgetFavorites.Item] = [
        .init(id: "1", title: "Biology", kind: "notebook", cover: "#2F7D5BFF", modified: nil),
        .init(id: "2", title: "Calculus", kind: "notebook", cover: "#3A62B8FF", modified: nil),
        .init(id: "3", title: "Ideas", kind: "whiteboard", cover: nil, modified: nil),
        .init(id: "4", title: "History", kind: "notebook", cover: "#B8483AFF", modified: nil),
    ]

    private func current() -> [WidgetFavorites.Item] {
        WidgetFavorites.sharedURL.map { WidgetFavorites.load(from: $0).items } ?? []
    }

    func placeholder(in context: Context) -> FavoritesEntry { FavoritesEntry(date: .now, favorites: Self.sample) }
    func getSnapshot(in context: Context, completion: @escaping (FavoritesEntry) -> Void) {
        let items = current()
        completion(FavoritesEntry(date: .now, favorites: items.isEmpty && context.isPreview ? Self.sample : items))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<FavoritesEntry>) -> Void) {
        completion(Timeline(entries: [FavoritesEntry(date: .now, favorites: current())], policy: .never))
    }
}

/// The Favorites widget: the four most recently changed favorites, with New Notebook and
/// Search. Kind string kept from the earlier actions widget so
/// widgets already on a Home Screen keep working.
struct NibActionsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.matyasrathonyi.nib.widget.actions", provider: FavoritesProvider()) { entry in
            FavoritesWidgetView(favorites: entry.favorites)
        }
        .configurationDisplayName("Favorites")
        .description("Quickly open your favorite notebooks.")
        .supportedFamilies([.systemMedium])
    }
}

struct FavoritesWidgetView: View {
    let favorites: [WidgetFavorites.Item]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Link(destination: NibLink.favorites) {
                    Label("Favorites", systemImage: "star.fill")
                        .font(.subheadline.weight(.semibold))
                        .labelStyle(.titleAndIcon)
                }
                Spacer(minLength: 0)
                headerButton(WidgetNew.title, symbol: "square.and.pencil", url: WidgetNew.url)
                headerButton("Search", symbol: "magnifyingglass", url: NibLink.search)
            }
            if favorites.isEmpty {
                Link(destination: NibLink.favorites) {
                    HStack(spacing: 14) {
                        WidgetDrawing(asset: "misc-favorites-empty", height: 60)
                        Text("Add Favorites in Betternotes and they\u{2019}ll appear here.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(0..<4, id: \.self) { i in
                        if i < favorites.count {
                            FavoriteTile(item: favorites[i])
                        } else {
                            Color.clear.frame(maxWidth: .infinity)
                        }
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .containerBackground(for: .widget) { Color(.systemBackground) }
    }

    private func headerButton(_ title: String, symbol: String, url: URL) -> some View {
        Link(destination: url) {
            HeaderButtonFace(symbol: symbol)
        }
        .accessibilityLabel(title)
    }
}

/// A header button: glyph on a round plate. In full colour the plate is the secondary background. On tinted and clear
/// Home Screens the system draws every opaque pixel in one colour, so an opaque plate swallowed its glyph (two blank
/// white circles): there the plate is a faint translucent fill and the glyph is the accented part.
struct HeaderButtonFace: View {
    let symbol: String
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .medium))
            .widgetAccentable()
            .frame(width: 30, height: 30)
            .background(Circle().fill(renderingMode == .fullColor
                                      ? AnyShapeStyle(Color(.secondarySystemBackground))
                                      : AnyShapeStyle(Color.primary.opacity(0.14))))
    }
}

struct FavoriteTile: View {
    let item: WidgetFavorites.Item

    var body: some View {
        Link(destination: NibLink.open(id: item.id)) {
            VStack(spacing: 4) {
                cover
                    .aspectRatio(0.78, contentMode: .fit)
                    .frame(maxHeight: .infinity)
                Text(item.title)
                    .font(.caption2)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityLabel(item.title)
    }

    @ViewBuilder private var cover: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 3,
                                           bottomTrailingRadius: 7, topTrailingRadius: 7)
        if let color = item.cover.flatMap(Color.init(hex:)) {
            shape.fill(color.gradient)
                .overlay(alignment: .leading) {
                    Rectangle().fill(.black.opacity(0.12)).frame(width: 4)
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 3))
                }
                .widgetAccentable()
        } else {
            shape.fill(Color.white)
                .overlay(shape.stroke(Color(.separator), lineWidth: 0.5))
                .overlay {
                    if let symbol = kindSymbol {
                        Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(.secondary)
                    }
                }
        }
    }

    private var kindSymbol: String? {
        switch item.kind {
        case "whiteboard": "scribble.variable"
        case "textDocument": "doc.text"
        default: nil
        }
    }
}

extension Color {
    /// `#RRGGBBAA` or `#RRGGBB`.
    init?(hex: String) {
        var digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        if digits.count == 6 { digits += "FF" }
        guard digits.count == 8, let v = UInt32(digits, radix: 16) else { return nil }
        self.init(.sRGB, red: Double((v >> 24) & 0xFF) / 255, green: Double((v >> 16) & 0xFF) / 255,
                  blue: Double((v >> 8) & 0xFF) / 255, opacity: Double(v & 0xFF) / 255)
    }
}

/// A Line and wash drawing in a widget. The app's `InkStill` is a UIKit view, which a widget cannot
/// show, so the widget draws the same `.nibink` through the same renderer (`LineWashRender`) into one small bitmap
/// while its view is built, synchronously: about 1 KB to decode and a few milliseconds of Core Graphics, no Metal. One
/// bitmap per appearance and scale, kept for the life of the process.
struct WidgetDrawing: View {
    let asset: String
    /// Height in points; the width follows the drawing. Shrinks to fit when the widget is shorter.
    let height: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale

    var body: some View {
        if let image = Self.image(asset, height: height, scale: max(scale, 1), dark: scheme == .dark) {
            Image(decorative: image, scale: max(scale, 1))
                .resizable()
                .widgetAccentedRenderingMode(.desaturated)
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: CGFloat(image.width) / max(scale, 1), maxHeight: height)
                .layoutPriority(1)
        }
    }

    private static var cache: [String: CGImage] = [:]

    static func image(_ asset: String, height: CGFloat, scale: CGFloat, dark: Bool) -> CGImage? {
        let key = "\(asset)|\(height)|\(scale)|\(dark)"
        if let image = cache[key] { return image }
        guard let url = Bundle.main.url(forResource: asset, withExtension: "nibink"),
              let data = try? Data(contentsOf: url), var t = try? InkTimeline(nibInk: data), t.size.height > 0 else { return nil }
        let p = LineWashStyle.palette(for: LineWashStyle.distinctColors(t.entries.map(\.stroke)))
        t.recolor(dark ? p.dark : p.light)
        let image = LineWashRender.image(of: t.entries.map(\.stroke), rect: CGRect(origin: .zero, size: t.size),
                                         scale: scale * height / t.size.height)
        cache[key] = image
        return image
    }
}
