import Foundation
import XCTest
@testable import Meridian

final class SolidSketchTests: XCTestCase {
    private func recipe(_ sketch: SolidSketch = .bracket) -> ShapeRecipe {
        var recipe = ShapeRecipe(kind: "sketch")
        recipe.sketch = sketch
        return recipe
    }

    func testMixedUnitsAndSnappingInSolvedCoordinates() throws {
        XCTAssertEqual(try SketchUnit.mm.dimension(" 0.25 in "), 6.35, accuracy: 1e-10)
        XCTAssertEqual(try SketchUnit.cm.dimension("2ft"), 60.96, accuracy: 1e-10)
        XCTAssertEqual(try SketchUnit.m.dimension("3e-2"), 0.03)
        for invalid in ["", "cm", "1 px", "NaN", "2 3mm", "1e999 m"] {
            XCTAssertThrowsError(try SketchUnit.mm.dimension(invalid))
        }
        var sketch = SolidSketch.bracket
        sketch.constraints[7].value = "4 in"
        let solved = try sketch.solve()
        XCTAssertEqual(solved.degreesOfFreedom, 0)
        XCTAssertEqual(solved.points[1].x, 101.6, accuracy: 1e-4)
        XCTAssertEqual(solved.points[2].x, 101.6, accuracy: 1e-4)
        let end = try sketch.snap(V2(101.4, 0.1), grid: 1, tolerance: 0.5)
        XCTAssertEqual(end.target, .endpoint)
        XCTAssertEqual(end.point, solved.points[1])
        let mid = try sketch.snap(V2(51, 0.1), grid: 1, tolerance: 0.5)
        XCTAssertEqual(mid.target, .midpoint)
        XCTAssertEqual(mid.point.x, 50.8, accuracy: 1e-4)
        let grid = try sketch.snap(V2(15.3, 14.9), grid: 5, tolerance: 1)
        XCTAssertEqual(grid.target, .grid)
        XCTAssertEqual(grid.point, V2(15, 15))
        XCTAssertEqual(try sketch.snap(V2(12, 12), grid: 5, tolerance: 0.1).target, .none)
        XCTAssertThrowsError(try sketch.snap(.zero, grid: 0, tolerance: 1))
    }

    func testIndependentRankCoincidenceLineRelationsAndConflict() throws {
        var sketch = SolidSketch(points: [V2(0, 0), V2(40, 0), V2(41, 3), V2(42, 30), V2(12, 29)], constraints: [
            .init(.fixed, [0]), .init(.horizontal, [0, 1]), .init(.length, [0, 1], "4 cm"),
            .init(.coincident, [1, 2]), .init(.perpendicular, [0, 1, 2, 3]),
            .init(.parallel, [0, 1, 3, 4]), .init(.length, [2, 3], "30")
        ])
        let s = try sketch.solve()
        XCTAssertEqual(s.degreesOfFreedom, 1)
        XCTAssertTrue(s.status.lowercased().contains("underconstrained"))
        XCTAssertEqual(s.points[2].x, 40, accuracy: 1e-4)
        XCTAssertEqual(s.points[2].y, 0, accuracy: 1e-4)
        XCTAssertEqual(s.points[3].x, 40, accuracy: 1e-4)
        XCTAssertEqual(s.points[4].y, 30, accuracy: 1e-4)
        sketch.constraints.append(.init(.vertical, [2, 3]))
        XCTAssertGreaterThan(try sketch.solve().redundantEquations, 0)
        sketch.constraints.append(.init(.length, [1, 0], "5 cm"))
        XCTAssertThrowsError(try sketch.solve()) { error in
            XCTAssertTrue(error.localizedDescription.lowercased().contains("constraint"), "\(error)")
        }
        sketch.constraints = [.init(.parallel, [0, 1, 2, -1])]
        XCTAssertThrowsError(try sketch.solve())
        sketch.constraints = [.init(.length, [0, 1], "0 mm")]
        XCTAssertThrowsError(try sketch.solve())
    }

    func testBracketIsOneSolidWithOneThroughHoleAndCorrectVolume() throws {
        let mesh = try recipe().build()
        let report = try mesh.checkWatertight()
        XCTAssertEqual(report.shells, 1)
        XCTAssertEqual(report.eulerCharacteristic, 0, "one handle, not a blind pocket or a solid disk")
        XCTAssertEqual(report.upper.x, 0.08, accuracy: 1e-6)
        XCTAssertEqual(report.upper.y, 0.06, accuracy: 1e-6)
        XCTAssertEqual(report.lower.z, -0.003, accuracy: 1e-7)
        XCTAssertEqual(report.upper.z, 0.003, accuracy: 1e-7)
        let areaMM = 80.0 * 20 + 40 * 20 - 32 * 25 * sin(2 * Double.pi / 64)
        XCTAssertEqual(report.volume, areaMM * 6e-9, accuracy: 1e-10)
        let open = try ShapeRecipe(kind: "plane", segments: 4).build()
        XCTAssertThrowsError(try open.exportSTL())
        let touching = try Mesh.merged([Mesh.cube(), Mesh.cube().transformed(translation: V3(1, 1, 1))])
        XCTAssertThrowsError(try touching.checkWatertight())
    }

    func testCoincidentClosingPointAndInvalidProfiles() throws {
        var profile = SolidSketch(points: [V2(0, 0), V2(40, 0), V2(40, 30), V2(0, 30), V2(1, 1)],
                                  constraints: [.init(.fixed, [0]), .init(.coincident, [0, 4])], size: "5 mm")
        let solid = try recipe(profile).build().checkWatertight()
        XCTAssertEqual(solid.volume, 0.04 * 0.03 * 0.005, accuracy: 1e-10)
        profile.path = [0, 2, 1, 3]
        XCTAssertThrowsError(try recipe(profile).build())
        profile.path = [0, 1, 2, 3]
        profile.points[4] = V2(10, 10)
        profile.constraints = []
        profile.hole = .init(center: 4, radius: "10 mm")
        XCTAssertThrowsError(try recipe(profile).build(), "Tangency leaves a zero-thickness wall.")
        profile.hole?.radius = "4 mm"
        XCTAssertEqual(try recipe(profile).build().checkWatertight().eulerCharacteristic, 0)
    }

    func testSharedRegenerationPreservesModifiersDependantsAndLastValidGeometry() throws {
        let game = Game(terrain: false)
        let shift = PolyEdit(kind: "transform", offset: V3(0.01, 0, 0))
        var shape = recipe()
        shape.edits = [shift]
        try game.modelShape(shape, as: "bracket")
        try game.modelShape(ShapeRecipe(kind: "mesh", source: "bracket"), as: "derived")
        try game.upsert(Entity(id: "A", mesh: "bracket", position: D3(1, 2, 3)))
        try game.upsert(Entity(id: "B", mesh: "bracket", position: D3(-3, 0, 9)))
        let before = try game.shapePolygons("derived")
        shape.sketch?.constraints[7].value = "4 in"
        try game.modelShape(shape, as: "bracket")
        let updated = try game.shapePolygons("bracket")
        XCTAssertNotEqual(updated, before)
        XCTAssertEqual(updated.bounds.high.x, 0.1116, accuracy: 1e-6)
        XCTAssertEqual(try game.shapePolygons("derived"), updated)
        XCTAssertEqual(game.shapes["bracket"]?.edits, [shift])
        XCTAssertEqual(game.entities["A"]?.position, D3(1, 2, 3))
        XCTAssertEqual(game.entities["B"]?.position, D3(-3, 0, 9))
        var broken = shape
        broken.sketch?.hole?.radius = "12 mm"
        XCTAssertThrowsError(try game.modelShape(broken, as: "bracket"))
        broken = shape
        broken.sketch?.constraints.append(.init(.length, [0, 1], "20 mm"))
        XCTAssertThrowsError(try game.modelShape(broken, as: "bracket"))
        broken = shape
        broken.edits?.append(.init(kind: "delete", select: .faces(facing: V3(0, 0, 1))))
        XCTAssertThrowsError(try game.modelShape(broken, as: "bracket"))
        XCTAssertEqual(game.shapes["bracket"], shape)
        XCTAssertEqual(try game.shapePolygons("derived"), updated)
        let restored = Game(terrain: false)
        try restored.load(game.save())
        XCTAssertEqual(restored.shapes["bracket"], shape)
        XCTAssertEqual(try restored.shapePolygons("derived"), updated)
        XCTAssertNil(try JSONDecoder().decode(ShapeRecipe.self, from: Data(#"{"kind":"box"}"#.utf8)).sketch)
        XCTAssertThrowsError(try ShapeRecipe(kind: "sketch").build())
    }

    func testOtherPlanesRevolutionAndSweep() throws {
        let profile = [V2(10, -20), V2(10, 20)]
        let turn = SolidSketch(plane: .xz, points: profile, feature: .revolve, segments: 32)
        let turned = try recipe(turn).build().checkWatertight()
        XCTAssertEqual(turned.upper.x, 0.01, accuracy: 1e-6)
        XCTAssertEqual(turned.upper.z, 0.02, accuracy: 1e-6)
        let bar = SolidSketch(plane: .yz, points: [V2(0, 0), V2(50, 0)], feature: .sweep, size: "0.5 cm")
        let swept = try recipe(bar).build().checkWatertight()
        XCTAssertEqual(swept.upper.y, 0.05, accuracy: 1e-6)
        XCTAssertEqual(swept.upper.x, 0.005, accuracy: 1e-6)
        var broken = bar
        broken.path = [-1, 1]
        XCTAssertThrowsError(try recipe(broken).build())
        broken = bar
        broken.hole = .init(center: 0, radius: "2 mm")
        XCTAssertThrowsError(try recipe(broken).build())
    }

    func testBinarySTLReadbackBoundsAndTriangleNormals() throws {
        let mesh = try recipe().build()
        for unit in [SketchUnit.mm, .m, .inch] {
            let bytes = try mesh.exportSTL(unit: unit)
            func word(_ start: Int) -> UInt32 {
                bytes[start..<(start + 4)].enumerated().reduce(UInt32(0)) { $0 | (UInt32($1.element) << ($1.offset * 8)) }
            }
            func vector(_ i: Int) -> V3 { V3(Float(bitPattern: word(i)), Float(bitPattern: word(i + 4)), Float(bitPattern: word(i + 8))) }
            let count = Int(word(80))
            XCTAssertEqual(count, mesh.indices.count / 3)
            XCTAssertEqual(bytes.count, 84 + 50 * count)
            var low = V3(repeating: .infinity), high = -low
            for i in 0..<count {
                let base = 84 + 50 * i
                let a = vector(base + 12), b = vector(base + 24), c = vector(base + 36)
                let n = vector(base)
                XCTAssertEqual(length(n), 1, accuracy: 1e-5)
                XCTAssertGreaterThan(dot(n, cross(b - a, c - a)), 0)
                for p in [a, b, c] {
                    for j in 0..<3 { low[j] = min(low[j], p[j]); high[j] = max(high[j], p[j]) }
                }
            }
            for (i, mm) in [80.0, 60.0, 6.0].enumerated() {
                XCTAssertEqual(Double(high[i] - low[i]) * unit.meters, mm / 1000, accuracy: 1e-7)
            }
        }
    }
}
