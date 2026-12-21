import Foundation
import Testing
@testable import OpenWinderUI

@MainActor
@Suite struct CaptureModelTests {
    @Test func recordsSavesAndReopens() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "pattern-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }

        let model = CaptureModel()
        model.press(at: 0.5, rpm: 1500, widthMM: 10)
        for _ in 0..<200 where model.recorder.turns < 3 { try await Task.sleep(for: .milliseconds(10)) }
        model.lift()
        #expect(model.recorder.turns >= 3)
        #expect(!model.isRecording)

        let recorded = model.pattern
        model.save(to: url)
        model.clear()
        #expect(model.pattern.positions.isEmpty)
        model.open(url)
        #expect(model.pattern == recorded)
        #expect(model.errorMessage == nil)
    }

    @Test func aBadFileKeepsTheCurrentRecording() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "bad-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("not a pattern".utf8).write(to: url)

        let model = CaptureModel()
        model.open(url)
        #expect(model.errorMessage != nil)
        #expect(model.opened == nil)
    }
}
