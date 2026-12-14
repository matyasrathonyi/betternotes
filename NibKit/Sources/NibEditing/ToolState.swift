import Foundation
import NibFormat

/// The editor's tool choice and per-tool presets, independent of PencilKit so it tests on the host.
/// Persisted per user (UserDefaults, `ToolStateStore`), never inside a notebook.
public struct ToolState: Codable, Sendable, Equatable {
    public enum Tool: String, Codable, Sendable, CaseIterable {
        case lasso, pen, pencil, highlighter, eraser
        /// Tape: opaque strips that hide what is under them until tapped.
        case tape
        /// Draw Shape: every stroke becomes the clean shape it looks like.
        case drawShape

        public var title: String {
            switch self {
            case .lasso: "Lasso"
            case .pen: "Pen"
            case .pencil: "Pencil"
            case .highlighter: "Highlighter"
            case .eraser: "Eraser"
            case .tape: "Tape"
            case .drawShape: "Draw Shape"
            }
        }

        /// The Writing sub-tools: they have width and colour slots.
        public var isInking: Bool {
            switch self {
            case .pen, .pencil, .highlighter, .tape, .drawShape: true
            case .lasso, .eraser: false
            }
        }

        /// Draws PencilKit ink that stays on the page (Tape's live stroke becomes a tape strip).
        public var drawsInk: Bool { isInking && self != .tape }
    }

    /// Pen types offered in the pen popover. The app maps each to a PencilKit ink (see `inkType`).
    /// A slider of the pen popover.
    public enum PenSlider: String, Sendable, CaseIterable {
        case tipSharpness, pressureSensitivity, tipFlatness, stabilization
    }

    public enum PenType: String, Codable, Sendable, CaseIterable {
        case fountain, ball, brush

        /// The pen popover's sliders for this pen. Nib's ball pen draws a
        /// constant-width round line, so Pressure Sensitivity, Tip Sharpness and Tip Flatness would change nothing:
        /// it shows Stroke Stabilization only (easy to revisit). The fountain and brush pens show all four, and each
        /// changes the ink.
        public var sliders: [PenSlider] {
            self == .ball ? [.stabilization] : [.tipSharpness, .pressureSensitivity, .tipFlatness, .stabilization]
        }

        public var title: String {
            switch self {
            case .fountain: "Fountain Pen"
            case .ball: "Ball Pen"
            case .brush: "Brush Pen"
            }
        }

        /// What Apple Pencil pressure does with this pen. PencilKit fixes this per ink;
        /// it cannot be turned on or off.
        public var pressureNote: String {
            switch self {
            case .fountain: "Width follows pressure and speed."
            case .ball: "Even width. Ignores pressure, like a ballpoint."
            case .brush: "Width follows the pen's angle to the line, thick and thin like a broad nib."
            }
        }

        public var respondsToPressure: Bool { self != .ball }
    }

    /// The eraser types. PencilKit has a pixel eraser and a whole
    /// stroke eraser but no segment eraser, so Standard erases like Precision.
    public enum EraserMode: String, Codable, Sendable, CaseIterable {
        /// Erases exactly the touched part of a stroke (PencilKit fixed-width bitmap eraser).
        case precision
        /// Erases the touched part of a stroke with the same bitmap eraser as Precision.
        case standard
        /// Erases whole strokes (PencilKit vector eraser).
        case stroke

        public var title: String {
            switch self {
            case .precision: "Precision"
            case .standard: "Standard"
            case .stroke: "Stroke"
            }
        }

        public var detail: String {
            switch self {
            case .precision: "Erases exactly where you touch"
            case .standard: "Efficient erasing without leaving any marks"
            case .stroke: "Erases whole strokes at once"
            }
        }

        /// Precision and Standard erase part of a stroke and so have sizes.
        public var hasSizes: Bool { self != .stroke }
    }

    /// Three width slots and one to twelve colour slots, one of each selected. Widths are nominal
    /// PencilKit tip widths in points.
    public struct InkPreset: Codable, Sendable, Equatable {
        public var widths: [Double]
        public var colors: [RGBA]
        public var widthIndex: Int
        public var colorIndex: Int

        public init(widths: [Double], colors: [RGBA], widthIndex: Int = 0, colorIndex: Int = 0) {
            self.widths = widths
            self.colors = colors
            self.widthIndex = widthIndex
            self.colorIndex = colorIndex
        }

        public var width: Double { widths[min(max(widthIndex, 0), widths.count - 1)] }
        public var color: RGBA { colors[min(max(colorIndex, 0), colors.count - 1)] }
        public var canAddColor: Bool { colors.count < ToolState.maxColorSlots }

        /// Repairs a decoded preset: exactly three widths inside `range`, one to twelve valid
        /// colours, indices in range.
        func normalized(defaults: InkPreset, range: ClosedRange<Double>) -> InkPreset {
            var p = self
            var widths = Array(p.widths.filter(\.isFinite).prefix(ToolState.widthSlotCount))
                .map { min(max($0, range.lowerBound), range.upperBound) }
            while widths.count < ToolState.widthSlotCount { widths.append(defaults.widths[widths.count]) }
            p.widths = widths
            let colors = Array(p.colors.filter(\.isValid).prefix(ToolState.maxColorSlots))
            p.colors = colors.isEmpty ? defaults.colors : colors
            p.widthIndex = min(max(p.widthIndex, 0), ToolState.widthSlotCount - 1)
            p.colorIndex = min(max(p.colorIndex, 0), p.colors.count - 1)
            return p
        }
    }

    /// Bumped when stored defaults change meaning, so `normalized()` can migrate old values.
    public static let currentVersion = 5
    public static let widthSlotCount = 3
    /// Kept for callers that mean width slots.
    public static let slotCount = widthSlotCount
    /// Add Slot stops at twelve colours.
    public static let maxColorSlots = 12
    public static let recentColorLimit = 16
    /// Room for 27 more presets after the built-in 21 (six rows of eight).
    public static let userPresetLimit = 27

    public var version: Int
    public var tool: Tool
    /// The tool to return to after erasing when Auto-Deselect is on: the last tool before the eraser.
    public var previousTool: Tool
    /// The Writing sub-tool (Pen, Pencil or Highlighter) the `Writing` button goes back to.
    public var lastWritingTool: Tool
    public var penType: PenType
    public var pen: InkPreset
    public var pencil: InkPreset
    public var highlighter: InkPreset
    /// Tape: strip widths and colours.
    public var tape: InkPreset
    /// Draw Shape: outline widths and colours.
    public var drawShape: InkPreset
    /// Tape popover `Straight Tape`: every strip is straight from where it starts to where it ends.
    public var straightTape: Bool
    /// Draw Shape popover `Require Hold to Snap` (off: every stroke snaps at once).
    public var drawShapeRequiresHold: Bool
    /// `Advanced Options` > `Snap to Other Shapes` (Draw and Hold and Draw Shape): corners and line
    /// ends that land near a shape drawn before on the page join it.
    public var snapToOtherShapes: Bool
    /// `Advanced Options` > `Fill Color`: a closed shape gets a light fill in its colour.
    public var shapeFillColor: Bool
    /// Pen Settings > Pen Gestures. Stored for the gesture work; not acted on yet. (Erase Shapes and
    /// Highlighter lives in `PenGestureSettings` only, which the switch writes and the eraser reads.)
    public var scribbleToErase: Bool
    public var circleToLasso: Bool
    /// The eraser filter. A tool listed here is ignored by the eraser.
    public var eraserIgnores: Set<Tool>
    /// The highlighter's "Draw in Straight Line": every highlighter stroke becomes a straight line
    /// from its start to its end (`InkSnapping`).
    public var highlighterStraightLine: Bool
    /// "Draw and Hold": a pen, pencil or highlighter stroke that ends with the pen held still
    /// becomes the clean shape it looks like. On by default.
    public var drawAndHold: Bool
    public var eraserMode: EraserMode
    /// Eraser diameters in screen points; used by the standard eraser.
    public var eraserSizes: [Double]
    public var eraserSizeIndex: Int
    /// After one erase gesture, go back to `previousTool`.
    public var eraserAutoDeselect: Bool
    /// Colours picked recently in the colour popover, newest first, shared by all tools.
    public var recentColors: [RGBA]
    /// Colours added with `Add to Presets`, after the 21 built-in presets, shared by all tools.
    public var userPresets: [RGBA]
    /// One finger draws and two fingers scroll. Off: only the Pencil draws, one finger scrolls.
    public var fingerDraws: Bool
    /// The pen popover's slider card, per pen type (`PenType.rawValue`); a missing
    /// type uses `PenFeel()`. Stored now, fed to the ink engine later (ink feel is out of scope).
    public var penFeel: [String: PenFeel]
    /// Highlighter popover `STROKE STABILIZATION`, 0...1.
    public var highlighterStabilization: Double
    /// Pen Settings: all on by default. Stored; ink feel reads them later.
    public var reactToPenRotation: Bool
    public var adjustThicknessBySpeed: Bool
    /// `Reduce Latency` per tool: on by default.
    public var reduceLatency: Set<Tool>
    /// Laser Pointer type: `Dot` by default.
    public var laserMode: LaserMode
    /// Draw Shape's Stroke Settings style. A dashed or dotted shape is drawn as short PencilKit
    /// strokes (`InkDashes`); pen, pencil and highlighter ink stays solid until the ink renderer.
    public var drawShapeDash: ShapeDash
    /// The pens' Stroke Settings style per thickness slot (a slot set to Dotted
    /// leaves the others solid). Ball, fountain and brush pens on Nib Ink draw it
    /// dashed or dotted (`StrokeDash`). Solid by default.
    public var penDashes: [ShapeDash]
    /// Saved pen styles, in the user's order (`SavedPenStyle.swift`).
    public var savedPenStyles: [SavedPenStyle] = []

    /// The selected pen slot's style.
    public var penDash: ShapeDash {
        get { penDashes.indices.contains(pen.widthIndex) ? penDashes[pen.widthIndex] : .solid }
        set {
            while penDashes.count < Self.widthSlotCount { penDashes.append(.solid) }
            if penDashes.indices.contains(pen.widthIndex) { penDashes[pen.widthIndex] = newValue }
        }
    }

    public enum LaserMode: String, Codable, Sendable, CaseIterable {
        case dot, line
        public var title: String { self == .dot ? "Dot" : "Line" }
    }

    public init(tool: Tool = .pen, penType: PenType = .fountain, pen: InkPreset = ToolState.defaultPen,
                pencil: InkPreset = ToolState.defaultPencil,
                highlighter: InkPreset = ToolState.defaultHighlighter, eraserMode: EraserMode = .standard,
                eraserSizes: [Double] = ToolState.defaultEraserSizes, eraserSizeIndex: Int = 1,
                fingerDraws: Bool = true) {
        self.version = Self.currentVersion
        self.tool = tool
        self.previousTool = tool == .eraser ? .pen : tool
        self.lastWritingTool = tool.isInking ? tool : .pen
        self.penType = penType
        self.pen = pen
        self.pencil = pencil
        self.highlighter = highlighter
        self.tape = ToolState.defaultTape
        self.drawShape = ToolState.defaultDrawShape
        self.straightTape = false
        self.drawShapeRequiresHold = false
        self.snapToOtherShapes = true
        self.shapeFillColor = true
        self.scribbleToErase = true
        self.circleToLasso = true
        self.eraserIgnores = []
        self.highlighterStraightLine = true
        self.drawAndHold = true
        self.eraserMode = eraserMode
        self.eraserSizes = eraserSizes
        self.eraserSizeIndex = eraserSizeIndex
        self.eraserAutoDeselect = false
        self.recentColors = []
        self.userPresets = []
        self.fingerDraws = fingerDraws
        self.penFeel = [:]
        self.highlighterStabilization = 0
        self.reactToPenRotation = true
        self.adjustThicknessBySpeed = true
        self.reduceLatency = [.pen, .pencil, .highlighter]
        self.laserMode = .dot
        self.drawShapeDash = .solid
        self.penDashes = Array(repeating: .solid, count: Self.widthSlotCount)
    }

    private enum CodingKeys: String, CodingKey {
        case version, tool, previousTool, lastWritingTool, penType, pen, pencil, highlighter, highlighterStraightLine, drawAndHold
        case tape, drawShape, straightTape, drawShapeRequiresHold, snapToOtherShapes, shapeFillColor
        case scribbleToErase, circleToLasso, eraserIgnores
        case eraserMode, eraserSizes, eraserSizeIndex, eraserAutoDeselect, recentColors, userPresets, fingerDraws
        case penFeel, highlighterStabilization, reactToPenRotation, adjustThicknessBySpeed, reduceLatency
        case laserMode, drawShapeDash, penDashes, savedPenStyles
    }

    /// Every field is optional so state saved by an older build (no version, no pencil, three
    /// colours) still loads; unknown enum values fall back to the default instead of failing.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ToolState()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        func raw(_ key: CodingKeys) -> String? {
            (try? c.decodeIfPresent(String.self, forKey: key)) ?? nil
        }
        func tool(_ key: CodingKeys, _ fallback: Tool) -> Tool {
            raw(key).flatMap(Tool.init(rawValue:)) ?? fallback
        }
        version = value(.version, 1)
        self.tool = tool(.tool, d.tool)
        previousTool = tool(.previousTool, self.tool == .eraser ? .pen : self.tool)
        let writing = tool(.lastWritingTool, self.tool.isInking ? self.tool : .pen)
        lastWritingTool = writing.isInking ? writing : .pen
        penType = raw(.penType).flatMap(PenType.init(rawValue:)) ?? d.penType
        pen = value(.pen, d.pen)
        pencil = value(.pencil, d.pencil)
        highlighter = value(.highlighter, d.highlighter)
        tape = value(.tape, d.tape)
        drawShape = value(.drawShape, d.drawShape)
        straightTape = value(.straightTape, d.straightTape)
        drawShapeRequiresHold = value(.drawShapeRequiresHold, d.drawShapeRequiresHold)
        snapToOtherShapes = value(.snapToOtherShapes, d.snapToOtherShapes)
        shapeFillColor = value(.shapeFillColor, d.shapeFillColor)
        scribbleToErase = value(.scribbleToErase, d.scribbleToErase)
        circleToLasso = value(.circleToLasso, d.circleToLasso)
        // Unknown tool names (a newer build) are dropped, not fatal.
        let ignored: [String] = value(.eraserIgnores, [])
        eraserIgnores = Set(ignored.compactMap(Tool.init(rawValue:)))
        highlighterStraightLine = value(.highlighterStraightLine, d.highlighterStraightLine)
        drawAndHold = value(.drawAndHold, d.drawAndHold)
        eraserMode = raw(.eraserMode).flatMap(EraserMode.init(rawValue:)) ?? d.eraserMode
        eraserSizes = value(.eraserSizes, d.eraserSizes)
        eraserSizeIndex = value(.eraserSizeIndex, d.eraserSizeIndex)
        eraserAutoDeselect = value(.eraserAutoDeselect, d.eraserAutoDeselect)
        recentColors = value(.recentColors, d.recentColors)
        userPresets = value(.userPresets, d.userPresets)
        fingerDraws = value(.fingerDraws, d.fingerDraws)
        penFeel = value(.penFeel, d.penFeel).filter { PenType(rawValue: $0.key) != nil }.mapValues { $0.clamped }
        highlighterStabilization = min(max(value(.highlighterStabilization, d.highlighterStabilization), 0), 1)
        reactToPenRotation = value(.reactToPenRotation, d.reactToPenRotation)
        adjustThicknessBySpeed = value(.adjustThicknessBySpeed, d.adjustThicknessBySpeed)
        if let latency: [String] = (try? c.decodeIfPresent([String].self, forKey: .reduceLatency)) ?? nil {
            reduceLatency = Set(latency.compactMap(Tool.init(rawValue:)))
        } else {
            reduceLatency = d.reduceLatency
        }
        laserMode = raw(.laserMode).flatMap(LaserMode.init(rawValue:)) ?? d.laserMode
        drawShapeDash = raw(.drawShapeDash).map(ShapeDash.init(rawValue:)) ?? .solid
        let dashes: [String] = value(.penDashes, [])
        penDashes = (0..<Self.widthSlotCount).map { $0 < dashes.count ? ShapeDash(rawValue: dashes[$0]) : .solid }
        savedPenStyles = SavedPenStyle.normalized(value(.savedPenStyles, []))
    }

    // MARK: Ink feel settings

    /// The pen popover's sliders, 0...1 each. The Fountain Pen starts at 50%, 50%, 33% and 0%.
    /// The Brush Pen starts the same but Round (0%), the round brush Nib Ink draws without a
    /// nib. The Ball Pen shows Stroke Stabilization only (`PenType.sliders`).
    public struct PenFeel: Codable, Hashable, Sendable {
        public var tipSharpness: Double
        public var pressureSensitivity: Double
        public var tipFlatness: Double
        public var stabilization: Double

        public init(tipSharpness: Double = 0.5, pressureSensitivity: Double = 0.5,
                    tipFlatness: Double = 1.0 / 3, stabilization: Double = 0) {
            self.tipSharpness = tipSharpness
            self.pressureSensitivity = pressureSensitivity
            self.tipFlatness = tipFlatness
            self.stabilization = stabilization
        }

        var clamped: PenFeel {
            func c(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }
            return PenFeel(tipSharpness: c(tipSharpness), pressureSensitivity: c(pressureSensitivity),
                           tipFlatness: c(tipFlatness), stabilization: c(stabilization))
        }

        /// A pen type's sliders before they are moved.
        public static func defaults(for type: PenType) -> PenFeel {
            type == .brush ? PenFeel(tipFlatness: 0) : PenFeel()
        }

        /// The label: whole percent ("33%").
        public static func percent(_ v: Double) -> String { "\(Int((min(max(v, 0), 1) * 100).rounded()))%" }
    }

    public func feel(for type: PenType) -> PenFeel { penFeel[type.rawValue] ?? PenFeel.defaults(for: type) }

    public mutating func setFeel(_ feel: PenFeel, for type: PenType) {
        penFeel[type.rawValue] = feel == PenFeel.defaults(for: type) ? nil : feel.clamped
    }

    public func reducesLatency(_ tool: Tool) -> Bool { reduceLatency.contains(tool) }

    public mutating func setReducesLatency(_ on: Bool, for tool: Tool) {
        if on { reduceLatency.insert(tool) } else { reduceLatency.remove(tool) }
    }

    // MARK: Defaults

    /// The default pen slots are 0.3, 0.9 and 1.5 mm with red, blue and near-black.
    /// PencilKit widths are nominal tip widths in page points. The middle slot, selected by default,
    /// is PencilKit's own default width for `.pen` (2.68), so at
    /// Actual Size a new pen writes at that width; the others are a finer and a bolder line.
    public static let defaultPen = InkPreset(
        widths: [1.8, 2.7, 4.5],
        colors: [RGBA(hex: "#F33F3FFF")!, RGBA(hex: "#53AAFFFF")!, RGBA(hex: "#1E1B1BFF")!],
        widthIndex: 1, colorIndex: 2)
    /// Version 1 and 2 pen widths, tuned for `.fountainPen` (whose thinnest width is 1.5).
    static let version2PenWidths: [Double] = [1.5, 3, 5]
    /// The pencil keeps its own palette of greys.
    public static let defaultPencil = InkPreset(
        widths: [2.4, 4, 7],
        colors: [RGBA(hex: "#1E1B1BFF")!, RGBA(hex: "#5D5C59FF")!, RGBA(hex: "#A8A6A1FF")!],
        widthIndex: 0, colorIndex: 0)
    public static let defaultHighlighter = InkPreset(
        widths: [10, 18, 28],
        colors: [RGBA(hex: "#F6E34FFF")!, RGBA(hex: "#7EDC74FF")!, RGBA(hex: "#6CCFF0FF")!],
        widthIndex: 1, colorIndex: 0)
    /// The tape slots: a thin, a medium and a wide strip in page points;
    /// white, red (selected), orange and green.
    public static let defaultTape = InkPreset(
        widths: [12, 20, 32],
        colors: [RGBA(hex: "#FFFFFFFF")!, RGBA(hex: "#FF5E67FF")!, RGBA(hex: "#FF9F40FF")!, RGBA(hex: "#5ED65EFF")!],
        widthIndex: 1, colorIndex: 1)
    /// The Draw Shape slots: the pen's red, blue and near-black, thin first.
    public static let defaultDrawShape = InkPreset(
        widths: [1.8, 2.7, 4.5],
        colors: [RGBA(hex: "#F33F3FFF")!, RGBA(hex: "#53AAFFFF")!, RGBA(hex: "#1E1B1BFF")!],
        widthIndex: 0, colorIndex: 2)
    /// The Precision and Standard eraser circles, small, medium and large: 25, 50 and 100 pt on
    /// screen at any zoom.
    /// PencilKit's fixed-width bitmap eraser (PencilKit strokes only) accepts 16.4 to 80.4 points (measured on
    /// macOS 27.2) and clamps the large one; Nib Ink's own eraser takes the full size.
    public static let defaultEraserSizes: [Double] = [25, 50, 100]
    /// Version 1 sizes, written for the plain bitmap eraser, which ignores widths.
    static let version1EraserSizes: [Double] = [8, 18, 36]
    /// Version 2 and 3 sizes, sized for PencilKit's eraser.
    static let version3EraserSizes: [Double] = [18, 32, 56]
    public static let eraserSizeRange: ClosedRange<Double> = 16.4...100

    /// Width slot range per inking tool. The app clamps further to the PencilKit ink's own range.
    public static func widthRange(for tool: Tool) -> ClosedRange<Double> {
        switch tool {
        case .pen: 0.5...14
        case .pencil: 2.4...7
        case .highlighter: 7.5...60
        case .tape: 6...60
        case .drawShape: 0.5...14
        case .lasso, .eraser: 0...0
        }
    }

    public static func defaultPreset(for tool: Tool) -> InkPreset? {
        switch tool {
        case .pen: defaultPen
        case .pencil: defaultPencil
        case .highlighter: defaultHighlighter
        case .tape: defaultTape
        case .drawShape: defaultDrawShape
        case .lasso, .eraser: nil
        }
    }

    public var eraserSize: Double { eraserSizes[min(max(eraserSizeIndex, 0), eraserSizes.count - 1)] }

    /// The eraser's radius in page points when one page point shows as `screenScale` screen points.
    ///
    /// Precision and Standard sizes are screen sizes: the circle keeps its size on screen at any zoom, as
    /// PencilKit's eraser ring does (and the tape eraser always did). Before, the Nib Ink
    /// cut was fixed in page points at fit zoom, so at 2.66x zoom it took 2.5 times the ring's width (measured:
    /// cut radius 26 page pt for the 56 pt slot, ring 55 pt on screen). Now the circle and cut are
    /// the slot's size on screen at any zoom (25, 50, 100 pt). The stroke eraser is a 4 pt circle on screen.
    public func eraserRadius(screenScale: Double) -> Double {
        let s = max(screenScale, 0.01)
        guard eraserMode.hasSizes else { return 4 / s }
        return min(max(eraserSize, Self.eraserSizeRange.lowerBound), Self.eraserSizeRange.upperBound) / 2 / s
    }

    // MARK: Presets

    public func preset(for tool: Tool) -> InkPreset? {
        switch tool {
        case .pen: pen
        case .pencil: pencil
        case .highlighter: highlighter
        case .tape: tape
        case .drawShape: drawShape
        case .lasso, .eraser: nil
        }
    }

    /// The preset the current tool edits, if it has one.
    public var activePreset: InkPreset? { preset(for: tool) }

    private mutating func updateActivePreset(_ change: (inout InkPreset) -> Void) {
        switch tool {
        case .pen: change(&pen)
        case .pencil: change(&pencil)
        case .highlighter: change(&highlighter)
        case .tape: change(&tape)
        case .drawShape: change(&drawShape)
        case .lasso, .eraser: break
        }
    }

    // MARK: Tool switching

    /// Switches tools, remembering the last non-eraser tool for Auto-Deselect.
    public mutating func select(_ newTool: Tool) {
        guard newTool != tool else { return }
        if tool != .eraser { previousTool = tool }
        tool = newTool
        if newTool.isInking { lastWritingTool = newTool }
    }

    /// The `Writing` button: back to the Writing sub-tool used last.
    public mutating func selectWriting() {
        select(lastWritingTool.isInking ? lastWritingTool : .pen)
    }

    /// Called when an erase gesture ends. Returns true when the tool changed.
    @discardableResult
    public mutating func finishedErasing() -> Bool {
        guard tool == .eraser, eraserAutoDeselect, previousTool != .eraser else { return false }
        tool = previousTool
        return true
    }

    // MARK: Widths

    public mutating func selectWidth(_ index: Int) {
        guard (0..<Self.widthSlotCount).contains(index) else { return }
        if tool == .eraser { eraserSizeIndex = index; return }
        updateActivePreset { $0.widthIndex = index }
    }

    /// The thickness slider: replaces the selected width slot, clamped to the tool's range; the pencil's snaps to
    /// the nearest of `pencilSizes`.
    public mutating func setSelectedWidth(_ width: Double) {
        guard width.isFinite else { return }
        let range = Self.widthRange(for: tool)
        let w = tool == .pencil ? Self.nearestPencilSize(width) : min(max(width, range.lowerBound), range.upperBound)
        updateActivePreset { $0.widths[$0.widthIndex] = w }
    }

    /// The pencil's only sizes: 0.3, 0.9 and 1.5 mm, the
    /// default slots' widths (page points; `PencilGrain.slots` draws them at those millimetres).
    public static let pencilSizes: [Double] = [2.4, 4, 7]

    public static func nearestPencilSize(_ width: Double) -> Double {
        pencilSizes.min { abs($0 - width) < abs($1 - width) }!
    }

    // MARK: Colours

    public mutating func selectColor(_ index: Int) {
        updateActivePreset { p in
            guard p.colors.indices.contains(index) else { return }
            p.colorIndex = index
        }
    }

    /// Replaces the selected colour slot of the current tool and records it as recent.
    public mutating func setSelectedColor(_ color: RGBA) {
        guard color.isValid, tool.isInking else { return }
        updateActivePreset { $0.colors[$0.colorIndex] = color }
        recordRecent(color)
    }

    /// Add Slot: appends a colour slot (a copy of the current colour unless one is given) and
    /// selects it. Returns false at twelve slots or for tools without colours.
    @discardableResult
    public mutating func addColorSlot(_ color: RGBA? = nil) -> Bool {
        guard let preset = activePreset, preset.canAddColor else { return false }
        let new = color.flatMap { $0.isValid ? $0 : nil } ?? preset.color
        updateActivePreset { p in
            p.colors.append(new)
            p.colorIndex = p.colors.count - 1
        }
        return true
    }

    /// Removes a colour slot; the last one stays. The selection stays on the same colour when it
    /// can, otherwise moves to the slot before.
    @discardableResult
    public mutating func removeColorSlot(_ index: Int) -> Bool {
        guard let preset = activePreset, preset.colors.count > 1, preset.colors.indices.contains(index) else {
            return false
        }
        updateActivePreset { p in
            p.colors.remove(at: index)
            if p.colorIndex > index || p.colorIndex >= p.colors.count { p.colorIndex -= 1 }
            p.colorIndex = min(max(p.colorIndex, 0), p.colors.count - 1)
        }
        return true
    }

    /// Drag to reorder: moves a colour slot of the current tool to `destination` (an
    /// index in the list after the move). The selection stays on the same colour.
    @discardableResult
    public mutating func moveColorSlot(from source: Int, to destination: Int) -> Bool {
        guard let preset = activePreset, preset.colors.indices.contains(source) else { return false }
        let target = min(max(destination, 0), preset.colors.count - 1)
        guard target != source else { return false }
        updateActivePreset { p in
            let selected = p.colorIndex
            let color = p.colors.remove(at: source)
            p.colors.insert(color, at: target)
            if selected == source {
                p.colorIndex = target
            } else {
                var i = selected
                if source < i { i -= 1 }
                if target <= i { i += 1 }
                p.colorIndex = i
            }
        }
        return true
    }

    /// `Add to Presets`: false when it is already a preset or the list is full.
    @discardableResult
    public mutating func addPreset(_ color: RGBA) -> Bool {
        guard color.isValid, !presets.contains(color), userPresets.count < Self.userPresetLimit else { return false }
        userPresets.append(color)
        return true
    }

    /// The eraser filter's rows, in order.
    public static let eraserFilterTools: [Tool] = [.pen, .pencil, .highlighter, .tape]

    /// Whether the eraser removes marks made with `tool`.
    public func eraserErases(_ tool: Tool) -> Bool { !eraserIgnores.contains(tool) }

    /// True when any filter switch is off.
    public var eraserIsFiltered: Bool { !eraserIgnores.isEmpty }

    /// `Restore color sets to original`: every tool's colour slots back to the
    /// defaults and the added presets gone. Widths and the rest stay.
    public mutating func restoreColorSets() {
        pen.colors = Self.defaultPen.colors; pen.colorIndex = Self.defaultPen.colorIndex
        pencil.colors = Self.defaultPencil.colors; pencil.colorIndex = Self.defaultPencil.colorIndex
        highlighter.colors = Self.defaultHighlighter.colors; highlighter.colorIndex = Self.defaultHighlighter.colorIndex
        tape.colors = Self.defaultTape.colors; tape.colorIndex = Self.defaultTape.colorIndex
        drawShape.colors = Self.defaultDrawShape.colors; drawShape.colorIndex = Self.defaultDrawShape.colorIndex
        userPresets = []
    }

    /// Edit mode of the presets: removes an added preset; the built-in 21 stay.
    @discardableResult
    public mutating func removePreset(at index: Int) -> Bool {
        let i = index - ColorPalette.presets.count
        guard userPresets.indices.contains(i) else { return false }
        userPresets.remove(at: i)
        return true
    }

    /// Edit mode of the presets: moves an added preset (indices count the built-in 21 first).
    @discardableResult
    public mutating func movePreset(from source: Int, to destination: Int) -> Bool {
        let base = ColorPalette.presets.count
        let a = source - base
        guard userPresets.indices.contains(a) else { return false }
        let b = min(max(destination - base, 0), userPresets.count - 1)
        guard a != b else { return false }
        userPresets.insert(userPresets.remove(at: a), at: b)
        return true
    }

    /// The built-in presets followed by the ones added.
    public var presets: [RGBA] { ColorPalette.presets + userPresets }

    public mutating func recordRecent(_ color: RGBA) {
        guard color.isValid else { return }
        recentColors.removeAll { $0 == color }
        recentColors.insert(color, at: 0)
        if recentColors.count > Self.recentColorLimit { recentColors.removeLast(recentColors.count - Self.recentColorLimit) }
    }

    // MARK: Repair

    /// Repairs a decoded state so every index and slot list is usable, and migrates older versions.
    public func normalized() -> ToolState {
        var s = self
        var pen = pen
        // Untouched pen widths from before the stroke feel change move to the new defaults; the
        // untouched first slot moves to the new default slot. Custom widths are kept.
        if version < 3, pen.widths == Self.version2PenWidths {
            pen.widths = Self.defaultPen.widths
            if pen.widthIndex == 0 { pen.widthIndex = Self.defaultPen.widthIndex }
        }
        s.pen = pen.normalized(defaults: Self.defaultPen, range: Self.widthRange(for: .pen))
        s.pencil = pencil.normalized(defaults: Self.defaultPencil, range: Self.widthRange(for: .pencil))
        // Only the three pencil sizes: saved slots of any other width start again from the defaults.
        if !s.pencil.widths.allSatisfy(Self.pencilSizes.contains) { s.pencil.widths = Self.defaultPencil.widths }
        s.highlighter = highlighter.normalized(defaults: Self.defaultHighlighter,
                                               range: Self.widthRange(for: .highlighter))
        s.tape = tape.normalized(defaults: Self.defaultTape, range: Self.widthRange(for: .tape))
        s.drawShape = drawShape.normalized(defaults: Self.defaultDrawShape, range: Self.widthRange(for: .drawShape))
        s.eraserIgnores = eraserIgnores.filter(Self.eraserFilterTools.contains)
        var sizes = eraserSizes
        if version < 2, sizes == Self.version1EraserSizes { sizes = Self.defaultEraserSizes }
        if version < 4, sizes == Self.version3EraserSizes { sizes = Self.defaultEraserSizes }
        // A build from before these sizes clamps the new set to its own 80.4 pt maximum and saves it as version 3;
        // read back here, that clamped set is the new defaults too (a downgrade then upgrade).
        if version < 4, sizes == [25, 50, 80.4] { sizes = Self.defaultEraserSizes }
        sizes = Array(sizes.filter(\.isFinite).prefix(Self.widthSlotCount))
            .map { min(max($0, Self.eraserSizeRange.lowerBound), Self.eraserSizeRange.upperBound) }
        while sizes.count < Self.widthSlotCount { sizes.append(Self.defaultEraserSizes[sizes.count]) }
        s.eraserSizes = sizes
        s.eraserSizeIndex = min(max(eraserSizeIndex, 0), Self.widthSlotCount - 1)
        if s.previousTool == .eraser { s.previousTool = .pen }
        if !s.lastWritingTool.isInking { s.lastWritingTool = .pen }
        s.recentColors = Array(recentColors.filter(\.isValid).prefix(Self.recentColorLimit))
        s.userPresets = Array(userPresets.filter(\.isValid).prefix(Self.userPresetLimit))
        s.savedPenStyles = SavedPenStyle.normalized(savedPenStyles)
        // The brush's Tip Flatness now flattens its nib, and its default is Round. A brush feel
        // saved before (with the old shared 33%) goes Round once, so a saved brush keeps its round look.
        if version < 5, var brush = s.penFeel[PenType.brush.rawValue] {
            brush.tipFlatness = 0
            s.penFeel[PenType.brush.rawValue] = brush == PenFeel.defaults(for: .brush) ? nil : brush
        }
        s.version = Self.currentVersion
        return s
    }
}

/// Key-value storage the tool state is kept in. `UserDefaults` conforms as is; tests use an
/// in-memory store so they never write preference files to disk.
public protocol ToolStateStorage {
    func data(forKey defaultName: String) -> Data?
    func set(_ value: Any?, forKey defaultName: String)
}

extension UserDefaults: ToolStateStorage {}

/// Loads and saves `ToolState` as JSON in UserDefaults (or any `ToolStateStorage`).
public struct ToolStateStore: Sendable {
    public let key: String
    public init(key: String = "editorToolState") { self.key = key }

    public func load(from defaults: some ToolStateStorage = UserDefaults.standard) -> ToolState {
        guard let data = defaults.data(forKey: key),
              let state = try? JSONDecoder().decode(ToolState.self, from: data) else { return ToolState() }
        return state.normalized()
    }

    public func save(_ state: ToolState, to defaults: some ToolStateStorage = UserDefaults.standard) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: key)
    }
}
