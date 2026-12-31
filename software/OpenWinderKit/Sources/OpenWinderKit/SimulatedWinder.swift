import Foundation

/// A stand-in for the winder that speaks the firmware's text protocol, for building and testing the app
/// without hardware.
///
/// It implements a small subset: `dir`, `rpm`, `turns`, `space`, `defcal`, `start`, `pause`, `resume`,
/// `stop`, `stat`, `help`, `recipes`, `recipe`, `saverecipe`, `delrecipe`. Saved recipes last only as long as
/// the simulator, and hold no chaos or tap settings. Reply wording and the STATUS line follow the firmware, but the behaviour is an
/// approximation: refine it from real transcripts recorded with `owterm monitor --log`. Commands outside
/// the subset get `ERR simulator: command not implemented`, which the real firmware never prints.
///
/// `Motion.instant` (the default) has no ramps or waiting, which suits tests. `Motion.realistic` adds the
/// spindle ramp, calibration, the move to the bottom and the periodic recalibration.
///
/// Time only advances when `tick(seconds:)` is called (or `startTicking` is running), so tests are
/// deterministic. Like the firmware, STATUS lines appear only while a wind is running.
public final class SimulatedWinderTransport: WinderTransport, @unchecked Sendable {
    /// How long things take. Ramp, traverse speed and recalibration interval are the firmware's
    /// defaults; the calibration time is an estimate.
    public struct Motion: Sendable, Equatable {
        public var rampRPMPerSecond: Double
        public var calibrationSeconds: Double
        /// Traverse speed on the way to the bottom before a wind.
        public var positioningMMPerSecond: Double
        /// Turns between automatic recalibrations; 0 turns them off.
        public var recalibrationTurns: Int

        public static let instant = Motion(rampRPMPerSecond: .infinity, calibrationSeconds: 0,
                                           positioningMMPerSecond: .infinity, recalibrationTurns: 0)
        public static let realistic = Motion(rampRPMPerSecond: 75, calibrationSeconds: 40,
                                             positioningMMPerSecond: 1.67, recalibrationTurns: 2000)
    }

    /// Winding window of the simulated bobbin, and where its bottom is in 12.5 um traverse steps.
    public static let windowMM = 10.0
    private static let bottomSteps = 214
    private static let stepMM = 0.0125
    private static let timeStep = 0.05

    public let incoming: AsyncStream<Data>

    private let motion: Motion
    private let addOn: (any SimulatorExtension)?
    private let continuation: AsyncStream<Data>.Continuation
    private let lock = NSLock()
    private var framer = LineFramer()
    private var model = Model()
    private var closed = false
    private var ticker: Task<Void, Never>?
    private var speedFactor = 1.0

    private struct Recipe {
        var name: String
        var cw: Bool
        var rpm: Int
        var turns: Int
        var spaceMicrons: Int
    }

    /// The firmware's built-in recipes: 42 AWG single build at 400 rpm.
    private static let builtinRecipes = [
        Recipe(name: "pbass", cw: true, rpm: 400, turns: 10_000, spaceMicrons: 71),
        Recipe(name: "pbass-rw", cw: false, rpm: 400, turns: 10_000, spaceMicrons: 71),
        Recipe(name: "jbass-neck", cw: true, rpm: 400, turns: 8_000, spaceMicrons: 71),
        Recipe(name: "jbass-bridge", cw: true, rpm: 400, turns: 8_500, spaceMicrons: 71),
    ]
    private static let recipeSlots = 8

    private enum Activity: Equatable {
        case none
        case calibrating(left: Double, returnTo: MachineState, isRecalibration: Bool)
        case movingToBottom
    }

    private enum Halt: Equatable { case pause, stop, recalibrate }

    private struct Model {
        var state = MachineState.idle
        var activity = Activity.none
        var halt: Halt?
        var cw = true
        var rpm = 500
        var rpmNow = 0.0
        var totalTurns = 10_000
        var spaceMicrons = 1000
        var haveDir = false, haveRPM = false, haveTurns = false, haveSpace = false
        var calibrated = false
        var turns = 0.0
        var nextRecalibration = 0
        /// Guide position above the bottom of the window.
        var positionMM = 0.0
        var upwards = true
        var chaosMicrons = 0.0
        var chaosTurnsLeft = 0.0
        var random: UInt64 = 0x9E3779B97F4A7C15
        var sinceStatus = 0.0
        var savedRecipes: [Recipe] = []

        var haveRequiredSettings: Bool { haveDir && haveRPM && haveTurns && haveSpace }
        var turnsDone: Int { min(totalTurns, Int(turns + 1e-6)) }
    }

    public init(banner: Bool = true, motion: Motion = .instant, addOn: (any SimulatorExtension)? = nil) {
        self.motion = motion
        self.addOn = addOn
        let (stream, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .unbounded)
        self.incoming = stream
        self.continuation = continuation
        if banner {
            emit("")
            emit("Open Winder Ready - simulated winder")
        }
    }

    public var state: MachineState { lock.withLock { model.state } }

    /// Simulated seconds per real second while `startTicking` is running, from 1 to 100.
    public var speed: Double {
        get { lock.withLock { speedFactor } }
        set { lock.withLock { speedFactor = newValue.isFinite ? min(max(newValue, 1), 100) : 1 } }
    }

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
            guard !closed, seconds.isFinite else { return }
            var left = seconds
            while left > 1e-9 {
                let dt = min(left, Self.timeStep)
                advance(dt)
                left -= dt
            }
        }
    }

    /// Advances by `interval` times `speed` every `interval` of real time, until `close()`.
    public func startTicking(every interval: Duration = .milliseconds(100)) {
        lock.withLock {
            guard ticker == nil, !closed else { return }
            let seconds = interval / .seconds(1)
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: interval)
                    guard let self else { return }
                    self.tick(seconds: seconds * self.speed)
                }
            }
        }
    }

    // MARK: - Motion (called with the lock held)

    private func advance(_ dt: Double) {
        switch model.activity {
        case .calibrating(let left, let returnTo, let isRecalibration):
            if left - dt > 1e-9 {
                model.activity = .calibrating(left: left - dt, returnTo: returnTo, isRecalibration: isRecalibration)
            } else {
                finishCalibration(returnTo: returnTo, isRecalibration: isRecalibration)
            }
        case .movingToBottom:
            model.positionMM -= min(model.positionMM, motion.positioningMMPerSecond * dt)
            if model.positionMM <= 1e-9 { beginWinding() }
        case .none:
            if model.state == .runningAuto { wind(dt) }
        }
    }

    private func wind(_ dt: Double) {
        // Start slowing early enough to land on the total or the recalibration turn.
        if model.halt == nil {
            let stoppingTurns = model.rpmNow * model.rpmNow / (120 * motion.rampRPMPerSecond)
            if motion.recalibrationTurns > 0, model.turns + stoppingTurns >= Double(model.nextRecalibration),
               model.nextRecalibration < model.totalTurns {
                model.halt = .recalibrate
            }
        }
        let stoppingTurns = model.rpmNow * model.rpmNow / (120 * motion.rampRPMPerSecond)
        let finishing = model.turns + stoppingTurns >= Double(model.totalTurns) - 0.5
        let target = model.halt != nil || (finishing && motion.rampRPMPerSecond.isFinite) ? 0 : Double(model.rpm)
        let change = motion.rampRPMPerSecond * dt
        let before = model.rpmNow
        model.rpmNow += min(max(target - model.rpmNow, -change), change)

        let average = motion.rampRPMPerSecond.isFinite ? (before + model.rpmNow) / 2 : model.rpmNow
        let turned = min(average / 60 * dt, Double(model.totalTurns) - model.turns)
        model.turns += turned
        traverse(turns: turned)

        if model.turnsDone >= model.totalTurns || (finishing && model.halt == nil && model.rpmNow == 0) {
            model.turns = Double(model.totalTurns)
            model.rpmNow = 0
            model.halt = nil
            model.state = .terminated
            emit("OK auto stopped")
            return
        }
        settle()
        guard model.state == .runningAuto else { return }

        model.sinceStatus += dt
        if model.sinceStatus >= 1 - 1e-9 {
            model.sinceStatus = 0
            emit(statusLine())
            let raw = 20 + model.turnsDone % 7
            emit("Min1s_raw:\(raw - 2) Max1s_raw:\(raw + 2) Avg3s_raw:\(raw)")
        }
    }

    /// Acts on a pause, stop or recalibration once the spindle has stopped.
    private func settle() {
        guard let halt = model.halt else { return }
        if !motion.rampRPMPerSecond.isFinite { model.rpmNow = 0 }
        guard model.rpmNow == 0 else { return }
        model.halt = nil
        switch halt {
        case .stop:
            model.state = .terminated
            emit("OK auto stopped")
        case .pause:
            model.state = .pausedAuto
            emit("OK paused")
        case .recalibrate:
            model.nextRecalibration += motion.recalibrationTurns
            emit("OK auto recal started")
            calibrate(returnTo: .runningAuto, isRecalibration: true)
        }
    }

    private func calibrate(returnTo: MachineState, isRecalibration: Bool) {
        model.state = .calFindLimits
        model.activity = .calibrating(left: motion.calibrationSeconds, returnTo: returnTo,
                                      isRecalibration: isRecalibration)
        if motion.calibrationSeconds <= 0 {
            finishCalibration(returnTo: returnTo, isRecalibration: isRecalibration)
        }
    }

    private func finishCalibration(returnTo: MachineState, isRecalibration: Bool) {
        model.activity = .none
        model.calibrated = true
        model.state = returnTo
        if isRecalibration {
            emit("OK auto recal complete, resumed")
        } else {
            model.positionMM = Self.windowMM / 2
            emit("OK profile calibration complete, state=\(returnTo.name)")
        }
    }

    private func beginWinding() {
        model.activity = .none
        model.state = .runningAuto
        model.upwards = true
        model.sinceStatus = 0
        emit("OK auto run started")
    }

    /// Geared to the spindle, with the firmware's default soft zone and chaos.
    private func traverse(turns: Double) {
        guard turns > 0 else { return }
        model.chaosTurnsLeft -= turns
        if model.chaosTurnsLeft <= 0 {
            model.random = model.random &* 6364136223846793005 &+ 1442695040888963407
            let unit = Double(model.random >> 11) / Double(1 << 53)
            model.chaosMicrons = (unit * 2 - 1) * 0.19 * Double(model.spaceMicrons)
            model.chaosTurnsLeft += 17
        }
        let fromEnd = min(model.positionMM, Self.windowMM - model.positionMM)
        let soft = 0.4 + 0.6 * min(max(fromEnd / 0.5, 0), 1)
        let extra = addOn?.pitchScale(at: model.positionMM / Self.windowMM) ?? 1
        let pitch = max(0, Double(model.spaceMicrons) + model.chaosMicrons) / 1000 * soft * extra
        var x = model.positionMM + (model.upwards ? 1 : -1) * min(pitch, 5) * turns
        while x > Self.windowMM || x < 0 {
            x = x > Self.windowMM ? 2 * Self.windowMM - x : -x
            model.upwards.toggle()
        }
        model.positionMM = x
    }

    // MARK: - Protocol (called with the lock held)

    private func emit(_ line: String) {
        continuation.yield(Data((line + "\n").utf8))
    }

    private func statusLine() -> String {
        let m = model
        let remaining = max(0, m.totalTurns - m.turnsDone)
        let steps = Self.bottomSteps + Int((m.positionMM / Self.stepMM).rounded())
        let top = Self.bottomSteps + Int(Self.windowMM / Self.stepMM)
        return "STATUS state=\(m.state.name) turns=\(m.turnsDone) remaining=\(remaining) total=\(m.totalTurns)"
            + " rpm_now=\(Int(m.rpmNow.rounded())) rpm_target=\(m.rpm) trav_steps=\(steps)"
            + " trav_mm=\(String(format: "%.3f", Double(steps) * Self.stepMM)) trav_dir=\(m.upwards ? "top" : "bottom")"
            + " act_top=\(top) act_bot=\(Self.bottomSteps) mid_active=0 mid_left=0"
            + " chaos_um=\(Int(m.chaosMicrons.rounded())) chaos_turns_left=\(max(0, Int(m.chaosTurnsLeft)))"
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
        case "defcal":
            if model.state.isMoving { return emit("ERR cannot start defcal while machine is moving/calibrating") }
            model.rpm = 500; model.spaceMicrons = 1000
            model.haveDir = true; model.haveTurns = true; model.haveRPM = true; model.haveSpace = true
            model.calibrated = false
            let returnTo: MachineState = model.state == .pausedAuto ? .pausedAuto : .ready
            emit("OK profile calibration started")
            calibrate(returnTo: returnTo, isRecalibration: false)
        case "start":
            guard model.haveRequiredSettings else { return emit("ERR missing required setup") }
            guard model.calibrated else { return emit("ERR calibration required") }
            guard [.ready, .idle, .terminated].contains(model.state) else {
                return emit("ERR cannot start in current state")
            }
            model.turns = 0; model.rpmNow = 0; model.halt = nil
            model.nextRecalibration = motion.recalibrationTurns
            if model.positionMM > 0 && motion.positioningMMPerSecond.isFinite {
                model.state = .ready
                model.activity = .movingToBottom
                emit("OK moving to bottom start position")
            } else {
                model.positionMM = 0
                emit("OK moving to bottom start position")
                beginWinding()
            }
        case "pause":
            guard model.state == .runningAuto else { return emit("ERR not in auto run") }
            model.halt = .pause
            emit("OK pause requested")
            settle()
        case "resume":
            guard model.state == .pausedAuto else { return emit("ERR not paused") }
            model.state = .runningAuto
            model.sinceStatus = 0
            emit("OK resumed")
        case "stop":
            if case .calibrating = model.activity {
                model.activity = .none
                model.state = .idle
                emit("OK calibration stopped")
            } else if model.state == .runningAuto {
                model.halt = .stop
                emit("OK auto stop requested")
                settle()
            } else {
                model.activity = .none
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
        case "recipes":
            listRecipes()
        case "recipe":
            loadRecipe(arg)
        case "saverecipe":
            saveRecipe(arg)
        case "delrecipe":
            deleteRecipe(arg)
        default:
            emit(addOn?.reply(to: words) ?? "ERR simulator: command not implemented")
        }
    }

    // MARK: - Recipes (called with the lock held)

    private func summary(_ r: Recipe) -> String {
        "space=\(String(format: "%.3f", Double(r.spaceMicrons) / 1000)) turns=\(r.turns) rpm=\(r.rpm) dir=\(r.cw ? "cw" : "ccw")"
    }

    private func listRecipes() {
        emit("=== RECIPES ===")
        emit("Built-in (rough starting points, adjust to your bobbin and target DCR):")
        for r in Self.builtinRecipes { emit("  \(r.name)  42 AWG pe \(summary(r))") }
        emit("Saved (\(Self.recipeSlots) slots):")
        for r in model.savedRecipes { emit("  \(r.name)  \(summary(r))") }
        if model.savedRecipes.isEmpty { emit("  none yet: set up a job, then saverecipe <name>") }
    }

    private var recipeChangeAllowed: Bool {
        !model.state.isMoving && model.state != .pausedAuto && model.state != .tapPause
    }

    private func loadRecipe(_ name: String) {
        guard recipeChangeAllowed else {
            return emit("ERR recipe refused while moving or with a wind paused (stop the wind first)")
        }
        let builtin = Self.builtinRecipes.first { $0.name == name }
        guard let r = builtin ?? model.savedRecipes.first(where: { $0.name == name }) else {
            return emit("ERR no recipe by that name (recipes lists them)")
        }
        model.cw = r.cw; model.rpm = r.rpm; model.totalTurns = r.turns; model.spaceMicrons = r.spaceMicrons
        model.haveDir = true; model.haveRPM = true; model.haveTurns = true; model.haveSpace = true
        emit("OK recipe \(r.name) (\(builtin == nil ? "saved" : "built-in"))")
        emit("  dir=\(r.cw ? "cw" : "ccw") rpm=\(r.rpm) turns=\(r.turns) space=\(String(format: "%.3f", Double(r.spaceMicrons) / 1000))")
    }

    private func saveRecipe(_ name: String) {
        guard recipeChangeAllowed else {
            return emit("ERR saverecipe refused while moving or with a wind paused (stop the wind first)")
        }
        guard RecipeSummary.isValidName(name) else {
            return emit("ERR use: saverecipe <name>   (1-15 chars: a-z 0-9 - _)")
        }
        if Self.builtinRecipes.contains(where: { $0.name == name }) {
            return emit("ERR that name is a built-in recipe; pick another (e.g. add your initials)")
        }
        let r = Recipe(name: name, cw: model.cw, rpm: model.rpm, turns: model.totalTurns,
                       spaceMicrons: model.spaceMicrons)
        if let i = model.savedRecipes.firstIndex(where: { $0.name == name }) {
            model.savedRecipes[i] = r
            emit("OK recipe \(name) updated")
        } else if model.savedRecipes.count < Self.recipeSlots {
            model.savedRecipes.append(r)
            emit("OK recipe \(name) saved")
        } else {
            emit("ERR all recipe slots are in use; delrecipe one first")
        }
    }

    private func deleteRecipe(_ name: String) {
        if model.state.isMoving { return emit("ERR stop all motion before delrecipe") }
        if Self.builtinRecipes.contains(where: { $0.name == name }) {
            return emit("ERR built-in recipes cannot be deleted")
        }
        guard let i = model.savedRecipes.firstIndex(where: { $0.name == name }) else {
            return emit("ERR no saved recipe by that name")
        }
        model.savedRecipes.remove(at: i)
        emit("OK recipe \(name) deleted")
    }
}
