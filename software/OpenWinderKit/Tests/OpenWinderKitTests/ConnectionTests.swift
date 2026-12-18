import Testing
import Foundation
@testable import OpenWinderKit

/// A transport that never answers, for timeout tests.
final class SilentTransport: WinderTransport, @unchecked Sendable {
    let incoming: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let lock = NSLock()
    private var sentData = [Data]()

    init() {
        (incoming, continuation) = AsyncStream<Data>.makeStream()
    }
    var sent: [Data] { lock.withLock { sentData } }
    func send(_ data: Data) async throws { lock.withLock { sentData.append(data) } }
    func close() async { continuation.finish() }
    func disconnect() { continuation.finish() }
    func deliver(_ text: String) { continuation.yield(Data(text.utf8)) }
}

@Suite("WinderConnection")
struct ConnectionTests {
    @Test func requestReturnsOKText() async throws {
        let connection = WinderConnection(transport: SimulatedWinderTransport())
        #expect(try await connection.request("dir cw") == "dir=cw")
        #expect(try await connection.request("rpm 400") == "rpm=400")
        await connection.close()
    }

    @Test func requestThrowsDeviceErrorOnERR() async throws {
        let connection = WinderConnection(transport: SimulatedWinderTransport())
        await #expect(throws: WinderError.device("rpm out of range")) {
            try await connection.request("rpm 99999")
        }
        await connection.close()
    }

    @Test func requestTimesOutWhenSilent() async throws {
        let transport = SilentTransport()
        let connection = WinderConnection(transport: transport)
        await #expect(throws: WinderError.timeout(command: "dir cw")) {
            try await connection.request("dir cw", timeout: .milliseconds(150))
        }
        #expect(transport.sent == [Data("dir cw\n".utf8)])
        await connection.close()
    }

    @Test func overlappingRequestsAreRejected() async throws {
        let connection = WinderConnection(transport: SilentTransport())
        let first = Task { try await connection.request("dir cw", timeout: .milliseconds(400)) }
        try await Task.sleep(for: .milliseconds(100))
        await #expect(throws: WinderError.requestInProgress) {
            try await connection.request("rpm 400")
        }
        _ = try? await first.value
        await connection.close()
    }

    @Test func commandWithLineBreakIsRefused() async throws {
        let transport = SilentTransport()
        let connection = WinderConnection(transport: transport)
        await #expect(throws: WinderError.invalidCommand) { try await connection.send("dir cw\nstart") }
        #expect(transport.sent.isEmpty)
        await connection.close()
    }

    @Test func disconnectFailsPendingRequestAndFinishesStreams() async throws {
        let transport = SilentTransport()
        let connection = WinderConnection(transport: transport)
        let stream = await connection.lines()
        let pending = Task { try await connection.request("dir cw", timeout: .seconds(2)) }
        try await Task.sleep(for: .milliseconds(100))
        transport.disconnect()
        await #expect(throws: WinderError.disconnected) { try await pending.value }
        var count = 0
        for await _ in stream { count += 1 }
        #expect(count == 0)
        #expect(await connection.isConnected == false)
        await #expect(throws: WinderError.disconnected) { try await connection.send("stat") }
    }

    @Test func collectGathersMultiLineReplies() async throws {
        let connection = WinderConnection(transport: SimulatedWinderTransport())
        let lines = try await connection.collect("stat", quietFor: .milliseconds(150))
        let text = lines.map(\.raw)
        #expect(text.contains("=== STATUS ==="))
        #expect(text.contains("STATE: IDLE"))
        await connection.close()
    }

    @Test func collectTimesOutWithNoReply() async throws {
        let connection = WinderConnection(transport: SilentTransport())
        await #expect(throws: WinderError.timeout(command: "stat")) {
            try await connection.collect("stat", quietFor: .milliseconds(100), timeout: .milliseconds(200))
        }
        await connection.close()
    }

    @Test func replayDeliversEarlyLines() async throws {
        let connection = WinderConnection(transport: SimulatedWinderTransport())
        try await Task.sleep(for: .milliseconds(100))
        var seen = [String]()
        for await line in await connection.lines(replay: true) {
            seen.append(line.raw)
            if seen.contains("Open Winder Ready - simulated winder") { break }
        }
        #expect(seen.contains("Open Winder Ready - simulated winder"))
        await connection.close()
    }

    @Test func fullWindAgainstSimulator() async throws {
        let sim = SimulatedWinderTransport()
        let connection = WinderConnection(transport: sim)

        await #expect(throws: WinderError.device("missing required setup")) { try await connection.request("start") }
        #expect(try await connection.request("defcal") == "profile calibration started")
        try await Task.sleep(for: .milliseconds(50))
        #expect(sim.state == .ready)

        _ = try await connection.request("turns 600")
        #expect(try await connection.request("rpm 600") == "rpm=600")

        let stream = await connection.lines()
        #expect(try await connection.request("start") == "moving to bottom start position")

        sim.tick(seconds: 1)    // 10 turns
        sim.tick(seconds: 1)

        var statuses = [WinderStatus]()
        for await line in stream {
            if case .status(let s) = line.message {
                statuses.append(s)
                if statuses.count == 2 { break }
            }
        }
        #expect(statuses.map(\.turns) == [10, 20])
        #expect(statuses.allSatisfy { $0.state == .runningAuto && $0.total == 600 })

        _ = try await connection.request("pause")
        #expect(sim.state == .pausedAuto)
        _ = try await connection.request("resume")
        #expect(try await connection.request("stop") == "auto stop requested")
        #expect(sim.state == .terminated)
        await connection.close()
    }

    @Test func windFinishesOnItsOwn() async throws {
        let sim = SimulatedWinderTransport()
        let connection = WinderConnection(transport: sim)
        _ = try await connection.request("defcal")
        _ = try await connection.request("turns 25")
        _ = try await connection.request("start")
        sim.tick(seconds: 1)
        sim.tick(seconds: 1)
        sim.tick(seconds: 1)
        try await Task.sleep(for: .milliseconds(100))
        #expect(sim.state == .terminated)
        await connection.close()
    }
}
