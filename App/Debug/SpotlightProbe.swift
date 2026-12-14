#if DEBUG
import CoreSpotlight
import Foundation
import NibStore

/// Debug builds, test libraries only (SpotlightUITests). `-NibSpotlightProbe "word word"`: every 2 s, asks Core
/// Spotlight for each word the way the system's search finds it (title or text, word prefix, any case) and writes
/// the identifiers of the test library's records to `<test library>/Support/Nib/spotlight-probe.json`, with the
/// sweep's state (counts and stage only). `-NibSpotlightProbeOpen <word>`: once that word has a result, opens the
/// first page result (else the first result) through the user activity Spotlight sends when a result is picked.
/// `-NibSpotlightProbeOpenVia intent` opens it through Open Search Result instead, and every report also lists what
/// Find in Betternotes' entity query returns for each word (`intents`).
/// Driven by launch arguments, not links: on the iPad a `nib://` link opened from a test makes a new window.
@MainActor
enum SpotlightProbe {
    private static var running = false
    private static var opened = false

    static func startIfRequested() {
        guard !running, !DebugIsolation.suffix.isEmpty,
              let words = UserDefaults.standard.string(forKey: "NibSpotlightProbe")?.split(separator: " ").map(String.init),
              !words.isEmpty else { return }
        running = true
        let openWord = UserDefaults.standard.string(forKey: "NibSpotlightProbeOpen")
        Task { @MainActor in
            while true {
                var results: [String: [String]] = [:]
                var intents: [String: [String]] = [:]
                var errors: [String] = []
                var queryMs: [String: Int] = [:]
                for word in words {
                    let t0 = ContinuousClock.now
                    let (ids, error) = await query(word)
                    results[word] = ids
                    if let error { errors.append(error) }
                    let t1 = ContinuousClock.now
                    // Shortcuts and Siri's search (Find in Betternotes), through its entity query.
                    do {
                        intents[word] = try await SearchResultQuery().entities(matching: word).map(\.id)
                    } catch {
                        errors.append("intent \((error as NSError).domain) \((error as NSError).code)")
                    }
                    let ms = { (d: Duration) in Int(Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15) }
                    queryMs[word] = ms(t1 - t0)
                    queryMs["intent " + word] = ms(ContinuousClock.now - t1)
                }
                guard let store = StorageSession.current?.store else {
                    try? await Task.sleep(for: .seconds(2))
                    continue
                }
                let sweep = SpotlightIndex.shared.lastSweep
                let report: [String: Any] = ["results": results, "intents": intents, "errors": errors,
                                             "written": sweep?.written ?? -1, "removed": sweep?.removed ?? -1,
                                             "failure": SpotlightIndex.lastFailure ?? "", "stage": SpotlightIndex.stage, "stages": SpotlightIndex.stages, "queryMs": queryMs, "slowestUpdateMs": SpotlightIndex.slowestUpdateMs,
                                             "loaded": store.hasLoaded, "revision": store.revision]
                if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) {
                    try? data.write(to: store.root.support.appending(path: "spotlight-probe.json"), options: .atomic)
                }
                if let openWord, !opened, let ids = results[openWord],
                   let first = ids.first(where: { $0.hasPrefix("p:") }) ?? ids.first {
                    opened = true
                    if UserDefaults.standard.string(forKey: "NibSpotlightProbeOpenVia") == "intent" {
                        // Open Search Result, as Shortcuts runs it with a result Find in Betternotes returned.
                        if let entity = try? await SearchResultQuery().entities(matching: openWord)
                            .first(where: { $0.id == first }) {
                            var intent = OpenSearchResultIntent()
                            intent.target = entity
                            _ = try? await intent.perform()
                        }
                    } else {
                        let activity = NSUserActivity(activityType: CSSearchableItemActionType)
                        activity.userInfo = [CSSearchableItemActivityIdentifier: first]
                        SystemRequests.shared.continueSpotlight(activity)
                    }
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    nonisolated private final class Found: @unchecked Sendable {
        let lock = NSLock()
        var ids: [String] = []
    }

    /// The test library's record identifiers matching `word` (sorted), and the query's error, if any.
    nonisolated private static func query(_ word: String) async -> ([String], String?) {
        let escaped = word.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "")
        let string = "title == \"\(escaped)*\"cdw || textContent == \"\(escaped)*\"cdw"
        let context = CSSearchQueryContext()
        context.fetchAttributes = ["title"]
        let query = CSSearchQuery(queryString: string, queryContext: context)
        let found = Found()
        query.foundItemsHandler = { items in
            // The test library's records only: a Debug build may also hold the real library's.
            let ids = items.compactMap { item -> String? in
                guard let domain = item.domainIdentifier else { return "no-domain" }
                return domain.hasPrefix(SpotlightIndex.testBase + ".") ? item.uniqueIdentifier : nil
            }
            found.lock.withLock { found.ids += ids }
        }
        let error: String? = await withCheckedContinuation { done in
            query.completionHandler = { error in done.resume(returning: error.map { "\(($0 as NSError).domain) \(($0 as NSError).code)" }) }
            query.start()
        }
        return (found.lock.withLock { found.ids.sorted() }, error)
    }
}
#endif
