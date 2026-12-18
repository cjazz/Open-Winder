import Foundation
import Darwin

/// A POSIX serial port (termios), for the Teensy 4.1's USB serial device.
///
/// The Teensy runs its USB serial at full USB speed whatever baud rate is set, and only talks while
/// the host holds DTR. Opening a tty on macOS asserts DTR, so no extra step is needed. The port is
/// opened exclusively, so the Arduino Serial Monitor (or a second copy of the app) cannot read from
/// it at the same time.
public final class SerialTransport: WinderTransport, @unchecked Sendable {
    public let path: String
    public let incoming: AsyncStream<Data>

    private let fd: Int32
    private let queue: DispatchQueue
    private let readSource: DispatchSourceRead
    private let continuation: AsyncStream<Data>.Continuation
    private let writeLock = NSLock()
    private let closeLock = NSLock()
    private var closed = false

    /// Opens and configures `path` as raw 8N1 at `baudRate`, no flow control.
    public init(path: String, baudRate: Int = 115_200) throws {
        let descriptor = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard descriptor >= 0 else {
            throw WinderTransportError.openFailed(path: path, errno: errno)
        }

        var settings = termios()
        guard tcgetattr(descriptor, &settings) == 0 else {
            let e = errno
            Darwin.close(descriptor)
            throw WinderTransportError.configureFailed(errno: e)
        }
        cfmakeraw(&settings)
        cfsetspeed(&settings, speed_t(baudRate))
        settings.c_cflag |= tcflag_t(CLOCAL | CREAD)
        settings.c_cflag &= ~tcflag_t(CRTSCTS)
        guard tcsetattr(descriptor, TCSANOW, &settings) == 0 else {
            let e = errno
            Darwin.close(descriptor)
            throw WinderTransportError.configureFailed(errno: e)
        }
        tcflush(descriptor, TCIOFLUSH)

        // Exclusive access. TIOCEXCL makes the tty driver refuse other open() calls (real USB serial
        // devices honour it; pseudo-terminals do not). flock() additionally stops other programs that
        // also take a lock, and fails here if one already holds the port.
        _ = ioctl(descriptor, UInt(TIOCEXCL))
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(descriptor)
            throw WinderTransportError.openFailed(path: path, errno: EBUSY)
        }

        let (stream, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .unbounded)
        self.path = path
        self.fd = descriptor
        self.incoming = stream
        self.continuation = continuation
        self.queue = DispatchQueue(label: "OpenWinderKit.SerialTransport.read")
        self.readSource = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)

        readSource.setEventHandler { [weak self] in self?.drain() }
        // The descriptor is closed in close(), after the source is cancelled.
        readSource.resume()
    }

    deinit { shutdown() }

    private func drain() {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                continuation.yield(Data(buffer[0..<n]))
                if n < buffer.count { return }
            } else if n == 0 {
                shutdown()   // end of file: the device went away
                return
            } else {
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { return }
                shutdown()   // EIO, ENXIO, ...: the device went away
                return
            }
        }
    }

    public func send(_ data: Data) async throws {
        try writeAll(data)
    }

    /// Blocking write of the whole buffer (commands are a few bytes), serialised so two writers never interleave.
    private func writeAll(_ data: Data) throws {
        try writeLock.withLock {
            let isClosed = closeLock.withLock { closed }
            if isClosed { throw WinderTransportError.closed }

            var offset = 0
            let deadline = Date().addingTimeInterval(2)
            try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                while offset < raw.count {
                    let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                    if n > 0 {
                        offset += n
                    } else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) {
                        if Date() > deadline { throw WinderTransportError.writeTimedOut }
                        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        _ = poll(&pfd, 1, 100)
                    } else {
                        throw WinderTransportError.writeFailed(errno: errno)
                    }
                }
            }
        }
    }

    public func close() async { shutdown() }

    private func shutdown() {
        let alreadyClosed = closeLock.withLock { () -> Bool in
            if closed { return true }
            closed = true
            return false
        }
        if alreadyClosed { return }

        let descriptor = fd
        readSource.setCancelHandler { Darwin.close(descriptor) }
        readSource.cancel()
        continuation.finish()
    }
}

/// Finds USB serial devices that could be the winder.
public enum SerialPortDiscovery {
    /// Call-out device paths for USB serial adapters, sorted. A Teensy 4.1 appears as
    /// `/dev/cu.usbmodem…`. Use the `cu.` (call-out) device, not `tty.`.
    public static func candidatePorts(devDirectory: String = "/dev") -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: devDirectory)) ?? []
        return names
            .filter { $0.hasPrefix("cu.usbmodem") || $0.hasPrefix("cu.usbserial") }
            .sorted()
            .map { devDirectory + "/" + $0 }
    }
}
