import Testing
@testable import OpenWinderKit

@Suite struct CoilShapeTests {
    private func preview(_ shape: CoilShape, turns: Int = 8000) -> CoilPreview {
        CoilPreview(shape: shape, turns: turns, widthMM: 10, spaceMM: 0.071, wireMM: 0.071)
    }

    @Test func weightsFollowShapeAndAmount() {
        let hump = CoilShape(kind: .hump, amountPercent: 50, peak: 0.3)
        #expect(abs(hump.weight(at: 0.3) - 1.5) < 1e-9)
        #expect(abs(hump.weight(at: 0) - 1) < 1e-9)
        #expect(abs(hump.weight(at: 1) - 1) < 1e-9)

        let ends = CoilShape(kind: .heavyEnds, amountPercent: 50)
        #expect(abs(ends.weight(at: 0) - 1.5) < 1e-9)
        #expect(abs(ends.weight(at: 0.5) - 1) < 1e-9)

        #expect(CoilShape(kind: .flat, amountPercent: 150).weight(at: 0.4) == 1)
    }

    @Test func settingsAreClamped() {
        var shape = CoilShape(kind: .hump, amountPercent: 900, peak: 0)
        #expect(shape.amountPercent == 200)
        #expect(shape.peak == 0.2)
        shape.amountPercent = -5
        #expect(shape.amountPercent == 0)
    }

    @Test func humpIsThickestAtItsPeak() {
        let coil = preview(CoilShape(kind: .hump, amountPercent: 80, peak: 0.7))
        let thickest = coil.points.max { $0.buildMM < $1.buildMM }!
        #expect(abs(thickest.positionMM - 7) < 1)
        #expect(coil.maxBuildMM > coil.minBuildMM * 1.5)
    }

    @Test func everyTurnEndsUpInTheCoil() {
        for kind in CoilShape.Kind.allCases {
            let coil = preview(CoilShape(kind: kind, amountPercent: 100))
            let area = coil.points.reduce(0) { $0 + $1.buildMM * 0.25 }
            #expect(abs(area - 8000 * 0.071 * 0.071) < 1e-6)
        }
    }

    @Test func shapingKeepsTheNumberOfPasses() {
        func reversals(_ shape: CoilShape) -> Int {
            let p = CoilPreview.positions(shape: shape, turns: 8000, widthMM: 10, spaceMM: 0.071)
            let steps = zip(p.dropFirst(), p).map { $0 - $1 > 0 }
            return zip(steps.dropFirst(), steps).filter { $0 != $1 }.count
        }
        let flat = reversals(CoilShape())
        #expect(abs(reversals(CoilShape(kind: .hump, amountPercent: 100)) - flat) <= 2)
    }

    @Test func impossibleInputsGiveAnEmptyPreview() {
        #expect(CoilPreview(shape: CoilShape(), turns: 0, widthMM: 10, spaceMM: 0.07, wireMM: 0.07).points.isEmpty)
        #expect(CoilPreview(shape: CoilShape(), turns: 100, widthMM: 0, spaceMM: 0.07, wireMM: 0.07).points.isEmpty)
        #expect(CoilPreview(shape: CoilShape(), turns: 100, widthMM: 10, spaceMM: -1, wireMM: 0.07).points.isEmpty)
        #expect(CoilPreview.positions(shape: CoilShape(), turns: .max, widthMM: 10, spaceMM: 0.07).count == CoilPreview.maxTurns)
    }
}
