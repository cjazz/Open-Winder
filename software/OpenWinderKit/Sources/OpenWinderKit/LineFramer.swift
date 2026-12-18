import Foundation

/// Splits a byte stream into text lines.
///
/// Lines end at LF; a CR before the LF is dropped. Bytes that are not valid UTF-8 are replaced
/// rather than rejected, so one corrupted byte never loses a whole line. A line longer than
/// `maxLineLength` is discarded up to its next newline and counted in `overflowedLines`, which
/// keeps a missing newline from growing the buffer without bound.
public struct LineFramer: Sendable {
    public let maxLineLength: Int
    public private(set) var overflowedLines = 0

    private var buffer = [UInt8]()
    private var discarding = false

    public init(maxLineLength: Int = 4096) {
        self.maxLineLength = maxLineLength
    }

    /// Feeds received bytes and returns the lines they completed, oldest first.
    public mutating func push(_ data: Data) -> [String] {
        var lines = [String]()
        for byte in data {
            if byte == 0x0A {
                if discarding {
                    discarding = false
                } else {
                    if buffer.last == 0x0D { buffer.removeLast() }
                    lines.append(String(decoding: buffer, as: UTF8.self))
                }
                buffer.removeAll(keepingCapacity: true)
            } else if !discarding {
                buffer.append(byte)
                if buffer.count > maxLineLength {
                    discarding = true
                    overflowedLines += 1
                    buffer.removeAll(keepingCapacity: true)
                }
            }
        }
        return lines
    }

    /// Bytes received since the last newline (for example a prompt with no line ending yet).
    public var pendingText: String { String(decoding: buffer, as: UTF8.self) }
}
