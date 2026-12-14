import Foundation
import Testing
@testable import NibStore

/// Templates for typed notes: Obsidian-compatible placeholders, the built-in set, the user's
/// Templates folder.
@Suite struct NoteTemplatesTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    /// Friday 11 December 2026, 09:05:07 UTC.
    private let now = Date(timeIntervalSince1970: 1_796_979_907)

    @Test func fillsObsidianPlaceholders() {
        let out = NoteTemplates.fill("# {{title}}\n{{date}} {{time}}\n{{ date:dddd, D MMMM YYYY }}\n{{time:h:mm A}}",
                                     title: "Plan", now: now, calendar: calendar)
        #expect(out == "# Plan\n2026-12-11 09:05\nFriday, 11 December 2026\n9:05 AM")
    }

    @Test func datesAreGregorianWhateverTheDeviceCalendar() {
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = TimeZone(identifier: "UTC")!
        var g = NoteTemplates.gregorian
        g.timeZone = TimeZone(identifier: "UTC")!
        #expect(NoteTemplates.fill("{{date}}", title: "", now: now, calendar: g) == "2026-12-11")
        #expect(NoteTemplates.gregorian.identifier == .gregorian)
        #expect(NoteTemplates.fill("{{date:YYYY}}", title: "", now: now, calendar: buddhist) == "2569", "the parameter still wins in tests")
    }

    @Test func leavesOtherBracesAlone() {
        #expect(NoteTemplates.fill("{{weather}} {{title:x}} {{ open", title: "T", now: now, calendar: calendar)
                == "{{weather}} {{title:x}} {{ open")
        #expect(NoteTemplates.fill("no placeholders", title: "T", now: now, calendar: calendar) == "no placeholders")
    }

    @Test func formatsShortTokens() {
        #expect(NoteTemplates.format(now, "YY/M/D ddd MMM HH:mm:ss", calendar: calendar, locale: Locale(identifier: "en_US_POSIX"))
                == "26/12/11 Fri Dec 09:05:07")
    }

    @Test func builtInsHaveTitlesAndText() {
        #expect(NoteTemplates.builtIn.map(\.name) == ["Meeting Notes", "Daily Note", "To-Do List", "Project Brief"])
        let daily = NoteTemplates.builtIn[1]
        #expect(NoteTemplates.fill(daily.title, title: "", now: now, calendar: calendar) == "2026-12-11")
        #expect(NoteTemplates.fill(daily.markdown, title: "2026-12-11", now: now, calendar: calendar)
            .hasPrefix("# Friday, 11 December 2026\n\n## Plan for today\n- [ ] \n"))
        for t in NoteTemplates.builtIn { #expect(!t.markdown.contains("    ")) }
    }

    @Test func listsTheUsersTemplatesAndHidesReplacedBuiltIns() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "templates-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(NoteTemplates.userTemplates(in: dir.appending(path: "missing")).isEmpty)
        try Data("x".utf8).write(to: dir.appending(path: "meeting notes.md"))
        try Data("x".utf8).write(to: dir.appending(path: "Weekly Review.md"))
        try FileManager.default.createDirectory(at: dir.appending(path: "Report.nibnote"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: dir.appending(path: "photo.png"))
        // Hidden files (AppleDouble) are skipped; a file iCloud has not downloaded is listed under its real name.
        try Data("x".utf8).write(to: dir.appending(path: "._Weekly Review.md"))
        try Data("x".utf8).write(to: dir.appending(path: ".Agenda.md.icloud"))
        let user = NoteTemplates.userTemplates(in: dir)
        #expect(user.map(\.name) == ["Agenda", "meeting notes", "Report", "Weekly Review"])
        #expect(user.map(\.isMarkdown) == [true, true, false, true])
        #expect(user[0].url.lastPathComponent == "Agenda.md")
        #expect(NoteTemplates.builtInsShown(besides: user).map(\.name) == ["Daily Note", "To-Do List", "Project Brief"])
    }
}
