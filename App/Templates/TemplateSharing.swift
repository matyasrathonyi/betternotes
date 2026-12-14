import SwiftUI
import UniformTypeIdentifiers
import NibFormat
import NibRender
import NibStore

/// Sharing custom templates as `.nibtemplate` files:
/// `Share` in a gallery's edit bar exports the one selected template; Import tiles and Open in Nib
/// read them back into the row (or a group of the same name) they came from.
extension UTType {
    nonisolated static let nibTemplate = UTType(exportedAs: NibTemplateFile.typeIdentifier, conformingTo: .data)
}

/// The share sheet item: the file is written only when a destination asks for it.
struct TemplateShareItem: Transferable {
    let template: TemplateLibrary.Template
    let groupID: String
    let groupName: String
    let folder: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .nibTemplate) { item in
            let source = item.folder.appending(path: item.template.file)
            let data = try Data(contentsOf: source, options: .mappedIfSafe)
            let file = NibTemplateFile(name: item.template.name, group: item.groupName, groupID: item.groupID,
                                       kind: item.template.kind == "pdf" ? .pdf : .image,
                                       ext: (item.template.file as NSString).pathExtension,
                                       pageSize: item.template.pageSize, data: data)
            let dir = FileManager.default.temporaryDirectory.appending(path: "TemplateShare-\(UUID().uuidString)",
                                                                       directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let safe = item.template.name.replacingOccurrences(of: "/", with: "-")
            let url = dir.appending(path: "\(safe).\(NibTemplateFile.fileExtension)")
            try file.encoded().write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

extension TemplateLibrary {
    /// The share item for a custom template, or nil when it is not one of the user's templates.
    func shareItem(for id: UUID) -> TemplateShareItem? {
        for g in groups {
            if let t = g.templates.first(where: { $0.id == id }) {
                return TemplateShareItem(template: t, groupID: g.id, groupName: g.name, folder: folder)
            }
        }
        return nil
    }

    /// Where a received template goes: the built-in row with its id, else a user group with its
    /// name, else a new group with that name (`Imported Templates` when the file names none).
    func groupID(forReceived file: NibTemplateFile) -> String {
        if let id = file.groupID, PaperCatalog.groups.contains(where: { $0.id == id }) { return id }
        let name = file.group.map { Self.cleanName($0, fallback: "Imported Templates") } ?? "Imported Templates"
        if let g = customGroups.first(where: { $0.name == name }) { return g.id }
        return createGroup(named: name).id
    }

    /// Open in Nib / Files: reads a `.nibtemplate` and saves it. True when `url` was a template file
    /// (the caller then does nothing else with it).
    @discardableResult
    func receive(_ url: URL) async -> Bool {
        guard url.pathExtension.lowercased() == NibTemplateFile.fileExtension else { return false }
        do {
            let (template, file) = try await ImportedTemplate.loadTemplateFile(from: url)
            try await add(template, to: groupID(forReceived: file))
        } catch {
            NSLog("[Nib] Template import failed: \(error.localizedDescription)")
        }
        return true
    }
}

extension ImportedTemplate {
    /// Reads a `.nibtemplate` (coordinated, off the main thread). The template gets a new id.
    static func loadTemplateFile(from url: URL) async throws -> (ImportedTemplate, NibTemplateFile) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let bytes = try await PackageIO(label: "nib.template-file").read(url, timeout: .seconds(120)) { u in
            try Data(contentsOf: u, options: .mappedIfSafe)
        }
        let file = try await Task.detached(priority: .userInitiated) { try NibTemplateFile.decode(bytes) }.value
        let t = ImportedTemplate(id: UUID(), name: file.name, data: file.data, ext: file.ext.lowercased(),
                                 kind: file.kind == .pdf ? .pdf : .image, pdfPageSize: file.pageSize)
        return (t, file)
    }
}
