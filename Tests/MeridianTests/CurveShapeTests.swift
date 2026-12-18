import XCTest
@testable import Meridian

final class CurveShapeTests: XCTestCase {
    func square(_ half: Float, z: Float = 0, clockwise: Bool = false) -> Spline {
        var corners = [V3(-half, -half, z), V3(half, -half, z), V3(half, half, z), V3(-half, half, z)]
        if clockwise { corners.reverse() }
        return Spline(.poly, points: corners.map { SplinePoint($0) }, closed: true)
    }

    func testTubeAlongOpenAndClosedSplines() throws {
        let open = Spline(points: [V3(0, 0, 0), V3(1, 0.5, 0), V3(2, 0, 0.5), V3(3, 1, 1)].map { SplinePoint($0) })
        let tube = try CurveShape(splines: [open], bevel: CurveBevel(radius: 0.1, sides: 8)).polygons()
        XCTAssertTrue(tube.isClosed)
        XCTAssertEqual(tube.eulerCharacteristic, 2)
        XCTAssertGreaterThan(CurveGeometry.volume(tube), 0)
        // A tube of radius 0.1 holds about π r² × length.
        let expected = Double.pi * 0.01 * open.arcLength * (8 * sin(Double.pi / 4) / (2 * .pi))
        XCTAssertEqual(CurveGeometry.volume(tube), expected, accuracy: expected * 0.03)
        // Closed: a ring with no ends, genus one.
        let ring = try CurveShape(splines: [SplineTests.circle(2)], bevel: CurveBevel(radius: 0.2)).polygons()
        XCTAssertTrue(ring.isClosed)
        XCTAssertEqual(ring.eulerCharacteristic, 0)
        XCTAssertEqual(ring.shells().max().map { $0 + 1 }, 1)
        // Each quad along the sides: no triangles in a tube.
        XCTAssertEqual(ring.triangleCount, 2 * ring.faceCount)
    }

    func testRadiusAndTiltPerPointAndZeroRadiusEnds() throws {
        var s = Spline(.poly, points: [SplinePoint(V3(0, 0, 0), radius: 0), SplinePoint(V3(1, 0, 0), radius: 1), SplinePoint(V3(2, 0, 0), radius: 0)])
        let spindle = try CurveShape(splines: [s], bevel: CurveBevel(radius: 0.5, sides: 12)).polygons()
        XCTAssertTrue(spindle.isClosed)
        XCTAssertEqual(spindle.bounds.high.y, 0.5, accuracy: 1e-4)
        XCTAssertEqual(spindle.bounds.low.x, 0, accuracy: 1e-5)
        // A square section turned 45° by tilt reaches √2 times as far up.
        s = Spline(.poly, points: [SplinePoint(V3(0, 0, 0), tilt: .pi / 4), SplinePoint(V3(1, 0, 0), tilt: .pi / 4)])
        let bar = try CurveShape(splines: [s], bevel: CurveBevel(profile: SweepProfile([V2(-1, -1), V2(1, -1), V2(1, 1), V2(-1, 1)]))).polygons()
        XCTAssertEqual(bar.bounds.high.y, Float(2.0.squareRoot()), accuracy: 1e-4)
    }

    func testFillWithHolesAndExtrudedBevel() throws {
        let shape = CurveShape(splines: [square(1), square(0.5, clockwise: true)], fill: CurveFill())
        let flat = try shape.polygons()
        XCTAssertEqual(CurveGeometry.area(flat, facing: V3(0, 0, 1)), 4 - 1, accuracy: 1e-5)
        // Nested by winding even when both are wound the same way, with even-odd.
        let evenOdd = try CurveShape(splines: [square(1), square(0.5)], fill: CurveFill(rule: .evenOdd)).polygons()
        XCTAssertEqual(CurveGeometry.area(evenOdd, facing: V3(0, 0, 1)), 3, accuracy: 1e-5)
        let nonzero = try CurveShape(splines: [square(1), square(0.5)], fill: CurveFill(rule: .nonzero)).polygons()
        XCTAssertEqual(CurveGeometry.area(nonzero, facing: V3(0, 0, 1)), 4, accuracy: 1e-5)
        let solid = try CurveShape(splines: [square(1), square(0.5, clockwise: true)],
                                   fill: CurveFill(depth: 0.4, bevel: PlanarBevel(width: 0.05, segments: 3))).polygons()
        XCTAssertTrue(solid.isClosed)
        XCTAssertEqual(solid.eulerCharacteristic, 0)
        XCTAssertEqual(Double(solid.bounds.high.z - solid.bounds.low.z), 0.4, accuracy: 1e-5)
        XCTAssertGreaterThan(CurveGeometry.volume(solid), 0)
        XCTAssertLessThan(CurveGeometry.volume(solid), 3 * 0.4)
        XCTAssertGreaterThan(CurveGeometry.volume(solid), 3 * 0.4 * 0.9)
        // Too wide a bevel narrows where it must; with clamp off it is refused, naming the widest that fits.
        XCTAssertTrue(try CurveShape(splines: [square(1), square(0.9, clockwise: true)],
                                     fill: CurveFill(depth: 1, bevel: PlanarBevel(width: 0.2))).polygons().isClosed)
        XCTAssertThrowsError(try CurveShape(splines: [square(1), square(0.9, clockwise: true)],
                                            fill: CurveFill(depth: 1, bevel: PlanarBevel(width: 0.2, clamp: false))).polygons()) { error in
            XCTAssertTrue("\(error)".contains("The widest that fits is about 0.04"), "\(error)")
        }
    }

    func testSeparateIslandsAndInnerCorners() throws {
        // An L with a sharp inner corner keeps its corner and stays simple when bevelled.
        let l = Spline(.poly, points: [V3(0, 0, 0), V3(2, 0, 0), V3(2, 0.5, 0), V3(0.5, 0.5, 0), V3(0.5, 2, 0), V3(0, 2, 0)].map { SplinePoint($0) }, closed: true)
        let far = square(0.2).points.map { SplinePoint($0.position + V3(5, 5, 0)) }
        let shape = CurveShape(splines: [l, Spline(.poly, points: far, closed: true)], fill: CurveFill(depth: 0.2, bevel: PlanarBevel(width: 0.1, round: false)))
        let mesh = try shape.polygons()
        XCTAssertTrue(mesh.isClosed)
        XCTAssertEqual(Set(mesh.shells()).count, 2)
        // Prism volume less the two 45° cuts: 0.005 m² of section along each of 9.6 m of outline.
        XCTAssertEqual(CurveGeometry.volume(mesh), (2 * 0.5 + 0.5 * 1.5 + 0.16) * 0.2 - 9.6 * 0.01, accuracy: 0.008)
        let a = try shape.polygons(), b = try shape.polygons()
        XCTAssertEqual(CurveGeometry.digest(a), CurveGeometry.digest(b))
    }

    func testRecipeRoundTripAndModifierStack() throws {
        var recipe = ShapeRecipe(kind: "curve")
        recipe.curve = CurveShape(splines: [square(1)], fill: CurveFill(depth: 0.2))
        recipe.edits = [PolyEdit(kind: "triangulate")]
        let data = try JSONEncoder().encode(recipe)
        let decoded = try JSONDecoder().decode(ShapeRecipe.self, from: data)
        XCTAssertEqual(decoded, recipe)
        let game = Game(terrain: false)
        try game.modelShape(recipe, as: "plate")
        let mesh = try game.shapePolygons("plate")
        XCTAssertEqual(mesh.faceCount, mesh.triangleCount)
        // Old recipes without the new fields still decode, and write nothing new.
        let old = try JSONDecoder().decode(ShapeRecipe.self, from: Data(#"{"kind":"box","radius":0.5,"height":1,"thickness":0.1,"segments":32,"profile":[]}"#.utf8))
        XCTAssertNil(old.curve)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(old), as: UTF8.self).contains("curve"))
        // A curve recipe without its curve fails and leaves the scene as it was.
        XCTAssertThrowsError(try game.modelShape(ShapeRecipe(kind: "curve"), as: "plate"))
        XCTAssertEqual(game.shapes["plate"], recipe)
    }

    func testLoftThroughSectionsWithCapsAndRail() throws {
        // A bottle: circles of different point counts and sizes, capped.
        let sections = [SplineTests.circle(0.4, z: 0), SplineTests.circle(0.4, z: 0.8),
                        Spline(.poly, points: (0..<6).map { k in
                            let a = Float(k) / 6 * 2 * .pi
                            return SplinePoint(V3(0.12 * cos(a), 0.12 * sin(a), 1.2))
                        }, closed: true),
                        SplineTests.circle(0.12, z: 1.5)]
        let bottle = try LoftShape(sections: sections, points: 32, steps: 6).polygons()
        XCTAssertTrue(bottle.isClosed)
        XCTAssertEqual(bottle.eulerCharacteristic, 2)
        XCTAssertGreaterThan(CurveGeometry.volume(bottle), 0)
        XCTAssertEqual(Double(bottle.bounds.high.z), 1.5, accuracy: 1e-4)
        // Smooth lofting carries the shoulder's slope down, so the body swells a little past its sections.
        XCTAssertGreaterThan(Double(bottle.bounds.high.x), 0.4)
        XCTAssertLessThan(Double(bottle.bounds.high.x), 0.43)
        let open = try LoftShape(sections: sections, points: 32, caps: LoftCaps(start: false, end: false)).polygons()
        XCTAssertFalse(open.isClosed)
        // Along a rail: sections stand across a curved path.
        let rail = Spline(points: [V3(0, 0, 0), V3(2, 0, 1), V3(4, 0, 0)].map { SplinePoint($0) })
        let arch = try LoftShape(sections: [SplineTests.circle(0.3), SplineTests.circle(0.1)], rail: rail).polygons()
        XCTAssertTrue(arch.isClosed)
        XCTAssertEqual(Double(arch.bounds.high.x), 4 + 0.0, accuracy: 0.35)
        XCTAssertThrowsError(try LoftShape(sections: [SplineTests.circle()]).polygons())
    }

    func testNURBSPatch() throws {
        let grid: [[V3]] = (0..<4).map { v in
            (0..<4).map { u in
                let raised: Bool = (u == 1 || u == 2) && (v == 1 || v == 2)
                return V3(Float(u), Float(v), raised ? 1 : 0)
            }
        }
        let patch = try LoftShape(patch: NURBSPatch(points: grid, resolution: [6, 6])).polygons()
        XCTAssertEqual(patch.faceCount, 36)
        XCTAssertEqual(patch.bounds.low.x, 0, accuracy: 1e-5)
        XCTAssertEqual(patch.bounds.high.x, 3, accuracy: 1e-5)
        XCTAssertGreaterThan(patch.bounds.high.z, 0.4)
        XCTAssertLessThan(patch.bounds.high.z, 1)
    }

    func testCurveSpeed() throws {
        // A wrought-iron scroll: 400 splines of 6 points, each swept with a 12 sided section.
        let splines = (0..<400).map { i in
            Spline(points: (0..<6).map { k in
                let a = Float(k) * 0.9, r = 0.2 + 0.08 * Float(k)
                return SplinePoint(V3(Float(i % 20) + r * cos(a), Float(i / 20) + r * sin(a), 0))
            })
        }
        let start = Date()
        let mesh = try CurveShape(splines: splines, bevel: CurveBevel(radius: 0.02, sides: 12)).polygons()
        let seconds = Date().timeIntervalSince(start)
        print("curve speed: \(mesh.faceCount) faces in \(seconds) s")
        XCTAssertLessThan(seconds, 5)
    }
}
