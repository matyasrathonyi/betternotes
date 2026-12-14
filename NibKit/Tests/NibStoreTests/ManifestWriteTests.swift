import CryptoKit
import Foundation
import NibFormat
import Testing
@testable import NibStore

// (a) The manifest write skips the decode of the manifest the package wrote, and (b)
// writes manifest.prev.json as an APFS clone (byte write when cloning is not possible).

/// A flush plan that writes only the manifest (no pages), as `performFlush` builds it.
func manifestOnlyPlan(_ manifest: Manifest, baseline: NotebookPackage.Baseline) -> NotebookPackage.FlushPlan {
    NotebookPackage.FlushPlan(pages: [], removals: [], manifest: manifest, writeManifest: true,
                              manifestBaseline: baseline, localAdded: [], localRemoved: [],
                              metadataEdited: true, outlineEdited: false, bookmarks: [:])
}

private func hash(_ d: Data) -> NotebookPackage.Baseline { .hash(sha256Hex(d)) }

private func rootListing(_ pkg: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: pkg.path).sorted()
}

/// A closed notebook with one written manifest after create; returns its URL and manifest bytes.
private func closedNotebook(_ lib: TempLibrary, title: String = "A") async throws -> (url: URL, bytes: Data) {
    let pkg = try await NotebookPackage.create(in: lib.root.documents, title: title, root: lib.root)
    try await pkg.close()
    let url = await pkg.url
    return (url, try lib.read(url, NibFormat.manifestFileName))
}

@Suite struct ManifestWriteTests {
    /// Extended attribute names on `url`.
    static func attributeNames(_ url: URL) -> Set<String> {
        let size = listxattr(url.path, nil, 0, 0)
        guard size > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: size)
        guard listxattr(url.path, &buffer, size, 0) == size else { return ["<unreadable>"] }
        return Set(buffer.split(separator: 0).map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) })
    }

    @Test func matchingBaselineSkipsTheDecodeAndClonesThePreviousCopy() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, m1) = try await closedNotebook(lib)
        var next = try NibJSON.decode(Manifest.self, from: m1)
        next.title = "B"
        let before = try rootListing(url)

        let out = NotebookPackage.execute(manifestOnlyPlan(next, baseline: hash(m1)), in: url, io: PackageIO())
        #expect(out.error == nil && out.otherError == nil)
        #expect(!out.manifestDecoded)
        #expect(!out.merged)
        #expect(out.previousManifest == .clone)
        #expect(try lib.read(url, NibFormat.previousManifestFileName) == m1)
        let m2 = try lib.read(url, NibFormat.manifestFileName)
        #expect(out.manifestHash == sha256Hex(m2))
        #expect(try lib.manifestOnDisk(url).title == "B")
        // No temporary clone left in the package: only manifest.prev.json is new.
        #expect(try rootListing(url) == (before + [NibFormat.previousManifestFileName]).sorted())
        // The clone carries no extended attributes of its source. `com.apple.provenance` is not one: macOS adds it to
        // every file a process makes on Macs that track provenance.
        #expect(Self.attributeNames(url.appending(path: NibFormat.previousManifestFileName)).subtracting(["com.apple.provenance"]).isEmpty)

        // A second write: the previous copy is now the first write's manifest, again by clone.
        next.title = "C"
        let out2 = NotebookPackage.execute(manifestOnlyPlan(next, baseline: hash(m2)), in: url, io: PackageIO())
        #expect(!out2.manifestDecoded && out2.previousManifest == .clone)
        #expect(try lib.read(url, NibFormat.previousManifestFileName) == m2)
        #expect(try rootListing(url) == (before + [NibFormat.previousManifestFileName]).sorted())
    }

    @Test func failedCloneFallsBackToTheByteWrite() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, m1) = try await closedNotebook(lib)
        var next = try NibJSON.decode(Manifest.self, from: m1)
        next.title = "B"
        let io = PackageIO(faults: FaultInjector(failFromWrite: .max, failClones: true))
        let out = NotebookPackage.execute(manifestOnlyPlan(next, baseline: hash(m1)), in: url, io: io)
        #expect(out.error == nil && out.otherError == nil)
        #expect(!out.manifestDecoded)
        #expect(out.previousManifest == .bytes)
        #expect(try lib.read(url, NibFormat.previousManifestFileName) == m1)
        #expect(try lib.manifestOnDisk(url).title == "B")
        // Still one write each for the fault hook: manifest.prev.json and manifest.json.
        #expect(io.faults?.writesSeen == 2)
    }

    @Test func cloneCountsAsOneWriteAndAFaultStopsItFirst() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, m1) = try await closedNotebook(lib)
        var next = try NibJSON.decode(Manifest.self, from: m1)
        next.title = "B"
        let ok = PackageIO(faults: FaultInjector(failFromWrite: .max))
        _ = NotebookPackage.execute(manifestOnlyPlan(next, baseline: hash(m1)), in: url, io: ok)
        #expect(ok.faults?.writesSeen == 2)

        let (url2, n1) = try await closedNotebook(lib, title: "Other")
        let failing = PackageIO(faults: FaultInjector(failFromWrite: 1))
        var next2 = try NibJSON.decode(Manifest.self, from: n1)
        next2.title = "B"
        let out = NotebookPackage.execute(manifestOnlyPlan(next2, baseline: hash(n1)), in: url2, io: failing)
        #expect(out.error == .faultInjected(NibFormat.previousManifestFileName))
        #expect(out.previousManifest == nil)
        #expect(!lib.exists(url2, NibFormat.previousManifestFileName))
        #expect(try lib.read(url2, NibFormat.manifestFileName) == n1)
    }

    @Test func foreignChangeIsDecodedAndMergedAsBefore() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, m1) = try await closedNotebook(lib)
        // Another device adds a page and renames the notebook.
        var remote = try NibJSON.decode(Manifest.self, from: m1)
        let theirPage = remote.makePage()
        remote.pages.append(theirPage)
        remote.title = "Theirs"
        let foreign = try NibJSON.encode(remote)
        try lib.foreignWrite(foreign, url, NibFormat.manifestFileName)

        var ours = try NibJSON.decode(Manifest.self, from: m1)
        let ourPage = ours.makePage()
        ours.pages.append(ourPage)
        var plan = manifestOnlyPlan(ours, baseline: hash(m1))
        plan.localAdded = [ourPage.id]
        plan.metadataEdited = false
        let out = NotebookPackage.execute(plan, in: url, io: PackageIO())
        #expect(out.manifestDecoded)
        #expect(out.merged)
        #expect(out.previousManifest == .clone)
        #expect(try lib.read(url, NibFormat.previousManifestFileName) == foreign)
        // Today's merge: both pages, their title.
        let expected = ManifestMerge.merge(local: ours, remote: remote.withCoverPage, localAdded: [ourPage.id],
                                           localRemoved: [], localMetadataEdited: false, localOutlineEdited: false,
                                           localBookmarks: [:])
        let onDisk = try lib.manifestOnDisk(url)
        #expect(onDisk.pages.map(\.id) == expected.pages.map(\.id))
        #expect(Set(onDisk.pages.map(\.id)).isSuperset(of: [theirPage.id, ourPage.id]))
        #expect(onDisk.title == "Theirs")
    }

    @Test func foreignGarbageIsDecodedAndNeverCopied() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let (url, m1) = try await closedNotebook(lib)
        try lib.foreignWrite(Data("good prev".utf8), url, NibFormat.previousManifestFileName)
        try lib.foreignWrite(Data("{not json".utf8), url, NibFormat.manifestFileName)
        var next = try NibJSON.decode(Manifest.self, from: m1)
        next.title = "B"
        let out = NotebookPackage.execute(manifestOnlyPlan(next, baseline: hash(m1)), in: url, io: PackageIO())
        #expect(out.manifestDecoded)
        #expect(!out.merged)
        #expect(out.previousManifest == nil)
        #expect(try lib.read(url, NibFormat.previousManifestFileName) == Data("good prev".utf8))
        #expect(try lib.manifestOnDisk(url).title == "B")
    }

    /// The open path: a manifest that does not decode is not a baseline the flush trusts, so a manifest
    /// recovered from manifest.prev.json never has the garbage copied over that good previous copy.
    @Test func garbageManifestFromOpenIsNotTrusted() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root)
        let url = await pkg.url
        try await pkg.setTitle("B")
        try await pkg.close()
        let goodPrev = try lib.read(url, NibFormat.previousManifestFileName)
        try lib.foreignWrite(Data("{not json".utf8), url, NibFormat.manifestFileName)

        for failClones in [false, true] {
            let io = PackageIO(faults: FaultInjector(failFromWrite: .max, failClones: failClones))
            let fromPrev = try await NotebookPackage.open(url, root: lib.root, io: io)
            #expect(await fromPrev.readOnlyReason == .recoveredManifest)
            await fromPrev.confirmRecovery()
            try await fromPrev.flush()
            try await fromPrev.close()
            #expect(try lib.read(url, NibFormat.previousManifestFileName) == goodPrev)
            try lib.foreignWrite(Data("{not json".utf8), url, NibFormat.manifestFileName)
        }
    }

    @Test func packageFlushPreviousCopyEqualsTheManifestItReplaced() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        for failClones in [false, true] {
            let io = PackageIO(faults: FaultInjector(failFromWrite: .max, failClones: failClones))
            let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "A", root: lib.root, io: io)
            let url = await pkg.url
            for title in ["B", "C", "D"] {
                let before = try lib.read(url, NibFormat.manifestFileName)
                try await pkg.setTitle(title)
                try await pkg.flush()
                #expect(try lib.read(url, NibFormat.previousManifestFileName) == before)
                #expect(try lib.manifestOnDisk(url).title == title)
            }
            try await pkg.close()
        }
    }

    /// A crash at each point of the manifest write leaves a manifest that opens, and manifest.prev.json
    /// brings back the manifest before it. Old and new sequences, in order:
    ///   old: prev write (temp, rename), manifest write (temp, rename)
    ///   new: clone to the replacement folder (outside the package), rename over prev, manifest write
    /// A crash before the prev rename leaves the package as it was (the clone is outside it): case 1.
    @Test func crashAtEachStepStillRecovers() async throws {
        for failClones in [false, true] {
            for failAt in [1, 2, Int.max] {
                let lib = try TempLibrary(); defer { lib.cleanup() }
                let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "T0", root: lib.root)
                let url = await pkg.url
                try await pkg.setTitle("T1")
                try await pkg.close()
                let m1 = try lib.read(url, NibFormat.manifestFileName)
                let p0 = try lib.read(url, NibFormat.previousManifestFileName)
                let before = try rootListing(url)

                let io = PackageIO(faults: FaultInjector(failFromWrite: failAt, failClones: failClones))
                let pkg2 = try await NotebookPackage.open(url, root: lib.root, io: io)
                try await pkg2.setTitle("T2")
                switch failAt {
                case 1:
                    await #expect(throws: StoreError.faultInjected(NibFormat.previousManifestFileName)) {
                        try await pkg2.flush()
                    }
                    #expect(try lib.read(url, NibFormat.manifestFileName) == m1)
                    #expect(try lib.read(url, NibFormat.previousManifestFileName) == p0)
                case 2:
                    await #expect(throws: StoreError.faultInjected(NibFormat.manifestFileName)) {
                        try await pkg2.flush()
                    }
                    #expect(try lib.read(url, NibFormat.manifestFileName) == m1)
                    #expect(try lib.read(url, NibFormat.previousManifestFileName) == m1)
                default:
                    try await pkg2.flush()
                    #expect(try lib.read(url, NibFormat.previousManifestFileName) == m1)
                }
                #expect(try rootListing(url) == before, "failAt \(failAt) failClones \(failClones)")
                // The crashed session stays failing (never disarmed), so its autosave cannot write later.

                // "Relaunch": the manifest opens as the last complete write.
                let reopened = try await NotebookPackage.open(url, root: lib.root)
                #expect(await reopened.readOnlyReason == nil)
                #expect(await reopened.manifest.title == (failAt == Int.max ? "T2" : "T1"), "failAt \(failAt) failClones \(failClones)")
                try await reopened.close()

                // The manifest lost as well: manifest.prev.json holds the one before it.
                try lib.foreignWrite(Data("{torn".utf8), url, NibFormat.manifestFileName)
                let fromPrev = try await NotebookPackage.open(url, root: lib.root)
                #expect(await fromPrev.readOnlyReason == .recoveredManifest)
                #expect(await fromPrev.manifest.title == (failAt == 1 ? "T0" : "T1"), "failAt \(failAt) failClones \(failClones)")
                try await fromPrev.close()
            }
        }
    }

    @Test func lockedNotebookWritesASealedPreviousCopy() async throws {
        let lib = try TempLibrary(); defer { lib.cleanup() }
        let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Sealed", root: lib.root)
        let url = await pkg.url
        try await pkg.setTitle("Sealed 1")
        try await pkg.close()
        let setup = try DocumentLock.setUp(password: "test-password-s6", hint: nil, useBiometrics: false,
                                           store: MemoryLockStore(), iterations: 1_000)
        let info = try await DocumentLock.lock(url, libraryKey: setup.libraryKey, master: setup.master)
        defer { PackageKeyRing.shared.remove(info.lockID) }

        // Direct: the copy goes through the lock layer, never a clone of the sealed file.
        let manifestURL = url.appending(path: NibFormat.manifestFileName)
        let prevURL = url.appending(path: NibFormat.previousManifestFileName)
        let plain = try PackageFiles.read(manifestURL)
        var next = try NibJSON.decode(Manifest.self, from: plain)
        next.title = "Sealed 2"
        let out = NotebookPackage.execute(manifestOnlyPlan(next, baseline: hash(plain)), in: url, io: PackageIO())
        #expect(out.error == nil && out.otherError == nil)
        #expect(!out.manifestDecoded)
        #expect(out.previousManifest == .bytes)
        let sealedPrev = try Data(contentsOf: prevURL)
        #expect(PackageLock.isSealed(sealedPrev))
        #expect(sealedPrev.range(of: Data("Sealed".utf8)) == nil)
        #expect(try PackageFiles.read(prevURL) == plain)
        #expect(PackageLock.isSealed(try Data(contentsOf: manifestURL)))

        // Through the package: open, edit, flush; the previous copy is sealed and opens to the old manifest.
        let opened = try await NotebookPackage.open(url, root: lib.root)
        let beforeFlush = try PackageFiles.read(manifestURL)
        try await opened.setTitle("Sealed 3")
        try await opened.flush()
        try await opened.close()
        #expect(PackageLock.isSealed(try Data(contentsOf: prevURL)))
        #expect(try PackageFiles.read(prevURL) == beforeFlush)
        #expect(try NibJSON.decode(Manifest.self, from: PackageFiles.read(prevURL)).title == "Sealed 2")

        // Recovery from the sealed previous copy still works.
        try lib.foreignWrite(Data("{torn".utf8), url, NibFormat.manifestFileName)
        let fromPrev = try await NotebookPackage.open(url, root: lib.root)
        #expect(await fromPrev.readOnlyReason == .recoveredManifest)
        #expect(await fromPrev.manifest.title == "Sealed 2")
    }
}

/// Manifest write host benchmark, old against new in the same run.
///
///     NIB_SPEED_BENCH=1 swift test -c release --filter SpeedManifestWriteBench
///
/// `oldWrite` is the old manifest write (read, hash, decode always, prev as a byte write, manifest),
/// kept here only. "new, fallback" is (a) alone (clone forced off); "new" is (a) and (b).
@Suite(.serialized) struct SpeedManifestWriteBench {
    static var enabled: Bool { ProcessInfo.processInfo.environment["NIB_SPEED_BENCH"] == "1" }

    static func load() -> String {
        var l = [Double](repeating: 0, count: 3)
        return getloadavg(&l, 3) == 3 ? String(format: "%.2f %.2f %.2f", l[0], l[1], l[2]) : "unknown"
    }

    nonisolated(unsafe) static var decodes = 0

    /// The manifest write as it was before (a) and (b), from `NotebookPackage.execute` step 3 (no merge: the
    /// on-disk manifest is ours).
    static func oldWrite(_ plan: NotebookPackage.FlushPlan, in pkg: URL, io: PackageIO) throws {
        let manifestURL = pkg.appending(path: NibFormat.manifestFileName)
        let current = try? PackageFiles.read(manifestURL)
        let currentState: NotebookPackage.Baseline = current.map { .hash(sha256Hex($0)) } ?? .absent
        let currentManifest = current.flatMap { try? NibJSON.decode(Manifest.self, from: $0) }?.withCoverPage
        decodes += 1
        precondition(currentState == plan.manifestBaseline)
        let data = try NibJSON.encode(plan.manifest)
        if let current, currentManifest != nil {
            try io.writeFile(current, to: pkg.appending(path: NibFormat.previousManifestFileName))
        }
        try io.writeFile(data, to: manifestURL)
    }

    /// A manifest of `pages` inked pages with checksums, as a long written notebook has.
    static func manifest(pages: Int) -> Manifest {
        var m = Manifest(title: "Bench")
        m.pages = (0..<pages).map { i in
            var p = m.makePage()
            p.inked = true
            p.inkContentVersion = 1
            p.inkSHA256 = sha256Hex(Data("page \(i)".utf8))
            return p
        }
        _ = m.addCoverPageIfNeeded()
        return m
    }

    /// Bytes this process wrote, logically (rusage `ri_logical_writes`).
    static func logicalWrites() -> UInt64 {
        var info = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return r == 0 ? info.ri_logical_writes : 0
    }

    static func ms(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    @Test(.enabled(if: SpeedManifestWriteBench.enabled)) func manifestWriteOldAgainstNew() async throws {
        #if DEBUG
        let config = "debug"
        #else
        let config = "release"
        #endif
        print("SpeedManifestWriteBench host \(ProcessInfo.processInfo.hostName), "
              + "cores \(ProcessInfo.processInfo.activeProcessorCount), \(config), load at start \(Self.load())")
        let rounds = 40
        for pages in [30, 300, 1000] {
            let lib = try TempLibrary(); defer { lib.cleanup() }
            let pkg = try await NotebookPackage.create(in: lib.root.documents, title: "Bench", root: lib.root)
            let url = await pkg.url
            try await pkg.close()
            let m = Self.manifest(pages: pages)
            let bytes = try NibJSON.encode(m)
            try lib.foreignWrite(bytes, url, NibFormat.manifestFileName)
            let plan = manifestOnlyPlan(m, baseline: .hash(sha256Hex(bytes)))
            // The plan's manifest encodes to the same bytes, so the baseline stays true round after round.

            var results: [(String, Double, Double, Int, UInt64)] = []
            for variant in ["old", "new, fallback", "new"] {
                let io = PackageIO(faults: FaultInjector(failFromWrite: .max, failClones: variant == "new, fallback"))
                var times: [Double] = []
                var decoded = 0
                var clones = 0
                let w0 = Self.logicalWrites()
                for _ in 0..<rounds {
                    let start = ContinuousClock.now
                    if variant == "old" {
                        try Self.oldWrite(plan, in: url, io: io)
                    } else {
                        let out = NotebookPackage.execute(plan, in: url, io: io)
                        #expect(out.error == nil && out.otherError == nil)
                        if out.manifestDecoded { decoded += 1 }
                        if out.previousManifest == .clone { clones += 1 }
                    }
                    times.append(Self.ms(ContinuousClock.now - start))
                }
                let written = (Self.logicalWrites() - w0) / UInt64(rounds)
                if variant == "old" { decoded = Self.decodes; Self.decodes = 0 }
                #expect(try lib.read(url, NibFormat.previousManifestFileName) == bytes)
                times.sort()
                results.append((variant, times[rounds / 2], times[rounds * 9 / 10], decoded, written))
                print(String(format: "manifest %4d pages, manifest %7d B, %@: p50 %.3f ms, p90 %.3f ms, decodes %d/%d, "
                             + "clones %d/%d, logical bytes written per write %llu (prev logical %d B)",
                             pages, bytes.count, variant, times[rounds / 2], times[rounds * 9 / 10], decoded, rounds,
                             clones, rounds, written, variant == "new" ? 0 : bytes.count))
            }
            print(String(format: "manifest %4d pages: new/old p50 %.2f, fallback/old p50 %.2f, load %@", pages,
                         results[2].1 / results[0].1, results[1].1 / results[0].1, Self.load()))
        }
    }
}
