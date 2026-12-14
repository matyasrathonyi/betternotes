/// The progress clock of Nib's display-link animations (the snap zoom, the page landing, the whiteboard zoom).
///
/// A frame's progress is taken at the time the frame will be on screen (the display link's
/// `targetTimestamp`), counted from one period before the first frame's, so every frame moves by the same amount
/// whatever the callback's jitter, and the first frame already moves by one step. The old clock (`-zoomAnimClock
/// now`) takes the callback's time, counted from the first callback (lead 0).
public struct FrameClock: Sendable {
    public var duration: Double
    public private(set) var start: Double?

    public init(duration: Double) {
        self.duration = duration
    }

    /// Progress 0...1 of the frame shown at `time`. `lead`: on the first frame, how far the start lies before
    /// `time` (the display period for the target clock, 0 for the callback clock).
    public mutating func progress(at time: Double, lead: Double) -> Double {
        let s = start ?? (time - lead)
        start = s
        guard duration > 0 else { return 1 }
        let x = (time - s) / duration
        // The frame that lands on the end by the clock's arithmetic (0.99999...) is the last one: no extra frame
        // that moves by a rounding error before the completion.
        return x >= 1 - 1e-6 ? 1 : max(0, x)
    }
}
