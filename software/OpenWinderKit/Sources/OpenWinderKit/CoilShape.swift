import Foundation

/// How wire is shared out across the winding width.
///
/// Positions run from 0 (bottom) to 1 (top). A shape changes only the traverse
/// pitch, slower where the coil should be thicker. A full pass takes the same
/// number of turns as a flat one, so there are no extra reversals.
public struct CoilShape: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case flat, hump, heavyEnds
    }

    public var kind: Kind
    /// How much more wire the thickest part gets than the thinnest, in percent.
    public var amountPercent: Double {
        didSet { amountPercent = Self.clamp(amountPercent, Self.amountRange) }
    }
    /// Where the hump peaks (or, for heavy ends, where the coil is thinnest).
    public var peak: Double {
        didSet { peak = Self.clamp(peak, Self.peakRange) }
    }

    public static let amountRange = 0.0...200.0
    public static let peakRange = 0.2...0.8

    public init(kind: Kind = .flat, amountPercent: Double = 30, peak: Double = 0.5) {
        self.kind = kind
        self.amountPercent = Self.clamp(amountPercent, Self.amountRange)
        self.peak = Self.clamp(peak, Self.peakRange)
    }

    private static func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : range.lowerBound
    }

    /// Relative amount of wire wanted at a position; 1 is the thinnest part.
    public func weight(at x: Double) -> Double {
        guard kind != .flat else { return 1 }
        let x = min(max(x, 0), 1)
        // Stretch each side of the peak so the bump is 0 at both ends and 1 at the peak.
        let u = x < peak ? x / (2 * peak) : 0.5 + (x - peak) / (2 * (1 - peak))
        let bump = pow(sin(.pi * u), 2)
        return 1 + amountPercent / 100 * (kind == .hump ? bump : 1 - bump)
    }

    /// Average of `weight` over the width. The bump averages 0.5 wherever the peak is.
    public var meanWeight: Double {
        kind == .flat ? 1 : 1 + amountPercent / 200
    }

    /// The firmware command that selects this shape, with whole percentages.
    public var command: String {
        guard kind != .flat else { return "shape flat" }
        let name = kind == .hump ? "hump" : "ends"
        return "shape \(name) \(Int(amountPercent.rounded())) \(Int((peak * 100).rounded()))"
    }

    /// Multiplier for the base traverse pitch at each position. `shapePitchScale`
    /// in the firmware is the same function: change them together.
    public func pitchScale(at x: Double, meanWeight: Double) -> Double {
        meanWeight / weight(at: x)
    }
}
