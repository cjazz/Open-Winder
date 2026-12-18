import Foundation
import OpenWinderKit

// owterm: a small terminal for the Open Winder, and a transcript recorder.
//
//   owterm ports                          list USB serial devices that look like a Teensy
//   owterm monitor [port|sim] [--log f]   show everything the winder prints; lines you type are sent
//   owterm send <port|sim> <command...>   send one command and print its reply
//
// "sim" uses the built-in simulated winder. --log appends a timestamped transcript ("<" received,
// ">" sent) that is handy as test data for the parser and simulator.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

func usage() -> Never {
    fail("""
    usage:
      owterm ports
      owterm monitor [<port>|sim] [--log <file>]
      owterm send <port>|sim <command...>
    """)
}

/// Appends timestamped transcript lines to a file.
final class TranscriptWriter: @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()
    private let formatter = ISO8601DateFormatter()

    init(path: String) throws {
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        try handle.seekToEnd()
    }

    func write(_ direction: String, _ text: String, at date: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        let line = "\(formatter.string(from: date)) \(direction) \(text)\n"
        try? handle.write(contentsOf: Data(line.utf8))
    }
}

func makeTransport(_ port: String, banner: Bool = true) throws -> any WinderTransport {
    if port == "sim" {
        let sim = SimulatedWinderTransport(banner: banner)
        sim.startTicking()
        return sim
    }
    return try SerialTransport(path: port)
}

func resolvePort(_ explicit: String?) -> String {
    if let explicit { return explicit }
    let ports = SerialPortDiscovery.candidatePorts()
    guard let first = ports.first else { fail("no USB serial device found; plug in the Teensy or pass a port path") }
    if ports.count > 1 { FileHandle.standardError.write(Data("several ports found, using \(first)\n".utf8)) }
    return first
}

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { usage() }

switch command {
case "ports":
    let ports = SerialPortDiscovery.candidatePorts()
    if ports.isEmpty { print("no USB serial devices found") }
    ports.forEach { print($0) }

case "monitor":
    var rest = Array(args.dropFirst())
    var logPath: String?
    if let i = rest.firstIndex(of: "--log") {
        guard i + 1 < rest.count else { usage() }
        logPath = rest[i + 1]
        rest.removeSubrange(i...(i + 1))
    }
    let port = resolvePort(rest.first)
    let transcript = try logPath.map { try TranscriptWriter(path: $0) }

    let connection: WinderConnection
    do { connection = WinderConnection(transport: try makeTransport(port)) } catch { fail("cannot open \(port): \(error)") }
    FileHandle.standardError.write(Data("connected to \(port); type commands, Ctrl-D to quit\n".utf8))

    // Keyboard input runs on its own thread because readLine() blocks.
    Thread.detachNewThread {
        while let line = readLine() {
            transcript?.write(">", line)
            Task { try? await connection.send(line) }
        }
        Task { await connection.close() }
    }

    for await line in await connection.lines(replay: true) {
        print(line.raw)
        fflush(stdout)
        transcript?.write("<", line.raw, at: line.time)
    }
    FileHandle.standardError.write(Data("[disconnected]\n".utf8))

case "send":
    guard args.count >= 3 else { usage() }
    let port = args[1]
    let text = args.dropFirst(2).joined(separator: " ")
    let connection: WinderConnection
    do { connection = WinderConnection(transport: try makeTransport(port, banner: false)) } catch { fail("cannot open \(port): \(error)") }
    do {
        for line in try await connection.collect(text) where !isPeriodic(line.message) { print(line.raw) }
    } catch {
        fail("\(error)")
    }
    await connection.close()

default:
    usage()
}

func isPeriodic(_ message: WinderMessage) -> Bool {
    switch message {
    case .status, .tensionPlot: true
    default: false
    }
}
