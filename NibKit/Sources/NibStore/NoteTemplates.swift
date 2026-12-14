import Foundation
import NibFormat

/// Templates for typed notes: New from Template for Markdown Notes and Documents, and
/// Save as Template. A template is an ordinary library file in the `Templates` folder at the library's top: a `.md`
/// file (also usable as Obsidian's core Templates folder: the same `{{title}}`, `{{date}}` and `{{time}}`
/// placeholders) or a Document package. Nothing new is stored: built-in templates live here in code and are listed
/// beside the folder's own; a user template with a built-in's name takes its place.
public enum NoteTemplates {
    /// The folder at the library's top that holds the user's templates.
    public static let folderName = "Templates"

    /// A built-in template: its name (also the new note's title, except `Daily Note`) and its Markdown text.
    public struct BuiltIn: Sendable, Equatable, Identifiable {
        public let name: String
        public let markdown: String
        /// The new note's title, from the same placeholders as the text (`{{date}}` for a daily note).
        public let title: String
        public var id: String { name }
    }

    /// The built-in set: what note apps offer by default (meeting notes, a daily note, a to-do list, a project brief).
    public static let builtIn: [BuiltIn] = [
        BuiltIn(name: "Meeting Notes", markdown: """
            # {{title}}

            Date: {{date}} at {{time}}
            People:

            ## Agenda
            -\u{20}

            ## Notes


            ## Decisions
            -\u{20}

            ## Next steps
            - [ ]\u{20}

            """, title: "Meeting Notes {{date}}"),
        BuiltIn(name: "Daily Note", markdown: """
            # {{date:dddd, D MMMM YYYY}}

            ## Plan for today
            - [ ]\u{20}

            ## Notes


            ## Done today
            -\u{20}

            """, title: "{{date}}"),
        BuiltIn(name: "To-Do List", markdown: """
            # {{title}}

            - [ ]\u{20}
            - [ ]\u{20}
            - [ ]\u{20}

            """, title: "To-Do List"),
        BuiltIn(name: "Project Brief", markdown: """
            # {{title}}

            ## Goal
            What the project should achieve, in a sentence or two.

            ## Why it matters


            ## Scope
            - In:
            - Out:

            ## Milestones
            - [ ]\u{20}

            ## People


            ## Open questions
            -\u{20}

            """, title: "Project Brief"),
    ]

    /// Fills Obsidian's core Templates placeholders: `{{title}}`, `{{date}}` (YYYY-MM-DD), `{{time}}` (HH:mm), and
    /// `{{date:FORMAT}}` / `{{time:FORMAT}}` with the Moment tokens YYYY, YY, MMMM, MMM, MM, M, DD, D, dddd, ddd, HH, H,
    /// hh, h, mm, ss, A. Anything else is left as written.
    public static func fill(_ text: String, title: String, now: Date = Date(), calendar: Calendar = gregorian,
                            locale: Locale = Locale(identifier: "en_US_POSIX")) -> String {
        var out = ""
        var rest = Substring(text)
        while let open = rest.range(of: "{{") {
            out += rest[..<open.lowerBound]
            let after = rest[open.upperBound...]
            guard let close = after.range(of: "}}") else { out += rest[open.lowerBound...]; return out }
            let body = after[..<close.lowerBound].trimmingCharacters(in: .whitespaces)
            if let value = placeholder(body, title: title, now: now, calendar: calendar, locale: locale) {
                out += value
            } else {
                out += rest[open.lowerBound..<close.upperBound]
            }
            rest = after[close.upperBound...]
        }
        out += rest
        return out
    }

    private static func placeholder(_ body: String, title: String, now: Date, calendar: Calendar, locale: Locale) -> String? {
        let parts = body.split(separator: ":", maxSplits: 1).map(String.init)
        switch parts.first?.lowercased() {
        case "title": return parts.count == 1 ? title : nil
        case "date": return format(now, parts.count > 1 ? parts[1] : "YYYY-MM-DD", calendar: calendar, locale: locale)
        case "time": return format(now, parts.count > 1 ? parts[1] : "HH:mm", calendar: calendar, locale: locale)
        default: return nil
        }
    }

    /// Moment-style date formatting for the tokens `fill` lists; other letters are copied.
    static func format(_ date: Date, _ pattern: String, calendar: Calendar, locale: Locale) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .weekday, .hour, .minute, .second], from: date)
        let symbols = DateFormatter()
        symbols.locale = locale
        symbols.calendar = calendar
        let month = (c.month ?? 1) - 1, weekday = (c.weekday ?? 1) - 1
        let hour = c.hour ?? 0
        let tokens: [(String, () -> String)] = [
            ("YYYY", { String(format: "%04d", c.year ?? 0) }),
            ("YY", { String(format: "%02d", (c.year ?? 0) % 100) }),
            ("MMMM", { symbols.monthSymbols[month] }),
            ("MMM", { symbols.shortMonthSymbols[month] }),
            ("MM", { String(format: "%02d", month + 1) }),
            ("M", { String(month + 1) }),
            ("DD", { String(format: "%02d", c.day ?? 0) }),
            ("D", { String(c.day ?? 0) }),
            ("dddd", { symbols.weekdaySymbols[weekday] }),
            ("ddd", { symbols.shortWeekdaySymbols[weekday] }),
            ("HH", { String(format: "%02d", hour) }),
            ("H", { String(hour) }),
            ("hh", { String(format: "%02d", hour % 12 == 0 ? 12 : hour % 12) }),
            ("h", { String(hour % 12 == 0 ? 12 : hour % 12) }),
            ("mm", { String(format: "%02d", c.minute ?? 0) }),
            ("ss", { String(format: "%02d", c.second ?? 0) }),
            ("A", { hour < 12 ? "AM" : "PM" }),
        ]
        var out = ""
        var i = pattern.startIndex
        outer: while i < pattern.endIndex {
            for (token, value) in tokens where pattern[i...].hasPrefix(token) {
                out += value()
                i = pattern.index(i, offsetBy: token.count)
                continue outer
            }
            out.append(pattern[i])
            i = pattern.index(after: i)
        }
        return out
    }

    /// Dates are Gregorian whatever the device's calendar, in the device's time zone.
    public static var gregorian: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c
    }

    /// A template file in the `Templates` folder: a Markdown file or a Document package.
    public struct UserTemplate: Sendable, Equatable, Identifiable {
        public let url: URL
        public let name: String
        public let isMarkdown: Bool
        public var id: URL { url }
    }

    /// The user's templates in `folder` (the library's `Templates` folder), by name; none when it is missing.
    /// Document packages are recognised by their extension; what kind a package holds is the caller's to check.
    /// Hidden files are skipped; a file iCloud has not downloaded yet is listed under its real name (a coordinated
    /// read downloads it).
    public static func userTemplates(in folder: URL) -> [UserTemplate] {
        let listing = Placeholder.listing((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        return (listing.present + listing.placeholders).compactMap { name -> UserTemplate? in
            let url = folder.appending(path: name)
            let ext = url.pathExtension.lowercased()
            if ext == NibFormat.markdownExtension {
                return UserTemplate(url: url, name: url.deletingPathExtension().lastPathComponent, isMarkdown: true)
            }
            if ext == NibFormat.packageExtension {
                return UserTemplate(url: url, name: url.deletingPathExtension().lastPathComponent, isMarkdown: false)
            }
            return nil
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The built-ins a user Markdown template of the same name does not replace (case-insensitive), so the user
    /// changes a built-in by saving a template under its name.
    public static func builtInsShown(besides user: [UserTemplate]) -> [BuiltIn] {
        let taken = Set(user.filter(\.isMarkdown).map { $0.name.lowercased() })
        return builtIn.filter { !taken.contains($0.name.lowercased()) }
    }
}
