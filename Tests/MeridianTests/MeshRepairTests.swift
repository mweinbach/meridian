import XCTest
@testable import Meridian

final class MeshRepairTests: XCTestCase {
    /// Deterministic noise in -1...1.
    private func noise(_ i: Int, _ salt: Int) -> Float {
        var x = UInt64(truncatingIfNeeded: i &* 0x9E37_79B9 &+ salt &* 0x85EB_CA6B) &* 0xD6E8_FEB8_6659_FD93
        x ^= x >> 32
        x = x &* 0xD6E8_FEB8_6659_FD93
        return Float(x >> 40) / Float(1 << 23) - 1
    }

    func testReportsSolidsAndOpenSurfaces() throws {
        let sphere = try Mesh.sphere(segments: 48).topologyReport()
        XCTAssertTrue(sphere.isSolid)
        XCTAssertTrue(sphere.isManifold)
        XCTAssertEqual(sphere.shells, 1)
        XCTAssertEqual(sphere.eulerCharacteristic, 2)
        XCTAssertEqual(sphere.boundaryLoops, 0)
        XCTAssertEqual(sphere.volume, 4 * Double.pi / 3, accuracy: 0.03)
        XCTAssertEqual(sphere.area, 4 * Double.pi, accuracy: 0.06)
        XCTAssertEqual(sphere.lower.y, -1)
        XCTAssertEqual(sphere.upper.y, 1)

        let torus = try ShapeRecipe(kind: "torus", radius: 1, thickness: 0.25, segments: 32).build().topologyReport()
        XCTAssertTrue(torus.isSolid)
        XCTAssertEqual(torus.eulerCharacteristic, 0)

        let plane = try ShapeRecipe(kind: "plane", segments: 4).build().topologyReport()
        XCTAssertFalse(plane.isClosed)
        XCTAssertTrue(plane.isManifold)
        XCTAssertEqual(plane.boundaryEdges, 16)
        XCTAssertEqual(plane.boundaryLoops, 1)
        XCTAssertEqual(plane.eulerCharacteristic, 1)
        XCTAssertEqual(plane.triangles, 32)

        let cube = try Mesh.cube().topologyReport()
        XCTAssertEqual(cube.vertices, 24)
        XCTAssertEqual(cube.points, 8)
        XCTAssertEqual(cube.edges, 18)
        XCTAssertEqual(cube.volume, 1, accuracy: 1e-9)
        XCTAssertEqual(cube.area, 6, accuracy: 1e-9)
    }

    func testReportsNonManifoldEdgesAndVertices() throws {
        let cube = Mesh.cube()
        let edge = try Mesh.merged([cube, try cube.transformed(translation: V3(1, 1, 0))]).topologyReport()
        XCTAssertTrue(edge.isClosed)
        XCTAssertTrue(edge.isOriented)
        XCTAssertFalse(edge.isManifold)
        XCTAssertEqual(edge.nonManifoldEdges, 1)
        XCTAssertEqual(edge.shells, 1)
        let vertex = try Mesh.merged([cube, try cube.transformed(translation: V3(1, 1, 1))]).topologyReport()
        XCTAssertTrue(vertex.isClosed)
        XCTAssertEqual(vertex.nonManifoldEdges, 0)
        XCTAssertEqual(vertex.nonManifoldVertices, 1)
        XCTAssertEqual(vertex.shells, 2)
        // A fin: a third triangle on an edge of a closed surface.
        var fin = cube.vertices
        fin.append(Vertex(position: V3(0, 2, 0), normal: V3(0, 0, 1), uv: .zero))
        let finned = try Mesh(vertices: fin, indices: cube.indices + [2, 3, 24]).topologyReport()
        XCTAssertEqual(finned.nonManifoldEdges, 1)
        XCTAssertEqual(finned.boundaryEdges, 2)
        XCTAssertFalse(finned.isClosed)
    }

    func testWeldClosesCracks() throws {
        var cracked = Mesh.cube().vertices
        for i in cracked.indices { cracked[i].position += V3(noise(i, 1), noise(i, 2), noise(i, 3)) * 2e-5 }
        let mesh = Mesh(vertices: cracked, indices: Mesh.cube().indices)
        XCTAssertFalse(try mesh.topologyReport().isClosed)
        let untouched = try mesh.repaired(MeshRepairOptions(maximumHoleEdges: 0))
        XCTAssertFalse(untouched.after.isClosed)
        let result = try mesh.repaired(MeshRepairOptions(weldDistance: 1e-4, maximumHoleEdges: 0))
        XCTAssertTrue(result.after.isSolid)
        XCTAssertEqual(result.after.points, 8)
        XCTAssertEqual(result.weldedVertices, 16)
        XCTAssertEqual(result.after.volume, 1, accuracy: 1e-3)
        XCTAssertEqual(result.mesh.vertices.count, 24, "normals and UVs keep the faces apart")
        // Points farther apart than the distance stay apart.
        XCTAssertEqual(try Mesh.sphere(segments: 12).repaired(MeshRepairOptions(weldDistance: 1e-3)).weldedVertices, 0)
    }

    func testRemovesDegenerateTrianglesWithoutOpeningTheSurface() throws {
        let cube = Mesh.cube()
        var vertices = cube.vertices
        vertices.append(vertices[0])
        vertices[24].position = (vertices[0].position + vertices[1].position) / 2
        // One face split at the middle of an edge and a sliver joining it to the unsplit neighbor.
        let sliver = Mesh(vertices: vertices, indices: [0, 24, 2, 24, 1, 2, 0, 1, 24] + cube.indices.dropFirst(3))
        let before = try sliver.topologyReport()
        XCTAssertTrue(before.isClosed)
        XCTAssertEqual(before.degenerateTriangles, 1)
        XCTAssertFalse(before.isSolid)
        let result = try sliver.repaired()
        XCTAssertEqual(result.removedDegenerate, 1)
        XCTAssertTrue(result.after.isSolid)
        XCTAssertTrue(result.after.isManifold)
        XCTAssertEqual(result.after.volume, 1, accuracy: 1e-9)
        XCTAssertEqual(result.after.triangles, 14)
        XCTAssertEqual(result.after.points, 9)
        // A triangle that repeats a vertex simply goes.
        let repeated = try Mesh(vertices: cube.vertices, indices: cube.indices + [0, 1, 1]).repaired()
        XCTAssertEqual(repeated.removedDegenerate, 1)
        XCTAssertEqual(repeated.mesh.indices, cube.indices)
    }

    func testRemovesDuplicateAndCancellingTriangles() throws {
        let cube = Mesh.cube()
        let doubled = try Mesh(vertices: cube.vertices, indices: cube.indices + cube.indices[0..<6]).repaired()
        XCTAssertEqual(doubled.before.duplicateTriangles, 2)
        XCTAssertFalse(doubled.before.isOriented)
        XCTAssertEqual(doubled.removedDuplicates, 2)
        XCTAssertTrue(doubled.after.isSolid)
        XCTAssertEqual(doubled.after.triangles, 12)
        // A zero-thickness flap: two triangles on the same points facing opposite ways.
        let flap = try Mesh(vertices: cube.vertices, indices: cube.indices + [0, 2, 20, 0, 20, 2]).repaired()
        XCTAssertEqual(flap.removedDuplicates, 2)
        XCTAssertEqual(flap.mesh.indices, cube.indices)
        let kept = try Mesh(vertices: cube.vertices, indices: cube.indices + cube.indices[0..<3])
            .repaired(MeshRepairOptions(removeDuplicates: false, orient: false, maximumHoleEdges: 0))
        XCTAssertEqual(kept.after.triangles, 13)
    }

    func testOrientsShellsOutward() throws {
        let cube = Mesh.cube()
        var indices = cube.indices
        for t in [1, 4, 5, 9] { indices.swapAt(t * 3 + 1, t * 3 + 2) }
        let mixed = try Mesh(vertices: cube.vertices, indices: indices).repaired()
        XCTAssertFalse(mixed.before.isOriented)
        XCTAssertGreaterThan(mixed.before.misorientedEdges, 0)
        XCTAssertEqual(mixed.flippedTriangles, 4)
        XCTAssertTrue(mixed.after.isSolid)
        XCTAssertEqual(mixed.after.volume, 1, accuracy: 1e-9)
        XCTAssertEqual(mixed.mesh.vertices.count, 24, "the normals already faced out")

        // Inside out, normals included: both are turned.
        var inverted = cube.vertices
        for i in inverted.indices { inverted[i].normal = -inverted[i].normal }
        var reversed = cube.indices
        for t in 0..<12 { reversed.swapAt(t * 3 + 1, t * 3 + 2) }
        let result = try Mesh(vertices: inverted, indices: reversed).repaired()
        XCTAssertEqual(result.before.volume, -1, accuracy: 1e-9)
        XCTAssertEqual(result.flippedTriangles, 12)
        XCTAssertEqual(result.after.volume, 1, accuracy: 1e-9)
        for t in 0..<12 {
            let v = (0..<3).map { result.mesh.vertices[Int(result.mesh.indices[t * 3 + $0])] }
            let face = cross(v[1].position - v[0].position, v[2].position - v[0].position)
            for vertex in v { XCTAssertGreaterThan(dot(face, vertex.normal), 0) }
        }

        // Two shells, one inverted: each is judged on its own.
        var pair = try Mesh.merged([cube, try cube.transformed(translation: V3(3, 0, 0))])
        var second = pair.indices
        for t in 12..<24 { second.swapAt(t * 3 + 1, t * 3 + 2) }
        pair = Mesh(vertices: pair.vertices, indices: second)
        let both = try pair.repaired()
        XCTAssertEqual(both.flippedTriangles, 12)
        XCTAssertEqual(both.after.volume, 2, accuracy: 1e-9)

        // An open sheet keeps the side most of it faced.
        let plane = try ShapeRecipe(kind: "plane", segments: 4).build()
        var sheet = plane.indices
        for t in [3, 17] { sheet.swapAt(t * 3 + 1, t * 3 + 2) }
        let open = try Mesh(vertices: plane.vertices, indices: sheet).repaired(MeshRepairOptions(maximumHoleEdges: 0))
        XCTAssertEqual(open.flippedTriangles, 2)
        XCTAssertEqual(open.after.misorientedEdges, 0)
        XCTAssertEqual(open.mesh.indices, plane.indices)
    }

    func testFillsHoles() throws {
        let cube = Mesh.cube()
        let lidless = Mesh(vertices: cube.vertices, indices: Array(cube.indices.dropLast(6)))
        XCTAssertEqual(try lidless.topologyReport().boundaryLoops, 1)
        let result = try lidless.repaired()
        XCTAssertEqual(result.filledHoles, 1)
        XCTAssertEqual(result.addedTriangles, 2)
        XCTAssertTrue(result.after.isSolid)
        XCTAssertEqual(result.after.volume, 1, accuracy: 1e-9)
        XCTAssertEqual(result.after.eulerCharacteristic, 2)

        // A sphere with its cap sliced off: a 32-sided hole, capped flat.
        let sphere = Mesh.sphere(segments: 32)
        var cut: [UInt32] = []
        for t in 0..<sphere.indices.count / 3 {
            let corners = (0..<3).map { sphere.vertices[Int(sphere.indices[t * 3 + $0])].position }
            if corners.allSatisfy({ $0.y < 0.6 }) { cut.append(contentsOf: sphere.indices[t * 3..<t * 3 + 3]) }
        }
        let capped = try Mesh(vertices: sphere.vertices, indices: cut).repaired()
        XCTAssertEqual(capped.before.boundaryLoops, 1)
        XCTAssertEqual(capped.filledHoles, 1)
        XCTAssertEqual(capped.addedTriangles, 30)
        XCTAssertTrue(capped.after.isSolid)
        XCTAssertTrue(capped.after.isManifold)
        XCTAssertLessThan(capped.after.volume, try sphere.topologyReport().volume)
        let rim = capped.mesh.vertices.filter { $0.normal == V3(0, 1, 0) }
        XCTAssertEqual(rim.count, 32, "the cap has its own flat-shaded vertices")

        // Holes larger than the limit stay open.
        let limited = try Mesh(vertices: sphere.vertices, indices: cut).repaired(MeshRepairOptions(maximumHoleEdges: 16))
        XCTAssertEqual(limited.filledHoles, 0)
        XCTAssertFalse(limited.after.isClosed)

        // A boundary that is not flat still closes.
        var bent = lidless.vertices
        for i in bent.indices where bent[i].position.y > 0 && bent[i].position.x > 0 && bent[i].position.z > 0 { bent[i].position.y += 0.4 }
        let saddle = try Mesh(vertices: bent, indices: lidless.indices).repaired()
        XCTAssertTrue(saddle.after.isSolid)
        XCTAssertGreaterThan(saddle.after.volume, 1)
    }

    func testRepairsAnImportedSoup() throws {
        // Everything at once: cracked, a face missing, a face reversed, one doubled.
        let source = Mesh.sphere(segments: 16)
        var vertices: [Vertex] = [], indices: [UInt32] = []
        for t in 0..<source.indices.count / 3 where t != 40 {
            for i in 0..<3 {
                var vertex = source.vertices[Int(source.indices[t * 3 + (t % 7 == 3 ? [0, 2, 1][i] : i)])]
                vertex.position += V3(noise(vertices.count, 4), noise(vertices.count, 5), noise(vertices.count, 6)) * 1e-5
                indices.append(UInt32(vertices.count))
                vertices.append(vertex)
            }
        }
        indices.append(contentsOf: indices[30..<33])
        let soup = Mesh(vertices: vertices, indices: indices)
        XCTAssertFalse(try soup.topologyReport().isClosed)
        let result = try soup.repaired(MeshRepairOptions(weldDistance: 1e-4))
        XCTAssertTrue(result.after.isSolid)
        XCTAssertTrue(result.after.isManifold)
        XCTAssertEqual(result.after.eulerCharacteristic, 2)
        XCTAssertEqual(result.filledHoles, 1)
        XCTAssertEqual(result.removedDuplicates, 1)
        XCTAssertEqual(result.after.volume, try source.topologyReport().volume, accuracy: 1e-3)
        let again = try soup.repaired(MeshRepairOptions(weldDistance: 1e-4))
        XCTAssertEqual(again.mesh.indices, result.mesh.indices)
        XCTAssertEqual(again.mesh.vertices.map(\.position), result.mesh.vertices.map(\.position))
        // A repaired mesh is a fixed point.
        let settled = try result.mesh.repaired(MeshRepairOptions(weldDistance: 1e-4))
        XCTAssertEqual(settled.mesh.indices, result.mesh.indices)
        XCTAssertEqual(settled.flippedTriangles + settled.removedDuplicates + settled.removedDegenerate + settled.filledHoles, 0)
        // And a valid boolean operand.
        XCTAssertNoThrow(try result.mesh.boolean(.difference, with: Mesh.cube()))
    }

    func testRejectsInvalidInput() throws {
        let cube = Mesh.cube()
        XCTAssertThrowsError(try cube.repaired(MeshRepairOptions(weldDistance: -1)))
        XCTAssertThrowsError(try cube.repaired(MeshRepairOptions(weldDistance: .nan)))
        XCTAssertThrowsError(try cube.repaired(MeshRepairOptions(maximumHoleEdges: -1)))
        var vertices = cube.vertices
        vertices[0].position.y = .nan
        XCTAssertThrowsError(try Mesh(vertices: vertices, indices: cube.indices).repaired())
        XCTAssertThrowsError(try Mesh(vertices: vertices, indices: cube.indices).topologyReport())
        vertices = cube.vertices
        vertices[5].uv.x = .infinity
        XCTAssertThrowsError(try Mesh(vertices: vertices, indices: cube.indices).repaired())
        XCTAssertThrowsError(try cube.repaired(MeshRepairOptions(weldDistance: 1e-30)))
        let empty = try Mesh(vertices: [], indices: []).repaired()
        XCTAssertEqual(empty.after.triangles, 0)
        XCTAssertFalse(empty.after.isClosed)
    }
}
