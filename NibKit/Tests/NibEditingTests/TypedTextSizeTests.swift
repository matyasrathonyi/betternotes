import Testing
import NibEditing

@Suite struct TypedTextSizeTests {
    @Test func defaultIsTodaysSize() {
        #expect(TypedTextSize.level(stored: 0) == 0)
        #expect(TypedTextSize.factor(0) == 1)
        #expect(TypedTextSize.scale(baseRatio: 1, level: 0) == 1)
        #expect(TypedTextSize.percent(0) == 100)
    }

    @Test func markdownKeepsTheMacZoomKey() {
        #expect(TypedTextSize.defaultsKey(.markdown) == "NibMarkdownZoomLevel")
        let keys = TypedTextSize.Kind.allCases.map(TypedTextSize.defaultsKey)
        #expect(Set(keys).count == keys.count)
    }

    @Test func storedLevelsSnapToHalfStepsInsideTheRange() {
        #expect(TypedTextSize.level(stored: 0.74) == 0.5)
        #expect(TypedTextSize.level(stored: 0.76) == 1)
        #expect(TypedTextSize.level(stored: 99) == 3)
        #expect(TypedTextSize.level(stored: -99) == -2.5)
        #expect(TypedTextSize.level(stored: .nan) == 0)
        #expect(TypedTextSize.level(stored: .infinity) == 0)
    }

    @Test func factorsMatchTheMacZoom() {
        // The ends: 0.634 and 1.728.
        #expect(abs(TypedTextSize.factor(-2.5) - 0.634) < 0.001)
        #expect(abs(TypedTextSize.factor(3) - 1.728) < 0.001)
        #expect(abs(TypedTextSize.factor(1) - 1.2) < 1e-12)
        #expect(TypedTextSize.percent(1) == 120)
        #expect(TypedTextSize.percent(-1) == 83)
    }

    @Test func stepsGrowAndStopAtTheEnds() {
        var level = 0.0
        var seen = [level]
        while let next = TypedTextSize.level(after: .bigger, from: level) {
            #expect(next == level + 0.5)
            level = next
            seen.append(level)
        }
        #expect(level == 3)
        #expect(!TypedTextSize.canChange(.bigger, from: 3))
        while let next = TypedTextSize.level(after: .smaller, from: level) { level = next }
        #expect(level == -2.5)
        #expect(!TypedTextSize.canChange(.smaller, from: -2.5))
        #expect(TypedTextSize.level(after: .actualSize, from: -2.5) == 0)
        #expect(TypedTextSize.level(after: .actualSize, from: 0) == nil)
        #expect(TypedTextSize.levels.count == 12)
        #expect(TypedTextSize.levels.first == -2.5 && TypedTextSize.levels.last == 3)
        let factors = TypedTextSize.levels.map(TypedTextSize.factor)
        #expect(factors == factors.sorted())
    }

    @Test func dynamicTypeIsTheBase() {
        // UIKit's body sizes: xSmall 14, Large (default) 17, xxxLarge 23, AX5 53.
        #expect(TypedTextSize.baseRatio(dynamicTypeBody: 17) == 1)
        #expect(abs(TypedTextSize.baseRatio(dynamicTypeBody: 23) - 23.0 / 17) < 1e-12)
        #expect(TypedTextSize.baseRatio(dynamicTypeBody: 0) == 1)
        #expect(TypedTextSize.baseRatio(dynamicTypeBody: .nan) == 1)
        // Effective body = 17 pt times the scale: AX5 at the default level is Dynamic Type's own 53 pt.
        let ax5 = TypedTextSize.scale(baseRatio: TypedTextSize.baseRatio(dynamicTypeBody: 53), level: 0)
        #expect(abs(17 * ax5 - 53) < 1e-9)
        // The level multiplies on top: Large at +1 is 17 * 1.2.
        #expect(abs(17 * TypedTextSize.scale(baseRatio: 1, level: 1) - 20.4) < 1e-9)
        #expect(TypedTextSize.scale(baseRatio: -3, level: 0) == 1)
    }
}

@Suite struct TypedTextFontTests {
    let families = ["Georgia", "Menlo"]

    @Test func storedValuesRoundTrip() {
        let all = TypedTextFont.all(families: families)
        for f in all { #expect(TypedTextFont(stored: f.stored, families: families) == f) }
        #expect(TypedTextFont(stored: nil, families: families) == .system)
        #expect(TypedTextFont(stored: "Comic Sans MS", families: families) == .system)
        #expect(Array(all.prefix(3)) == [.system, .serif, .mono])
        #expect(all.count == 5)
        #expect(Set(all.map(\.title)).count == all.count)
    }
}
