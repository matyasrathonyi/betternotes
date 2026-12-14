import Foundation
@testable import NibVault

/// A generated vault: deterministic, nothing downloaded. Name clashes across folders, case differences, aliases,
/// headings with punctuation, non-Latin names, spaces, and links inside code and frontmatter that are not links.
enum VaultFixtures {
    struct RNG {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 33
        }
        mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    }

    static let folders = ["", "Projects", "Projects/Alpha", "Archive", "Daily", "Ünnepek", "日本語", "With Space"]
    static let stems = ["Meeting", "Plan", "Ideas", "Reading list", "Budget 2026", "Café notes", "Résumé", "東京",
                        "Ötletek", "Q&A", "Tasks", "Inbox"]

    /// `count` notes as (path, text).
    static func vault(count: Int, seed: UInt64 = 7) -> [(path: String, text: String)] {
        var rng = RNG(state: seed)
        var paths: [String] = []
        var seen = Set<String>()
        var k = 0
        while paths.count < count {
            let folder = folders[rng.int(folders.count)]
            // Every stem appears in several folders (clashes); numbered names keep the rest unique.
            let stem = k < stems.count * 3 ? stems[k % stems.count] : "\(stems[rng.int(stems.count)]) \(k)"
            k += 1
            let path = VaultPath.join(folder, stem + ".md")
            if seen.insert(VaultPath.fold(path)).inserted { paths.append(path) }
        }
        var out: [(String, String)] = []
        for (i, p) in paths.enumerated() {
            var t = ""
            if i % 5 == 0 {
                t += "---\naliases: [Alias \(i), \"Other \(i)\"]\ntags:\n  - fm/tag\n  - topic\nrelated: \"[[\(VaultPath.title(of: paths[(i + 1) % paths.count]))]]\"\n---\n"
            }
            t += "# Heading: one? \(i)\n\nIntro with #topic and #project/alpha and [[\(VaultPath.title(of: paths[(i + 3) % paths.count]))]].\n"
            t += "\n## Sub [x] 100%\n\nSee [[\(VaultPath.title(of: paths[(i + 7) % paths.count]))#Heading: one? \((i + 7) % paths.count)|shown]] ^b\(i)\n"
            t += "\n```\n[[Not a link \(i)]] #notatag\n```\n\nInline `[[Also not]]` and %% [[Comment link]] %% end.\n"
            if i % 3 == 0 { t += "\nUnresolved [[Missing \(i)]] and ![[image \(i % 4).png]].\n" }
            if i % 4 == 0 {
                let target = paths[(i + 11) % paths.count]
                let enc = target.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? target
                t += "\nMarkdown [link](\(enc)) and [web](https://example.org/x.md).\n"
            }
            out.append((p, t))
        }
        return out
    }

    static func index(_ notes: [(path: String, text: String)], attachments: [String] = []) -> VaultIndex {
        VaultIndex(notes: notes.map { VaultNote(path: $0.path, text: $0.text) }, attachments: attachments)
    }

    /// Writes the vault under a new folder in the temporary directory.
    static func write(_ notes: [(path: String, text: String)], attachments: [String] = []) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "nib-vault-\(UUID().uuidString)", directoryHint: .isDirectory)
        for n in notes {
            let u = root.appending(path: n.path, directoryHint: .notDirectory)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(n.text.utf8).write(to: u)
        }
        for a in attachments {
            let u = root.appending(path: a, directoryHint: .notDirectory)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([0x89, 0x50]).write(to: u)
        }
        return root
    }

    /// CPU time of the calling thread, in milliseconds.
    static func threadCPU() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
        return Double(ts.tv_sec) * 1000 + Double(ts.tv_nsec) / 1_000_000
    }
}
