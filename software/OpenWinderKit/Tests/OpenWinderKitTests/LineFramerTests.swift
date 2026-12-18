import Testing
import Foundation
@testable import OpenWinderKit

@Suite("LineFramer")
struct LineFramerTests {
    @Test func splitsLinesAcrossChunks() {
        var framer = LineFramer()
        #expect(framer.push(Data("OK di".utf8)) == [])
        #expect(framer.push(Data("r=cw\nOK rpm=5".utf8)) == ["OK dir=cw"])
        #expect(framer.pendingText == "OK rpm=5")
        #expect(framer.push(Data("00\n".utf8)) == ["OK rpm=500"])
        #expect(framer.pendingText == "")
    }

    @Test func dropsCarriageReturnAndKeepsBlankLines() {
        var framer = LineFramer()
        #expect(framer.push(Data("one\r\n\r\ntwo\n".utf8)) == ["one", "", "two"])
    }

    @Test func manyLinesInOneChunk() {
        var framer = LineFramer()
        #expect(framer.push(Data("a\nb\nc\n".utf8)) == ["a", "b", "c"])
    }

    @Test func invalidUTF8IsReplacedNotDropped() {
        var framer = LineFramer()
        let lines = framer.push(Data([0x4F, 0x4B, 0xFF, 0x0A]))
        #expect(lines.count == 1)
        #expect(lines[0].hasPrefix("OK"))
    }

    @Test func overlongLineIsDiscardedUntilNextNewline() {
        var framer = LineFramer(maxLineLength: 8)
        let lines = framer.push(Data("0123456789ABCDEF\nOK\n".utf8))
        #expect(lines == ["OK"])
        #expect(framer.overflowedLines == 1)
    }
}
