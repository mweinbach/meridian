import XCTest
@testable import Meridian

/// Timings on representative sizes. Run in release with
/// `MERIDIAN_MESH_BENCHMARK=1 swift test -c release --filter MeshToolsBenchmarks`.
final class MeshToolsBenchmarks: XCTestCase {
    private func timed<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
        let start = DispatchTime.now().uptimeNanoseconds
        let value = try body()
        print(String(format: "BENCH %@: %.3f s", label, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9))
        return value
    }

    func testBooleans() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_MESH_BENCHMARK"] == "1", "Set MERIDIAN_MESH_BENCHMARK=1")
        for segments in [128, 256, 512, 724] {
            let a = Mesh.sphere(segments: segments), b = try a.transformed(translation: V3(0.9, 0.2, 0.1))
            let count = a.indices.count / 3
            for operation in MeshBooleanOperation.allCases {
                let result = try timed("boolean \(operation.rawValue) spheres \(count) + \(count) triangles") { try a.boolean(operation, with: b) }
                XCTAssertTrue(result.statistics.topology.isSolid)
                print("BENCH   result \(result.mesh.indices.count / 3) triangles, \(result.statistics.cutTriangles) cut, "
                      + "\(result.statistics.candidatePairs) pairs, \(result.statistics.exactEvaluations) exact")
            }
        }
        // A dense curve: a torus threaded through a sphere, and many small solids against one large.
        let torus = try ShapeRecipe(kind: "torus", radius: 1, thickness: 0.3, segments: 384).build()
        let sphere = Mesh.sphere(segments: 384)
        let drilled = try timed("boolean difference sphere \(sphere.indices.count / 3) - torus \(torus.indices.count / 3)") {
            try sphere.boolean(.difference, with: torus)
        }
        XCTAssertTrue(drilled.statistics.topology.isSolid)
        var studs: [Mesh] = []
        for i in 0..<400 {
            let angle = Float(i) * 2.399963, y = 1 - 2 * (Float(i) + 0.5) / 400, r = (1 - y * y).squareRoot()
            studs.append(try Mesh.sphere(segments: 24).transformed(translation: V3(cos(angle) * r, y, sin(angle) * r), scale: V3(repeating: 0.07)))
        }
        let cloud = try Mesh.merged(studs)
        let studded = try timed("boolean union sphere \(sphere.indices.count / 3) + 400 shells \(cloud.indices.count / 3)") {
            try sphere.boolean(.union, with: cloud)
        }
        XCTAssertTrue(studded.statistics.topology.isSolid)
        // Coplanar and coincident: the same surface twice.
        let grid = Mesh.sphere(segments: 256)
        let same = try timed("boolean intersection identical spheres \(grid.indices.count / 3)") { try grid.boolean(.intersection, with: grid) }
        XCTAssertTrue(same.statistics.topology.isSolid)
    }

    func testRepairDecimateAndUnwrap() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_MESH_BENCHMARK"] == "1", "Set MERIDIAN_MESH_BENCHMARK=1")
        for segments in [256, 512] {
            let sphere = Mesh.sphere(segments: segments), count = sphere.indices.count / 3
            // An unindexed soup with jitter, as a scan or a careless export would deliver it.
            var vertices: [Vertex] = []
            for (i, index) in sphere.indices.enumerated() {
                var vertex = sphere.vertices[Int(index)]
                vertex.position += V3(repeating: Float(i % 7) * 1e-7)
                vertices.append(vertex)
            }
            let soup = Mesh(vertices: vertices, indices: (0..<UInt32(vertices.count)).map { $0 })
            _ = try timed("topology report \(count) triangles") { try sphere.topologyReport() }
            let repaired = try timed("repair with weld \(count) triangles") { try soup.repaired(MeshRepairOptions(weldDistance: 1e-5)) }
            XCTAssertTrue(repaired.after.isSolid)
            for target in [count / 2, count / 10, count / 100] {
                let result = try timed("decimate \(count) to \(target) triangles") { try sphere.decimated(MeshDecimateOptions(targetTriangles: target)) }
                XCTAssertTrue(result.reachedTarget)
                print(String(format: "BENCH   error %.5f m", result.error))
            }
        }
        for segments in [64, 128, 256, 512] {
            let sphere = Mesh.sphere(segments: segments), count = sphere.indices.count / 3
            for method in [MeshUnwrapOptions.Method.charts, .angle] {
                let result = try timed("unwrap \(method.rawValue) sphere \(count) triangles") {
                    try sphere.uvUnwrapped(MeshUnwrapOptions(method: method, resolution: 2048))
                }
                let m = result.metrics
                print(String(format: "BENCH   %d charts, angle %.3f, area %.3f, coverage %.2f, overlap %.4f", m.charts, m.angleDistortion,
                             m.areaDistortion, m.coverage, m.overlap))
            }
        }
        let torus = try ShapeRecipe(kind: "torus", radius: 1, thickness: 0.3, segments: 256).build()
        let relaxed = try timed("unwrap charts torus \(torus.indices.count / 3) triangles, 10 relaxations") {
            try torus.uvUnwrapped(MeshUnwrapOptions(relaxIterations: 10, resolution: 2048))
        }
        XCTAssertEqual(relaxed.metrics.overlap, 0)
    }
}
