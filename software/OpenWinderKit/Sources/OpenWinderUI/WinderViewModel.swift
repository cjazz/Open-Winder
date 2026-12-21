import Foundation
import OpenWinderKit

public struct LogEntry: Identifiable, Equatable, Sendable {
    public let id: Int
    public let text: String
}

@MainActor
public final class WinderViewModel: ObservableObject {
    public static let simulatorPort = "Simulator"

    public enum Link: Equatable {
        case disconnected
        case connected(String)
        /// The link dropped on its own. The winder may still be running.
        case lost(String)
    }

    @Published public private(set) var link = Link.disconnected
    @Published public private(set) var dashboard = Dashboard()
    @Published public private(set) var log: [LogEntry] = []
    @Published public private(set) var ports = [simulatorPort]
    @Published public private(set) var isStarting = false
    @Published public var selectedPort = simulatorPort
    @Published public var errorMessage: String?
    /// How fast the simulator runs compared with a real winder. No effect on a serial port.
    @Published public var simulatorSpeed = 1.0 {
        didSet { simulator?.speed = simulatorSpeed }
    }
    private var simulator: SimulatedWinderTransport?

    @Published public var clockwise = true
    @Published public var rpm = 500
    @Published public var turns = 8000
    @Published public var spaceMM = 0.071

    // Coil shape. Start sends the shape; width and wire only feed the preview.
    @Published public var shape = CoilShape()
    @Published public var coilWidthMM = 10.0
    @Published public var wireMM = 0.071

    public var isConnected: Bool { if case .connected = link { true } else { false } }

    private var connection: WinderConnection?
    private var reader: Task<Void, Never>?
    private var logCount = 0
    private var stopCount = 0
    /// Set while an `ERR unknown command` for `shape flat` is harmless and should not be shown.
    private var expectsNoShapeSupport = false

    public init() {}

    public func refreshPorts() {
        ports = [Self.simulatorPort] + SerialPortDiscovery.candidatePorts()
        if !ports.contains(selectedPort) { selectedPort = Self.simulatorPort }
    }

    /// Opens the selected port. Nothing is sent, so connecting never moves the machine.
    public func connect() async {
        let port = selectedPort
        do {
            let transport: any WinderTransport
            if port == Self.simulatorPort {
                let simulator = SimulatedWinderTransport(motion: .realistic)
                simulator.speed = simulatorSpeed
                simulator.startTicking()
                self.simulator = simulator
                transport = simulator
            } else {
                transport = try SerialTransport(path: port)
            }
            await connect(transport: transport, name: port)
        } catch {
            errorMessage = "Cannot open \(port): \(error)"
        }
    }

    public func connect(transport: any WinderTransport, name: String) async {
        await disconnect()
        let connection = WinderConnection(transport: transport)
        let lines = await connection.lines(replay: true)
        self.connection = connection
        dashboard = Dashboard()
        log = []
        errorMessage = nil
        link = .connected(name)
        reader = Task { [weak self] in
            for await line in lines { self?.receive(line) }
            self?.linkEnded(connection, name: name)
        }
    }

    public func disconnect() async {
        guard let old = connection else { link = .disconnected; return }
        connection = nil
        reader?.cancel()
        reader = nil
        link = .disconnected
        await old.close()
    }

    private func receive(_ line: ReceivedLine) {
        dashboard.apply(line.message)
        if case .error(let text) = line.message {
            if expectsNoShapeSupport && text.contains("unknown command") {
                expectsNoShapeSupport = false
            } else {
                errorMessage = text
            }
        }
        switch line.message {
        case .status, .tensionPlot: break   // shown as numbers and chart, not logged
        default: append(line.raw)
        }
    }

    private func linkEnded(_ ended: WinderConnection, name: String) {
        guard connection === ended else { return }
        connection = nil
        link = .lost(name)
    }

    private func append(_ text: String) {
        guard !text.isEmpty else { return }
        logCount += 1
        log.append(LogEntry(id: logCount, text: text))
        if log.count > 500 { log.removeFirst(log.count - 500) }
    }

    private func send(_ command: String) async {
        guard let connection else { return }
        append("> " + command)
        do { try await connection.send(command) } catch { errorMessage = "Could not send \(command): \(error)" }
    }

    public func calibrate() async { errorMessage = nil; await send("defcal") }
    public func pause() async { await send("pause") }
    public func resume() async { await send("resume") }
    public func clearFault() async { errorMessage = nil; await send("ack") }

    /// Never waits on anything else, so it works while another command is in flight.
    public func stop() async {
        stopCount += 1
        await send("stop")
    }

    /// Applies the job settings one at a time and sends `start` only if every one was accepted
    /// and Stop was not pressed in the meantime.
    public func start() async {
        guard let connection, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        errorMessage = nil
        let stopsBefore = stopCount
        let settings = [
            "dir \(clockwise ? "cw" : "ccw")",
            "rpm \(rpm)",
            "turns \(turns)",
            "space \(String(format: "%.3f", spaceMM))",
            shape.command,
        ]
        let flat = shape.kind == .flat
        for command in settings {
            append("> " + command)
            expectsNoShapeSupport = flat && command == "shape flat"
            do {
                _ = try await connection.request(command)
                expectsNoShapeSupport = false
            } catch WinderError.device(let text) where flat && command == "shape flat" && text.contains("unknown command") {
                // Firmware without shapes can only wind flat, which is what was asked for.
            } catch {
                errorMessage = "Not started: \(command) failed (\(error))"
                return
            }
            guard stopCount == stopsBefore, self.connection === connection else { return }
        }
        await send("start")
    }
}
