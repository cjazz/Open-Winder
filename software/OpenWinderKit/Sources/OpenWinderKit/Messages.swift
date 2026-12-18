import Foundation

/// The firmware's machine states (`stateName()` in the sketch). Unrecognised names are kept, not lost,
/// so a newer firmware with an extra state still decodes.
public enum MachineState: Equatable, Sendable {
    case idle, calFindLimits, calJog, ready
    case runningAuto, runningSpin
    case pausedAuto, tapPause
    case faultFailsafe, faultSnag, faultTension
    case terminated
    case unknown(String)

    public init(name: String) {
        switch name {
        case "IDLE": self = .idle
        case "CAL_FIND_LIMITS": self = .calFindLimits
        case "CAL_JOG": self = .calJog
        case "READY": self = .ready
        case "RUNNING_AUTO": self = .runningAuto
        case "RUNNING_SPIN": self = .runningSpin
        case "PAUSED_AUTO": self = .pausedAuto
        case "TAP_PAUSE": self = .tapPause
        case "FAULT_FAILSAFE": self = .faultFailsafe
        case "FAULT_SNAG": self = .faultSnag
        case "FAULT_TENSION": self = .faultTension
        case "TERMINATED": self = .terminated
        default: self = .unknown(name)
        }
    }

    public var name: String {
        switch self {
        case .idle: "IDLE"
        case .calFindLimits: "CAL_FIND_LIMITS"
        case .calJog: "CAL_JOG"
        case .ready: "READY"
        case .runningAuto: "RUNNING_AUTO"
        case .runningSpin: "RUNNING_SPIN"
        case .pausedAuto: "PAUSED_AUTO"
        case .tapPause: "TAP_PAUSE"
        case .faultFailsafe: "FAULT_FAILSAFE"
        case .faultSnag: "FAULT_SNAG"
        case .faultTension: "FAULT_TENSION"
        case .terminated: "TERMINATED"
        case .unknown(let s): s
        }
    }

    public var isFault: Bool {
        switch self {
        case .faultFailsafe, .faultSnag, .faultTension: true
        default: false
        }
    }

    /// A wind (or spin, or calibration move) is actively in progress.
    public var isMoving: Bool {
        switch self {
        case .calFindLimits, .calJog, .runningAuto, .runningSpin: true
        default: false
        }
    }
}

/// One `STATUS …` line, printed once a second during a wind.
///
/// `state` and `turns` are required; every other field defaults to 0/false if an older or newer
/// firmware omits it. The untouched key/value pairs are in `fields`.
public struct WinderStatus: Equatable, Sendable {
    public var state: MachineState
    public var turns: Int
    public var remaining: Int
    public var total: Int
    public var rpmNow: Int
    public var rpmTarget: Int
    public var travSteps: Int
    public var travMm: Double
    public var travDirection: String
    public var activeTop: Int
    public var activeBottom: Int
    public var midActive: Bool
    public var midTurnsLeft: Int
    public var chaosMicrons: Int
    public var chaosTurnsLeft: Int
    public var permitOK: Bool
    public var snagOK: Bool
    public var topLimit: Bool
    public var bottomLimit: Bool
    /// Tension in grams once `zero` + `tare` are done, otherwise raw counts (see `tensionIsCalibrated`).
    public var tension: Int
    public var tensionIsCalibrated: Bool
    public var tensionBaseline: Int
    public var tensionThreshold: Int
    public var tensionLowTurns: Int
    public var fields: [String: String]

    public init?(fields: [String: String]) {
        guard let stateName = fields["state"], let turns = fields["turns"].flatMap({ Int($0) }) else { return nil }
        func int(_ k: String) -> Int { fields[k].flatMap { Int($0) } ?? 0 }
        func flag(_ k: String) -> Bool { fields[k] == "1" }

        self.state = MachineState(name: stateName)
        self.turns = turns
        self.remaining = int("remaining")
        self.total = int("total")
        self.rpmNow = int("rpm_now")
        self.rpmTarget = int("rpm_target")
        self.travSteps = int("trav_steps")
        self.travMm = fields["trav_mm"].flatMap { Double($0) } ?? 0
        self.travDirection = fields["trav_dir"] ?? ""
        self.activeTop = int("act_top")
        self.activeBottom = int("act_bot")
        self.midActive = flag("mid_active")
        self.midTurnsLeft = int("mid_left")
        self.chaosMicrons = int("chaos_um")
        self.chaosTurnsLeft = int("chaos_turns_left")
        self.permitOK = fields["permit"] != "0"
        self.snagOK = fields["snag"] != "0"
        self.topLimit = flag("top_lim")
        self.bottomLimit = flag("bottom_lim")
        if let g = fields["tension_g"] {
            self.tension = Int(g) ?? 0
            self.tensionIsCalibrated = true
        } else {
            self.tension = int("tension_raw")
            self.tensionIsCalibrated = false
        }
        self.tensionBaseline = int("tension_base_g")
        self.tensionThreshold = int("tension_thresh_g")
        self.tensionLowTurns = int("tension_low_turns")
        self.fields = fields
    }

    /// Fraction of the coil done, 0…1 (0 if the total is unknown).
    public var progress: Double { total > 0 ? min(1, Double(turns) / Double(total)) : 0 }
}

/// The once-a-second tension plot line: `Min1s_g:… Max1s_g:… Avg3s_g:…` (or `_raw` before calibration).
public struct TensionPlotSample: Equatable, Sendable {
    public var min1s: Int
    public var max1s: Int
    public var avg3s: Int
    public var isCalibrated: Bool
}

/// One line from the winder, classified.
public enum WinderMessage: Equatable, Sendable {
    /// `OK …`: the text after "OK", trimmed (may be empty).
    case ok(String)
    /// `ERR …`: the text after "ERR", trimmed.
    case error(String)
    /// A periodic `STATUS …` line.
    case status(WinderStatus)
    /// A tension plot line.
    case tensionPlot(TensionPlotSample)
    /// A one-line report made of `key=value` pairs, such as `RECAL_DRIFT …` or `FAULTSNAP …`.
    case event(name: String, fields: [String: String])
    /// Anything else: banners, `stat` / `help` output, blank lines.
    case info(String)
}

/// A line as received, with its classification and arrival time (for transcripts).
public struct ReceivedLine: Equatable, Sendable {
    public let raw: String
    public let message: WinderMessage
    public let time: Date

    public init(raw: String, message: WinderMessage, time: Date = Date()) {
        self.raw = raw
        self.message = message
        self.time = time
    }
}

public enum WinderParser {
    /// Report lines made of `key=value` pairs that are surfaced as `.event`.
    static let eventNames: Set<String> = ["RECAL_DRIFT", "FAULTSNAP"]

    public static func parse(_ line: String) -> WinderMessage {
        if line == "OK" { return .ok("") }
        if line.hasPrefix("OK ") { return .ok(String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)) }
        if line == "ERR" { return .error("") }
        if line.hasPrefix("ERR ") { return .error(String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)) }

        if line.hasPrefix("STATUS ") {
            if let status = WinderStatus(fields: keyValueFields(String(line.dropFirst(7)))) { return .status(status) }
            return .info(line)
        }

        if line.hasPrefix("Min1s_"), let plot = parsePlot(line) { return .tensionPlot(plot) }

        if let space = line.firstIndex(of: " ") {
            let name = String(line[..<space])
            if eventNames.contains(name) {
                let fields = keyValueFields(String(line[line.index(after: space)...]))
                if !fields.isEmpty { return .event(name: name, fields: fields) }
            }
        }
        return .info(line)
    }

    /// Parses space-separated `key=value` tokens. Tokens without `=` are skipped; a repeated key keeps its last value.
    public static func keyValueFields(_ text: String) -> [String: String] {
        var result = [String: String]()
        for token in text.split(separator: " ", omittingEmptySubsequences: true) {
            guard let eq = token.firstIndex(of: "=") else { continue }
            let key = String(token[..<eq])
            if key.isEmpty { continue }
            result[key] = String(token[token.index(after: eq)...])
        }
        return result
    }

    private static func parsePlot(_ line: String) -> TensionPlotSample? {
        var values = [String: Int]()
        var calibrated = true
        for token in line.split(separator: " ") {
            guard let colon = token.firstIndex(of: ":"), let v = Int(token[token.index(after: colon)...]) else { return nil }
            let key = String(token[..<colon])
            if key.hasSuffix("_raw") { calibrated = false }
            values[String(key.prefix(while: { $0 != "_" }))] = v
        }
        guard let lo = values["Min1s"], let hi = values["Max1s"], let avg = values["Avg3s"] else { return nil }
        return TensionPlotSample(min1s: lo, max1s: hi, avg3s: avg, isCalibrated: calibrated)
    }
}
