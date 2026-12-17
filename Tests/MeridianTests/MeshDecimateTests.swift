import XCTest
@testable import Meridian

final class MeshDecimateTests: XCTestCase {
    private func bits(_ mesh: Mesh) -> [[UInt32]] {
        mesh.vertices.map { v in
            [v.position.x, v.position.y, v.position.z, v.normal.x, v.normal.y, v.normal.z, v.uv.x, v.uv.y].map(\.bitPattern)
        }
    }

    /// Area of every triangle in UV space, signed by its winding there.
    private func chartArea(_ mesh: Mesh) -> Float {
        var sum: Float = 0
        for t in 0..<mesh.indices.count / 3 {
            let a = mesh.vertices[Int(mesh.indices[t * 3])].uv, b = mesh.vertices[Int(mesh.indices[t * 3 + 1])].uv
            let c = mesh.vertices[Int(mesh.indices[t * 3 + 2])].uv
            sum += abs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)) / 2
        }
        return sum
    }

    func testSphereKeepsItsShapeTopologyAndAttributes() throws {
        let sphere = Mesh.sphere(segments: 64)
        let result = try sphere.decimated(MeshDecimateOptions(targetTriangles: 1000))
        XCTAssertTrue(result.reachedTarget)
        XCTAssertEqual(result.trianglesBefore, sphere.indices.count / 3)
        XCTAssertLessThanOrEqual(result.trianglesAfter, 1000)
        XCTAssertGreaterThanOrEqual(result.trianglesAfter, 998)
        XCTAssertGreaterThan(result.collapses, 1000)
        XCTAssertLessThan(result.error, 0.02)
        let report = try result.mesh.topologyReport()
        XCTAssertTrue(report.isSolid)
        XCTAssertTrue(report.isManifold)
        XCTAssertEqual(report.eulerCharacteristic, 2)
        XCTAssertEqual(report.volume, try sphere.topologyReport().volume, accuracy: 0.05)
        for vertex in result.mesh.vertices {
            XCTAssertEqual(length(vertex.position), 1, accuracy: 0.02)
            XCTAssertEqual(length(vertex.normal), 1, accuracy: 1e-4)
            XCTAssertGreaterThan(dot(vertex.normal, normalized(vertex.position)), 0.98)
            XCTAssertTrue((0...1).contains(vertex.uv.x) && (0...1).contains(vertex.uv.y))
            // UVs still describe the sphere's own parameterization.
            XCTAssertEqual(vertex.uv.y, acosf(max(-1, min(1, vertex.position.y / length(vertex.position)))) / .pi, accuracy: 0.03)
        }
        // No face flipped: every triangle still faces away from the center.
        for t in 0..<result.mesh.indices.count / 3 {
            let p = (0..<3).map { result.mesh.vertices[Int(result.mesh.indices[t * 3 + $0])].position }
            XCTAssertGreaterThan(dot(cross(p[1] - p[0], p[2] - p[0]), p[0] + p[1] + p[2]), 0)
        }
        // The seam is still a seam: the chart covers the same UV area, with no face stretched across it.
        XCTAssertEqual(chartArea(result.mesh), chartArea(sphere), accuracy: 0.02)
    }

    func testPolesDoNotPinTheRingsAroundThem() throws {
        // Every pole triangle has its own pole vertex, so texture coordinates
        // fan out there with no seam. Only the pole itself has to stay.
        let sphere = Mesh.sphere(segments: 64)
        let result = try sphere.decimated(MeshDecimateOptions(targetTriangles: 120))
        XCTAssertTrue(result.reachedTarget)
        XCTAssertLessThan(result.error, 0.05)
        let report = try result.mesh.topologyReport()
        XCTAssertTrue(report.isSolid)
        XCTAssertEqual(report.eulerCharacteristic, 2)
        // The poles stay exactly where they were. Free points settle just outside the sphere.
        XCTAssertTrue(result.mesh.vertices.contains { $0.position == V3(0, 1, 0) })
        XCTAssertTrue(result.mesh.vertices.contains { $0.position == V3(0, -1, 0) })
        XCTAssertEqual(report.upper.y, 1, accuracy: 0.02)
        XCTAssertEqual(report.volume, 4 / 3 * .pi, accuracy: 0.5)
    }

    func testTextureLayoutDoesNotFold() throws {
        let torus = try ShapeRecipe(kind: "torus", radius: 1, thickness: 0.3, segments: 48).build()
        let layout = try torus.uvUnwrapped(MeshUnwrapOptions(resolution: 512)).mesh
        let result = try layout.decimated(MeshDecimateOptions(targetTriangles: layout.indices.count / 12))
        XCTAssertTrue(result.reachedTarget)
        let metrics = try result.mesh.unwrapMetrics(resolution: 512)
        XCTAssertEqual(metrics.flippedTriangles, 0)
        XCTAssertEqual(metrics.charts, try layout.unwrapMetrics(resolution: 512).charts)
        XCTAssertLessThan(metrics.overlap, 0.01)
        XCTAssertTrue(try result.mesh.topologyReport().isSolid)
    }

    func testFlatRegionsCollapseCompletelyAndCornersStay() throws {
        let plane = try ShapeRecipe(kind: "plane", radius: 2, height: 3, segments: 32).build()
        let result = try plane.decimated(MeshDecimateOptions(targetTriangles: 2))
        XCTAssertEqual(result.trianglesAfter, 2)
        XCTAssertEqual(result.verticesAfter, 4)
        XCTAssertEqual(result.error, 0, accuracy: 1e-6)
        let report = try result.mesh.topologyReport(), before = try plane.topologyReport()
        XCTAssertEqual(report.area, before.area, accuracy: 1e-5)
        XCTAssertEqual(report.lower, before.lower)
        XCTAssertEqual(report.upper, before.upper)
        XCTAssertEqual(report.boundaryEdges, 4)
        XCTAssertEqual(Set(result.mesh.vertices.map { [$0.uv.x, $0.uv.y] }), [[0, 0], [1, 0], [0, 1], [1, 1]])
        // A zero error bound alone removes everything that costs nothing.
        let free = try plane.decimated(MeshDecimateOptions(maximumError: 0))
        XCTAssertEqual(free.trianglesAfter, 2)
        XCTAssertFalse(free.reachedTarget)
    }

    func testLockedBoundariesDoNotMove() throws {
        let plane = try ShapeRecipe(kind: "plane", segments: 16).build()
        let result = try plane.decimated(MeshDecimateOptions(targetTriangles: 2, lockBoundaries: true))
        XCTAssertFalse(result.reachedTarget)
        let report = try result.mesh.topologyReport()
        XCTAssertEqual(report.boundaryEdges, 64)
        XCTAssertLessThan(result.trianglesAfter, 100)
        XCTAssertEqual(report.area, try plane.topologyReport().area, accuracy: 1e-5)
        let rim = Set(plane.vertices.filter { abs($0.position.x) == 0.5 || abs($0.position.z) == 0.5 }.map { [$0.position.x, $0.position.z] })
        XCTAssertEqual(Set(result.mesh.vertices.map { [$0.position.x, $0.position.z] }), rim)
    }

    func testHardEdgesAndCornersSurvive() throws {
        // Every cube corner joins three hard edges, so nothing may go.
        let cube = try Mesh.cube().decimated(MeshDecimateOptions(targetTriangles: 4))
        XCTAssertFalse(cube.reachedTarget)
        XCTAssertEqual(cube.collapses, 0)
        XCTAssertEqual(cube.mesh.indices, Mesh.cube().indices)
        XCTAssertEqual(bits(cube.mesh), bits(Mesh.cube()))

        // A cylinder: the rims are hard edges and the side has a UV seam.
        let cylinder = try ShapeRecipe(kind: "cylinder", radius: 0.5, height: 2, segments: 96).build()
        let before = try cylinder.topologyReport()
        let result = try cylinder.decimated(MeshDecimateOptions(maximumError: 0.002))
        let report = try result.mesh.topologyReport()
        XCTAssertLessThan(result.trianglesAfter, result.trianglesBefore * 2 / 3)
        XCTAssertLessThanOrEqual(result.error, 0.002)
        XCTAssertTrue(report.isSolid)
        XCTAssertTrue(report.isManifold)
        XCTAssertEqual(report.eulerCharacteristic, 2)
        XCTAssertEqual(report.volume, before.volume, accuracy: 0.01 * before.volume)
        XCTAssertEqual(report.lower.y, -1)
        XCTAssertEqual(report.upper.y, 1)
        for vertex in result.mesh.vertices {
            // Rim vertices stay on the rim with their cap or side normal intact.
            let radius = (vertex.position.x * vertex.position.x + vertex.position.z * vertex.position.z).squareRoot()
            if abs(vertex.normal.y) < 0.5 { XCTAssertEqual(radius, 0.5, accuracy: 2e-3) }
            else { XCTAssertEqual(abs(vertex.position.y), 1, accuracy: 1e-6) }
        }
        XCTAssertEqual(chartArea(result.mesh), chartArea(cylinder), accuracy: 0.02 * chartArea(cylinder))
    }

    func testSharpAngleKeepsASmoothShadedRidge() throws {
        // A tent with one shared vertex per grid point, so the ridge is not a discontinuity.
        var builder = MeshBuilder(vertices: 0, triangles: 0)
        let n = 16
        for row in 0...n {
            for column in 0...n {
                let x = Float(column) / Float(n) * 2 - 1
                builder.vertices.append(Vertex(position: V3(x, 1 - abs(x), Float(row) / Float(n)), normal: V3(0, 1, 0),
                                               uv: V2(Float(column) / Float(n), Float(row) / Float(n))))
                if row > 0 && column > 0 {
                    let i = UInt32(builder.vertices.count - 1), previous = i - UInt32(n + 1)
                    builder.quad(previous - 1, i - 1, i, previous)
                }
            }
        }
        let tent = builder.build()
        let result = try tent.decimated(MeshDecimateOptions(targetTriangles: 4, sharpAngle: 30))
        XCTAssertEqual(result.trianglesAfter, 4)
        let report = try result.mesh.topologyReport()
        XCTAssertEqual(report.area, 2 * 2.0.squareRoot(), accuracy: 1e-5)
        XCTAssertEqual(result.mesh.vertices.filter { $0.position.x == 0 }.count, 2)
        XCTAssertEqual(result.mesh.vertices.count, 6)
    }

    func testPreservesGenusAndBooleanSeams() throws {
        let torus = try ShapeRecipe(kind: "torus", radius: 1, thickness: 0.3, segments: 64).build()
        let reduced = try torus.decimated(MeshDecimateOptions(targetTriangles: 600))
        let report = try reduced.mesh.topologyReport()
        XCTAssertTrue(report.isSolid)
        XCTAssertTrue(report.isManifold)
        XCTAssertEqual(report.eulerCharacteristic, 0)
        XCTAssertLessThanOrEqual(reduced.trianglesAfter, 600)

        // The intersection curve of a boolean is a hard edge, so it stays closed and sharp.
        let lens = try Mesh.sphere(segments: 48).boolean(.intersection, with: try Mesh.sphere(segments: 48).transformed(translation: V3(1, 0, 0)))
        let before = lens.statistics.topology
        let result = try lens.mesh.decimated(MeshDecimateOptions(targetTriangles: before.triangles / 4))
        let after = try result.mesh.topologyReport()
        XCTAssertTrue(after.isSolid)
        XCTAssertEqual(after.eulerCharacteristic, 2)
        XCTAssertEqual(after.volume, before.volume, accuracy: 0.03 * before.volume)
        XCTAssertLessThanOrEqual(after.triangles, before.triangles / 4 + 1)
        // Rim vertices lie on the plane between the spheres, as before.
        XCTAssertTrue(result.mesh.vertices.contains { abs($0.position.x - 0.5) < 1e-4 })
    }

    func testErrorBoundLimitsDeviation() throws {
        let sphere = Mesh.sphere(segments: 96)
        var previous = sphere.indices.count / 3
        for bound in [0.0005, 0.002, 0.01] as [Float] {
            let result = try sphere.decimated(MeshDecimateOptions(maximumError: bound))
            XCTAssertLessThanOrEqual(result.error, bound)
            XCTAssertLessThan(result.trianglesAfter, previous, "a looser bound removes more")
            previous = result.trianglesAfter
            for vertex in result.mesh.vertices { XCTAssertEqual(length(vertex.position), 1, accuracy: 6 * bound + 1e-4) }
            XCTAssertTrue(try result.mesh.topologyReport().isSolid)
        }
        // Both limits together: whichever stops first.
        let both = try sphere.decimated(MeshDecimateOptions(targetTriangles: 5000, maximumError: 0.01))
        XCTAssertTrue(both.reachedTarget)
        XCTAssertGreaterThanOrEqual(both.trianglesAfter, 4998)
    }

    func testDeterministicAndIdempotentAtTarget() throws {
        let mesh = try ShapeRecipe(kind: "torus", radius: 1, thickness: 0.3, segments: 48).build()
        let first = try mesh.decimated(MeshDecimateOptions(targetTriangles: 900))
        let second = try mesh.decimated(MeshDecimateOptions(targetTriangles: 900))
        XCTAssertEqual(first.mesh.indices, second.mesh.indices)
        XCTAssertEqual(bits(first.mesh), bits(second.mesh))
        let again = try first.mesh.decimated(MeshDecimateOptions(targetTriangles: 900))
        XCTAssertEqual(again.collapses, 0)
        XCTAssertEqual(again.mesh.indices, first.mesh.indices)
        XCTAssertEqual(bits(again.mesh), bits(first.mesh))
    }

    func testRejectsInvalidInput() throws {
        let sphere = Mesh.sphere(segments: 12)
        XCTAssertThrowsError(try sphere.decimated(MeshDecimateOptions()))
        XCTAssertThrowsError(try sphere.decimated(MeshDecimateOptions(targetTriangles: -1)))
        XCTAssertThrowsError(try sphere.decimated(MeshDecimateOptions(maximumError: -0.1)))
        XCTAssertThrowsError(try sphere.decimated(MeshDecimateOptions(maximumError: .nan)))
        XCTAssertThrowsError(try sphere.decimated(MeshDecimateOptions(targetTriangles: 10, sharpAngle: 200)))
        var vertices = sphere.vertices
        vertices[3].position.z = .infinity
        XCTAssertThrowsError(try Mesh(vertices: vertices, indices: sphere.indices).decimated(MeshDecimateOptions(targetTriangles: 10)))
        vertices = sphere.vertices
        vertices[3].uv.y = .nan
        XCTAssertThrowsError(try Mesh(vertices: vertices, indices: sphere.indices).decimated(MeshDecimateOptions(targetTriangles: 10)))
        // A closed surface cannot shrink to nothing: it stops at a valid solid.
        let least = try sphere.decimated(MeshDecimateOptions(targetTriangles: 0))
        XCTAssertFalse(least.reachedTarget)
        XCTAssertTrue(try least.mesh.topologyReport().isSolid)
        XCTAssertGreaterThanOrEqual(least.trianglesAfter, 4)
        let empty = try Mesh(vertices: [], indices: []).decimated(MeshDecimateOptions(targetTriangles: 0))
        XCTAssertEqual(empty.trianglesAfter, 0)
    }
}
