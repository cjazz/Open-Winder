import Foundation
import Testing
@testable import OpenWinderKit

@Suite struct SimulatorMotionTests {
    /// Sends commands and returns every line the simulator printed, after `run`.
    private func transcript(_ commands: [String], motion: SimulatedWinderTransport.Motion = .realistic,
                            run: (SimulatedWinderTransport) async throws -> Void) async throws -> [String] {
        let sim = SimulatedWinderTransport(banner: false, motion: motion)
        for command in commands { try await sim.send(Data((command + "\n").utf8)) }
        try await run(sim)
        await sim.close()
        var framer = LineFramer()
        var lines: [String] = []
        for await data in sim.incoming { lines += framer.push(data) }
        return lines
    }

    private func send(_ sim: SimulatedWinderTransport, _ command: String) async throws {
        try await sim.send(Data((command + "\n").utf8))
    }

    private func statuses(_ lines: [String]) -> [WinderStatus] {
        lines.compactMap { if case .status(let s) = WinderParser.parse($0) { s } else { nil } }
    }

    @Test func calibrationAndTheMoveToTheBottomTakeTime() async throws {
        _ = try await transcript(["defcal"]) { sim in
            sim.tick(seconds: 39)
            #expect(sim.state == .calFindLimits)
            sim.tick(seconds: 2)
            #expect(sim.state == .ready)
            try await send(sim, "start")
            sim.tick(seconds: 2)    // 5 mm at 1.67 mm/s
            #expect(sim.state == .ready)
            sim.tick(seconds: 1.5)
            #expect(sim.state == .runningAuto)
        }
    }

    private let job = ["defcal", "dir cw", "rpm 500", "turns 4500", "space 0.071"]

    private func startWinding(_ sim: SimulatedWinderTransport) async throws {
        sim.tick(seconds: 41)
        try await send(sim, "start")
        sim.tick(seconds: 3.05)
    }

    @Test func spindleRampsAndTheJobLandsOnItsTotal() async throws {
        let lines = try await transcript(job) { sim in
            try await startWinding(sim)
            sim.tick(seconds: 700)
            #expect(sim.state == .terminated)
        }
        let rpm = statuses(lines).map(\.rpmNow)
        #expect(rpm.first! > 0 && rpm.first! < 100)
        #expect(rpm.max() == 500)
        #expect(statuses(lines).last!.turns > 4480)
        #expect(lines.last == "OK auto stopped")
        #expect(lines.filter { $0 == "OK auto recal started" }.count == 2)   // at 2000 and 4000
        #expect(lines.filter { $0 == "OK auto recal complete, resumed" }.count == 2)
    }

    @Test func traverseSweepsInsideTheWindowAndTurnsAround() async throws {
        let lines = try await transcript(job) { sim in
            try await startWinding(sim)
            sim.tick(seconds: 120)
        }
        let seen = statuses(lines)
        #expect(seen.allSatisfy { (214...1014).contains($0.travSteps) })
        #expect(Set(seen.map(\.travDirection)) == ["top", "bottom"])
    }

    @Test func pauseWaitsForTheSpindleToStop() async throws {
        _ = try await transcript(job) { sim in
            try await startWinding(sim)
            sim.tick(seconds: 30)
            try await send(sim, "pause")
            sim.tick(seconds: 3)
            #expect(sim.state == .runningAuto)
            sim.tick(seconds: 5)    // 500 rpm at 75 rpm/s is 6.7 s
            #expect(sim.state == .pausedAuto)
        }
    }

    @Test func stoppingACalibrationLeavesItUncalibrated() async throws {
        let lines = try await transcript(["defcal"]) { sim in
            sim.tick(seconds: 5)
            try await send(sim, "stop")
            #expect(sim.state == .idle)
            try await send(sim, "start")
        }
        #expect(lines.suffix(2) == ["OK calibration stopped", "ERR calibration required"])
    }

    @Test func speedIsKeptInRange() {
        let sim = SimulatedWinderTransport()
        sim.speed = 10
        #expect(sim.speed == 10)
        sim.speed = 0
        #expect(sim.speed == 1)
        sim.speed = .nan
        #expect(sim.speed == 1)
    }
}
