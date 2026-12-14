import Foundation

/// Deliberate defects for the detector self-test: `-inkInjectDefect
/// <name>` makes today's engine show one known kind of wrong picture, so a detector can prove it fails
/// on it. A detector that never failed its injected defect does not count.
///
/// Only in NIB_INK builds, and only with the launch argument; `active` is nil otherwise and every
/// hook is one comparison. The hooks live where the defect would really come from (the display path's
/// own files, and PageSlotView): any display path that wants a detector proven keeps a hook for each
/// name. This file names no display class.
nonisolated enum InkDefects {
    enum Kind: String, CaseIterable, Sendable {
        /// D1: the wet stroke leaves before the finished ink shows it (the handoff clears too early).
        case gap
        /// D2: the wet stroke stays 4 frames after the finished ink shows it (translucent ink darkens).
        case double
        /// D3: the wet stroke is drawn 30% wider than the finished one (a pop at the handoff).
        case pop
        /// D4: the finished ink is placed one pixel to the right (a shift at the handoff).
        case shift
        /// D5: the wet surface jumps by 2 pt for one frame in every 6 while writing (flicker).
        case flicker
        /// D6: a stroke cleared from the wet surface comes back on it when the next stroke starts.
        case stale
        /// D7: after a zoom the sharp render is held back 1 s (a long blur, then a pop).
        case blur
        /// D8: every third finished-ink render draws nothing (a blank frame).
        case blank
        /// D9: finished ink is cut by a one-pixel gap every 256 pixels (tile seams).
        case seam
        /// D10: while the page moves, the finished ink lags 3 pt behind the paper.
        case misreg
        /// D11: a 40 ms main-thread stall every 20 wet frames (missed frames).
        case pacing
        /// D12: every wet frame waits 30 ms before it renders (latency).
        case latency
        /// D13: the finished ink presents again every 100 ms while nothing happens.
        case idle
        /// D14: every 10th live frame is presented twice in one transaction, so the first drawable never
        /// reaches the screen (presentedTime 0).
        case nevershown
        /// D10: every 7th camera move finds no drawable and moves the layer anyway (the old
        /// order), so the old picture is shown in the new place.
        case nodrawable
        /// D15: every 10th scroll, pinch or snap turn the page column jumps 300 pt (a camera jump).
        case camjump
    }

    #if NIB_INK
    static let active: Kind? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-inkInjectDefect"), i + 1 < a.count else { return nil }
        return Kind(rawValue: a[i + 1])
    }()
    #else
    static let active: Kind? = nil
    #endif

    @inline(__always) static func on(_ k: Kind) -> Bool { active == k }

    /// Set by a hook for the frame it altered (main thread); the ledger flags that present `injected`.
    nonisolated(unsafe) static var injectedThisFrame = false
}
