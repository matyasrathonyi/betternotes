import Testing
import NibEditing

// Hooks gated on a test library (`-NibStartPenType`, the field build's `-NibOpenNotebook`)
// must agree with storage, which opens the real library for a missing or empty `-NibStorageRoot`.
@Suite struct LaunchArgumentsTests {
    @Test func testLibraryFollowsStoragesRule() {
        #expect(LaunchArguments.testLibrary(in: ["Nib", "-NibStorageRoot", "p1pens"]) == "p1pens")
        #expect(LaunchArguments.testLibrary(in: ["Nib", "-NibStorageRoot", "/tmp/x"]) == "/tmp/x")
        #expect(LaunchArguments.testLibrary(in: ["Nib", "-NibStorageRoot", "", "-NibStartPenType", "brush"]) == nil)
        #expect(LaunchArguments.testLibrary(in: ["Nib", "-NibStartPenType", "brush", "-NibStorageRoot"]) == nil)
        #expect(LaunchArguments.testLibrary(in: ["Nib", "-NibStartPenType", "brush"]) == nil)
    }

    @Test func valueNeedsANonEmptyFollower() {
        #expect(LaunchArguments.value("-NibStartPenType", in: ["-NibStartPenType", "fountain"]) == "fountain")
        #expect(LaunchArguments.value("-NibStartPenType", in: ["-NibStartPenType", ""]) == nil)
        #expect(LaunchArguments.value("-NibStartPenType", in: ["-NibStartPenType"]) == nil)
    }
}
