import Foundation

/// A recorded traverse movement: the guide position (0 = bottom, 1 = top) at each turn.
///
/// Positions are stored against turns, not time, so a pattern plays the same at any rpm.
public struct TraversePattern: Equatable, Sendable, Codable {
    public static let version = 1

    public private(set) var positions: [Double]

    public enum LoadError: Error, Equatable {
        case unsupportedVersion(Int)
        case invalid
    }

    public init(positions: [Double] = []) {
        self.positions = positions
    }

    private enum Keys: String, CodingKey { case version, positions }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        let version = try values.decode(Int.self, forKey: .version)
        guard version == Self.version else { throw LoadError.unsupportedVersion(version) }
        positions = try values.decode([Double].self, forKey: .positions)
        guard (2...CoilPreview.maxTurns).contains(positions.count),
              positions.allSatisfy({ (0...1).contains($0) }) else { throw LoadError.invalid }
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: Keys.self)
        try values.encode(Self.version, forKey: .version)
        try values.encode(positions, forKey: .positions)
    }

    /// The pattern stretched over a whole job. It plays forwards, then backwards,
    /// and so on, so that repeating it never makes the guide jump.
    public func positions(forTurns turns: Int) -> [Double] {
        guard turns > 0, !positions.isEmpty else { return [] }
        let count = min(turns, CoilPreview.maxTurns)
        guard positions.count > 1 else { return Array(repeating: positions[0], count: count) }
        let period = 2 * (positions.count - 1)
        return (0..<count).map {
            let i = $0 % period
            return positions[i < positions.count ? i : period - i]
        }
    }

    /// Where the guide turned around. Wobbles smaller than `tolerance` are ignored.
    public func turnarounds(tolerance: Double = 0.02) -> (top: [Double], bottom: [Double]) {
        var top: [Double] = [], bottom: [Double] = []
        guard var low = positions.first else { return (top, bottom) }
        var high = low
        var rising: Bool?
        for x in positions {
            switch rising {
            case nil:
                low = min(low, x)
                high = max(high, x)
                if x - low > tolerance { rising = true; high = x }
                else if high - x > tolerance { rising = false; low = x }
            case true?:
                if x > high { high = x }
                else if high - x > tolerance { top.append(high); rising = false; low = x }
            case false?:
                if x < low { low = x }
                else if x - low > tolerance { bottom.append(low); rising = true; high = x }
            }
        }
        return (top, bottom)
    }

    /// Largest movement in one turn, as a fraction of the winding width.
    public var fastestStep: Double {
        zip(positions, positions.dropFirst()).map { abs($1 - $0) }.max() ?? 0
    }
}

/// Turns finger positions into a `TraversePattern`. The recorded guide follows the
/// finger no faster than the given limit, so it never jumps when the finger does.
public struct PatternRecorder: Equatable, Sendable {
    public private(set) var pattern = TraversePattern()
    /// Where the guide is now.
    public private(set) var guide = 0.0
    private var positions: [Double] = []
    private var partTurn = 0.0

    public init() {}

    public var turns: Int { max(positions.count - 1, 0) }

    /// - Parameters:
    ///   - turns: spindle turns since the last call.
    ///   - target: finger position, 0...1.
    ///   - maxStep: fastest movement per turn, as a fraction of the width.
    public mutating func advance(turns: Double, toward target: Double, maxStep: Double) {
        guard turns.isFinite, turns > 0, target.isFinite, maxStep > 0 else { return }
        let target = min(max(target, 0), 1)
        if positions.isEmpty {
            guide = target
            positions = [guide]
        }
        var left = turns
        while left > 1e-9, positions.count < CoilPreview.maxTurns {
            let part = min(left, 1 - partTurn)
            let reach = maxStep * part
            guide += min(max(target - guide, -reach), reach)
            partTurn += part
            left -= part
            if partTurn >= 1 - 1e-9 {
                positions.append(guide)
                partTurn = 0
            }
        }
        pattern = TraversePattern(positions: positions)
    }
}
