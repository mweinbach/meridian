import XCTest
@testable import Meridian

final class MeshUnwrapTests: XCTestCase {
    private struct Box {
        var low = V2(repeating: .infinity), high = V2(repeating: -.infinity)
        var layout = 0.0, surface = 0.0
    }

    /// Structural guarantees of every layout: the same triangles, coordinates
    /// in the unit square, nothing flipped or overlapping, charts apart by
    /// the margin, one texel density, and no vertex shared between charts.
    @discardableResult
    private func verify(_ source: Mesh, _ result: MeshUnwrapResult, _ options: MeshUnwrapOptions,
                        file: StaticString = #filePath, line: UInt = #line) -> [Box] {
        let mesh = result.mesh
        XCTAssertEqual(mesh.indices.count, source.indices.count, file: file, line: line)
        XCTAssertEqual(result.chart.count, mesh.indices.count / 3, file: file, line: line)
        XCTAssertEqual(result.metrics.flippedTriangles, 0, file: file, line: line)
        XCTAssertEqual(result.metrics.overlap, 0, file: file, line: line)
        XCTAssertEqual(result.metrics.vertices, mesh.vertices.count, file: file, line: line)
        var boxes = [Box](repeating: Box(), count: result.metrics.charts), owner = [Int](repeating: -1, count: mesh.vertices.count)
        for t in 0..<mesh.indices.count / 3 {
            let chart = Int(result.chart[t])
            XCTAssertLessThan(chart, boxes.count, file: file, line: line)
            let v = (0..<3).map { mesh.vertices[Int(mesh.indices[t * 3 + $0])] }
            for i in 0..<3 {
                let before = source.vertices[Int(source.indices[t * 3 + i])]
                XCTAssertEqual(v[i].position, before.position, file: file, line: line)
                XCTAssertEqual(v[i].normal, before.normal, file: file, line: line)
                XCTAssertTrue((0...1).contains(v[i].uv.x) && (0...1).contains(v[i].uv.y), file: file, line: line)
                boxes[chart].low = pointwiseMin(boxes[chart].low, v[i].uv)
                boxes[chart].high = pointwiseMax(boxes[chart].high, v[i].uv)
                let index = Int(mesh.indices[t * 3 + i])
                XCTAssertTrue(owner[index] < 0 || owner[index] == chart, "a vertex spans two charts", file: file, line: line)
                owner[index] = chart
            }
            let image = (v[1].uv.x - v[0].uv.x) * (v[2].uv.y - v[0].uv.y) - (v[1].uv.y - v[0].uv.y) * (v[2].uv.x - v[0].uv.x)
            XCTAssertLessThan(image, 0, "texture rows run downward, so images wind clockwise", file: file, line: line)
            boxes[chart].layout += Double(abs(image)) / 2
            boxes[chart].surface += Double(length(cross(v[1].position - v[0].position, v[2].position - v[0].position))) / 2
        }
        let margin = Float(options.margin) / Float(options.resolution), slack: Float = 1e-5
        let density = boxes.reduce(0) { $0 + $1.layout } / boxes.reduce(0) { $0 + $1.surface }
        for (i, box) in boxes.enumerated() {
            XCTAssertGreaterThanOrEqual(box.low.x, margin / 2 - slack, file: file, line: line)
            XCTAssertGreaterThanOrEqual(box.low.y, margin / 2 - slack, file: file, line: line)
            XCTAssertLessThanOrEqual(box.high.x, 1 - margin / 2 + slack, file: file, line: line)
            XCTAssertLessThanOrEqual(box.high.y, 1 - margin / 2 + slack, file: file, line: line)
            XCTAssertEqual(box.layout / box.surface, density, accuracy: 0.01 * density, "charts share one texel density", file: file, line: line)
            for other in boxes[(i + 1)...] {
                let gap = max(max(other.low.x - box.high.x, box.low.x - other.high.x), max(other.low.y - box.high.y, box.low.y - other.high.y))
                XCTAssertGreaterThanOrEqual(gap, margin - slack, "charts closer than the margin", file: file, line: line)
            }
        }
        return boxes
    }

    func testSolverReproducesALinearField() {
        // A grid Laplacian with its border pinned to a linear field has that field as its solution.
        let n = 24
        var triangles: [Int32] = []
        for y in 0..<n {
            for x in 0..<n {
                let a = Int32(y * (n + 1) + x), b = a + 1, c = a + Int32(n + 1), d = c + 1
                triangles.append(contentsOf: [a, b, d, a, d, c])
            }
        }
        var system = MeshUnwrapSystem(count: (n + 1) * (n + 1), triangles: triangles)
        for t in stride(from: 0, to: triangles.count, by: 3) {
            for i in 0..<3 {
                let a = triangles[t + i], b = triangles[t + (i + 1) % 3]
                system.add(a, a, SIMD4(1, 0, 0, 1))
                system.add(b, b, SIMD4(1, 0, 0, 1))
                system.add(a, b, SIMD4(-1, 0, 0, -1))
                system.add(b, a, SIMD4(-1, 0, 0, -1))
            }
        }
        // The diagonal edges make the stencil skew, but any linear field is still harmonic for it.
        func field(_ i: Int) -> D2 { D2(3 * Double(i % (n + 1)) - Double(i / (n + 1)), 0.5 * Double(i / (n + 1)) + 2) }
        var x = [D2](repeating: .zero, count: system.count)
        for i in 0..<system.count where i % (n + 1) == 0 || i % (n + 1) == n || i / (n + 1) == 0 || i / (n + 1) == n {
            system.pinned[i] = true
            x[i] = field(i)
        }
        let iterations = system.solve(&x, tolerance: 1e-12)
        XCTAssertGreaterThan(iterations, 0)
        XCTAssertLessThan(iterations, 200)
        for i in 0..<system.count {
            XCTAssertEqual(x[i].x, field(i).x, accuracy: 1e-8)
            XCTAssertEqual(x[i].y, field(i).y, accuracy: 1e-8)
        }
    }

    func testCubeUnfoldsIntoSixUndistortedSquares() throws {
        for method in [MeshUnwrapOptions.Method.angle, .charts] {
            let options = MeshUnwrapOptions(method: method, resolution: 512, margin: 8)
            let result = try Mesh.cube().uvUnwrapped(options)
            let boxes = verify(Mesh.cube(), result, options)
            XCTAssertEqual(result.metrics.charts, 6)
            XCTAssertEqual(result.metrics.seamEdges, 12)
            XCTAssertEqual(result.mesh.vertices.count, 24)
            XCTAssertEqual(result.metrics.angleDistortion, 1, accuracy: 1e-5)
            XCTAssertEqual(result.metrics.maximumAngleDistortion, 1, accuracy: 1e-5)
            XCTAssertEqual(result.metrics.areaDistortion, 1, accuracy: 1e-5)
            XCTAssertEqual(result.metrics.stretch, 1, accuracy: 1e-5)
            for box in boxes {
                XCTAssertEqual(box.high.x - box.low.x, box.high.y - box.low.y, accuracy: 1e-5)
                XCTAssertEqual(box.surface, 1, accuracy: 1e-6)
            }
            // Three squares across with margins: each just under a third of the texture.
            let side: Double = (1 - 3 * 8 / 512) / 3
            XCTAssertEqual(Double(boxes[0].high.x - boxes[0].low.x), side, accuracy: 2e-3)
            XCTAssertEqual(result.metrics.coverage, 6 * side * side, accuracy: 0.01)
            XCTAssertEqual(result.metrics.texelsPerMeter, 512 * side, accuracy: 1)
        }
    }

    func testPlaneIsOneIsometricChart() throws {
        let plane = try ShapeRecipe(kind: "plane", radius: 1, height: 1, segments: 12).build()
        let options = MeshUnwrapOptions(method: .seams, resolution: 256, margin: 2)
        let result = try plane.uvUnwrapped(options)
        verify(plane, result, options)
        XCTAssertEqual(result.metrics.charts, 1)
        XCTAssertEqual(result.metrics.seamEdges, 0)
        XCTAssertEqual(result.mesh.vertices.count, plane.vertices.count)
        XCTAssertEqual(result.metrics.maximumAngleDistortion, 1, accuracy: 1e-4)
        XCTAssertEqual(result.metrics.maximumAreaDistortion, 1, accuracy: 1e-4)
        // The long side fills the texture, less the margin.
        let rows = result.mesh.vertices.map(\.uv.y), columns = result.mesh.vertices.map(\.uv.x)
        XCTAssertEqual(max(rows.max()! - rows.min()!, columns.max()! - columns.min()!), 1 - 2 / 256, accuracy: 1e-4)
        XCTAssertEqual(result.metrics.coverage, 0.5, accuracy: 0.02)
    }

    func testCylinderUnrollsAlongASuppliedSeam() throws {
        let cylinder = try ShapeRecipe(kind: "cylinder", radius: 0.5, height: 2, segments: 48).build()
        // Rims are creases. Without a cut the side is a ring, which has no flat image
        // of its own, so it is halved into two strips that unroll exactly.
        let ring = try cylinder.uvUnwrapped(MeshUnwrapOptions(method: .angle, angle: 60))
        verify(cylinder, ring, MeshUnwrapOptions(method: .angle, angle: 60))
        XCTAssertEqual(ring.metrics.charts, 4)
        XCTAssertEqual(ring.metrics.maximumAreaDistortion, 1, accuracy: 1e-3)

        // Cut the side along one vertical line of edges.
        var seams: [SIMD2<UInt32>] = []
        var line = V2(repeating: .infinity)
        for vertex in cylinder.vertices where abs(vertex.normal.y) < 0.5 {
            let place = V2(vertex.position.x, vertex.position.z)
            if place.x < line.x || (place.x == line.x && place.y < line.y) { line = place }
        }
        for t in 0..<cylinder.indices.count / 3 {
            for i in 0..<3 {
                let a = cylinder.indices[t * 3 + i], b = cylinder.indices[t * 3 + (i + 1) % 3]
                let p = cylinder.vertices[Int(a)].position, q = cylinder.vertices[Int(b)].position
                if V2(p.x, p.z) == line && V2(q.x, q.z) == line && p.y != q.y { seams.append(SIMD2(a, b)) }
            }
        }
        XCTAssertFalse(seams.isEmpty)
        let options = MeshUnwrapOptions(method: .angle, seams: seams, angle: 60)
        let result = try cylinder.uvUnwrapped(options)
        let boxes = verify(cylinder, result, options)
        XCTAssertEqual(result.metrics.charts, 3)
        XCTAssertEqual(result.metrics.maximumAngleDistortion, 1, accuracy: 1e-3)
        XCTAssertEqual(result.metrics.maximumAreaDistortion, 1, accuracy: 1e-3)
        // The side is a rectangle whose sides are the height and the polygon's perimeter.
        let side = boxes.max { $0.surface < $1.surface }!
        let perimeter = 48 * 2 * 0.5 * sin(Float.pi / 48), extent = side.high - side.low
        XCTAssertEqual(max(extent.x, extent.y) / min(extent.x, extent.y), perimeter / 2, accuracy: 1e-3)
    }

    func testClosedSurfacesAreCutUntilTheyLieFlat() throws {
        let sphere = Mesh.sphere(segments: 32)
        // No seams asked for: a closed chart is halved until its pieces flatten.
        let options = MeshUnwrapOptions(method: .seams)
        let closed = try sphere.uvUnwrapped(options)
        verify(sphere, closed, options)
        XCTAssertGreaterThanOrEqual(closed.metrics.charts, 2)
        XCTAssertGreaterThan(closed.metrics.seamEdges, 0)

        let torus = try ShapeRecipe(kind: "torus", radius: 1, thickness: 0.35, segments: 32).build()
        let automatic = MeshUnwrapOptions(method: .charts)
        let result = try torus.uvUnwrapped(automatic)
        verify(torus, result, automatic)
        XCTAssertGreaterThanOrEqual(result.metrics.charts, 4)
        XCTAssertLessThan(result.metrics.stretch, 1.3)
    }

    func testChartGrowingBoundsDistortion() throws {
        let sphere = Mesh.sphere(segments: 48)
        let options = MeshUnwrapOptions(method: .charts, angle: 60, maximumStretch: 1.15)
        let result = try sphere.uvUnwrapped(options)
        verify(sphere, result, options)
        XCTAssertGreaterThanOrEqual(result.metrics.charts, 4)
        XCTAssertLessThanOrEqual(result.metrics.charts, 40)
        // Conformal charts: angles nearly exact, area within the stretch bound.
        XCTAssertLessThan(result.metrics.angleDistortion, 1.03)
        XCTAssertLessThan(result.metrics.areaDistortion, 1.25)
        XCTAssertLessThan(result.metrics.stretch, 1.2)
        XCTAssertGreaterThan(result.metrics.coverage, 0.35)
        // A tighter bound buys less distortion with more charts.
        let tight = try sphere.uvUnwrapped(MeshUnwrapOptions(method: .charts, angle: 30, maximumStretch: 1.02))
        XCTAssertGreaterThan(tight.metrics.charts, result.metrics.charts)
        XCTAssertLessThan(tight.metrics.areaDistortion, result.metrics.areaDistortion)
        XCTAssertLessThan(tight.metrics.stretch, 1.05)
        // The existing sphere mapping is far from conformal at the poles and stretched throughout.
        let original = try sphere.unwrapMetrics()
        XCTAssertGreaterThan(original.angleDistortion, result.metrics.angleDistortion)
        XCTAssertGreaterThan(original.areaDistortion, result.metrics.areaDistortion)
    }

    /// Charts seen along their mean normal, with no solve: as valid a layout,
    /// with a stretch no larger than the cone the charts grew in allows.
    func testProjectedChartsLieFlatWithoutASolve() throws {
        let sphere = Mesh.sphere(segments: 48)
        let options = MeshUnwrapOptions(method: .charts, angle: 40, maximumStretch: 1.6, projected: true)
        let result = try sphere.uvUnwrapped(options)
        verify(sphere, result, options)
        XCTAssertGreaterThanOrEqual(result.metrics.charts, 6)
        XCTAssertLessThan(result.metrics.maximumAngleDistortion, 1 / cos(40 * Double.pi / 180) + 0.05)
        XCTAssertNotEqual(result.mesh.vertices.map(\.uv), try sphere.uvUnwrapped(MeshUnwrapOptions(method: .charts, angle: 40,
                                                                                                    maximumStretch: 1.6)).mesh.vertices.map(\.uv))
    }

    func testRelaxationEvensOutArea() throws {
        // A spherical cap as one chart: conformal maps shrink the middle against the rim.
        let sphere = Mesh.sphere(segments: 48)
        var indices: [UInt32] = []
        for t in 0..<sphere.indices.count / 3 {
            let corners = (0..<3).map { sphere.vertices[Int(sphere.indices[t * 3 + $0])].position }
            if corners.allSatisfy({ $0.y > 0.2 }) { indices.append(contentsOf: sphere.indices[t * 3..<t * 3 + 3]) }
        }
        let cap = Mesh(vertices: sphere.vertices, indices: indices).removingUnusedVertices()
        let conformal = try cap.uvUnwrapped(MeshUnwrapOptions(method: .seams))
        let relaxed = try cap.uvUnwrapped(MeshUnwrapOptions(method: .seams, relaxIterations: 30))
        verify(cap, conformal, MeshUnwrapOptions(method: .seams))
        verify(cap, relaxed, MeshUnwrapOptions(method: .seams, relaxIterations: 30))
        XCTAssertEqual(conformal.metrics.charts, 1)
        XCTAssertEqual(relaxed.metrics.charts, 1)
        XCTAssertLessThan(conformal.metrics.angleDistortion, 1.06)
        XCTAssertGreaterThan(conformal.metrics.areaDistortion, 1.15)
        XCTAssertLessThan(relaxed.metrics.areaDistortion, conformal.metrics.areaDistortion - 0.05)
        XCTAssertGreaterThan(relaxed.metrics.angleDistortion, conformal.metrics.angleDistortion)
        XCTAssertLessThan(relaxed.metrics.stretch, conformal.metrics.stretch)
    }

    func testMeasuresExistingCoordinates() throws {
        // Every cube face maps onto the whole texture: full coverage, all of it shared.
        let cube = try Mesh.cube().unwrapMetrics(resolution: 64)
        XCTAssertEqual(cube.charts, 6)
        XCTAssertEqual(cube.coverage, 1)
        XCTAssertEqual(cube.overlap, 1)
        XCTAssertEqual(cube.flippedTriangles, 0)
        XCTAssertEqual(cube.angleDistortion, 1, accuracy: 1e-6)
        XCTAssertEqual(cube.areaDistortion, 1, accuracy: 1e-6)
        XCTAssertEqual(cube.texelsPerMeter, 64, accuracy: 1e-3)
        // One mirrored face is wound against the others.
        var vertices = Mesh.cube().vertices
        for i in 0..<4 { vertices[i].uv.x = 1 - vertices[i].uv.x }
        XCTAssertEqual(try Mesh(vertices: vertices, indices: Mesh.cube().indices).unwrapMetrics().flippedTriangles, 2)
        // A plane stretched to twice its width in the texture is sheared 2:1 everywhere.
        let plane = try ShapeRecipe(kind: "plane", radius: 1, height: 1, segments: 4).build().unwrapMetrics()
        XCTAssertEqual(plane.angleDistortion, 2, accuracy: 1e-4)
        XCTAssertEqual(plane.areaDistortion, 1, accuracy: 1e-4)
        XCTAssertEqual(plane.stretch, (1.25).squareRoot(), accuracy: 1e-4)
        XCTAssertEqual(plane.overlap, 0)
    }

    func testDeterministic() throws {
        let mesh = try ShapeRecipe(kind: "torus", radius: 1, thickness: 0.4, segments: 24).build()
        let first = try mesh.uvUnwrapped(), second = try mesh.uvUnwrapped()
        XCTAssertEqual(first.mesh.indices, second.mesh.indices)
        XCTAssertEqual(first.mesh.vertices.map(\.uv), second.mesh.vertices.map(\.uv))
        XCTAssertEqual(first.chart, second.chart)
        XCTAssertEqual(first.metrics, second.metrics)
    }

    func testRejectsInvalidInput() throws {
        let cube = Mesh.cube()
        XCTAssertThrowsError(try cube.uvUnwrapped(MeshUnwrapOptions(angle: -1)))
        XCTAssertThrowsError(try cube.uvUnwrapped(MeshUnwrapOptions(angle: .nan)))
        XCTAssertThrowsError(try cube.uvUnwrapped(MeshUnwrapOptions(maximumStretch: 0.5)))
        XCTAssertThrowsError(try cube.uvUnwrapped(MeshUnwrapOptions(relaxIterations: -1)))
        XCTAssertThrowsError(try cube.uvUnwrapped(MeshUnwrapOptions(resolution: 8)))
        XCTAssertThrowsError(try cube.uvUnwrapped(MeshUnwrapOptions(resolution: 64, margin: 17)))
        XCTAssertThrowsError(try cube.uvUnwrapped(MeshUnwrapOptions(seams: [SIMD2(0, 99)])))
        XCTAssertThrowsError(try cube.uvUnwrapped(MeshUnwrapOptions(seams: [SIMD2(0, 7)]))) { XCTAssertTrue("\($0)".contains("not an edge")) }
        XCTAssertNoThrow(try cube.uvUnwrapped(MeshUnwrapOptions(seams: [SIMD2(0, 1)])))
        XCTAssertThrowsError(try Mesh(vertices: [], indices: []).uvUnwrapped())
        XCTAssertThrowsError(try Mesh(vertices: cube.vertices, indices: cube.indices + [0, 1, 1]).uvUnwrapped())
        var vertices = cube.vertices
        vertices[0].position.x = .nan
        XCTAssertThrowsError(try Mesh(vertices: vertices, indices: cube.indices).uvUnwrapped())
        XCTAssertThrowsError(try cube.unwrapMetrics(resolution: 4))
        // More charts than the margin leaves room for.
        XCTAssertThrowsError(try Mesh.sphere(segments: 48).uvUnwrapped(MeshUnwrapOptions(method: .angle, angle: 0, resolution: 64, margin: 8))) {
            XCTAssertTrue("\($0)".contains("do not fit"))
        }
    }

    func testNeedleTrianglesFromABooleanDoNotShatterCharts() throws {
        // A fine cylinder through a cube leaves long thin triangles on the cube's faces.
        let drill = try ShapeRecipe(kind: "cylinder", radius: 0.25, height: 2, segments: 96).build()
        let block = try Mesh.cube().boolean(.difference, with: drill).mesh
        let result = try block.uvUnwrapped(MeshUnwrapOptions(method: .charts, resolution: 1024))
        let m = result.metrics
        XCTAssertEqual(m.flippedTriangles, 0)
        XCTAssertEqual(m.overlap, 0)
        XCTAssertLessThanOrEqual(m.charts, 12)
        XCTAssertLessThan(m.stretch, 1.15)
        XCTAssertLessThan(m.maximumAngleDistortion, 1.01)
        XCTAssertLessThanOrEqual(m.angleDistortion, m.maximumAngleDistortion)
        XCTAssertEqual(try result.mesh.unwrapMetrics(resolution: 1024), m)
    }
}
