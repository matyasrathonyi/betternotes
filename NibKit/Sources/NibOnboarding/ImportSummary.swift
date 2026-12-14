import Foundation
import NibImportModel
import NibImportWording

/// What the onboarding summary (screen D) says about one notebook import: the count that
/// came over, a stop line for a run that ended early, and the sections in their fixed order. Built from the
/// importer's `LibraryImportReport`; the importer is not changed. Plain words, no notebook content beyond the
/// names the report already holds (they are shown to their owner only, never logged).
public struct ImportSummary: Equatable, Sendable {
    /// How the run ended.
    public enum Ending: Equatable, Sendable {
        case finished
        /// The person tapped Cancel Import (or the system stopped the background task).
        case cancelled
        /// The run stopped before a notebook that did not fit (`needed` and `available` in bytes).
        case outOfSpace(needed: Int64, available: Int64)
        /// Nib was closed in the middle; the summary comes from the run journal. `canResume`: the backup file is
        /// still reachable, so the rest can be imported from it.
        case interrupted(canResume: Bool)

        public init(_ stop: LibraryImportReport.Stop?) {
            switch stop {
            case nil: self = .finished
            case .cancelled: self = .cancelled
            case .outOfSpace(let needed, let available): self = .outOfSpace(needed: needed, available: available)
            }
        }
    }

    /// The three end states of the plan.
    public enum State: Equatable, Sendable {
        /// Every notebook offered is here and nothing came over differently.
        case allCameOver
        /// The run finished; some notebooks were refused or came over without some content.
        case someWorthALook
        /// Cancelled, out of space or interrupted.
        case stoppedEarly
    }

    public struct Row: Identifiable, Equatable, Sendable {
        public var id: String
        public var name: String
        /// Folder path in the source ("" at the top), shown under the name.
        public var folder: String
        /// Plain words: why it was refused, or what came over differently.
        public var detail: String
        /// The notebook in the library, relative to its Documents folder. A row with a path opens it.
        public var notebookPath: String?

        public init(id: String, name: String, folder: String = "", detail: String, notebookPath: String? = nil) {
            self.id = id
            self.name = name
            self.folder = folder
            self.detail = detail
            self.notebookPath = notebookPath
        }
    }

    public struct Section: Identifiable, Equatable, Sendable {
        public enum Kind: String, Sendable {
            case notImported, worthALook, notInBackup
        }
        public var kind: Kind
        public var title: String
        public var footer: String?
        public var rows: [Row]
        public var id: Kind { kind }
    }

    public var ending: Ending
    public var state: State
    /// Notebooks of this backup now in the library: imported, added as an updated copy, or already there.
    public var here: Int
    /// Notebooks the backup offered (planned plus refused while planning).
    public var offered: Int
    /// Pages in the notebooks that are here.
    public var pages: Int
    /// Planned notebooks the run did not reach.
    public var notReached: Int
    /// The headline: "269 notebooks came over", "268 of 269 notebooks came over".
    public var title: String
    /// Short lines under the title.
    public var body: [String]
    /// First line of a run that stopped early: what happened and how to continue. Nil when it finished.
    public var stopLine: String?
    /// In the plan's order, only the ones with rows.
    public var sections: [Section]
    /// "Import the rest" is offered (the run stopped before every notebook was reached).
    public var canImportRest: Bool
    /// "You can delete the backup file from Files now." Only once everything is here: the file is still needed for
    /// the rest otherwise.
    public var closingLine: String?

    /// - Parameters:
    ///   - ending: nil takes it from `report.stop`; pass `.interrupted` for a summary built from a run journal.
    ///   - favoritesMapped: the importer carries notebook favourites. Until then the fixed
    ///     section says they are not in the backup.
    ///   - pensFound: "Pens you wrote with" found pens in the imported notes and shows them; the fixed
    ///     section then names only the toolbar.
    public init(report: LibraryImportReport, ending: Ending? = nil, favoritesMapped: Bool = false, pensFound: Bool = false,
                locale: Locale = .current) {
        let ending = ending ?? Ending(report.stop)
        self.ending = ending
        let arrived = report.notebooks.filter { $0.status != .refused }
        here = arrived.count
        notReached = report.notAttempted
        offered = max(report.total, report.notebooks.count) + report.refused.count
        pages = arrived.reduce(0) { $0 + $1.pages }

        func count(_ n: Int) -> String { n.formatted(.number.locale(locale)) }
        func plural(_ n: Int, _ one: String, _ many: String) -> String { "\(count(n)) \(n == 1 ? one : many)" }

        // Title.
        if offered == 0 {
            title = "No notebooks were found"
        } else if here == 0 {
            title = "No notebooks came over"
        } else if here == offered {
            title = "\(plural(here, "notebook", "notebooks")) came over"
        } else {
            title = "\(count(here)) of \(plural(offered, "notebook", "notebooks")) came over"
        }

        // Body.
        var body: [String] = []
        if offered == 0 {
            body.append(ImportWording.summaryNothingRead)
        }
        if here > 0 {
            body.append("\(plural(pages, "page", "pages")). Folders, covers, page order and bookmarks are as you left them.")
        }
        let skipped = report.skipped.count
        if skipped > 0 {
            body.append(skipped == 1 ? "1 of them was already in Betternotes and was left as it is."
                                     : "\(count(skipped)) of them were already in Betternotes and were left as they are.")
        }
        let updated = report.notebooks.filter { $0.status == .updatedCopy }.count
        if updated > 0 {
            body.append(updated == 1 ? "1 had changed since the last import and was added as a new copy."
                                     : "\(count(updated)) had changed since the last import and were added as new copies.")
        }
        self.body = body

        // Stop line.
        let toGo = plural(notReached, "notebook", "notebooks")
        switch ending {
        case .finished:
            stopLine = nil
        case .cancelled:
            stopLine = notReached > 0 ? "You stopped the import. \(toGo) did not come over yet."
                                      : "You stopped the import."
        case .outOfSpace(let needed, let available):
            let bytes = ByteCountFormatter()
            bytes.countStyle = .file
            stopLine = "The import stopped: this device is out of space. About \(bytes.string(fromByteCount: needed)) is needed and \(bytes.string(fromByteCount: available)) is free. Free up space, then import the rest."
        case .interrupted(let canResume):
            stopLine = canResume
                ? "The import stopped when Betternotes closed. \(toGo) did not come over yet; Import the Rest picks up where it stopped."
                : "The import stopped when Betternotes closed, and the backup file is no longer there. Choose it again with Import the Rest: notebooks already here are skipped."
        }
        canImportRest = ending != .finished && notReached > 0

        // Sections, in the plan's order.
        var sections: [Section] = []
        var refusedRows = report.refusedNotebooks.map {
            Row(id: "refused.\($0.key)", name: $0.name, folder: $0.folder,
                detail: $0.reason ?? "It could not be read.")
        }
        for (i, r) in report.refused.enumerated() {
            refusedRows.append(Row(id: "plan.\(i)", name: r.name, detail: r.reason))
        }
        if !refusedRows.isEmpty {
            sections.append(Section(kind: .notImported, title: "Not imported", footer: nil, rows: refusedRows))
        }
        let changed = arrived.filter { !$0.lost.isEmpty && $0.status != .skippedUnchanged }.map { n in
            Row(id: "changed.\(n.key)", name: n.name, folder: n.folder,
                detail: Self.lostDetail(n.lost) + Self.pagesDetail(n.pagesToCheck),
                notebookPath: n.notebookPath)
        }
        if !changed.isEmpty {
            sections.append(Section(kind: .worthALook, title: "Worth a look",
                                    footer: "These notebooks are here, but the items listed did not come over as they were. Tap one to open it.",
                                    rows: changed))
        }
        var fixed = [
            Row(id: "fixed.locked", name: "Locked notebooks",
                detail: ImportWording.summaryLockedDetail),
            pensFound ? Row(id: "fixed.pens", name: "Toolbar", detail: "Set it once in Betternotes.")
                      : Row(id: "fixed.pens", name: "Pens and toolbar", detail: "Set yours once in Betternotes."),
        ]
        if !favoritesMapped {
            fixed.append(Row(id: "fixed.favorites", name: "Favorites", detail: "Star them again in Betternotes."))
        }
        sections.append(Section(kind: .notInBackup, title: ImportWording.summaryNotInBackupTitle, footer: nil, rows: fixed))
        self.sections = sections

        if case .finished = ending {
            state = (here == offered && changed.isEmpty) ? .allCameOver : .someWorthALook
        } else {
            state = .stoppedEarly
        }
        closingLine = (state != .stoppedEarly && here > 0) ? "You can delete the backup file from Files now." : nil
    }

    public func section(_ kind: Section.Kind) -> Section? { sections.first { $0.kind == kind } }

    /// The pages to look at, after the row's lost items: ". Look at page 2." or ". Look at pages 2, 5 and 9."
    public static func pagesDetail(_ pages: [Int]?) -> String {
        guard let pages, !pages.isEmpty else { return "" }
        let names = pages.map(String.init)
        if names.count == 1 { return ". Look at page \(names[0])." }
        return ". Look at pages \(names.dropLast().joined(separator: ", ")) and \(names.last!)."
    }

    /// A "Worth a look" row's words for what one notebook lost: one phrase per kind of thing, so kinds the importer
    /// names in the same words add up ("28 other items", never "1 other item, 27 other items"). Phrases keep the
    /// order of their first kind by name.
    public static func lostDetail(_ lost: [String: Int]) -> String {
        var order: [String] = []
        var groups: [String: (kind: String, count: Int)] = [:]
        for (kind, count) in lost.sorted(by: { $0.key < $1.key }) where count > 0 {
            // The plural phrase without its number is the group: kinds that read the same are one thing to a person.
            let phrase = LibraryImportReport.describe(kind, 2).drop { $0 != " " }.dropFirst()
            let key = String(phrase)
            if let g = groups[key] {
                groups[key] = (g.kind, g.count + count)
            } else {
                order.append(key)
                groups[key] = (kind, count)
            }
        }
        return order.compactMap { groups[$0] }.map { LibraryImportReport.describe($0.kind, $0.count) }
            .joined(separator: ", ")
    }
}
