import Foundation
import OpenWinderKit

public struct TensionPoint: Identifiable, Equatable, Sendable {
    public let id: Int
    public let value: Int
    public let isCalibrated: Bool
}

/// What the screen knows about the winder, built up from the lines it prints.
///
/// STATUS lines only arrive while a wind is running, so pauses, stops, taps and calibration are
/// followed through the firmware's `OK …` replies and `FAULTSNAP` reports as well.
public struct Dashboard: Equatable, Sendable {
    /// `nil` until the winder has said something that reveals its state.
    public private(set) var state: MachineState?
    public private(set) var status: WinderStatus?
    public private(set) var turns = 0
    public private(set) var total = 0
    public private(set) var tension: [TensionPoint] = []

    public static let tensionHistory = 120

    private var samples = 0
    private var stopRequested = false

    public init() {}

    public var progress: Double { total > 0 ? min(1, Double(turns) / Double(total)) : 0 }

    public mutating func apply(_ message: WinderMessage) {
        switch message {
        case .status(let s):
            status = s
            state = s.state
            turns = s.turns
            total = s.total
            samples += 1
            tension.append(TensionPoint(id: samples, value: s.tension, isCalibrated: s.tensionIsCalibrated))
            // Raw counts and grams must never share one axis.
            tension.removeAll { $0.isCalibrated != s.tensionIsCalibrated }
            if tension.count > Self.tensionHistory { tension.removeFirst(tension.count - Self.tensionHistory) }
        case .ok(let text):
            applyReply(text)
        case .event(let name, let fields) where name == "FAULTSNAP":
            if let name = fields["state"] { state = MachineState(name: name) }
        default:
            break
        }
    }

    private mutating func applyReply(_ text: String) {
        if let range = text.range(of: "state=") {
            state = MachineState(name: String(text[range.upperBound...].prefix { !$0.isWhitespace }))
            return
        }
        switch text {
        case "auto run started":
            state = .runningAuto
            status = nil
            turns = 0
            tension = []
            stopRequested = false
        case "resumed", "auto recal complete, resumed": state = .runningAuto
        case "paused": state = .pausedAuto
        case "auto stop requested": stopRequested = true
        case "auto stopped":
            state = .terminated
            // A wind that ends by itself lands exactly on the total, after the last STATUS line.
            if !stopRequested, total > 0 { turns = total }
        case "stopped", "spin stopped": state = .terminated
        case "profile calibration started", "calibration started", "auto recal started": state = .calFindLimits
        case "calibration stopped", "reset complete", "resetall complete": state = .idle
        default:
            if text.hasPrefix("tap pause") { state = .tapPause }
            else if text.hasPrefix("spin ") { state = .runningSpin }
            else if text.hasPrefix("reset complete") { state = .idle }
        }
    }

    public var canCalibrate: Bool { [nil, .idle, .ready, .terminated].contains(state) }
    public var canStart: Bool { [.ready, .terminated].contains(state) }
    public var canPause: Bool { state == .runningAuto }
    public var canResume: Bool { [.pausedAuto, .tapPause].contains(state) }
}
