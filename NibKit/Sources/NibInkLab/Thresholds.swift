import Foundation

/// Every detector threshold in one place (tune them here, nowhere else).
public struct InkThresholds: Sendable, Codable {
    /// D1: a stroke may be missing from every layer for at most this long (s). 0: never.
    public var gapSeconds = 0.0
    /// D1 device: a finished frame may reach the screen at most this much after the transaction that
    /// removed the wet copy (fraction of a display frame).
    public var lateFinishedFrames = 0.5
    /// D3: inside a handed-off stroke's box (+2 px), largest coverage change and mean change.
    public var popMaxDelta = 2.0 / 255
    public var popMeanDelta = 0.01
    /// D3: share of box pixels whose coverage changed by more than 8/255 (allowance for the wet capture
    /// being a Core Graphics render of the shape layers; INFERENCE, start value).
    public var popChangedShare = 0.02
    /// D4: centroid shift of the stroke's coverage at the handoff (pixels).
    public var shiftPixels = 0.1
    /// D5: pixels of a wet frame that flash (A-B-A over three frames) at the frame's resolution.
    public var flashPixels = 40
    /// D7: blur that magnifying a frame adds to the ink edge (device pixels: the 10 to 90 percent ramp
    /// of the shown frame minus the engine's own ramp at 1:1) during a zoom gesture and after it settled,
    /// and the largest drop between two frames (a pop). Absolute edges (1.6 and 1.1 px) do not
    /// work: the engine's own ramp is 1.39 px, so the absolute settled value failed every frame at 1:1
    /// (simulator). These are the same limits over a 1 px ramp (INFERENCE).
    public var zoomEdgeDuring = 0.6
    public var zoomEdgeSettled = 0.1
    public var zoomPop = 0.5
    /// D7: seconds after the last zoom step before the picture counts as settled.
    public var settleSeconds = 0.5
    /// D8: a finished frame that loses more than this share of its ink pixels and gets them back within
    /// `blankWindow` frames is a blank frame.
    public var blankDrop = 0.5
    public var blankWindow = 3
    /// D8 with the reference render: reference pixels (coverage above 0.5) the frame leaves empty
    /// (below 0.05), as a share of the reference's ink pixels.
    public var missingInkShare = 0.005
    /// D8 with the reference render: ink pixels of a frame (coverage above 0.5) that no listed stroke's
    /// reference reaches within 1 px (below 0.05), as a share of the frame's ink pixels: extra or thicker
    /// ink. INFERENCE: the same share as missing ink.
    public var extraInkShare = 0.005
    /// D8 and D9: at most this many ring frames are judged per run, evenly spaced in (layer, content)
    /// order (all of them when there are fewer). INFERENCE: cost, about 20 ms per reference frame.
    public var pixelSampleFrames = 400
    /// D9: mean coverage dip on a tile line against its neighbours, and rows that must show it.
    public var seamDip = 0.15
    public var seamRows = 10
    public var tileSize = 256
    /// D10: largest offset of a layer from where its page placement says it belongs (device pixels).
    public var misregistrationPixels = 0.25
    /// D11: an interval between wet frames while samples arrive counts as missed above this many display
    /// periods; at most `missedShare` of the intervals may be missed and none may exceed `longestGap`.
    public var missedPeriods = 1.5
    public var missedShare = 0.05
    public var longestGapPeriods = 4.0
    /// D12: touch to presented (device, with frame timings) or touch to commit (simulator), ms.
    public var latencyP50 = 25.0
    public var latencyP95 = 45.0
    public var commitLatencyP50 = 16.0
    /// D12: the median over strokes of touch-down (hardware timestamp) to the stroke's first ink on glass
    /// (device) or in a commit (simulator), ms. INFERENCE: the first frame is a frame, so the per-frame p95
    /// limit applies to it.
    public var firstInkP50 = 45.0
    /// D13: presents later than this after the last touch or camera change count as idle presents
    /// (compaction runs 2 s after the last change; B5 allows none in 5 s of idle).
    public var idleAfterSeconds = 3.0
    public var idlePresents = 0
    /// D13: an ink surface of a page may be created at most this many times in a row with no real input
    /// between (touch, gesture camera, replay). INFERENCE: a page open creates one; a rotation may
    /// recreate it once more.
    public var recreatedSurfaces = 2
    /// D13: layout camera records that return to a camera seen two records earlier, this many times in a
    /// row with no real input between, are a layout loop (A, B, A, B: 2).
    public var layoutCycleRepeats = 2
    /// D14: frames that carry ink and never reached the screen (presentedTime 0) allowed per run.
    public var neverShownFrames = 0
    /// D15 rule A: two camera records of one page less than this apart are one step.
    public var cameraStepSeconds = 0.05
    /// D15 rule A: largest move of the visible centre (screen points) in one step, unless a scroll keeps its
    /// speed (within twice the previous step).
    public var cameraJumpPoints = 150.0
    /// D15 rule A: largest scale change in one step (ratio).
    public var cameraScaleStep = 1.15
    /// D15 rule B: largest move (screen points) of the page point under the pinch centre between two steps.
    public var pinchAnchorPoints = 8.0
    /// D15 rule C: largest distance (screen points) between the camera a shown ink frame was drawn for and the
    /// page's camera in the same transaction.
    public var shownCameraPoints = 2.0
    /// D15 rule C: how long (seconds) the frame on screen may stay drawn for an older camera after
    /// the page's camera changed (one held refresh at 60 Hz plus slack: a hold redraws at the next update).
    public var staleShownSeconds = 0.05
    /// D15 rule B: largest move of the visible centre (screen points) when the pinch's touch count
    /// changes (a finger lifted or added).
    public var touchChangePoints = 32.0
    /// D15 rule D: transaction presents of one layer allowed in one commit.
    public var presentsPerCommit = 1
    /// D10: a frame that moved its layer and never reached the screen may be followed by a shown
    /// frame of that layer within this many seconds (one 60 Hz refresh) before the old picture counts as shown
    /// in the new place.
    public var unshownMoveSeconds = 1.0 / 60

    public init() {}
    public static let standard = InkThresholds()
}
