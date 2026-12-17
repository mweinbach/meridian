import XCTest
@testable import Meridian

final class MeshBooleanTests: XCTestCase {
    private func box(_ center: V3 = .zero, _ size: V3 = V3(repeating: 1)) throws -> Mesh {
        try Mesh.cube().transformed(translation: center, scale: size)
    }

    private func volume(_ mesh: Mesh) throws -> Double { try mesh.topologyReport().volume }

    /// Every attribute of every vertex as bits, for exact comparison.
    private func bits(_ mesh: Mesh) -> [[UInt32]] {
        mesh.vertices.map { v in
            [v.position.x, v.position.y, v.position.z, v.normal.x, v.normal.y, v.normal.z, v.uv.x, v.uv.y].map(\.bitPattern)
        }
    }

    /// Closed, consistently oriented, no degenerate faces, and tagged per triangle.
    @discardableResult
    private func solid(_ result: MeshBooleanResult, file: StaticString = #filePath, line: UInt = #line) throws -> MeshRepairReport {
        let report = try result.mesh.topologyReport()
        XCTAssertTrue(report.isClosed, "open edges: \(report.boundaryEdges)", file: file, line: line)
        XCTAssertTrue(report.isOriented, file: file, line: line)
        XCTAssertEqual(report.degenerateTriangles, 0, file: file, line: line)
        XCTAssertEqual(report.duplicateTriangles, 0, file: file, line: line)
        XCTAssertEqual(result.operand.count, result.mesh.indices.count / 3, file: file, line: line)
        XCTAssertEqual(result.sourceTriangle.count, result.operand.count, file: file, line: line)
        XCTAssertEqual(report, result.statistics.topology, file: file, line: line)
        for vertex in result.mesh.vertices {
            XCTAssertEqual(length(vertex.normal), 1, accuracy: 1e-4, file: file, line: line)
        }
        return report
    }

    private func all(_ a: Mesh, _ b: Mesh) throws -> (union: MeshBooleanResult, difference: MeshBooleanResult, intersection: MeshBooleanResult) {
        (try a.boolean(.union, with: b), try a.boolean(.difference, with: b), try a.boolean(.intersection, with: b))
    }

    /// |A ∪ B| + |A ∩ B| = |A| + |B| and |A − B| = |A| − |A ∩ B| hold for the
    /// polyhedra themselves, whatever they approximate.
    private func verifyIdentities(_ a: Mesh, _ b: Mesh, accuracy: Double = 1e-5,
                                  file: StaticString = #filePath, line: UInt = #line) throws -> (union: Double, difference: Double, intersection: Double) {
        let r = try all(a, b)
        // The difference is empty when the second solid covers the first.
        let u = try solid(r.union, file: file, line: line).volume
        let d = r.difference.mesh.indices.isEmpty ? 0 : try solid(r.difference, file: file, line: line).volume
        let i = r.intersection.mesh.indices.isEmpty ? 0 : try solid(r.intersection, file: file, line: line).volume
        let va = try volume(a), vb = try volume(b)
        XCTAssertEqual(u + i, va + vb, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(d, va - i, accuracy: accuracy, file: file, line: line)
        return (u, d, i)
    }

    func testOffsetCubesMatchAnalyticVolumes() throws {
        let a = try box(), b = try box(V3(0.3, 0.2, 0.1))
        let v = try verifyIdentities(a, b)
        let overlap = 0.7 * 0.8 * 0.9
        XCTAssertEqual(v.intersection, overlap, accuracy: 1e-6)
        XCTAssertEqual(v.union, 2 - overlap, accuracy: 1e-6)
        XCTAssertEqual(v.difference, 1 - overlap, accuracy: 1e-6)
        let r = try all(a, b)
        for result in [r.union, r.difference, r.intersection] {
            let report = try solid(result)
            XCTAssertEqual(report.shells, 1)
            XCTAssertEqual(report.eulerCharacteristic, 2)
            XCTAssertTrue(report.isManifold)
        }
        // The intersection is a box. Each face is the corner of a source quad,
        // split only where that quad's own diagonal crosses it.
        XCTAssertLessThanOrEqual(r.intersection.statistics.topology.points, 16)
        XCTAssertLessThanOrEqual(r.intersection.mesh.indices.count / 3, 28)
    }

    func testCubeCornerAtCubeCenterCrossesEdgesAndDiagonals() throws {
        // Faces of one cube pass through the other's vertices and face diagonals.
        let v = try verifyIdentities(try box(), try box(V3(repeating: 0.5)))
        XCTAssertEqual(v.intersection, 0.125, accuracy: 1e-7)
        XCTAssertEqual(v.union, 1.875, accuracy: 1e-7)
        XCTAssertEqual(v.difference, 0.875, accuracy: 1e-7)
    }

    func testCoplanarFacesAreDecidedExactly() throws {
        // Four side planes are common to both boxes.
        let a = try box(), b = try box(V3(0.5, 0, 0))
        let v = try verifyIdentities(a, b)
        XCTAssertEqual(v.union, 1.5, accuracy: 1e-7)
        XCTAssertEqual(v.intersection, 0.5, accuracy: 1e-7)
        XCTAssertEqual(v.difference, 0.5, accuracy: 1e-7)
        let union = try a.boolean(.union, with: b)
        XCTAssertGreaterThan(union.statistics.coplanarPairs, 0)
        let report = try solid(union)
        XCTAssertEqual(report.lower, V3(-0.5, -0.5, -0.5))
        XCTAssertEqual(report.upper, V3(1, 0.5, 0.5))
        XCTAssertEqual(report.eulerCharacteristic, 2)
    }

    func testTouchingFacesMergeOrVanish() throws {
        let a = try box(), b = try box(V3(1, 0, 0))
        let r = try all(a, b)
        let union = try solid(r.union)
        XCTAssertEqual(union.volume, 2, accuracy: 1e-7)
        XCTAssertEqual(union.shells, 1)
        XCTAssertEqual(union.eulerCharacteristic, 2)
        XCTAssertTrue(r.intersection.mesh.indices.isEmpty)
        XCTAssertEqual(try solid(r.difference).volume, 1, accuracy: 1e-7)
    }

    func testTouchingEdgeAndVertexStayClosed() throws {
        let a = try box()
        let edge = try a.boolean(.union, with: try box(V3(1, 1, 0)))
        XCTAssertEqual(try solid(edge).volume, 2, accuracy: 1e-7)
        let vertex = try a.boolean(.union, with: try box(V3(1, 1, 1)))
        XCTAssertEqual(try solid(vertex).volume, 2, accuracy: 1e-7)
        XCTAssertTrue(try a.boolean(.intersection, with: try box(V3(1, 1, 1))).mesh.indices.isEmpty)
    }

    func testNestedSolids() throws {
        let outer = try box(), inner = try box(V3(0.05, 0, 0), V3(repeating: 0.5))
        let r = try all(outer, inner)
        XCTAssertEqual(try solid(r.union).volume, 1, accuracy: 1e-7)
        XCTAssertEqual(try solid(r.intersection).volume, 0.125, accuracy: 1e-7)
        let hollow = try solid(r.difference)
        XCTAssertEqual(hollow.volume, 0.875, accuracy: 1e-7)
        XCTAssertEqual(hollow.shells, 2)
        XCTAssertEqual(hollow.eulerCharacteristic, 4)
        XCTAssertTrue(try inner.boolean(.difference, with: outer).mesh.indices.isEmpty)
        // A hollow operand is a valid solid: fill half of the cavity back in.
        let plug = try box(V3(0.05, 0.125, 0), V3(0.5, 0.25, 0.5))
        XCTAssertEqual(try solid(try r.difference.mesh.boolean(.union, with: plug)).volume, 0.9375, accuracy: 1e-6)
    }

    func testDisjointSolids() throws {
        let a = try box(), b = try box(V3(3, 0, 0))
        let r = try all(a, b)
        let union = try solid(r.union)
        XCTAssertEqual(union.volume, 2, accuracy: 1e-7)
        XCTAssertEqual(union.shells, 2)
        XCTAssertTrue(r.intersection.mesh.indices.isEmpty)
        XCTAssertEqual(bits(r.difference.mesh), bits(a))
        XCTAssertEqual(r.difference.mesh.indices, a.indices)
        XCTAssertEqual(r.union.statistics.cutTriangles, 0)
    }

    func testIdenticalSolids() throws {
        let a = try box()
        let r = try all(a, a)
        XCTAssertEqual(try solid(r.union).volume, 1, accuracy: 1e-7)
        XCTAssertEqual(try solid(r.intersection).volume, 1, accuracy: 1e-7)
        XCTAssertTrue(r.difference.mesh.indices.isEmpty)
        // Same surface, different triangulation.
        let sphere = Mesh.sphere(segments: 24)
        let turned = try sphere.transformed(scale: V3(1, 1, 1))
        XCTAssertEqual(try solid(try sphere.boolean(.intersection, with: turned)).volume, try volume(sphere), accuracy: 1e-6)
    }

    func testSpheresApproachLensVolume() throws {
        let a = Mesh.sphere(segments: 96), b = try a.transformed(translation: V3(0.8, 0.13, 0.07))
        let v = try verifyIdentities(a, b, accuracy: 1e-4)
        // Two unit spheres at distance d share a lens of π (4 + d)(2 − d)² / 12.
        let d = Double(length(V3(0.8, 0.13, 0.07)))
        let lens = Double.pi * (4 + d) * (2 - d) * (2 - d) / 12
        XCTAssertEqual(v.intersection, lens, accuracy: 0.01 * lens)
        XCTAssertEqual(v.union, 8 * Double.pi / 3 - lens, accuracy: 0.02)
    }

    func testCylinderDrillsCube() throws {
        let cylinder = try ShapeRecipe(kind: "cylinder", radius: 0.25, height: 2, segments: 48).build()
        let cube = try box()
        let drilled = try cube.boolean(.difference, with: cylinder)
        let report = try solid(drilled)
        // The removed prism has the area of a regular 48-gon inscribed in the circle.
        let polygon = 0.5 * 48 * 0.25 * 0.25 * sin(2 * Double.pi / 48)
        XCTAssertEqual(report.volume, 1 - polygon, accuracy: 1e-5)
        XCTAssertEqual(report.eulerCharacteristic, 0, "a through hole makes a torus")
        XCTAssertEqual(report.shells, 1)
        let plug = try cube.boolean(.intersection, with: cylinder)
        XCTAssertEqual(try solid(plug).volume, polygon, accuracy: 1e-5)
        _ = try verifyIdentities(cube, cylinder)
    }

    func testCylinderFlushWithCubeFaces() throws {
        // Caps lie in the cube's top and bottom planes.
        let cylinder = try ShapeRecipe(kind: "cylinder", radius: 0.25, height: 1, segments: 32).build()
        let cube = try box()
        let polygon = 0.5 * 32 * 0.25 * 0.25 * sin(2 * Double.pi / 32)
        let drilled = try solid(try cube.boolean(.difference, with: cylinder))
        XCTAssertEqual(drilled.volume, 1 - polygon, accuracy: 1e-5)
        XCTAssertEqual(drilled.eulerCharacteristic, 0)
        XCTAssertEqual(try solid(try cube.boolean(.union, with: cylinder)).volume, 1, accuracy: 1e-6)
        XCTAssertEqual(try solid(try cube.boolean(.intersection, with: cylinder)).volume, polygon, accuracy: 1e-5)
    }

    func testRotatedOperandsAndManyShells() throws {
        let a = try Mesh.merged([try box(), try box(V3(2, 0, 0)), try box(V3(0, 2, 0))])
        let b = try Mesh.cube().transformed(translation: V3(1, 0.1, 0.05), scale: V3(2.2, 0.4, 0.3), yaw: 0.3, pitch: 0.2, roll: 0.1)
        let v = try verifyIdentities(a, b)
        XCTAssertGreaterThan(v.intersection, 0.01)
        XCTAssertEqual(try solid(try a.boolean(.union, with: b)).shells, 2)
    }

    func testAttributesSurviveAndTheCutIsAHardEdge() throws {
        let sphere = Mesh.sphere(segments: 32), cutter = try box(V3(0, 1, 0), V3(3, 1, 3))
        let result = try sphere.boolean(.difference, with: cutter)
        try solid(result)
        var flat = 0, round = 0
        for t in result.operand.indices {
            for i in 0..<3 {
                let vertex = result.mesh.vertices[Int(result.mesh.indices[t * 3 + i])]
                if result.operand[t] == 0 {
                    // Sphere normals stay radial and UVs stay the sphere's own.
                    XCTAssertEqual(length(vertex.normal - normalized(vertex.position)), 0, accuracy: 0.02)
                    let v = acosf(vertex.position.y / length(vertex.position)) / .pi
                    XCTAssertEqual(vertex.uv.y, v, accuracy: 0.03)
                    round += 1
                } else {
                    // The cap comes from the cutter's bottom face, turned to face out of the result.
                    XCTAssertEqual(vertex.normal, V3(0, 1, 0))
                    XCTAssertEqual(vertex.position.y, 0.5, accuracy: 1e-6)
                    flat += 1
                }
            }
        }
        XCTAssertGreaterThan(flat, 0)
        XCTAssertGreaterThan(round, 0)
        XCTAssertGreaterThan(result.statistics.intersectionEdges, 0)
        let parts = result.parts()
        XCTAssertEqual(parts.map(\.operand), [0, 1])
        XCTAssertEqual(parts.reduce(0) { $0 + $1.mesh.indices.count }, result.mesh.indices.count)
        // Source vertices away from the cut are reused bit for bit.
        let kept = Set(sphere.vertices.map { [$0.position.x, $0.position.y, $0.position.z, $0.uv.x, $0.uv.y] })
        XCTAssertTrue(result.mesh.vertices.contains { $0.position.y < 0 && kept.contains([$0.position.x, $0.position.y, $0.position.z, $0.uv.x, $0.uv.y]) })
    }

    func testDeterministic() throws {
        let a = Mesh.sphere(segments: 40), b = try ShapeRecipe(kind: "torus", radius: 0.9, thickness: 0.3, segments: 24).build()
        for operation in MeshBooleanOperation.allCases {
            let first = try a.boolean(operation, with: b), second = try a.boolean(operation, with: b)
            XCTAssertEqual(bits(first.mesh), bits(second.mesh))
            XCTAssertEqual(first.mesh.indices, second.mesh.indices)
            XCTAssertEqual(first.operand, second.operand)
            XCTAssertEqual(first.sourceTriangle, second.sourceTriangle)
            XCTAssertEqual(first.statistics, second.statistics)
            try solid(first)
        }
    }

    private func noise(_ i: Int) -> Float {
        var x = UInt64(truncatingIfNeeded: i &+ 1) &* 0x9E37_79B9_7F4A_7C15
        x ^= x >> 29
        x = x &* 0xBF58_476D_1CE4_E5B9
        x ^= x >> 32
        return Float(x >> 40) / Float(1 << 24)
    }

    private func shape(_ kind: Int, _ segments: Int) throws -> Mesh {
        switch kind % 5 {
        case 0: return Mesh.cube()
        case 1: return Mesh.sphere(segments: segments)
        case 2: return try ShapeRecipe(kind: "cylinder", radius: 0.5, height: 1, segments: segments).build()
        case 3: return try ShapeRecipe(kind: "torus", radius: 0.6, thickness: 0.25, segments: segments).build()
        default: return try ShapeRecipe(kind: "cone", radius: 0.5, height: 1, segments: segments).build()
        }
    }

    func testRandomPairsKeepVolumeIdentities() throws {
        let count = ProcessInfo.processInfo.environment["MERIDIAN_BOOLEAN_FUZZ"].flatMap(Int.init) ?? 40
        for seed in 0..<count {
            let n = { (k: Int) in self.noise(seed * 16 + k) }
            let a = try shape(Int(n(0) * 5), 6 + Int(n(1) * 14))
                .transformed(scale: V3(0.6 + n(2), 0.6 + n(3), 0.6 + n(4)), yaw: n(5) * 6, pitch: n(6) * 6, roll: n(7) * 6)
            let b = try shape(Int(n(8) * 5), 6 + Int(n(9) * 14))
                .transformed(translation: V3(n(10) - 0.5, n(11) - 0.5, n(12) - 0.5), scale: V3(repeating: 0.5 + n(13)),
                             yaw: n(14) * 6, pitch: n(15) * 6)
            do { _ = try verifyIdentities(a, b, accuracy: 2e-5) }
            catch { XCTFail("seed \(seed): \(error)") }
        }
    }

    func testAlignedPairsAreDegenerateEverywhere() throws {
        // Grid-aligned boxes: every contact is a shared plane, edge or vertex.
        var index = 0
        for dx in [-1, -0.5, 0, 0.25] as [Float] {
            for dy in [0, 0.5, 1] as [Float] {
                for size in [V3(1, 1, 1), V3(0.5, 1, 2), V3(2, 0.5, 0.5)] {
                    index += 1
                    let a = try box(), b = try box(V3(dx, dy, 0), size)
                    do {
                        let v = try verifyIdentities(a, b, accuracy: 1e-6)
                        let overlap = (0..<3).reduce(1.0) { product, axis in
                            let low = max(-0.5, [dx, dy, 0][axis] - size[axis] / 2), high = min(0.5, [dx, dy, 0][axis] + size[axis] / 2)
                            return product * Double(max(0, high - low))
                        }
                        XCTAssertEqual(v.intersection, overlap, accuracy: 1e-6, "case \(index)")
                    } catch { XCTFail("case \(index): \(error)") }
                }
            }
        }
        // The same surface of revolution turned by whole and half segments.
        let cylinder = try ShapeRecipe(kind: "cylinder", radius: 0.5, height: 1, segments: 16).build()
        for (i, yaw) in ([Float.pi / 8, Float.pi / 16, Float.pi / 2, 0.01] as [Float]).enumerated() {
            do { _ = try verifyIdentities(cylinder, try cylinder.transformed(yaw: yaw), accuracy: 1e-5) }
            catch { XCTFail("cylinder \(i): \(error)") }
        }
        let sphere = Mesh.sphere(segments: 16)
        for (i, other) in [try sphere.transformed(yaw: .pi / 8), try sphere.transformed(scale: V3(1, 0.5, 1)),
                           try sphere.transformed(translation: V3(0, 1, 0)), try sphere.transformed(translation: V3(2, 0, 0)),
                           try sphere.transformed(pitch: .pi / 2), try box(.zero, V3(repeating: 2))].enumerated() {
            do { _ = try verifyIdentities(sphere, other, accuracy: 1e-5) }
            catch { XCTFail("sphere \(i): \(error)") }
        }
    }

    func testChainedOperationsStaySolid() throws {
        // Results are valid operands: carve a block repeatedly, then add to it.
        var block = try box(.zero, V3(2, 1, 2))
        var expected = 4.0
        for i in 0..<6 {
            let hole = try ShapeRecipe(kind: "cylinder", radius: 0.1, height: 3, segments: 12).build()
                .transformed(translation: V3(-0.75 + 0.3 * Float(i), 0, 0.2 * Float(i % 3) - 0.2))
            block = try block.boolean(.difference, with: hole).mesh
            expected -= 0.5 * 12 * 0.01 * sin(2 * Double.pi / 12)
            XCTAssertEqual(try block.topologyReport().volume, expected, accuracy: 1e-5)
        }
        let report = try block.topologyReport()
        XCTAssertTrue(report.isSolid)
        XCTAssertEqual(report.eulerCharacteristic, 2 - 2 * 6)
        let slab = try box(V3(0, 0.5, 0), V3(1, 0.25, 1))
        XCTAssertTrue(try block.boolean(.union, with: slab).statistics.topology.isSolid)
        XCTAssertTrue(try block.boolean(.intersection, with: Mesh.sphere(segments: 24)).statistics.topology.isSolid)
    }

    func testLargeOperandsUseTheBroadPhase() throws {
        let a = Mesh.sphere(segments: 160), b = try a.transformed(translation: V3(0.9, 0.2, 0.1))
        XCTAssertGreaterThan(a.indices.count / 3, 25_000)
        let result = try a.boolean(.union, with: b)
        try solid(result)
        // Only triangles near the intersection curve are ever paired.
        XCTAssertLessThan(result.statistics.candidatePairs, 20_000)
        XCTAssertLessThan(result.statistics.cutTriangles, 4_000)
        XCTAssertEqual(result.statistics.patches, 4)
    }

    func testRejectsInvalidOperands() throws {
        let cube = try box()
        let plane = try ShapeRecipe(kind: "plane", segments: 4).build()
        XCTAssertThrowsError(try cube.boolean(.union, with: plane))
        XCTAssertThrowsError(try plane.boolean(.union, with: cube))
        XCTAssertThrowsError(try cube.boolean(.union, with: Mesh(vertices: [], indices: [])))
        var open = cube.indices
        open.removeLast(3)
        XCTAssertThrowsError(try Mesh(vertices: cube.vertices, indices: open).boolean(.union, with: cube))
        // A closed surface with a triangle of three collinear points: the
        // first face split at the middle of its first edge, and a sliver
        // joining the halves to the neighbor across that edge.
        var flat = cube.vertices
        flat.append(flat[0])
        flat[24].position = (flat[0].position + flat[1].position) / 2
        let sliver = Mesh(vertices: flat, indices: [0, 24, 2, 24, 1, 2, 0, 1, 24] + cube.indices.dropFirst(3))
        XCTAssertTrue(try sliver.topologyReport().isClosed)
        XCTAssertThrowsError(try sliver.boolean(.union, with: cube)) { XCTAssertTrue("\($0)".contains("zero-area")) }
        XCTAssertNoThrow(try sliver.repaired().mesh.boolean(.union, with: cube))
        var infinite = cube.vertices
        infinite[3].position.x = .infinity
        XCTAssertThrowsError(try Mesh(vertices: infinite, indices: cube.indices).boolean(.union, with: cube))
        // Inside out is still closed and balanced, and means the complement.
        var reversed = cube.indices
        for t in 0..<reversed.count / 3 { reversed.swapAt(t * 3 + 1, t * 3 + 2) }
        XCTAssertThrowsError(try Mesh(vertices: cube.vertices, indices: reversed).boolean(.union, with: cube))
    }

    func testExactPredicatesAgreeWithRationalPoints() throws {
        // An implicit point built as a crossing must sit exactly on both carriers.
        let points = MeshBooleanPoints([V3(0, 0, 0), V3(1, 0, 0), V3(0, 1, 0), V3(0.25, 0.25, -1), V3(0.3, 0.2, 2), V3(0, 0, 1)])
        XCTAssertEqual(points.orient3d(0, 1, 2, 5), 1)
        XCTAssertEqual(points.orient3d(0, 2, 1, 5), -1)
        XCTAssertEqual(points.orient3d(0, 1, 2, 1), 0)
        let below = points.orient3dValue(0, 1, 2, 3), above = points.orient3dValue(0, 1, 2, 4)
        let crossing = points.crossing(3, 4, below, above)
        XCTAssertEqual(points.orient3d(0, 1, 2, crossing), 0)
        XCTAssertEqual(points.orient3d(0, 1, 5, crossing), points.orient3d(0, 1, 5, 3))
        let place = points.approximate[Int(crossing)]
        XCTAssertEqual(place.z, 0, accuracy: 1e-15)
        XCTAssertEqual(place.x, 0.25 + 0.05 / 3, accuracy: 1e-7)
        XCTAssertEqual(points.crossing(3, 4, below, above), crossing, "equal points share one id")
        XCTAssertEqual(points.orient2d(0, 1, crossing, dropping: 2), 1)
        XCTAssertEqual(points.orient2d(1, 0, crossing, dropping: 2), -1)
    }

    func testBigIntegerArithmetic() {
        typealias Z = MeshBooleanInteger
        let a = Z(Int64(0x1234_5678_9ABC_DEF), shiftedLeft: 70), b = Z(Int64(-987_654_321), shiftedLeft: 3)
        XCTAssertEqual((a * b).signum, -1)
        XCTAssertEqual(((a + b) - a - b).signum, 0)
        XCTAssertTrue((a * b + a * (-b)).isZero)
        XCTAssertEqual(Z.order(a, b), 1)
        XCTAssertEqual(Z.order(b, a), -1)
        XCTAssertEqual((a * a).ratio(to: a), Double(0x1234_5678_9ABC_DEF) * 0x1p70, accuracy: 0x1p80 as Double)
        XCTAssertEqual(Z(0.1, shiftedLeft: 60).ratio(to: Z(Int64(1), shiftedLeft: 60)), 0.1)
        XCTAssertEqual((Z(3) * -7).ratio(to: Z(2)), -10.5)
    }
}
