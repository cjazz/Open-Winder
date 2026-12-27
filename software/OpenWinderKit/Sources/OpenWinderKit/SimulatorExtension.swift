/// Extra behaviour for `SimulatedWinderTransport`, for features that live outside this package.
///
/// The simulator calls these while holding its lock: return quickly and do not call the simulator back.
public protocol SimulatorExtension: Sendable {
    /// The reply to a command, or nil if it is not this extension's. `words` are lower case.
    func reply(to words: [String]) -> String?
    /// Traverse pitch multiplier at a position, 0 = bottom, 1 = top. Return 1 to leave it alone.
    func pitchScale(at position: Double) -> Double
}
