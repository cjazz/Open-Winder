import SwiftUI
import Charts
import OpenWinderKit

/// Designs a buildup shape and previews the coil. The view model sends the shape on Start.
struct CoilShapeView: View {
    @ObservedObject var model: WinderViewModel

    var body: some View {
        let coil = preview(model.shape)
        let flat = preview(CoilShape())
        VStack(alignment: .leading, spacing: 12) {
            Label("Start sends this shape to the winder. Winding it needs firmware with the shape command.",
                  systemImage: "info.circle")
                .foregroundStyle(.secondary)
            controls
            if coil.points.isEmpty {
                Text("Enter turns, space, width and wire above zero, with space no wider than the winding width.")
                    .foregroundStyle(.red)
            } else {
                Text("Side view (mm)").font(.headline)
                CoilChart(coil: coil, flat: flat, widthMM: model.coilWidthMM)
                Text(String(format: "Build per side: %.2f mm thickest, %.2f mm thinnest (flat: %.2f mm)",
                            coil.maxBuildMM, coil.minBuildMM, flat.maxBuildMM))
                    .monospacedDigit()
                Text("Uses Turns and Space from the Job settings. Shows where turns land, not how the wire settles; soft zones and chaos are left out. Check real coils with calipers.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func preview(_ shape: CoilShape) -> CoilPreview {
        CoilPreview(shape: shape, turns: model.turns, widthMM: model.coilWidthMM,
                    spaceMM: model.spaceMM, wireMM: model.wireMM)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Shape", selection: $model.shape.kind) {
                Text("Flat").tag(CoilShape.Kind.flat)
                Text("Hump").tag(CoilShape.Kind.hump)
                Text("Heavy ends").tag(CoilShape.Kind.heavyEnds)
            }
            .pickerStyle(.segmented)
            slider("Amount", value: $model.shape.amountPercent, in: CoilShape.amountRange,
                   text: String(format: "%.0f %%", model.shape.amountPercent))
            slider(model.shape.kind == .heavyEnds ? "Thinnest point" : "Peak position", value: $model.shape.peak, in: CoilShape.peakRange,
                   text: String(format: "%.0f %% from bottom", model.shape.peak * 100))
            HStack {
                Text("Winding width (mm)")
                TextField("Winding width (mm)", value: $model.coilWidthMM, format: .number)
                    .frame(width: 80)
                Text("Wire diameter (mm)").padding(.leading, 16)
                TextField("Wire diameter (mm)", value: $model.wireMM, format: .number.precision(.fractionLength(3)))
                    .frame(width: 80)
            }
        }
    }

    private func slider(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>,
                        text: String) -> some View {
        HStack {
            Text(title).frame(width: 100, alignment: .leading)
            Slider(value: value, in: range)
            Text(text).monospacedDigit().frame(width: 130, alignment: .trailing)
        }
        .disabled(model.shape.kind == .flat)
    }
}
