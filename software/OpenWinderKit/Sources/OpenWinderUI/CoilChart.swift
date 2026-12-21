import SwiftUI
import Charts
import OpenWinderKit

/// The coil from the side: wire build mirrored above and below the bobbin core,
/// with a flat coil of the same turns dashed for comparison.
struct CoilChart: View {
    let coil: CoilPreview
    let flat: CoilPreview
    let widthMM: Double

    var body: some View {
        let core = 1.0
        Chart {
            RectangleMark(xStart: .value("Position", 0), xEnd: .value("Position", widthMM),
                          yStart: .value("Height", -core), yEnd: .value("Height", core))
                .foregroundStyle(.gray.opacity(0.35))
            ForEach([1.0, -1.0], id: \.self) { side in
                ForEach(coil.points) { point in
                    AreaMark(x: .value("Position", point.positionMM),
                             yStart: .value("Height", side * core),
                             yEnd: .value("Height", side * (core + point.buildMM)),
                             series: .value("Side", side > 0 ? "top" : "bottom"))
                        .foregroundStyle(Color(red: 0.76, green: 0.45, blue: 0.24))
                }
                ForEach(flat.points) { point in
                    LineMark(x: .value("Position", point.positionMM),
                             y: .value("Height", side * (core + point.buildMM)),
                             series: .value("Side", side > 0 ? "flat top" : "flat bottom"))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .chartXScale(domain: 0...max(widthMM, 0.1))
        .frame(minHeight: 180, maxHeight: 260)
    }
}
