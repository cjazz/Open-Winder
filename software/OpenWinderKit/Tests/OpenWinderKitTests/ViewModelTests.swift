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

    private struct Extra: WinderExtension {
        let skipIfUnknown: Bool
        func startCommands() -> [StartCommand] { [StartCommand("extra 1", skipIfUnknown: skipIfUnknown)] }
    }

    @Test(arguments: [true, false])
    func unknownExtensionCommandStopsTheStartUnlessItMayBeSkipped(skippable: Bool) async throws {
        let transport = SilentTransport()
        let model = WinderViewModel(extensions: [Extra(skipIfUnknown: skippable)])
        await model.connect(transport: transport, name: "test")
        let starting = Task { await model.start() }
        for (index, reply) in ["OK", "OK", "OK", "OK", "ERR unknown command"].enumerated() {
            try await wait { transport.sent.count == index + 1 }
            transport.deliver(reply + "\n")
        }
        await starting.value
        #expect((transport.sent.last == Data("start\n".utf8)) == skippable)
        #expect((model.errorMessage == nil) == skippable)
        await model.disconnect()
    }

    private struct Echo: SimulatorExtension {
        func reply(to words: [String]) -> String? { words.first == "extra" ? "OK extra" : nil }
        func pitchScale(at position: Double) -> Double { 1 }
    }

    @Test func simulatorAsksItsExtensionAboutOtherCommands() async throws {
        let connection = WinderConnection(transport: SimulatedWinderTransport(addOn: Echo()))
        #expect(try await connection.request("extra") == "extra")
        await #expect(throws: (any Error).self) { try await connection.request("other") }
        await connection.close()
    }

    @Test func droppedLinkIsReportedAsLost() async throws {
        let transport = SilentTransport()
        let model = WinderViewModel()
        await model.connect(transport: transport, name: "test")
        transport.disconnect()
        try await wait { model.link == .lost("test") }
    }
}

@MainActor
@Suite("Recipes")
struct RecipeTests {
    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    @Test func readsTheFirmwareListing() {
        let lines = [
            "=== RECIPES ===",
            "Built-in (rough starting points, adjust to your bobbin and target DCR):",
            "  pbass  42 AWG pe space=0.071 turns=10000 rpm=400 dir=cw  - P-bass split coil, one half",
            "Saved (8 slots):",
            "  my-pbass  space=0.071 turns=9800 rpm=400 dir=cw chaos=19%/17 taps=0",
            "  none yet: set up a job, then saverecipe <name>",
        ]
        #expect(RecipeSummary.list(from: lines) == [
            RecipeSummary(name: "pbass", isBuiltin: true), RecipeSummary(name: "my-pbass", isBuiltin: false),
        ])
        #expect(JobSummary(line: "  dir=ccw rpm=400 turns=10000 space=0.071 chaos=19%/17 taps=0")?.clockwise == false)
    }

    @Test func loadSaveAndDeleteAgainstTheSimulator() async throws {
        let model = WinderViewModel()
        await model.connect(transport: SimulatedWinderTransport(), name: "test")
        await model.refreshRecipes()
        #expect(model.recipes.map(\.name) == ["pbass", "pbass-rw", "jbass-neck", "jbass-bridge"])

        await model.selectRecipe("pbass-rw")
        #expect(model.selectedRecipe == "pbass-rw" && !model.clockwise && model.turns == 10_000 && model.rpm == 400)

        model.turns = 9_800
        await model.saveRecipe(named: "My-PBass")
        #expect(model.selectedRecipe == "my-pbass" && model.recipes.last == RecipeSummary(name: "my-pbass", isBuiltin: false))

        model.turns = 1
        await model.selectRecipe("my-pbass")
        #expect(model.turns == 9_800 && !model.clockwise)

        await model.saveRecipe(named: "pbass")
        #expect(model.errorMessage?.contains("built-in") == true)

        await model.deleteRecipe(named: "my-pbass")
        #expect(model.selectedRecipe == nil && model.recipes.count == 4)
    }

    @Test func startKeepsEditsMadeAfterChoosingARecipe() async throws {
        let model = WinderViewModel()
        await model.connect(transport: SimulatedWinderTransport(), name: "test")
        await model.selectRecipe("jbass-neck")
        await model.calibrate()
        try await wait { model.dashboard.canStart }
        model.turns = 50
        await model.start()
        try await wait { model.dashboard.state == .runningAuto }
        #expect(model.errorMessage == nil)
        #expect(model.log.map(\.text).contains("> recipe jbass-neck"))
        #expect(model.log.map(\.text).contains("OK turns=50"))
        #expect(!model.canChangeRecipe)
        await model.disconnect()
    }
}
