import Testing
import Foundation
import Darwin
@testable import OpenWinderKit

/// A pseudo-terminal pair: `master` plays the Teensy, the slave path is opened by `SerialTransport`.
final class VirtualSerialPort {
    let master: Int32
    private let slave: Int32
    let path: String

    init() throws {
        var m: Int32 = 0, s: Int32 = 0
        guard openpty(&m, &s, nil, nil, nil) == 0 else { throw WinderTransportError.openFailed(path: "openpty", errno: errno) }
        master = m
        slave = s
        path = String(cString: ttyname(s))
        let flags = fcntl(m, F_GETFL)
        _ = fcntl(m, F_SETFL, flags | O_NONBLOCK)
    }

    deinit {
        Darwin.close(master)
        Darwin.close(slave)
    }

    /// What the "device" prints.
    func deviceWrites(_ text: String) {
        let bytes = Array(text.utf8)
        _ = bytes.withUnsafeBytes { Darwin.write(master, $0.baseAddress, $0.count) }
    }

    /// What the app has sent, waiting up to `timeout` for at least `count` bytes.
    func deviceReads(atLeast count: Int, timeout: TimeInterval = 2) -> String {
        var collected = [UInt8]()
        let deadline = Date().addingTimeInterval(timeout)
        while collected.count < count && Date() < deadline {
            var pfd = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
            _ = poll(&pfd, 1, 50)
            var buf = [UInt8](repeating: 0, count: 256)
            let n = buf.withUnsafeMutableBytes { Darwin.read(master, $0.baseAddress, $0.count) }
            if n > 0 { collected += buf[0..<n] }
        }
        return String(decoding: collected, as: UTF8.self)
    }
}

@Suite("SerialTransport", .serialized)
struct SerialTransportTests {
    @Test func receivesTextFromTheDevice() async throws {
        let port = try VirtualSerialPort()
        let transport = try SerialTransport(path: port.path)
        let connection = WinderConnection(transport: transport)
        let stream = await connection.lines()

        port.deviceWrites("Open Winder Ready\r\nOK dir=cw\r\n")

        var seen = [WinderMessage]()
        for await line in stream {
            seen.append(line.message)
            if seen.count == 2 { break }
        }
        #expect(seen == [.info("Open Winder Ready"), .ok("dir=cw")])
        await connection.close()
    }

    @Test func sendsCommandsWithNewline() async throws {
        let port = try VirtualSerialPort()
        let transport = try SerialTransport(path: port.path)
        let connection = WinderConnection(transport: transport)

        try await connection.send("rpm 500")
        try await connection.send("stat")

        let sent = port.deviceReads(atLeast: "rpm 500\nstat\n".utf8.count)
        #expect(sent.replacingOccurrences(of: "\r\n", with: "\n") == "rpm 500\nstat\n")
        await connection.close()
    }

    @Test func requestAcrossARealPort() async throws {
        let port = try VirtualSerialPort()
        let transport = try SerialTransport(path: port.path)
        let connection = WinderConnection(transport: transport)

        async let reply = connection.request("rpm 500", timeout: .seconds(3))
        _ = port.deviceReads(atLeast: 8)
        port.deviceWrites("STATUS state=READY turns=0 total=10\nOK rpm=500\n")
        #expect(try await reply == "rpm=500")
        await connection.close()
    }

    @Test func largeBurstArrivesIntact() async throws {
        let port = try VirtualSerialPort()
        let transport = try SerialTransport(path: port.path)
        let connection = WinderConnection(transport: transport)
        let stream = await connection.lines()

        let expected = (0..<200).map { "line \($0) " + String(repeating: "x", count: 40) }
        // Write in pieces so the pty buffer never fills.
        Task.detached {
            for chunk in stride(from: 0, to: expected.count, by: 20) {
                port.deviceWrites(expected[chunk..<min(chunk + 20, expected.count)].joined(separator: "\n") + "\n")
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        var got = [String]()
        for await line in stream {
            got.append(line.raw)
            if got.count == expected.count { break }
        }
        #expect(got == expected)
        await connection.close()
    }

    @Test func closingFinishesTheStream() async throws {
        let port = try VirtualSerialPort()
        let transport = try SerialTransport(path: port.path)
        let connection = WinderConnection(transport: transport)
        let stream = await connection.lines()
        await connection.close()
        var count = 0
        for await _ in stream { count += 1 }
        #expect(count == 0)
        await #expect(throws: WinderTransportError.closed) { try await transport.send(Data("x".utf8)) }
    }

    @Test func portIsExclusive() throws {
        let port = try VirtualSerialPort()
        let first = try SerialTransport(path: port.path)
        #expect(throws: WinderTransportError.openFailed(path: port.path, errno: EBUSY)) {
            try SerialTransport(path: port.path)
        }
        withExtendedLifetime(first) {}
    }

    @Test func openingAMissingPortFailsClearly() {
        #expect(throws: WinderTransportError.openFailed(path: "/dev/cu.does-not-exist", errno: ENOENT)) {
            try SerialTransport(path: "/dev/cu.does-not-exist")
        }
    }

    @Test func discoveryListsUSBSerialDevicesOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("owk-dev-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["cu.usbmodem1401", "tty.usbmodem1401", "cu.Bluetooth-Incoming-Port", "cu.usbserial-A1", "null"] {
            FileManager.default.createFile(atPath: dir.appendingPathComponent(name).path, contents: nil)
        }
        let found = SerialPortDiscovery.candidatePorts(devDirectory: dir.path).map { ($0 as NSString).lastPathComponent }
        #expect(found == ["cu.usbmodem1401", "cu.usbserial-A1"])
    }
}
