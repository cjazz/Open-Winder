import Foundation

/// A stand-in for the winder that speaks the firmware's text protocol, for building and testing the app
/// without hardware.
///
/// It implements a small subset: `dir`, `rpm`, `turns`, `space`, `shape`, `defcal`, `start`, `pause`, `resume`,
/// `stop`, `stat`, `help`. Reply wording and the STATUS line follow the firmware, but the behaviour is an
/// approximation: refine it from real transcripts recorded with `owterm monitor --log`. Commands outside
/// the subset get `ERR simulator: command not implemented`, which the real firmware never prints.
///
/// Time only advances when `tick(seconds:)` is called (or `startTicking` is running), so tests are
/// deterministic. Like the firmware, STATUS lines appear only while a wind is running.
public final class SimulatedWinderTransport: WinderTransport, @unchecked Sendable {
    public let incoming: AsyncStream<Data>

    private let continuation: AsyncStream<Data>.Continuation
    private let lock = NSLock()
    private var framer = LineFramer()
    private var model = Model()
    private var closed = false
    private var ticker: Task<Void, Never>?

    private struct Model {
        var state = MachineState.idle
        var cw = true
        var rpm = 500
        var totalTurns = 10_000
        var spaceMicrons = 1000
        var haveDir = false, haveRPM = false, haveTurns = false, haveSpace = false
        var calibrated = false
        var turnsDone = 0
        var fractionalTurns = 0.0
        var travelPosition = 0

        var haveRequiredSettings: Bool { haveDir && haveRPM && haveTurns && haveSpace }
    }

    public init(banner: Bool = true) {
        let (stream, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .unbounded)
        self.incoming = stream
        self.continuation = continuation
        if banner {
            emit("")
            emit("Open Winder Ready - simulated winder")
        }
    }

    public var state: MachineState { lock.withLock { model.state } }

    public func send(_ data: Data) async throws {
        try lock.withLock {
            if closed { throw WinderTransportError.closed }
            for line in framer.push(data) { handle(line) }
        }
    }

    public func close() async {
        let task: Task<Void, Never>? = lock.withLock {
            if closed { return nil }
            closed = true
            defer { ticker = nil }
            return ticker
        }
        task?.cancel()
        continuation.finish()
    }

    /// Advances the simulation by `seconds` and prints the lines the firmware would print in that time.
    public func tick(seconds: Double = 1) {
        lock.withLock {
            guard !closed, model.state == .runningAuto else { return }
            let turnsPerSecond = Double(model.rpm) / 60
            model.fractionalTurns += turnsPerSecond * seconds
            let whole = Int(model.fractionalTurns)
            model.fractionalTurns -= Double(whole)
            model.turnsDone = min(model.totalTurns, model.turnsDone + whole)
            model.travelPosition = (model.turnsDone * model.spaceMicrons / 12) % 4000   // sawtooth, in 12.5 um steps (approx.)
            if model.turnsDone >= model.totalTurns {
                model.state = .terminated
                emit("OK auto stopped")
                return
            }
            emit(statusLine())
            let raw = 20 + model.turnsDone % 7
            emit("Min1s_raw:\(raw - 2) Max1s_raw:\(raw + 2) Avg3s_raw:\(raw)")
        }
    }

    /// Calls `tick` every `interval` of real time until `close()`.
    public func startTicking(every interval: Duration = .seconds(1)) {
        lock.withLock {
            guard ticker == nil, !closed else { return }
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: interval)
                    self?.tick(seconds: 1)
                }
            }
        }
    }

    // MARK: - Protocol (called with the lock held)

    private func emit(_ line: String) {
        continuation.yield(Data((line + "\n").utf8))
    }

    private func statusLine() -> String {
        let m = model
        let remaining = max(0, m.totalTurns - m.turnsDone)
        return "STATUS state=\(m.state.name) turns=\(m.turnsDone) remaining=\(remaining) total=\(m.totalTurns)"
            + " rpm_now=\(m.rpm) rpm_target=\(m.rpm) trav_steps=\(m.travelPosition)"
            + " trav_mm=\(String(format: "%.3f", Double(m.travelPosition) * 0.0125)) trav_dir=top"
            + " act_top=4000 act_bot=100 mid_active=0 mid_left=0 chaos_um=0 chaos_turns_left=0"
            + " permit=1 snag=1 top_lim=0 bottom_lim=0 tension_raw=\(20 + m.turnsDone % 7)"
            + " tension_base_g=0 tension_thresh_g=0 tension_low_turns=0"
    }

    private func handle(_ rawLine: String) {
        let words = rawLine.trimmingCharacters(in: .whitespaces).lowercased()
            .split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let command = words.first else { return }
        let arg = words.dropFirst().first ?? ""

        switch command {
        case "dir":
            guard arg == "cw" || arg == "ccw" else { return emit("ERR use: dir <cw|ccw>") }
            model.cw = arg == "cw"; model.haveDir = true
            emit("OK dir=\(arg)")
        case "rpm":
            guard let v = Int(arg), (1...1500).contains(v) else { return emit("ERR rpm out of range") }
            model.rpm = v; model.haveRPM = true
            emit("OK rpm=\(v)")
        case "turns":
            guard let v = Int(arg), v > 0 else { return emit("ERR turns invalid") }
            model.totalTurns = v; model.haveTurns = true
            emit("OK turns=\(v)")
        case "space":
            guard let mm = Double(arg), mm >= 0 else { return emit("ERR space invalid") }
            model.spaceMicrons = Int((mm * 1000).rounded()); model.haveSpace = true
            emit("OK space=\(String(format: "%.3f", mm))")
        case "shape":
            let numbers = words.dropFirst(2).map { Int($0) }
            let valid = arg == "flat" && numbers.isEmpty
                || ["hump", "ends"].contains(arg) && (1...2).contains(numbers.count)
                && numbers[0].map { (0...200).contains($0) } == true
                && (numbers.count == 1 || numbers[1].map { (20...80).contains($0) } == true)
            guard valid else { return emit("ERR use: shape flat | shape <hump|ends> <0-200> [peak 20-80]") }
            emit(arg == "flat" ? "OK shape=flat"
                 : "OK shape=\(arg) amount=\(words[2]) peak=\(words.count > 3 ? words[3] : "50")")
        case "defcal":
            if model.state.isMoving { return emit("ERR cannot start defcal while machine is moving/calibrating") }
            model.rpm = 500; model.spaceMicrons = 1000
            model.haveDir = true; model.haveTurns = true; model.haveRPM = true; model.haveSpace = true
            model.calibrated = true; model.state = .ready
            emit("OK profile calibration started")
            emit("OK profile calibration complete, state=READY")
        case "start":
            guard model.haveRequiredSettings else { return emit("ERR missing required setup") }
            guard model.calibrated, [.ready, .idle, .terminated].contains(model.state) else {
                return emit("ERR calibration required")
            }
            model.turnsDone = 0; model.fractionalTurns = 0; model.state = .runningAuto
            emit("OK moving to bottom start position")
            emit("OK auto run started")
        case "pause":
            guard model.state == .runningAuto else { return emit("ERR not running") }
            model.state = .pausedAuto
            emit("OK pause requested")
            emit("OK paused")
        case "resume":
            guard model.state == .pausedAuto else { return emit("ERR not paused") }
            model.state = .runningAuto
            emit("OK resumed")
        case "stop":
            if model.state == .runningAuto {
                model.state = .terminated
                emit("OK auto stop requested")
                emit("OK auto stopped")
            } else {
                if model.state == .pausedAuto { model.state = .terminated }
                emit("OK stopped")
            }
        case "stat":
            emit("")
            emit("=== STATUS ===")
            emit("STATE: \(model.state.name)")
            emit("TURNS: \(model.turnsDone) / \(model.totalTurns)")
            emit("RPM_TARGET: \(model.rpm)")
        case "help", "?":
            emit("OPEN WINDER COMMANDS")
            emit("  start / pause / resume / stop")
            emit("  dir / rpm / turns / space")
        default:
            emit("ERR simulator: command not implemented")
        }
    }
}
