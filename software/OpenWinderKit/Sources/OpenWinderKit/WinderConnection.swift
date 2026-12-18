import Foundation

public enum WinderError: Error, Equatable, Sendable {
    /// The winder answered `ERR <text>`.
    case device(String)
    /// No `OK`/`ERR` arrived in time.
    case timeout(command: String)
    /// The link closed before the winder answered.
    case disconnected
    /// Another `request` is still waiting; requests must not overlap.
    case requestInProgress
    /// The command contains a line break, which would send two commands.
    case invalidCommand
}

/// A session with a winder over any `WinderTransport`.
///
/// It frames and classifies incoming lines, broadcasts them to subscribers, and offers
/// request/response for the commands that answer with one `OK`/`ERR` line.
///
/// The firmware is not a request/response protocol: status and plot lines arrive on their own and a few
/// commands (`stat`, `help`, `saved`, `recipes`) print many lines with no final `OK`. Use `request` for the
/// single-reply commands and `collect` for the multi-line ones. Both assume nothing else is commanding
/// the winder at the same moment, because the first `OK`/`ERR` that arrives is taken as the reply.
public actor WinderConnection {
    private let transport: any WinderTransport
    private var framer = LineFramer()
    private var pump: Task<Void, Never>?
    private var subscribers = [UUID: AsyncStream<ReceivedLine>.Continuation]()
    private var recent = [ReceivedLine]()
    private let recentLimit: Int
    private var requestInFlight = false

    public private(set) var isConnected = true

    /// Starts reading from `transport` immediately.
    public init(transport: any WinderTransport, recentLineLimit: Int = 1000) {
        self.transport = transport
        self.recentLimit = recentLineLimit
        Task { await self.startPump() }
    }

    private func startPump() {
        guard pump == nil else { return }
        let incoming = transport.incoming
        pump = Task { [weak self] in
            for await chunk in incoming {
                await self?.receive(chunk)
            }
            await self?.linkEnded()
        }
    }

    private func receive(_ chunk: Data) {
        for raw in framer.push(chunk) {
            let line = ReceivedLine(raw: raw, message: WinderParser.parse(raw))
            recent.append(line)
            if recent.count > recentLimit { recent.removeFirst(recent.count - recentLimit) }
            for continuation in subscribers.values { continuation.yield(line) }
        }
    }

    private func linkEnded() {
        isConnected = false
        for continuation in subscribers.values { continuation.finish() }
        subscribers.removeAll()
    }

    /// A stream of every line from now on. With `replay`, it first yields the most recent lines already
    /// received (for example the power-up banner). The stream finishes when the link closes.
    public func lines(replay: Bool = false) -> AsyncStream<ReceivedLine> {
        let (stream, continuation) = AsyncStream<ReceivedLine>.makeStream(bufferingPolicy: .unbounded)
        if replay { for line in recent { continuation.yield(line) } }
        guard isConnected else {
            continuation.finish()
            return stream
        }
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        return stream
    }

    private func subscribe() -> (UUID, AsyncStream<ReceivedLine>) {
        let id = UUID()
        let (stream, continuation) = AsyncStream<ReceivedLine>.makeStream(bufferingPolicy: .unbounded)
        if isConnected { subscribers[id] = continuation } else { continuation.finish() }
        return (id, stream)
    }

    private func unsubscribe(_ id: UUID) {
        subscribers.removeValue(forKey: id)?.finish()
    }

    /// Sends one command line (a newline is added). Does not wait for a reply.
    public func send(_ command: String) async throws {
        guard !command.contains("\n"), !command.contains("\r") else { throw WinderError.invalidCommand }
        guard isConnected else { throw WinderError.disconnected }
        try await transport.send(Data((command + "\n").utf8))
    }

    /// Sends a command and returns the text of its `OK` reply, or throws `WinderError.device` for `ERR`.
    public func request(_ command: String, timeout: Duration = .seconds(3)) async throws -> String {
        guard !requestInFlight else { throw WinderError.requestInProgress }
        requestInFlight = true
        defer { requestInFlight = false }

        let (id, stream) = subscribe()
        defer { unsubscribe(id) }

        try await send(command)

        return try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                for await line in stream {
                    switch line.message {
                    case .ok(let text): return text
                    case .error(let text): throw WinderError.device(text)
                    default: continue
                    }
                }
                throw WinderError.disconnected
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw WinderError.timeout(command: command)
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    /// Sends a command and gathers every line until the winder has been quiet for `quietFor`.
    /// For multi-line commands such as `stat`, `help`, `saved` and `recipes`. Periodic STATUS and plot
    /// lines that arrive meanwhile are included. Waits up to `timeout` for the first line and throws
    /// `WinderError.timeout` if none comes, or if lines keep arriving past `timeout` in total.
    public func collect(
        _ command: String,
        quietFor: Duration = .milliseconds(400),
        timeout: Duration = .seconds(5)
    ) async throws -> [ReceivedLine] {
        guard !requestInFlight else { throw WinderError.requestInProgress }
        requestInFlight = true
        defer { requestInFlight = false }

        let (id, stream) = subscribe()
        defer { unsubscribe(id) }

        let clock = ContinuousClock()
        let collector = LineCollector(now: clock.now)
        let reader = Task {
            for await line in stream { collector.add(line, at: clock.now) }
            collector.finish()
        }
        defer { reader.cancel() }

        try await send(command)
        let deadline = clock.now.advanced(by: timeout)

        while true {
            try await Task.sleep(for: .milliseconds(20))
            let snap = collector.snapshot()
            if snap.finished { return snap.lines }
            if !snap.lines.isEmpty, clock.now - snap.lastLineAt >= quietFor { return snap.lines }
            if clock.now >= deadline { throw WinderError.timeout(command: command) }
        }
    }

    /// Closes the link and finishes every stream.
    public func close() async {
        pump?.cancel()
        await transport.close()
        linkEnded()
    }
}

/// Thread-safe accumulator used by `WinderConnection.collect`.
private final class LineCollector: @unchecked Sendable {
    struct Snapshot { var lines: [ReceivedLine]; var lastLineAt: ContinuousClock.Instant; var finished: Bool }

    private let lock = NSLock()
    private var state: Snapshot

    init(now: ContinuousClock.Instant) {
        state = Snapshot(lines: [], lastLineAt: now, finished: false)
    }

    func add(_ line: ReceivedLine, at time: ContinuousClock.Instant) {
        lock.lock(); defer { lock.unlock() }
        state.lines.append(line)
        state.lastLineAt = time
    }

    func finish() {
        lock.lock(); defer { lock.unlock() }
        state.finished = true
    }

    func snapshot() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        return state
    }
}
