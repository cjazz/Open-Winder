import SwiftUI
import Charts
import UniformTypeIdentifiers
import OpenWinderKit

/// Records a hand-made traverse pattern by dragging, and previews the coil it
/// would make. Nothing here is sent to the winder.
struct CaptureView: View {
    @ObservedObject var model: WinderViewModel
    @ObservedObject var capture: CaptureModel

    var body: some View {
        let pattern = capture.pattern
        VStack(alignment: .leading, spacing: 10) {
            Label("Drag side to side on the pad; turns count at the job's RPM while you hold. The winder can't play patterns yet.",
                  systemImage: "info.circle")
                .foregroundStyle(.secondary)
            pad
            buttons(pattern)
            if let message = capture.errorMessage {
                Text(message).foregroundStyle(.red)
            }
            if pattern.positions.count > 1 {
                trace(pattern)
                // The coil is redrawn when you let go, to keep recording smooth.
                if !capture.isRecording { results(pattern) }
            }
        }
        .onDisappear { capture.lift() }
    }

    private var pad: some View {
        GeometryReader { area in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(.quaternary)
                Text("BOTTOM").font(.caption).foregroundStyle(.secondary).padding(.leading, 8)
                Text("TOP").font(.caption).foregroundStyle(.secondary).padding(.trailing, 8)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                if capture.recorder.turns > 0 {
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: 3)
                        .offset(x: capture.recorder.guide * (area.size.width - 3))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    capture.press(at: min(max(drag.location.x / area.size.width, 0), 1),
                                  rpm: model.rpm, widthMM: model.coilWidthMM)
                }
                .onEnded { _ in capture.lift() })
        }
        .frame(height: 70)
    }

    private func buttons(_ pattern: TraversePattern) -> some View {
        HStack {
            Text(capture.opened == nil ? "\(capture.recorder.turns) turns recorded"
                                       : "\(pattern.positions.count - 1) turns from file")
                .monospacedDigit()
            Spacer()
            Button("Open…", action: openPattern)
            Button("Save…", action: savePattern)
                .disabled(pattern.positions.count < 2 || capture.isRecording)
            Button("Clear") { capture.clear() }
                .disabled(pattern.positions.isEmpty)
        }
    }

    /// The newest part of the recording: position against turns.
    private func trace(_ pattern: TraversePattern) -> some View {
        let shown = 400
        let first = max(pattern.positions.count - shown, 0)
        return Chart(Array(pattern.positions.enumerated().dropFirst(first)), id: \.offset) { turn, x in
            LineMark(x: .value("Turn", turn), y: .value("Position (mm)", x * model.coilWidthMM))
        }
        .chartXScale(domain: first...max(pattern.positions.count - 1, first + 1))
        .chartYScale(domain: 0...max(model.coilWidthMM, 0.1))
        .frame(height: 90)
    }

    @ViewBuilder private func results(_ pattern: TraversePattern) -> some View {
        let coil = CoilPreview(pattern: pattern, turns: model.turns,
                               widthMM: model.coilWidthMM, wireMM: model.wireMM)
        let flat = CoilPreview(shape: CoilShape(), turns: model.turns, widthMM: model.coilWidthMM,
                               spaceMM: model.spaceMM, wireMM: model.wireMM)
        if !coil.points.isEmpty {
            Text(summary(pattern)).monospacedDigit()
            if pattern.positions.count <= 100 {
                Label("Short recording: it repeats many times over the job. Hold and sweep longer (at 500 RPM, a minute is 500 turns).",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            CoilChart(coil: coil, flat: flat, widthMM: model.coilWidthMM)
            Text("Predicted coil for the job's \(model.turns) turns, playing the recording forwards and backwards. Dashed: a flat coil. Build per side: \(coil.maxBuildMM, specifier: "%.2f") mm thickest, \(coil.minBuildMM, specifier: "%.2f") mm thinnest.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Figures that describe the hand movement, and how often it would reverse.
    private func summary(_ pattern: TraversePattern) -> String {
        let turned = pattern.turnarounds()
        let count = turned.top.count + turned.bottom.count
        let recorded = pattern.positions.count - 1
        guard count > 0, recorded > 0 else { return "No turnarounds yet: sweep back and forth." }
        func range(_ values: [Double]) -> String {
            guard let low = values.min(), let high = values.max() else { return "–" }
            return String(format: "%.1f–%.1f mm", low * model.coilWidthMM, high * model.coilWidthMM)
        }
        return String(format: "%.1f turns per pass, fastest %.2f mm/turn, about %d reversals in the job\n",
                      Double(recorded) / Double(count), pattern.fastestStep * model.coilWidthMM,
                      Int((Double(count) / Double(recorded) * Double(model.turns)).rounded()))
            + "Turnarounds: top \(range(turned.top)), bottom \(range(turned.bottom))"
    }

    private func openPattern() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url { capture.open(url) }
    }

    private func savePattern() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "traverse-pattern.json"
        if panel.runModal() == .OK, let url = panel.url { capture.save(to: url) }
    }
}
