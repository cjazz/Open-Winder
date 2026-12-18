import Foundation

/// Errors from the byte link to the winder.
public enum WinderTransportError: Error, Equatable, Sendable {
    case openFailed(path: String, errno: Int32)
    case configureFailed(errno: Int32)
    case writeFailed(errno: Int32)
    case writeTimedOut
    case closed
}

/// A bidirectional byte link to a winder: a real serial port, a simulator, or a recorded replay.
///
/// Everything above this layer (framing, parsing, requests) works on any transport, so the app and
/// tests never need hardware.
public protocol WinderTransport: Sendable {
    /// Chunks of received bytes, in order. The stream finishes when the link closes or the
    /// device disappears (for example the USB cable is pulled).
    var incoming: AsyncStream<Data> { get }

    /// Writes all of `data`, or throws.
    func send(_ data: Data) async throws

    /// Closes the link. Safe to call more than once.
    func close() async
}
