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
    /// What the winder's `recipes` command listed; empty if the firmware has no recipes.
    @Published public private(set) var recipes: [RecipeSummary] = []
    /// The recipe the job fields came from. Start loads it again before applying the fields.
    @Published public private(set) var selectedRecipe: String?
    @Published public private(set) var isUsingRecipes = false

    private var simulator: SimulatedWinderTransport?
    private let extensions: [any WinderExtension]

    @Published public var clockwise = true
    @Published public var rpm = 500
    @Published public var turns = 8000
    @Published public var spaceMM = 0.071

    public var isConnected: Bool { if case .connected = link { true } else { false } }

    private var connection: WinderConnection?
    private var reader: Task<Void, Never>?
    private var logCount = 0
    private var stopCount = 0

    /// An `ERR unknown command` that is harmless while this is set, and should not be shown.
    private var expectsUnknownCommand = false

    public init(extensions: [any WinderExtension] = []) {
        self.extensions = extensions
    }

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
                let simulator = SimulatedWinderTransport(motion: .realistic,
                                                         addOn: extensions.lazy.compactMap(\.simulator).first)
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
        recipes = []
        selectedRecipe = nil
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
            if expectsUnknownCommand && text.contains("unknown command") {
                expectsUnknownCommand = false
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

    public var canChangeRecipe: Bool {
        guard isConnected, !isStarting, !isUsingRecipes else { return false }
        switch dashboard.state {
        case .pausedAuto, .tapPause: return false
        default: return dashboard.state?.isMoving != true
        }
    }

    /// Asks the winder which recipes it has. Reads only; nothing moves.
    public func refreshRecipes() async {
        guard !isUsingRecipes else { return }
        isUsingRecipes = true
        defer { isUsingRecipes = false }
        await listRecipes()
    }

    /// Loads a recipe on the winder and copies its settings into the job fields. Nil clears the choice
    /// and leaves the fields as they are.
    public func selectRecipe(_ name: String?) async {
        guard let name else { selectedRecipe = nil; return }
        guard canChangeRecipe else { return }
        isUsingRecipes = true
        defer { isUsingRecipes = false }
        errorMessage = nil
        guard let lines = await ask("recipe \(name)") else { return }
        guard let job = lines.lazy.compactMap({ JobSummary(line: $0.raw) }).first else { return }
        clockwise = job.clockwise
        rpm = job.rpm
        turns = job.turns
        spaceMM = job.spaceMM
        selectedRecipe = name
    }

    /// Stores the job fields on the winder under `name`, replacing a saved recipe of that name.
    public func saveRecipe(named name: String) async {
        let name = name.trimmingCharacters(in: .whitespaces).lowercased()
        guard RecipeSummary.isValidName(name) else {
            errorMessage = "Recipe names are 1 to 15 characters: a-z, 0-9, - and _"
            return
        }
        guard canChangeRecipe, let connection else { return }
        isUsingRecipes = true
        defer { isUsingRecipes = false }
        errorMessage = nil
        // The firmware saves what it holds, so send it what is on screen first.
        guard await apply(on: connection, failure: "Not saved") else { return }
        guard await ask("saverecipe \(name)") != nil else { return }
        selectedRecipe = name
        await listRecipes()
    }

    public func deleteRecipe(named name: String) async {
        guard canChangeRecipe else { return }
        isUsingRecipes = true
        defer { isUsingRecipes = false }
        errorMessage = nil
        guard await ask("delrecipe \(name)") != nil else { return }
        if selectedRecipe == name { selectedRecipe = nil }
        await listRecipes()
    }

    private func listRecipes() async {
        expectsUnknownCommand = true
        let lines = await ask("recipes")
        expectsUnknownCommand = false
        recipes = RecipeSummary.list(from: lines?.map(\.raw) ?? [])
    }

    /// Sends a command and returns its whole reply, or nil if it failed. A device `ERR` is shown by `receive`.
    private func ask(_ command: String) async -> [ReceivedLine]? {
        guard let connection else { return nil }
        append("> " + command)
        do {
            let lines = try await connection.collect(command)
            guard self.connection === connection else { return nil }
            let failed = lines.contains { if case .error = $0.message { true } else { false } }
            return failed ? nil : lines
        } catch {
            errorMessage = "Could not send \(command): \(error)"
            return nil
        }
    }

    /// Applies the job settings one at a time and sends `start` only if every one was accepted
    /// and Stop was not pressed in the meantime.
    public func start() async {
        guard let connection, !isStarting, !isUsingRecipes else { return }
        isStarting = true
        defer { isStarting = false }
        errorMessage = nil
        let stopsBefore = stopCount
        // Reloading the recipe restores its chaos and taps, which `defcal` resets. The fields follow, so they win.
        let recipe = selectedRecipe.map { ["recipe \($0)"] } ?? []
        guard await apply(on: connection, first: recipe, failure: "Not started",
                          while: { self.stopCount == stopsBefore }) else { return }
        await send("start")
    }

    /// Sends the job settings one at a time, then the extensions' commands. False as soon as one is
    /// rejected, `keepGoing` says no, or the connection changes.
    private func apply(on connection: WinderConnection, first: [String] = [], failure: String,
                       while keepGoing: () -> Bool = { true }) async -> Bool {
        let job = first + [
            "dir \(clockwise ? "cw" : "ccw")",
            "rpm \(rpm)",
            "turns \(turns)",
            "space \(String(format: "%.3f", spaceMM))",
        ]
        let settings = job.map { StartCommand($0) } + extensions.flatMap { $0.startCommands() }
        for setting in settings {
            let command = setting.text
            append("> " + command)
            expectsUnknownCommand = setting.skipIfUnknown
            do {
                _ = try await connection.request(command)
                expectsUnknownCommand = false
            } catch WinderError.device(let text) where setting.skipIfUnknown && text.contains("unknown command") {
                // Firmware without this command; what was asked for is what it does anyway.
            } catch {
                errorMessage = "\(failure): \(command) failed (\(error))"
                return false
            }
            guard keepGoing(), self.connection === connection else { return false }
        }
        return true
    }
}
