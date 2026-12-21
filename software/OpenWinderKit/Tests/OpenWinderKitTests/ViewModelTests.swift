import Testing
import Foundation
@testable import OpenWinderKit
@testable import OpenWinderUI

@Suite("Dashboard")
struct DashboardTests {
    private func apply(_ lines: [String], to board: inout Dashboard) {
        for line in lines { board.apply(WinderParser.parse(line)) }
    }

    @Test func followsStateWithoutStatusLines() {
        var board = Dashboard()
        #expect(board.state == nil && board.canCalibrate && !board.canStart)
        apply(["OK profile calibration complete, state=READY"], to: &board)
        #expect(board.canStart)
        apply(["OK auto run started"], to: &board)
        #expect(board.canPause)
        apply(["OK pause requested"], to: &board)
        #expect(board.state == .runningAuto)
        apply(["OK paused"], to: &board)
        #expect(board.canResume)
        apply(["OK resumed", "OK tap pause at tap1"], to: &board)
        #expect(board.state == .tapPause)
        apply(["FAULTSNAP reason=tension_drop state=FAULT_TENSION turns=5"], to: &board)
        #expect(board.state == .faultTension)
    }

    @Test func naturalFinishFillsTheTotalButAStopDoesNot() {
        var finished = Dashboard()
        apply(["STATUS state=RUNNING_AUTO turns=90 total=100 tension_g=20", "OK auto stopped"], to: &finished)
        #expect(finished.turns == 100 && finished.state == .terminated)

        var stopped = Dashboard()
        apply(["STATUS state=RUNNING_AUTO turns=40 total=100 tension_g=20", "OK auto stop requested", "OK auto stopped"], to: &stopped)
        #expect(stopped.turns == 40)
    }

    @Test func tensionHistoryIsBoundedAndNeverMixesUnits() {
        var board = Dashboard()
        for i in 0..<(Dashboard.tensionHistory + 10) {
            apply(["STATUS state=RUNNING_AUTO turns=\(i) total=999 tension_raw=\(i)"], to: &board)
        }
        #expect(board.tension.count == Dashboard.tensionHistory)
        apply(["STATUS state=RUNNING_AUTO turns=200 total=999 tension_g=12"], to: &board)
        #expect(board.tension.map(\.value) == [12])
    }
}

@MainActor
@Suite("WinderViewModel")
struct ViewModelTests {
    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    @Test func calibrateStartPauseStopAgainstTheSimulator() async throws {
        let simulator = SimulatedWinderTransport()
        let model = WinderViewModel()
        await model.connect(transport: simulator, name: "test")

        await model.calibrate()
        try await wait { model.dashboard.canStart }
        model.turns = 600
        model.rpm = 600
        await model.start()
        try await wait { model.dashboard.state == .runningAuto }
        simulator.tick()
        try await wait { model.dashboard.turns == 10 && model.dashboard.total == 600 }
        await model.pause()
        try await wait { model.dashboard.canResume }
        await model.stop()
        try await wait { model.dashboard.state == .terminated }
        await model.disconnect()
        #expect(model.link == .disconnected)
    }

    @Test func rejectedSettingMeansNoStart() async throws {
        let simulator = SimulatedWinderTransport()
        let model = WinderViewModel()
        await model.connect(transport: simulator, name: "test")
        await model.calibrate()
        try await wait { model.dashboard.canStart }
        model.rpm = 99_999
        await model.start()
        #expect(model.errorMessage != nil)
        #expect(simulator.state == .ready)
        await model.disconnect()
    }

    @Test func stopDuringStartCancelsTheStart() async throws {
        let transport = SilentTransport()
        let model = WinderViewModel()
        await model.connect(transport: transport, name: "test")
        let starting = Task { await model.start() }
        try await wait { transport.sent.count == 1 }   // waiting for the first reply
        await model.stop()
        transport.deliver("OK dir=cw\n")
        await starting.value
        let sent = transport.sent.map { String(decoding: $0, as: UTF8.self) }
        #expect(sent == ["dir cw\n", "stop\n"])
        await model.disconnect()
    }

    @Test func startSendsTheShapeBeforeStart() async throws {
        let model = WinderViewModel()
        await model.connect(transport: SimulatedWinderTransport(), name: "test")
        await model.calibrate()
        try await wait { model.dashboard.canStart }
        model.shape = CoilShape(kind: .heavyEnds, amountPercent: 80, peak: 0.6)
        await model.start()
        try await wait { model.dashboard.state == .runningAuto }
        let sent = model.log.map(\.text).filter { $0.hasPrefix("> ") }
        #expect(sent.suffix(2) == ["> shape ends 80 60", "> start"])
        await model.disconnect()
    }

    @Test(arguments: [CoilShape.Kind.flat, .hump])
    func firmwareWithoutShapesStartsOnlyAFlatCoil(kind: CoilShape.Kind) async throws {
        let transport = SilentTransport()
        let model = WinderViewModel()
        await model.connect(transport: transport, name: "test")
        model.shape = CoilShape(kind: kind)
        let starting = Task { await model.start() }
        for (index, reply) in ["OK", "OK", "OK", "OK", "ERR unknown command"].enumerated() {
            try await wait { transport.sent.count == index + 1 }
            transport.deliver(reply + "\n")
        }
        await starting.value
        let started = transport.sent.last == Data("start\n".utf8)
        #expect(started == (kind == .flat))
        #expect((model.errorMessage == nil) == (kind == .flat))
        await model.disconnect()
    }

    @Test func droppedLinkIsReportedAsLost() async throws {
        let transport = SilentTransport()
        let model = WinderViewModel()
        await model.connect(transport: transport, name: "test")
        transport.disconnect()
        try await wait { model.link == .lost("test") }
    }
}
