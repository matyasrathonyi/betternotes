import Foundation
import NibFormat
import Testing
@testable import NibStore

@Suite struct RemoteChangePlanTests {
    typealias Plan = RemoteChangePlan
    let p = PageID("P1")

    // MARK: decide

    @Test func sameHashIsIgnored() {
        #expect(Plan.decide(.init(target: .ink(p), diskHash: "a", recordedHash: "a")) == .ignore(.sameHash))
        // Even with unsaved edits or a stroke down: nothing changed on disk.
        #expect(Plan.decide(.init(target: .ink(p), diskHash: "a", recordedHash: "a", hasUnsavedEdits: true,
                                  strokeInProgress: true)) == .ignore(.sameHash))
    }

    @Test func pageNotReadIsIgnored() {
        #expect(Plan.decide(.init(target: .ink(p), diskHash: "b", recordedHash: nil, isLoaded: false))
                == .ignore(.notLoaded))
        #expect(Plan.decide(.init(target: .objects(p), diskHash: "b", recordedHash: "a", isLoaded: false,
                                  hasUnsavedEdits: true)) == .ignore(.notLoaded))
    }

    @Test func missingFileIsIgnored() {
        // Gone, a placeholder or unreadable: what is shown stays.
        #expect(Plan.decide(.init(target: .ink(p), diskHash: nil, recordedHash: "a")) == .ignore(.unavailable))
        #expect(Plan.decide(.init(target: .manifest, diskHash: nil, recordedHash: "a")) == .ignore(.unavailable))
    }

    @Test func changedFilesReload() {
        #expect(Plan.decide(.init(target: .ink(p), diskHash: "b", recordedHash: "a")) == .reloadInk(p))
        #expect(Plan.decide(.init(target: .objects(p), diskHash: "b", recordedHash: "a")) == .reloadObjects(p))
        #expect(Plan.decide(.init(target: .manifest, diskHash: "b", recordedHash: "a")) == .reloadManifest)
        // A blank page (no file at our read) that got ink elsewhere.
        #expect(Plan.decide(.init(target: .ink(p), diskHash: "b", recordedHash: nil)) == .reloadInk(p))
    }

    @Test func neverReloadsOverUnsavedEdits() {
        for target in [Plan.Target.ink(p), .objects(p), .manifest] {
            for stroke in [false, true] {
                let action = Plan.decide(.init(target: target, diskHash: "b", recordedHash: "a", hasUnsavedEdits: true,
                                               strokeInProgress: stroke))
                #expect(action == .leave(target))
                #expect(!action.isReload)
            }
        }
    }

    @Test func strokeInProgressWaits() {
        #expect(Plan.decide(.init(target: .ink(p), diskHash: "b", recordedHash: "a", strokeInProgress: true))
                == .wait(.ink(p)))
        #expect(Plan.decide(.init(target: .objects(p), diskHash: "b", recordedHash: "a", strokeInProgress: true))
                == .wait(.objects(p)))
    }

    /// Every combination: a reload only when the file changed, was read, has no unsaved edits and no stroke is down.
    @Test func everyCombination() {
        for target in [Plan.Target.ink(p), .objects(p), .manifest] {
            for disk in [nil, "a", "b"] as [String?] {
                for recorded in [nil, "a"] as [String?] {
                    for loaded in [false, true] {
                        for unsaved in [false, true] {
                            for stroke in [false, true] {
                                let a = Plan.decide(.init(target: target, diskHash: disk, recordedHash: recorded,
                                                          isLoaded: loaded, hasUnsavedEdits: unsaved,
                                                          strokeInProgress: stroke))
                                let changed = disk != nil && disk != recorded
                                #expect(a.isReload == (changed && loaded && !unsaved && !stroke))
                                if a == .leave(target) { #expect(unsaved && changed && loaded) }
                                if a == .wait(target) { #expect(stroke && !unsaved && changed && loaded) }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Paths

    private func manifest() -> Manifest {
        var m = Manifest(title: "T")
        var a = m.makePage(id: PageID("A"))
        a.objects = "objects/A-moved.json"
        let b = m.makePage(id: PageID("B"))
        m.pages = [a, b]
        return m
    }

    @Test func pathsOfFilesTheNotebookReads() {
        let m = manifest()
        #expect(Plan.target(ofPath: "manifest.json", in: m) == .manifest)
        #expect(Plan.target(ofPath: "/manifest.json", in: m) == .manifest)
        #expect(Plan.target(ofPath: m.pages[0].ink, in: m) == .ink(PageID("A")))
        #expect(Plan.target(ofPath: m.pages[1].ink, in: m) == .ink(PageID("B")))
        // The manifest's pointer wins; without one, the default name.
        #expect(Plan.target(ofPath: "objects/A-moved.json", in: m) == .objects(PageID("A")))
        #expect(Plan.target(ofPath: "objects/A.json", in: m) == nil)
        #expect(Plan.target(ofPath: "objects/B.json", in: m) == .objects(PageID("B")))
    }

    @Test func otherPathsAreIgnored() {
        let m = manifest()
        let ignored = [
            "manifest.json.sb-1a2b3c-XyZ",         // atomic write temp name (seen on the Mac host)
            "manifest.prev.json",
            "ink/.B.nibink.icloud",                 // placeholder
            "ink/.B.nibink.sb-123",                 // hidden temp
            "ink/unknown.nibink",                   // not in the manifest
            "thumbs/B.png", "removed/B.nibink", "assets/abc.pdf", "",
        ]
        for path in ignored { #expect(Plan.target(ofPath: path, in: m) == nil, "\(path)") }
    }

    @Test func relativePathResolvesSymlinks() {
        let pkg = URL(filePath: "/var/folders/x/N.nibnote", directoryHint: .isDirectory)
        #expect(Plan.relativePath(of: URL(filePath: "/var/folders/x/N.nibnote/ink/A.nibink"), inPackage: pkg)
                == "ink/A.nibink")
        #expect(Plan.relativePath(of: URL(filePath: "/var/folders/x/Other.nibnote/ink/A.nibink"), inPackage: pkg) == nil)
        #expect(Plan.relativePath(of: pkg, inPackage: pkg) == nil)
        let tmp = FileManager.default.temporaryDirectory.appending(path: "rcp-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let resolved = tmp.resolvingSymlinksInPath()
        #expect(Plan.relativePath(of: resolved.appending(path: "manifest.json"), inPackage: tmp) == "manifest.json")
    }

    @Test func batchListsEachPageOnce() {
        let b = RemoteChangeBatch(actions: [.reloadInk(PageID("A")), .reloadObjects(PageID("A")), .wait(.ink(PageID("B"))),
                                            .reloadManifest])
        #expect(b.pages == [PageID("A"), PageID("B")])
        #expect(b.manifest)
        #expect(!RemoteChangeBatch(actions: [.reloadInk(PageID("A"))]).manifest)
    }

    @Test func searchSkipsNotebooksNotOnTheDevice() {
        #expect(DownloadState.current.isSearchable)
        #expect(DownloadState.stale.isSearchable)
        #expect(!DownloadState.notDownloaded.isSearchable)
        #expect(!DownloadState.downloading.isSearchable)
        #expect(!DownloadState.error.isSearchable)
    }
}
