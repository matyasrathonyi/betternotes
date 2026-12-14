import CoreGraphics
import Foundation
import Testing
import NibStroke

/// The graphite pencil's paper.
@Suite struct GraphitePaperTests {
    let paper = GraphitePaper.shared

    /// Deterministic from its seed: the content hash is pinned (a generator change must update it on purpose).
    @Test func paperIsDeterministic() {
        print(String(format: "[graphite paper] built in %.2f s, %.2f MB, hash 0x%016llX", paper.buildSeconds,
                     Double(paper.memoryBytes) / 1_048_576, paper.contentHash))
        #expect(paper.height.count == 1024 * 1024)
        #expect(paper.knots.count == 10 && paper.knots[0].count == 16 * 512 * 512 && paper.knots[9].count == 16)
        #expect(paper.contentHash == Self.pinnedHash)
    }

    static let pinnedHash: UInt64 = 0xE8C3D10EF3E67ECF   // ramp 0.35 (earlier code: 0xD5A10855C6FAD822)

    /// Uniform histogram (rank-equalised) and seamless tile: the step across the wrap equals the step inside.
    @Test func paperIsUniformAndSeamless() {
        var hist = [Int](repeating: 0, count: 10)
        for v in paper.height { hist[min(Int(v) * 10 / 256, 9)] += 1 }
        let share = hist.map { Double($0) / Double(paper.height.count) }
        print("[graphite paper] deciles " + share.map { String(format: "%.4f", $0) }.joined(separator: " "))
        for s in share { #expect(abs(s - 0.1) < 0.006) }
        let n = GraphitePaper.size
        var seamX = 0.0, innerX = 0.0, seamY = 0.0, innerY = 0.0
        for j in 0..<n {
            seamX += abs(Double(paper.height[j * n]) - Double(paper.height[j * n + n - 1]))
            seamY += abs(Double(paper.height[j]) - Double(paper.height[(n - 1) * n + j]))
            for i in 1..<n {
                innerX += abs(Double(paper.height[j * n + i]) - Double(paper.height[j * n + i - 1]))
                innerY += abs(Double(paper.height[i * n + j]) - Double(paper.height[(i - 1) * n + j]))
            }
        }
        seamX /= Double(n); seamY /= Double(n); innerX /= Double(n * (n - 1)); innerY /= Double(n * (n - 1))
        print(String(format: "[graphite paper] seam step x %.2f (inner %.2f), y %.2f (inner %.2f)", seamX, innerX, seamY, innerY))
        #expect(seamX / innerX > 0.8 && seamX / innerX < 1.25)
        #expect(seamY / innerY > 0.8 && seamY / innerY < 1.25)
        // Fibres run along x (machine direction): neighbours along x are more alike than along y.
        #expect(innerX < innerY)
    }

    /// Zoom gate (README 4.3): the mean coverage of a 16 x 16 pt area at depths 0.2 to 1.05 stays within 2
    /// darkness levels from 0.5x to 8x zoom at three scroll phases (prototype: 0.03 to 0.15 over a whole tile).
    @Test func coverageIsStableAcrossZoom() {
        var worst = 0.0
        var table: [String] = []
        for L in [0.2, 0.5, 0.8, 1.05] {
            var vals: [Double] = []
            for z in [0.5, 0.75, 1, 1.5, 2, 3, 4, 6, 8] {
                let ppp = 2 * z
                let m = Int((16 * ppp).rounded())
                for ph in [(0.0, 0.0), (0.5, 0.5), (0.37, 0.81)] {
                    var s = 0.0
                    let lod = log2(GraphitePaper.texelsPerPoint / ppp)
                    for j in 0..<m {
                        let y = 8 + (Double(j) + 0.5 + ph.1) / ppp
                        for i in 0..<m { s += paper.coverage(L, x: 3 + (Double(i) + 0.5 + ph.0) / ppp, y: y, lod: lod) }
                    }
                    vals.append(s / Double(m * m))
                }
            }
            let spread = ((vals.max() ?? 0) - (vals.min() ?? 0)) * GraphiteLookRender.levels
            worst = max(worst, spread)
            table.append(String(format: "L %.2f: mean %.3f spread %.2f levels", L, vals[0], spread))
        }
        print("[graphite paper] zoom 0.5 to 8: " + table.joined(separator: "; "))
        #expect(worst < 2)
    }

    /// Coverage is the paper's share above L: about L - ramp / 2 at the finest scale (uniform histogram), 0 at L 0,
    /// 1 past 1 + ramp, and monotone in L.
    @Test func coverageFollowsDepth() {
        for lod in [-0.5, 0, 0.5, 1, 2.5] {
            var prev = -1.0
            for L in stride(from: 0.0, through: 1.4, by: 0.1) {
                var s = 0.0
                for j in 0..<40 { for i in 0..<40 { s += paper.coverage(L, x: 5 + Double(i) * 0.37, y: 9 + Double(j) * 0.41, lod: lod) } }
                s /= 1600
                #expect(s >= prev - 0.02)
                prev = s
                if L == 0 { #expect(s < 0.01) }
                if L >= 1 + GraphitePaper.ramp - 1e-9 { #expect(s > 0.99) }
                if L == 0.5 { #expect(abs(s - (0.5 - GraphitePaper.ramp / 2)) < 0.06) }  // E[T(0.5 - h)] = 0.5 - ramp / 2
            }
        }
    }
}
