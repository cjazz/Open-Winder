import Foundation
import Testing
@testable import OpenWinderKit

@Suite struct TraversePatternTests {
    @Test func recorderCountsTurnsAcrossSmallTicks() {
        var recorder = PatternRecorder()
        for _ in 0..<250 { recorder.advance(turns: 0.1, toward: 0.5, maxStep: 0.2) }
        #expect(recorder.turns == 25)
        #expect(recorder.pattern.positions.allSatisfy { $0 == 0.5 })
    }

    @Test func guideNeverMovesFasterThanTheLimit() {
        var recorder = PatternRecorder()
        recorder.advance(turns: 1, toward: 0, maxStep: 0.2)
        recorder.advance(turns: 3, toward: 1, maxStep: 0.2)   // finger jumps across
        #expect(abs(recorder.guide - 0.6) < 1e-9)
        #expect(recorder.pattern.fastestStep <= 0.2 + 1e-9)
    }

    @Test func recorderIgnoresNonsense() {
        var recorder = PatternRecorder()
        recorder.advance(turns: .infinity, toward: 0.5, maxStep: 0.2)
        recorder.advance(turns: 1, toward: .nan, maxStep: 0.2)
        recorder.advance(turns: 1, toward: 0.5, maxStep: 0)
        #expect(recorder.turns == 0)
        recorder.advance(turns: 1, toward: 7, maxStep: 0.2)
        #expect(recorder.guide == 1)
    }

    @Test func repeatingPlaysBackAndForthWithoutJumps() {
        let pattern = TraversePattern(positions: [0, 0.1, 0.2])
        #expect(pattern.positions(forTurns: 7) == [0, 0.1, 0.2, 0.1, 0, 0.1, 0.2])
        #expect(pattern.positions(forTurns: 0).isEmpty)
    }

    @Test func turnaroundsIgnoreSmallWobbles() {
        let pattern = TraversePattern(positions: [0.1, 0.5, 0.49, 0.9, 0.4, 0.41, 0.2, 0.8, 0.5])
        let found = pattern.turnarounds()
        #expect(found.top == [0.9, 0.8])
        #expect(found.bottom == [0.2])
    }

    @Test func savesAndLoads() throws {
        let pattern = TraversePattern(positions: [0, 0.25, 1])
        let data = try JSONEncoder().encode(pattern)
        #expect(try JSONDecoder().decode(TraversePattern.self, from: data) == pattern)
    }

    @Test(arguments: [#"{"version":2,"positions":[0,1]}"#, #"{"version":1,"positions":[0,1.5]}"#,
                      #"{"version":1,"positions":[0.5]}"#, #"{"positions":[0,1]}"#])
    func rejectsBadFiles(json: String) {
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(TraversePattern.self, from: Data(json.utf8))
        }
    }

    @Test func previewKeepsEveryTurnOfWire() {
        let pattern = TraversePattern(positions: [0, 0.3, 0.6, 0.9, 0.6, 0.3, 0])
        let coil = CoilPreview(pattern: pattern, turns: 1000, widthMM: 10, wireMM: 0.071)
        let area = coil.points.reduce(0) { $0 + $1.buildMM * 0.25 }
        #expect(abs(area - 1000 * 0.071 * 0.071) < 1e-6)
    }
}
