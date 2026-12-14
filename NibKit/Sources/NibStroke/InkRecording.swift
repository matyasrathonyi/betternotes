import Foundation

/// A recording of real stylus input (`-NibRecordInk`, DEBUG builds): every coalesced, predicted and
/// estimated-property update with its timestamp, so strokes can be replayed through the engine in host tests
/// and the simulator.
///
/// JSON, `format` `nib.inkrec`, `formatVersion` 2 (adds Pencil Pro roll, touch radius and
/// its tolerance, the properties an update carries, and hover events; version 1 files read the same
/// with those members absent). Locations are page points. Times are the touch timestamps (seconds of
/// system uptime). Unknown members are ignored by readers.
public struct InkRecording: Codable, Sendable, Equatable {
    public var format = "nib.inkrec"
    public var formatVersion = 2
    /// Free text: device model, OS, app build.
    public var device: String
    /// Screen points per page point when the strokes were drawn (the page zoom).
    public var pageScale: Double
    public var strokes: [Stroke]
    /// Pencil hover events between strokes (v2, Apple Pencil Pro and M-series iPads), oldest first.
    public var hover: [Event]?

    public init(device: String, pageScale: Double, strokes: [Stroke], hover: [Event]? = nil) {
        self.device = device; self.pageScale = pageScale; self.strokes = strokes; self.hover = hover
    }

    public struct Stroke: Codable, Sendable, Equatable {
        /// `ballPen` or another engine tool name; strokes of PencilKit tools record as `pencilKit`.
        public var tool: String
        public var width: Double
        public var rgba: [Double]
        public var stabilization: Double
        /// `pencil`, `direct` (finger), `indirectPointer` (mouse or trackpad).
        public var touchType: String
        public var events: [Event]
        /// Screen points per page point for this stroke (nil in older files: use the recording's).
        public var pageScale: Double?
        /// PencilKit ink type of the tool that drew it (`monoline`, `pen`, `pencil`, ...). Engine
        /// strokes record the PencilKit ink their tool replaces.
        public var inkType: String?
        /// The colour the canvas tool reported. PencilKit's getter returns its dark-mode
        /// conversion, so `rgba` holds the preset colour and this only documents what the getter said.
        public var canvasRGBA: [Double]?

        public init(tool: String, width: Double, rgba: [Double], stabilization: Double, touchType: String,
                    events: [Event], pageScale: Double? = nil, inkType: String? = nil, canvasRGBA: [Double]? = nil) {
            self.tool = tool; self.width = width; self.rgba = rgba; self.stabilization = stabilization
            self.touchType = touchType; self.events = events
            self.pageScale = pageScale; self.inkType = inkType; self.canvasRGBA = canvasRGBA
        }
    }

    public struct Event: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable {
            /// A real (coalesced) sample; `phase` says which touch phase delivered it.
            case sample
            /// A predicted sample of the frame (`predictedTouches`).
            case predicted
            /// Late values for an earlier sample (`touchesEstimatedPropertiesUpdated`).
            case update
            /// The Pencil hovering over the page (no contact): location, `zOffset`, angles and roll.
            case hover
        }
        public var kind: Kind
        /// `began`, `moved`, `ended`, `cancelled` (for samples and predictions: the delivering phase).
        public var phase: String
        /// When the app handled the event (CACurrentMediaTime), to measure delivery delay.
        public var handledAt: Double
        public var t: Double
        public var x: Double
        public var y: Double
        public var force: Double?
        public var altitude: Double?
        public var azimuth: Double?
        /// UIKit's estimation update index, when the sample expects or carries updates.
        public var estimationIndex: Int?
        /// Properties still expected to update (`force`, `altitude`, `azimuth`, `location`, `roll`).
        public var expects: [String]?
        /// Barrel roll in radians (Apple Pencil Pro, `UITouch.rollAngle`; v2).
        public var roll: Double?
        /// Contact radius and its tolerance in screen points (`majorRadius`, `majorRadiusTolerance`; v2).
        public var majorRadius: Double?
        public var radiusTolerance: Double?
        /// For `update` events: the properties this update carries (`estimatedProperties`; v2).
        public var props: [String]?
        /// For `hover` events: height over the screen, 0 to 1 (`UIHoverGestureRecognizer.zOffset`; v2).
        public var zOffset: Double?

        public init(kind: Kind, phase: String, handledAt: Double, t: Double, x: Double, y: Double,
                    force: Double? = nil, altitude: Double? = nil, azimuth: Double? = nil,
                    estimationIndex: Int? = nil, expects: [String]? = nil, roll: Double? = nil,
                    majorRadius: Double? = nil, radiusTolerance: Double? = nil, props: [String]? = nil,
                    zOffset: Double? = nil) {
            self.kind = kind; self.phase = phase; self.handledAt = handledAt; self.t = t; self.x = x; self.y = y
            self.force = force; self.altitude = altitude; self.azimuth = azimuth
            self.estimationIndex = estimationIndex; self.expects = expects
            self.roll = roll; self.majorRadius = majorRadius; self.radiusTolerance = radiusTolerance
            self.props = props; self.zOffset = zOffset
        }

        public var sample: InkSample {
            InkSample(x: x, y: y, t: t, force: force ?? 0, altitude: altitude ?? .pi / 2, azimuth: azimuth ?? 0)
        }
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try e.encode(self)
    }

    public static func decode(_ data: Data) throws -> InkRecording {
        let r = try JSONDecoder().decode(InkRecording.self, from: data)
        guard r.format == "nib.inkrec" else { throw CocoaError(.fileReadCorruptFile) }
        return r
    }
}

/// Replays recorded input through the same `StrokeBuilder` the app uses (model level: no UIKit, so it
/// runs in host tests and keeps the recorded force, which synthetic simulator touches lack).
public enum InkReplayer {
    /// The finished stroke, and the live point lists after each event batch (what the screen showed).
    public struct Result: Sendable {
        public var stroke: EngineStroke?
        public var frames: [[StrokePoint]]
        /// How many points at the end of each frame are predicted (parallel to `frames`).
        public var predictedCounts: [Int] = []
    }

    public static func replay(_ s: InkRecording.Stroke, style override: StrokeStyle? = nil) -> Result {
        let tool = EngineTool(name: s.tool) ?? .ballPen
        let color = s.rgba.count == 4 ? InkColor(r: s.rgba[0], g: s.rgba[1], b: s.rgba[2], a: s.rgba[3]) : .inkBlack
        var builder = StrokeBuilder(style: override ?? StrokeStyle(tool: tool, color: color, width: s.width,
                                                                   stabilization: s.stabilization))
        var frames: [[StrokePoint]] = []
        var predictedCounts: [Int] = []
        var batch: [InkSample] = [], batchIndex: [Int?] = []
        var predicted: [InkSample] = []
        var lastHandled: Double?
        func flush() {
            if !batch.isEmpty { builder.add(batch, estimationIndex: batchIndex) }
            if !predicted.isEmpty { builder.setPredicted(predicted) }
            if !batch.isEmpty || !predicted.isEmpty {
                frames.append(builder.livePoints())
                predictedCounts.append(builder.predicted.count)
            }
            batch = []; batchIndex = []; predicted = []
        }
        for e in s.events where e.kind != .hover {
            // Events handled at the same moment came in one UIKit callback: one frame.
            if let l = lastHandled, e.handledAt != l { flush() }
            lastHandled = e.handledAt
            switch e.kind {
            case .sample:
                batch.append(e.sample); batchIndex.append(e.estimationIndex)
            case .predicted:
                predicted.append(e.sample)
            case .hover:
                break
            case .update:
                if !batch.isEmpty { builder.add(batch, estimationIndex: batchIndex); batch = []; batchIndex = [] }
                if let i = e.estimationIndex {
                    builder.update(estimationIndex: i, force: e.force, altitude: e.altitude, azimuth: e.azimuth)
                }
            }
            if e.phase == "cancelled" { return Result(stroke: nil, frames: frames, predictedCounts: predictedCounts) }
        }
        flush()
        return Result(stroke: builder.finish(), frames: frames, predictedCounts: predictedCounts)
    }
}

extension EngineTool {
    public var name: String {
        switch self {
        case .ballPen: "ballPen"
        case .fountainPen: "fountainPen"
        case .brushPen: "brushPen"
        case .highlighter: "highlighter"
        case .pencil: "pencil"
        }
    }

    public init?(name: String) {
        guard let t = EngineTool.allCases.first(where: { $0.name == name }) else { return nil }
        self = t
    }
}

/// Synthetic strokes for the corpus (stand-ins for real recordings): lines, a zigzag, circles, dots
/// and a handwriting-like loop, sampled at 240 Hz with a little seeded jitter like a real Pencil.
public enum SyntheticInk {
    public struct Generator: Sendable {
        private var state: UInt64
        public init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
        public mutating func next() -> Double {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Double(state % 1_000_000) / 1_000_000
        }
    }

    /// A stroke along `path(u)` for u in 0...1 over `duration` seconds at 240 Hz.
    public static func stroke(name: String, duration: Double, jitter: Double = 0.06, seed: UInt64 = 1,
                              force: @escaping @Sendable (Double) -> Double = { _ in 1 },
                              path: (Double) -> (Double, Double)) -> (name: String, samples: [InkSample]) {
        var g = Generator(seed: seed)
        let n = max(1, Int(duration * 240))
        var out: [InkSample] = []
        for i in 0...n {
            let u = Double(i) / Double(n)
            let (x, y) = path(u)
            out.append(InkSample(x: x + (g.next() - 0.5) * 2 * jitter, y: y + (g.next() - 0.5) * 2 * jitter,
                                 t: 100 + u * duration, force: force(u), altitude: 1.0, azimuth: 0.8))
        }
        return (name, out)
    }

    /// The seed corpus: straight lines at three speeds, a fast zigzag, slow and fast circles, a tap, a
    /// short tick and a cursive "l" loop. Page points on a 612 x 792 page.
    public static var corpus: [(name: String, samples: [InkSample])] {
        [
            stroke(name: "line-slow", duration: 3) { u in (60 + 340 * u, 100) },
            stroke(name: "line-medium", duration: 0.8, seed: 2) { u in (60 + 340 * u, 130) },
            stroke(name: "line-fast", duration: 0.25, seed: 3) { u in (60 + 340 * u, 160) },
            stroke(name: "zigzag-fast", duration: 0.5, seed: 4) { u in
                let k = u * 8, f = k - floor(k)
                return (60 + 300 * u, 200 + (Int(k) % 2 == 0 ? f : 1 - f) * 20)
            },
            stroke(name: "circle-slow", duration: 2, seed: 5) { u in (160 + 40 * cos(2 * .pi * u), 300 + 40 * sin(2 * .pi * u)) },
            stroke(name: "circle-fast", duration: 0.4, seed: 6) { u in (300 + 40 * cos(2 * .pi * u), 300 + 40 * sin(2 * .pi * u)) },
            stroke(name: "dot", duration: 0.03, jitter: 0.02, seed: 7) { _ in (100, 400) },
            stroke(name: "tick", duration: 0.08, seed: 8) { u in (140 + 6 * u, 400 + 10 * u) },
            stroke(name: "loop-l", duration: 0.6, seed: 9) { u in
                let a = 2 * .pi * u
                return (200 + 30 * u + 8 * sin(a), 420 - 30 * sin(.pi * u) + 6 * (1 - cos(a)))
            },
            // Handwriting speeds, where UIKit starts predicting (200 to 700 pt/s).
            stroke(name: "line-writing", duration: 1.1, seed: 10) { u in (60 + 340 * u, 460) },
            stroke(name: "word-cursive", duration: 1.2, seed: 11) { u in
                let a = 2 * .pi * 6 * u
                return (60 + 260 * u + 7 * sin(a), 520 - 9 * (1 - cos(a)))
            },
        ]
    }

    /// The corpus as a recording (every sample its own frame, no prediction), for replay tests.
    public static func recording(width: Double = 0.6) -> InkRecording {
        InkRecording(device: "synthetic", pageScale: 1, strokes: corpus.map { item in
            var events: [InkRecording.Event] = []
            for (i, s) in item.samples.enumerated() {
                let phase = i == 0 ? "began" : (i == item.samples.count - 1 ? "ended" : "moved")
                events.append(.init(kind: .sample, phase: phase, handledAt: s.t, t: s.t, x: s.x, y: s.y,
                                    force: s.force, altitude: s.altitude, azimuth: s.azimuth))
            }
            return .init(tool: "ballPen", width: width, rgba: [0x1E / 255.0, 0x1B / 255.0, 0x1B / 255.0, 1],
                         stabilization: 0, touchType: "pencil", events: events)
        })
    }
}
