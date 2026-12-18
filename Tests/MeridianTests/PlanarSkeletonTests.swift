import XCTest
@testable import Meridian

/// The bevel on the straight skeleton: full width where there is room, a ridge where there is not.
final class PlanarSkeletonTests: XCTestCase {
    func loop(_ points: [(Double, Double)]) -> Spline {
        Spline(.poly, points: points.map { SplinePoint(V3(Float($0.0), Float($0.1), 0)) }, closed: true)
    }

    func rectangle(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, clockwise: Bool = false) -> Spline {
        let corners = [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]
        return loop(clockwise ? corners.reversed() : corners)
    }

    func solid(_ splines: [Spline], depth: Float, bevel: PlanarBevel, rule: PlanarFill = .nonzero) throws -> PolyMesh {
        try CurveShape(splines: splines, fill: CurveFill(rule: rule, depth: depth, bevel: bevel)).polygons()
    }

    /// Faces of the front cap: those facing +Z at the very front.
    func frontCap(_ mesh: PolyMesh) -> [Int] {
        let front = mesh.bounds.high.z
        return (0..<mesh.faceCount).filter { f in
            mesh.faceNormal(f).z > 0.9999 && mesh.faceVertices(f).allSatisfy { abs(mesh.positions[$0].z - front) < 1e-6 }
        }
    }

    func assertSolid(_ mesh: PolyMesh, euler: Int, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(mesh.isClosed, file: file, line: line)
        XCTAssertEqual(mesh.eulerCharacteristic, euler, file: file, line: line)
        XCTAssertGreaterThan(CurveGeometry.volume(mesh), 0, file: file, line: line)
        XCTAssertEqual(CurveGeometry.selfIntersections(mesh).count, 0, file: file, line: line)
    }

    func testThinRingNarrowsInsteadOfFailing() throws {
        // A frame 0.1 m wide with a 0.2 m bevel: each side becomes a ridge 0.05 m in.
        let frame = [rectangle(-1, -1, 1, 1), rectangle(-0.9, -0.9, 0.9, 0.9, clockwise: true)]
        let mesh = try solid(frame, depth: 1, bevel: PlanarBevel(width: 0.2, round: false))
        assertSolid(mesh, euler: 0)
        XCTAssertTrue(frontCap(mesh).isEmpty)
        // A 45° roof meets at 0.05 m: its section is the 0.1 × 0.3 wall part plus two 0.05 m high roofs.
        let section = 0.1 * (1 - 2 * 0.2) + 2 * (0.1 * 0.05 / 2)
        XCTAssertEqual(CurveGeometry.volume(mesh), section * 7.6, accuracy: 0.002)
        let solidAgain = try solid(frame, depth: 1, bevel: PlanarBevel(width: 0.2, round: false))
        XCTAssertEqual(CurveGeometry.digest(mesh), CurveGeometry.digest(solidAgain))
        // The strict bevel refuses, naming the widest that fits.
        XCTAssertThrowsError(try solid(frame, depth: 1, bevel: PlanarBevel(width: 0.2, clamp: false))) { error in
            XCTAssertTrue("\(error)".contains("The widest that fits is about 0.04"), "\(error)")
        }
        XCTAssertNoThrow(try solid(frame, depth: 1, bevel: PlanarBevel(width: 0.04, clamp: false)))
    }

    func testFullWidthAwayFromANeck() throws {
        // Two squares joined by a neck 0.04 m thick; the 0.05 m bevel closes the neck into a ridge
        // but keeps its full width on the squares.
        let w = 0.05
        let corners = [(0.0, 0.0), (1.0, 0.0), (1.0, 0.48), (1.5, 0.48), (1.5, 0.0), (2.5, 0.0), (2.5, 1.0), (1.5, 1.0), (1.5, 0.52),
                       (1.0, 0.52), (1.0, 1.0), (0.0, 1.0)]
        let dumbbell = loop(corners)
        for segments in [1, 3] {
            let mesh = try solid([dumbbell], depth: 0.2, bevel: PlanarBevel(width: Float(w), segments: segments))
            assertSolid(mesh, euler: 2)
            let cap = frontCap(mesh)
            let area = cap.reduce(0.0) { $0 + Double(mesh.faceArea($1)) }
            XCTAssertEqual(area, 2 * (1 - 2 * w) * (1 - 2 * w), accuracy: 1e-5)
            let xs = cap.flatMap { mesh.faceVertices($0).map { Double(mesh.positions[$0].x) } }
            XCTAssertEqual(xs.min()!, w, accuracy: w * 0.01)
            XCTAssertEqual(xs.max()!, 2.5 - w, accuracy: w * 0.01)
        }
        // The narrowest the bevel became is half the neck.
        let area = try PlanarLoops.resolve([PlanarLoop(corners.map { D2($0.0, $0.1) })], rule: .nonzero)
        let skeleton = try PlanarSkeleton(area[0], levels: [w])
        XCTAssertEqual(skeleton.narrowest ?? 0, 0.02, accuracy: 1e-9)
    }

    func testHoleNearItsOutlineMergesIntoIt() throws {
        // A hole 0.01 m from the right side; a 0.03 m bevel meets it there and keeps the hole open.
        let plate = [rectangle(0, 0, 1, 1), rectangle(0.4, 0.3, 0.99, 0.7, clockwise: true)]
        for round in [false, true] {
            let mesh = try solid(plate, depth: 0.1, bevel: PlanarBevel(width: 0.03, segments: 2, round: round))
            assertSolid(mesh, euler: 0)
            let fit = try solid(plate, depth: 0.1, bevel: PlanarBevel(width: 0.004, round: round))
            XCTAssertLessThan(CurveGeometry.volume(mesh), CurveGeometry.volume(fit))
        }
    }

    func testSpikesTinyAndHugeOutlines() throws {
        // A star with sharp points, a sliver and collinear points, at three sizes.
        var star: [(Double, Double)] = []
        for k in 0..<10 {
            let a = Double(k) * .pi / 5, r = k % 2 == 0 ? 1.0 : 0.25
            star.append((r * cos(a), r * sin(a)))
        }
        let sliver = [(2.0, 0.0), (2.5, 0.0), (3.0, 0.0), (3.0, 0.03), (2.0, 0.001)]
        for scale in [1e-4, 1.0, 1e4] {
            let splines = [star, sliver].map { points in loop(points.map { ($0.0 * scale, $0.1 * scale) }) }
            let mesh = try solid(splines, depth: Float(0.2 * scale), bevel: PlanarBevel(width: Float(0.08 * scale), segments: 3))
            XCTAssertTrue(mesh.isClosed)
            XCTAssertEqual(Set(mesh.shells()).count, 2)
            XCTAssertEqual(mesh.eulerCharacteristic, 4)
            XCTAssertGreaterThan(CurveGeometry.volume(mesh), 0)
            XCTAssertEqual(CurveGeometry.selfIntersections(mesh, tolerance: 1e-7 * scale).count, 0)
        }
    }

    func testEveryLevelOfAStraightSkeleton() throws {
        // An L: the reflex corner's path is a straight skeleton arc at 45°, and the arms' ridges stand at half their width.
        let l = loop([(0, 0), (2, 0), (2, 0.5), (0.5, 0.5), (0.5, 2), (0, 2)])
        let area = try PlanarLoops.resolve([PlanarLoop(l.points.map { D2(Double($0.position.x), Double($0.position.y)) })], rule: .nonzero)
        let skeleton = try PlanarSkeleton(area[0], levels: [0.05, 0.1, 0.15])
        XCTAssertNil(skeleton.narrowest)
        XCTAssertEqual(skeleton.top.count, 1)
        for face in skeleton.faces {
            let polygon = PlanarLoop(face.points.map { skeleton.points[$0] })
            XCTAssertGreaterThan(polygon.doubledArea, 0)
        }
        // Every roof point of a face sits as far from its edge's line as its time.
        for face in skeleton.faces {
            let outline = skeleton.loops[face.loop].points
            let a = outline[face.edge], b = outline[(face.edge + 1) % outline.count], d = (b - a) / length2(b - a).squareRoot()
            for p in face.points {
                XCTAssertEqual(((skeleton.points[p] - a) * D2(-d.y, d.x)).sum(), skeleton.times[p], accuracy: 1e-9)
            }
        }
        let deeper = try PlanarSkeleton(area[0], levels: [0.2, 0.4])
        XCTAssertEqual(deeper.narrowest ?? 0, 0.25, accuracy: 1e-9)
        XCTAssertTrue(deeper.top.isEmpty)
    }

    func testSimultaneousEventsMeetAtOneVertexAndStayOrderIndependent() throws {
        // Exact regular polygons and stars collapse every face to one shared apex vertex.
        for n in [4, 5, 12, 32] {
            let poly = (0..<n).map { k -> D2 in let a = Double(k) * 2 * .pi / Double(n); return D2(cos(a), sin(a)) }
            let sk = try PlanarSkeleton(PlanarArea(outer: PlanarLoop(poly), holes: []), levels: [1.5])
            XCTAssertTrue(sk.top.isEmpty)
            let apex = Set(sk.faces.flatMap(\.points)).filter { sk.times[$0] > 0 }
            XCTAssertEqual(apex.count, 1, "regular \(n)-gon must meet at one apex")
            let p = sk.points[apex.first!]
            XCTAssertEqual(length2(p).squareRoot(), 0, accuracy: 1e-12)
        }
        for n in [5, 12, 24] {
            let inner = 0.2
            let star = (0..<(2 * n)).map { k -> D2 in
                let r = k % 2 == 0 ? 0.5 : inner, a = Double(k) * .pi / Double(n)
                return D2(r * cos(a), r * sin(a))
            }
            let base = try PlanarSkeleton(PlanarArea(outer: PlanarLoop(star), holes: []), levels: [0.4])
            XCTAssertTrue(base.top.isEmpty)
            let apex = Set(base.faces.flatMap(\.points)).filter { base.times[$0] > 0 }
            XCTAssertEqual(apex.count, 1, "\(n)-point star must meet at one apex")
            XCTAssertEqual(length2(base.points[apex.first!]).squareRoot(), 0, accuracy: 1e-12)
            // Cyclically shifting the starting point preserves the apex inset and single-vertex topology.
            let shifted = Array(star.dropFirst(3) + star.prefix(3))
            let again = try PlanarSkeleton(PlanarArea(outer: PlanarLoop(shifted), holes: []), levels: [0.4])
            XCTAssertEqual(again.narrowest ?? 0, base.narrowest ?? 0, accuracy: 1e-14)
            let shiftedApex = Set(again.faces.flatMap(\.points)).filter { again.times[$0] > 0 }
            XCTAssertEqual(shiftedApex.count, 1)
        }
        // Plus sign: four reflex corners meet at one vertex at the origin; four arms close to straight ridges.
        let a = 0.1, b = 0.5
        let plus = [D2(-a, -b), D2(a, -b), D2(a, -a), D2(b, -a), D2(b, a), D2(a, a),
                    D2(a, b), D2(-a, b), D2(-a, a), D2(-b, a), D2(-b, -a), D2(-a, -a)]
        let plusSk = try PlanarSkeleton(PlanarArea(outer: PlanarLoop(plus), holes: []), levels: [0.15])
        XCTAssertTrue(plusSk.top.isEmpty)
        let centerIDs = Set(plusSk.faces.flatMap(\.points)).filter { length2(plusSk.points[$0]) < 1e-20 }
        XCTAssertEqual(centerIDs.count, 1)
        // Rotated square with centered square hole (float-rounded): must merge into a closed ridge, never pass through.
        let c = cos(0.37), s = sin(0.37)
        let rot: (D2) -> D2 = { p in D2(Double(Float(c * p.x - s * p.y)), Double(Float(s * p.x + c * p.y))) }
        let outer = [D2(-0.5, -0.5), D2(0.5, -0.5), D2(0.5, 0.5), D2(-0.5, 0.5)].map(rot)
        let hole = [D2(-0.3, -0.3), D2(-0.3, 0.3), D2(0.3, 0.3), D2(0.3, -0.3)].map(rot)
        let frame = try PlanarSkeleton(PlanarArea(outer: PlanarLoop(outer), holes: [PlanarLoop(hole)]), levels: [0.15])
        XCTAssertTrue(frame.top.isEmpty)
        XCTAssertEqual(frame.narrowest ?? 0, 0.1, accuracy: 1e-6)
        // Actionable refusal names the outline and the widest width that fits.
        let err = PlanarSolid.bevelError(outline: 2, area: PlanarArea(outer: PlanarLoop(outer), holes: []),
                                         bevel: PlanarBevel(width: 0.2))
        XCTAssertTrue(err.description.contains("Outline 2"), err.description)
        XCTAssertTrue(err.description.contains("widest that fits") || err.description.contains("smaller bevel width"), err.description)
    }
}
