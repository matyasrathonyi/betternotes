import Foundation
import Observation
import NibFormat
import NibRender
import NibStore

/// The user's own templates, hidden built-in templates (edit mode's Delete), and the
/// defaults a new notebook starts with.
///
/// Templates live in `Application Support/Nib/Templates/` (local, never synced, never inside a library):
/// `templates.json` plus one file per template (`<id>.png|jpg|pdf...`). The index is a few hundred
/// bytes, read once on first use; template files are memory mapped when a gallery first shows them.
@MainActor @Observable
final class TemplateLibrary {
    static let shared = TemplateLibrary()

    struct Template: Codable, Hashable, Identifiable, Sendable {
        var id: UUID
        var name: String
        var file: String
        var kind: String // "image" | "pdf"
        var pageSize: Size?
    }

    struct Group: Codable, Hashable, Identifiable, Sendable {
        var id: String
        var name: String
        var templates: [Template]
    }

    struct Index: Codable, Equatable, Sendable {
        var groups: [Group] = []
        /// Built-in template ids the user deleted (shown again by Restore Default Templates).
        var hiddenBuiltIns: [String] = []
        /// Built-in cover design ids the user deleted in the cover gallery's edit mode.
        var hiddenCovers: [String] = []
        /// Names the user gave built-in rows and templates in edit mode, keyed by `NameKey`.
        var names: [String: String] = [:]
        /// Row order set with the edit mode reorder handles (ids; rows not listed keep catalogue order).
        var paperGroupOrder: [String] = []
        var coverGroupOrder: [String] = []

        init() {}

        // Older index files have only the first two keys; every later key is optional.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            groups = try c.decodeIfPresent([Group].self, forKey: .groups) ?? []
            hiddenBuiltIns = try c.decodeIfPresent([String].self, forKey: .hiddenBuiltIns) ?? []
            hiddenCovers = try c.decodeIfPresent([String].self, forKey: .hiddenCovers) ?? []
            names = try c.decodeIfPresent([String: String].self, forKey: .names) ?? [:]
            paperGroupOrder = try c.decodeIfPresent([String].self, forKey: .paperGroupOrder) ?? []
            coverGroupOrder = try c.decodeIfPresent([String].self, forKey: .coverGroupOrder) ?? []
        }
    }

    /// Keys of `Index.names`: a built-in paper row, paper template, cover row or cover design.
    enum NameKey {
        static func paperGroup(_ id: String) -> String { "paperGroup:\(id)" }
        static func paper(_ id: String) -> String { "paper:\(id)" }
        static func coverGroup(_ id: String) -> String { "coverGroup:\(id)" }
        static func cover(_ id: String) -> String { "cover:\(id)" }
    }

    /// One row of the paper gallery in display order: a built-in group (its visible templates plus the
    /// user's additions) or a group the user created.
    struct PaperRow: Identifiable, Hashable {
        let id: String
        let name: String
        let isBuiltIn: Bool
        let styles: [PaperCatalog.Style]
        let custom: [Template]
    }

    /// Custom templates added to a built-in row (Essentials, Writing Papers...) use that row's id;
    /// templates in groups the user created use the group's own id.
    private(set) var index = Index()
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var dataCache: [UUID: ImportedTemplate] = [:]
    private(set) var revision = 0

    let folder: URL

    init(folder: URL? = nil) {
        self.folder = folder ?? (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                              appropriateFor: nil, create: true))
            .map { $0.appending(path: "Nib/Templates\(DebugIsolation.suffix)", directoryHint: .isDirectory) }
            ?? FileManager.default.temporaryDirectory.appending(path: "NibTemplates", directoryHint: .isDirectory)
    }

    private var indexURL: URL { folder.appending(path: "templates.json") }

    private func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        // Tiny metadata file; a damaged one is kept aside and the library starts empty.
        guard let data = try? Data(contentsOf: indexURL) else { return }
        if let i = try? NibJSON.decode(Index.self, from: data) {
            index = i
        } else {
            try? FileManager.default.moveItem(at: indexURL, to: folder.appending(path: "templates-damaged-\(Int(Date().timeIntervalSince1970)).json"))
        }
    }

    private func save() {
        revision += 1
        let data = try? NibJSON.encode(index)
        let url = indexURL, folder = self.folder
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data?.write(to: url, options: .atomic)
        }
    }

    // MARK: Reading

    var groups: [Group] { ensureLoaded(); return index.groups }

    /// Built-in paper template groups, without the templates the user deleted.
    var builtInPaperGroups: [PaperCatalog.Group] {
        ensureLoaded()
        let hidden = Set(index.hiddenBuiltIns)
        return PaperCatalog.groups.map { g in
            PaperCatalog.Group(id: g.id, name: g.name, styles: g.styles.filter { !hidden.contains($0.id) })
        }
    }

    /// Groups the user created (rows after the built-in ones).
    var customGroups: [Group] {
        let builtIn = Set(PaperCatalog.groups.map(\.id))
        return groups.filter { !builtIn.contains($0.id) }
    }

    /// The user's templates added to a row.
    func templates(in groupID: String) -> [Template] {
        groups.first { $0.id == groupID }?.templates ?? []
    }

    /// The user's name for a built-in item, else its catalogue name.
    func name(_ key: String, default fallback: String) -> String {
        ensureLoaded()
        return index.names[key] ?? fallback
    }

    /// Every paper row in the order the user set (built-in rows first by default).
    var paperRows: [PaperRow] {
        let builtIn = builtInPaperGroups.map { g in
            PaperRow(id: g.id, name: name(NameKey.paperGroup(g.id), default: g.name), isBuiltIn: true,
                     styles: g.styles, custom: templates(in: g.id))
        }
        let custom = customGroups.map { g in
            PaperRow(id: g.id, name: g.name, isBuiltIn: false, styles: [], custom: g.templates)
        }
        return Self.ordered(builtIn + custom, by: index.paperGroupOrder)
    }

    /// Cover rows without deleted designs (empty rows dropped), renamed and in the user's order. Hidden ids,
    /// names and row order saved for the covers before the Route family name no Route design or group, so
    /// they are ignored (several old designs map to one Route design, and none of them should hide or
    /// rename it).
    var coverGroups: [CoverCatalog.Group] {
        ensureLoaded()
        let hidden = Set(index.hiddenCovers)
        let groups = CoverCatalog.groups.compactMap { g -> CoverCatalog.Group? in
            let designs = g.designs.filter { !hidden.contains($0.id) }
            guard !designs.isEmpty else { return nil }
            return CoverCatalog.Group(id: g.id, name: name(NameKey.coverGroup(g.id), default: g.name), designs: designs)
        }
        return Self.ordered(groups, by: index.coverGroupOrder)
    }

    func coverName(_ design: CoverCatalog.Design) -> String { name(NameKey.cover(design.id), default: design.name) }
    func paperName(_ style: PaperCatalog.Style) -> String { name(NameKey.paper(style.id), default: style.name) }

    /// Items listed in `order` first, in that order; the rest keep their place after them.
    static func ordered<T: Identifiable>(_ items: [T], by order: [T.ID]) -> [T] where T.ID == String {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return items.enumerated().sorted { a, b in
            (rank[a.element.id] ?? order.count + a.offset, a.offset) < (rank[b.element.id] ?? order.count + b.offset, b.offset)
        }.map(\.element)
    }

    func isHidden(_ style: PaperCatalog.Style) -> Bool {
        ensureLoaded()
        return index.hiddenBuiltIns.contains(style.id)
    }

    /// A custom template as an `ImportedTemplate` (data memory mapped, read off the main thread).
    func load(_ t: Template) async -> ImportedTemplate? {
        if let hit = dataCache[t.id] { return hit }
        let url = folder.appending(path: t.file)
        let loaded: Data? = await Task.detached(priority: .userInitiated) {
            try? Data(contentsOf: url, options: .mappedIfSafe)
        }.value
        guard let data = loaded else { return nil }
        let ext = (t.file as NSString).pathExtension
        let it = ImportedTemplate(id: t.id, name: t.name, data: data, ext: ext,
                                  kind: t.kind == "pdf" ? .pdf : .image, pdfPageSize: t.pageSize)
        dataCache[t.id] = it
        return it
    }

    // MARK: Changing

    /// Saves an imported file as a reusable template in `groupID`. The file is written off
    /// the main thread before the index points at it.
    @discardableResult
    func add(_ imported: ImportedTemplate, name: String? = nil, to groupID: String) async throws -> Template {
        ensureLoaded()
        let file = "\(imported.id.uuidString).\(imported.ext)"
        let url = folder.appending(path: file), folder = self.folder, data = imported.data
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }.value
        let t = Template(id: imported.id, name: name ?? imported.name, file: file,
                         kind: imported.kind == .pdf ? "pdf" : "image", pageSize: imported.pdfPageSize)
        dataCache[t.id] = imported
        if let gi = index.groups.firstIndex(where: { $0.id == groupID }) {
            index.groups[gi].templates.append(t)
        } else {
            let name = PaperCatalog.groups.first { $0.id == groupID }?.name ?? "My Templates"
            index.groups.append(Group(id: groupID, name: name, templates: [t]))
        }
        save()
        return t
    }

    /// `Create new group`.
    @discardableResult
    func createGroup(named name: String) -> Group {
        ensureLoaded()
        let g = Group(id: "custom-\(UUID().uuidString)", name: Self.cleanName(name, fallback: "New Group"), templates: [])
        index.groups.append(g)
        save()
        return g
    }

    /// Renames a row: a group the user made keeps its name in the group, a built-in row in `names`.
    func renameGroup(_ id: String, to name: String) {
        ensureLoaded()
        if PaperCatalog.groups.contains(where: { $0.id == id }) {
            rename(key: NameKey.paperGroup(id), to: name)
            // The row of the user's additions to a built-in group shows the same name.
            if let i = index.groups.firstIndex(where: { $0.id == id }) { index.groups[i].name = Self.cleanName(name, fallback: index.groups[i].name) }
            save()
            return
        }
        guard let i = index.groups.firstIndex(where: { $0.id == id }) else { return }
        index.groups[i].name = Self.cleanName(name, fallback: index.groups[i].name)
        save()
    }

    /// Renames a built-in item (`NameKey`); an empty name brings the catalogue name back.
    func rename(key: String, to name: String) {
        ensureLoaded()
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { index.names[key] = nil } else { index.names[key] = String(t.prefix(80)) }
        save()
    }

    /// Edit mode reorder: moves row `id` to the place of `target` (paper or cover rows).
    func movePaperRow(_ id: String, to target: String) {
        index.paperGroupOrder = Self.moved(id, to: target, in: paperRows.map(\.id))
        save()
    }

    func moveCoverRow(_ id: String, to target: String) {
        index.coverGroupOrder = Self.moved(id, to: target, in: coverGroups.map(\.id))
        save()
    }

    /// `ids` with `id` moved to `target`'s index (unchanged when either is unknown).
    static func moved(_ id: String, to target: String, in ids: [String]) -> [String] {
        guard id != target, let from = ids.firstIndex(of: id), let to = ids.firstIndex(of: target) else { return ids }
        var ids = ids
        ids.remove(at: from)
        ids.insert(id, at: to)
        return ids
    }

    /// Deletes cover designs from the gallery (Restore Default Templates shows them again).
    func hideCovers(_ ids: Set<String>) {
        ensureLoaded()
        for id in ids where !index.hiddenCovers.contains(id) { index.hiddenCovers.append(id) }
        save()
    }

    func rename(_ templateID: UUID, to name: String) {
        ensureLoaded()
        for gi in index.groups.indices {
            if let ti = index.groups[gi].templates.firstIndex(where: { $0.id == templateID }) {
                index.groups[gi].templates[ti].name = Self.cleanName(name, fallback: index.groups[gi].templates[ti].name)
                dataCache[templateID] = nil
                save()
                return
            }
        }
    }

    /// Deletes custom templates (their files too) and hides built-in ones. Empty user groups go away.
    func delete(custom ids: Set<UUID>, builtIn styleIDs: Set<String>) {
        ensureLoaded()
        var files: [URL] = []
        var emptied: Set<String> = []
        for gi in index.groups.indices {
            let before = index.groups[gi].templates.count
            for t in index.groups[gi].templates where ids.contains(t.id) { files.append(folder.appending(path: t.file)) }
            index.groups[gi].templates.removeAll { ids.contains($0.id) }
            if before > 0 && index.groups[gi].templates.isEmpty { emptied.insert(index.groups[gi].id) }
        }
        // Rows of built-in groups only carried the user's additions; drop them once empty.
        let builtIn = Set(PaperCatalog.groups.map(\.id))
        index.groups.removeAll { emptied.contains($0.id) && builtIn.contains($0.id) }
        for id in styleIDs where !index.hiddenBuiltIns.contains(id) { index.hiddenBuiltIns.append(id) }
        for id in ids { dataCache[id] = nil }
        save()
        Task.detached(priority: .utility) { for f in files { try? FileManager.default.removeItem(at: f) } }
    }

    func deleteGroup(_ id: String) {
        ensureLoaded()
        guard let g = index.groups.first(where: { $0.id == id }) else { return }
        delete(custom: Set(g.templates.map(\.id)), builtIn: [])
        index.groups.removeAll { $0.id == id }
        save()
    }

    /// Troubleshooting > `Restore Default Templates`: shows deleted built-in templates again; the
    /// user's own templates and groups stay as they are.
    func restoreDefaultTemplates() {
        ensureLoaded()
        index.hiddenBuiltIns = []
        index.hiddenCovers = []
        save()
    }

    static func cleanName(_ s: String, fallback: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? fallback : String(t.prefix(80))
    }
}

// MARK: New notebook defaults

/// What the New Notebook sheet starts with: the last choices made there, or the ones set in
/// Manage Notebook Templates. Kept in UserDefaults; unknown ids fall back to the built-in defaults.
struct NotebookTemplateDefaults: Codable, Equatable, Sendable {
    var coverOn = true
    var coverDesign = CoverCatalog.defaultDesign.id
    var coverVariant = CoverCatalog.defaultVariant.id
    /// A built-in style id, or `custom:<uuid>` for one of the user's templates.
    var paper = PaperCatalog.defaultStyle.id
    var paperColor = PaperCatalog.defaultColor.id
    var size = PaperCatalog.defaultSize.portrait

    static let key = "newNotebookDefaults" + DebugIsolation.suffix

    static func load(_ defaults: UserDefaults = .standard) -> NotebookTemplateDefaults {
        guard let data = defaults.data(forKey: key),
              let d = try? JSONDecoder().decode(NotebookTemplateDefaults.self, from: data) else { return .init() }
        return d
    }

    func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    /// The remembered cover. Ids saved before the Route covers map to their Route design
    /// and nearest colourway; unknown ids give the default.
    var design: CoverCatalog.Design { CoverCatalog.resolve(design: coverDesign, variant: coverVariant, rgba: nil).0 }
    var variant: CoverCatalog.Variant { CoverCatalog.resolve(design: coverDesign, variant: coverVariant, rgba: nil).1 }
    var style: PaperCatalog.Style? { PaperCatalog.style(id: paper) }
    var customTemplateID: UUID? {
        paper.hasPrefix("custom:") ? UUID(uuidString: String(paper.dropFirst(7))) : nil
    }
    @MainActor var color: PaperCatalog.PaperColor {
        let c = PaperCatalog.allColors.first { $0.id == paperColor }
            ?? CustomPaperColors.shared.color(id: paperColor)
            ?? PaperCatalog.defaultColor
        return (style ?? PaperCatalog.defaultStyle).color(preferring: c)
    }

    /// The paper choice these defaults name (a custom template must still exist).
    @MainActor
    func paperChoice(library: TemplateLibrary = .shared) async -> PaperChoice {
        if let id = customTemplateID,
           let t = library.groups.flatMap(\.templates).first(where: { $0.id == id }),
           let loaded = await library.load(t) {
            return .imported(loaded)
        }
        return .builtIn(style.flatMap { library.isHidden($0) ? nil : $0 } ?? PaperCatalog.defaultStyle)
    }

    /// Records a sheet's choices.
    mutating func record(coverOn: Bool, design: CoverCatalog.Design, variant: CoverCatalog.Variant,
                         paper: PaperChoice, color: PaperCatalog.PaperColor, size: Size) {
        self.coverOn = coverOn
        coverDesign = design.id
        coverVariant = variant.id
        switch paper {
        case .builtIn(let s): self.paper = s.id
        case .imported(let t): self.paper = "custom:\(t.id.uuidString)"
        case .existing: break
        }
        paperColor = color.id
        self.size = size
    }
}
