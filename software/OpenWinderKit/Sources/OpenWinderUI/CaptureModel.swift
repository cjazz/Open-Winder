import Foundation
import OpenWinderKit

/// State of the trackpad capture. Kept apart from the winder's view model because it
/// changes many times a second while recording.
@MainActor
final class CaptureModel: ObservableObject {
    @Published private(set) var recorder = PatternRecorder()
    /// A pattern opened from a file, shown until the next recording replaces it.
    @Published private(set) var opened: TraversePattern?
    @Published private(set) var isRecording = false
    @Published var errorMessage: String?

    /// Fastest guide movement, in mm per turn.
    static let speedLimitMM = 2.5

    private var finger = 0.0
    private var clock: Task<Void, Never>?

    var pattern: TraversePattern { opened ?? recorder.pattern }

    /// Call while the finger is down. Turns advance at `rpm` until `lift`.
    func press(at position: Double, rpm: Int, widthMM: Double) {
        finger = position
        guard clock == nil, widthMM > 0 else { return }
        if opened != nil { clear() }
        isRecording = true
        let turnsPerSecond = Double(min(max(rpm, 1), 1500)) / 60
        let maxStep = Self.speedLimitMM / widthMM
        clock = Task { [weak self] in
            var last = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                guard let self, !Task.isCancelled else { return }
                let now = ContinuousClock.now
                let elapsed = (now - last) / .seconds(1)
                last = now
                recorder.advance(turns: elapsed * turnsPerSecond, toward: finger, maxStep: maxStep)
            }
        }
    }

    func lift() {
        clock?.cancel()
        clock = nil
        isRecording = false
    }

    func clear() {
        lift()
        recorder = PatternRecorder()
        opened = nil
        errorMessage = nil
    }

    func save(to url: URL) {
        do {
            try JSONEncoder().encode(pattern).write(to: url, options: .atomic)
            errorMessage = nil
        } catch {
            errorMessage = "Could not save: \(error.localizedDescription)"
        }
    }

    func open(_ url: URL) {
        do {
            let loaded = try JSONDecoder().decode(TraversePattern.self, from: Data(contentsOf: url))
            clear()
            opened = loaded
        } catch {
            errorMessage = "\(url.lastPathComponent) is not a traverse pattern."
        }
    }
}
