import Foundation

/// A predicted side view of a coil: where the turns land, not exactly how the
/// wire settles. Soft zones and chaos are not included.
public struct CoilPreview: Equatable, Sendable {
    public struct Point: Equatable, Sendable, Identifiable {
        public let id: Int
        /// Distance from the bottom of the winding window, at the middle of the slice.
        public let positionMM: Double
        /// Wire build on each side of the bobbin core.
        public let buildMM: Double
    }

    public let points: [Point]

    public var maxBuildMM: Double { points.map(\.buildMM).max() ?? 0 }
    public var minBuildMM: Double { points.map(\.buildMM).min() ?? 0 }

    public static let maxTurns = 100_000

    /// Guide position (0...1) for each turn, reversing at both ends.
    public static func positions(shape: CoilShape, turns: Int, widthMM: Double, spaceMM: Double) -> [Double] {
        let step = spaceMM / widthMM
        guard turns > 0, step.isFinite, step > 0, step <= 1 else { return [] }
        let mean = shape.meanWeight
        var x = 0.0
        var direction = 1.0
        return (0..<min(turns, maxTurns)).map { _ in
            let here = x
            x += direction * step * shape.pitchScale(at: x, meanWeight: mean)
            while x > 1 || x < 0 {
                x = x > 1 ? 2 - x : -x
                direction = -direction
            }
            return here
        }
    }

    /// Stacks one turn of wire at each position. Also works for recorded patterns.
    public init(positions: [Double], widthMM: Double, wireMM: Double, slices: Int = 40) {
        guard !positions.isEmpty, widthMM > 0, wireMM > 0, slices > 0 else {
            points = []
            return
        }
        var counts = [Int](repeating: 0, count: slices)
        for x in positions {
            counts[min(max(Int(x * Double(slices)), 0), slices - 1)] += 1
        }
        let sliceMM = widthMM / Double(slices)
        // Square packing: each turn fills one wire diameter squared of cross-section.
        points = counts.enumerated().map {
            Point(id: $0.offset,
                  positionMM: (Double($0.offset) + 0.5) * sliceMM,
                  buildMM: Double($0.element) * wireMM * wireMM / sliceMM)
        }
    }

    public init(shape: CoilShape, turns: Int, widthMM: Double, spaceMM: Double, wireMM: Double) {
        self.init(positions: Self.positions(shape: shape, turns: turns, widthMM: widthMM, spaceMM: spaceMM),
                  widthMM: widthMM, wireMM: wireMM)
    }
}
