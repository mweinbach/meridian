import XCTest
@testable import Meridian

final class DenseMeshTests: XCTestCase {
    private typealias Recipe = DenseMeshRecipe
    private struct Edge: Hashable {
        let a, b: V3
    }

    func testExactAllocationAtTheGLBLimitAndBeforeRejectingOverflow() throws {
        let plan = try Recipe(form: .plane(span: V2(20, 15)), segments: 2048, rings: 2048)
        XCTAssertEqual(plan.vertices, 4_198_401)
        XCTAssertEqual(plan.triangles, 8_388_608)
        XCTAssertEqual(plan.meshBytes, 4_198_401 * MemoryLayout<Vertex>.stride + 100_663_296)
        XCTAssertEqual(plan.bufferBytes, 235_012_128)
        let globe = try Recipe(form: .sphere(radius: 0.6), segments: 2048, rings: 1024)
        XCTAssertEqual(globe.vertices, 2_100_223)
        XCTAssertEqual(globe.triangles, 4_190_208)
        for count in [0, -1, 2049, 16_384, Int.max] {
            XCTAssertThrowsError(try Recipe(form: .plane(span: V2(2, 2)), segments: count, rings: 2048))
        }
        XCTAssertThrowsError(try Recipe(form: .sphere(radius: 1), segments: 2048, triangleBudget: 4_190_207))
        XCTAssertThrowsError(try Recipe(form: .sphere(radius: 1), segments: 2))
        XCTAssertThrowsError(try Recipe(form: .torus(radius: 1, tubeRadius: 0.1), rings: 2))
        XCTAssertThrowsError(try Recipe(form: .sphere(radius: 1), uvScale: V2(.nan, 1)))
        XCTAssertThrowsError(try Recipe(form: .lathe(profile: [V2(1, 0), V2(1, 1)]), rings: 2))
        XCTAssertThrowsError(try Recipe(form: .lathe(profile: [V2(1, 0), V2(0, 1), V2(1, 2)])))
        XCTAssertThrowsError(try Recipe(form: .lathe(profile: [V2(1, 0), V2(2, 2), V2(2, 0), V2(1, 2)])))
    }

    func testHeightMapMovesGeometryAndItsReconstructedNormals() throws {
        let texture = try Texture2D(width: 4, height: 1, pixels: [Float(0), 0.25, 0.75, 1].map { V4($0, 0.75, 0, 1) })
        let relief = Recipe.Relief(map: texture, displacement: 2)
        let plan = try Recipe(form: .plane(span: V2(2, 4)), segments: 8, rings: 2, relief: relief)
        let mesh = try plan.build()
        XCTAssertEqual(plan.heightLOD, 0)
        XCTAssertEqual(mesh.vertices.count, 27)
        XCTAssertEqual(mesh.indices.count, 96)
        XCTAssertEqual(mesh.vertices[1].position, V3(-0.75, -1, -2))
        XCTAssertEqual(mesh.vertices[7].position, V3(0.75, 1, -2))
        XCTAssertEqual(mesh.vertices[13].position, .zero)
        XCTAssertLessThan(length(mesh.vertices[13].normal - normalized(V3(-2, 1, 0))), 1e-6)
        let inverse = Recipe.Relief(map: texture, displacement: -2, midpoint: 0.25, channel: .green)
        let green = try Recipe(form: .plane(span: V2(2, 1)), segments: 4, rings: 2, relief: inverse).build()
        XCTAssertTrue(green.vertices.allSatisfy { $0.position.y == -1 && $0.normal == V3(0, 1, 0) })
        let filtered = try Recipe(form: .plane(span: V2(2, 1)), segments: 2, rings: 1,
                                  uvScale: V2(2, 1), relief: relief)
        XCTAssertEqual(filtered.heightLOD, 2)
        XCTAssertTrue(try filtered.build().vertices.allSatisfy { $0.position.y == 0 })
    }

    func testClosedFormsWeldEdgesAndNormalsAcrossDisplacedCharts() throws {
        let pixels = (0..<128).map { i in V4(Float(i % 11) / 10, 0, 0, 1) }
        let map = try Texture2D(width: 16, height: 8, pixels: pixels)
        let relief = Recipe.Relief(map: map, displacement: 0.004)
        let forms: [Recipe.Form] = [
            .sphere(radius: 0.6),
            .torus(radius: 0.9, tubeRadius: 0.15),
            .lathe(profile: [V2(0.3, -0.2), V2(0.4, -0.1), V2(0.4, 0.15), V2(0.32, 0.2)])
        ]
        for form in forms {
            let recipe = try Recipe(form: form, segments: 31, rings: 17, uvScale: V2(2, 1), relief: relief)
            let mesh = try recipe.build()
            XCTAssertEqual(mesh.vertices.count, recipe.vertices)
            XCTAssertEqual(mesh.indices.count, recipe.triangles * 3)
            var edges: [Edge: Int] = [:], normals: [V3: V3] = [:]
            for v in mesh.vertices {
                XCTAssertEqual(length(v.normal), 1, accuracy: 0.00001)
                if let prior = normals[v.position] { XCTAssertEqual(v.normal, prior) }
                normals[v.position] = v.normal
            }
            XCTAssertLessThan(normals.count, mesh.vertices.count)
            for i in stride(from: 0, to: mesh.indices.count, by: 3) {
                let a = mesh.vertices[Int(mesh.indices[i])]
                let b = mesh.vertices[Int(mesh.indices[i + 1])]
                let c = mesh.vertices[Int(mesh.indices[i + 2])]
                let area = cross(b.position - a.position, c.position - a.position)
                XCTAssertGreaterThan(dot(area, a.normal + b.normal + c.normal), 0)
                edges[Edge(a: a.position, b: b.position), default: 0] += 1
                edges[Edge(a: b.position, b: c.position), default: 0] += 1
                edges[Edge(a: c.position, b: a.position), default: 0] += 1
            }
            for (edge, count) in edges {
                XCTAssertEqual(count, 1)
                XCTAssertEqual(edges[Edge(a: edge.b, b: edge.a)], 1)
            }
        }
    }

    func testDisplacementRejectsCollapsedSolidsAndNonperiodicSeams() throws {
        let black = try Texture2D(width: 1, height: 1, pixels: [.zero])
        let relief = Recipe.Relief(map: black, displacement: 2)
        XCTAssertThrowsError(try Recipe(form: .sphere(radius: 1), segments: 8, relief: relief).build())
        XCTAssertThrowsError(try Recipe(form: .torus(radius: 1, tubeRadius: 0.3), segments: 16, relief: relief).build())
        XCTAssertThrowsError(try Recipe(form: .sphere(radius: 2), uvScale: V2(1.3, 2), relief: relief))
        XCTAssertThrowsError(try Recipe(form: .torus(radius: 1, tubeRadius: 0.1), uvScale: V2(1, 1.1), relief: relief))
    }

    func testLatheRetainsAllProfileKnotsAndCapsWithExactStripCount() throws {
        let profile = [V2(0.3, -0.7), V2(0.6, -0.5), V2(0.55, -0.49), V2(0.35, 0.3), V2(0.2, 0.31)]
        let recipe = try Recipe(form: .lathe(profile: profile), segments: 17, rings: 11)
        let mesh = try recipe.build()
        XCTAssertEqual(mesh.indices.count, 17 * 10 * 6)
        for p in profile {
            XCTAssertTrue(mesh.vertices.contains { $0.position == V3(0, p.y, -p.x) })
        }
        XCTAssertEqual(mesh.vertices.first?.position, V3(0, -0.7, 0))
        XCTAssertEqual(mesh.vertices.last?.position, V3(0, 0.31, 0))
    }

    func testUInt32IndicesAbove65535RemainAddressable() throws {
        let plan = try Recipe(form: .plane(span: V2(2, 3)), segments: 257, rings: 256)
        let mesh = try plan.build()
        XCTAssertEqual(mesh.indices.max(), UInt32(plan.vertices - 1))
        XCTAssertEqual(mesh.vertices.last?.uv, V2(1, 1))
        XCTAssertEqual(mesh.vertices.last?.position, V3(1, 0, 1.5))
    }

    func testRefinementBudgetAndIndexedGridPreserveSourceCorners() throws {
        let source = Mesh.cube()
        let large = try Recipe(form: .refine(source: source, levels: 9))
        XCTAssertEqual(large.triangles, 3_145_728)
        XCTAssertEqual(large.vertices, 6 * 513 * 513)
        XCTAssertThrowsError(try Recipe(form: .refine(source: source, levels: 10)))
        XCTAssertThrowsError(try Recipe(form: .refine(source: source, levels: .max)))
        XCTAssertThrowsError(try Recipe(form: .refine(source: source, levels: 1), rings: 4))
        XCTAssertThrowsError(try Recipe(form: .refine(source: source, levels: 1), triangleBudget: 47))
        XCTAssertTrue(try source.subdivided(levels: 0) === source)
        for level in 1...4 {
            let mesh = try source.subdivided(levels: level)
            let side = (1 << level) + 1
            XCTAssertEqual(mesh.vertices.count, 6 * side * side)
            XCTAssertEqual(mesh.indices.count, 36 << (level * 2))
            for i in source.vertices.indices {
                XCTAssertEqual(mesh.vertices[i].position, source.vertices[i].position)
                XCTAssertEqual(mesh.vertices[i].normal, source.vertices[i].normal)
                XCTAssertEqual(mesh.vertices[i].uv, source.vertices[i].uv)
            }
            for i in stride(from: 0, to: mesh.indices.count, by: 3) {
                let a = mesh.vertices[Int(mesh.indices[i])]
                let b = mesh.vertices[Int(mesh.indices[i + 1])]
                let c = mesh.vertices[Int(mesh.indices[i + 2])]
                let area = cross(b.position - a.position, c.position - a.position)
                XCTAssertEqual(area, a.normal / Float((side - 1) * (side - 1)))
            }
        }
    }

    func testRefinedUVDiscontinuitySharesDisplacementAndGeometricNormal() throws {
        // Coplanar panels with independently charted UVs. One edge samples
        // black and the matching opposite edge samples white.
        var vertices: [Vertex] = []
        for i in 0..<8 {
            let x = Float(i / 4 + i % 2 - 1), v = Float(i / 2 % 2)
            let u = [Float(0.125), 0.25, 0.75, 0.875][i / 4 * 2 + i % 2]
            vertices.append(Vertex(position: V3(x, 0, v * 2 - 1), normal: V3(0, 1, 0), uv: V2(u, v)))
        }
        let source = Mesh(vertices: vertices, indices: [0, 2, 3, 0, 3, 1, 4, 6, 7, 4, 7, 5])
        let map = try Texture2D(width: 2, height: 1, pixels: [.zero, V4(repeating: 1)])
        let recipe = try Recipe(form: .refine(source: source, levels: 3), relief: .init(map: map, displacement: 0.2))
        let mesh = try recipe.build()
        XCTAssertEqual(mesh.vertices.count, 162)
        XCTAssertEqual(mesh.indices.count, 768)
        let seam = mesh.vertices.filter { $0.position.x == 0 }
        XCTAssertEqual(seam.count, 18)
        for p in seam {
            XCTAssertEqual(p.position.y, 0)
            let peer = try XCTUnwrap(seam.first { $0.position == p.position && $0.uv.x != p.uv.x })
            XCTAssertEqual(p.normal, peer.normal)
            XCTAssertLessThan(p.normal.x, 0)
        }
        XCTAssertTrue(mesh.vertices.contains { $0.position.y > 0.05 })
        XCTAssertTrue(mesh.vertices.contains { $0.position.y < -0.05 })
    }

    func testRefinedHardEdgesStayClosedWithDistinctShadingNormals() throws {
        let white = try Texture2D(width: 1, height: 1, pixels: [V4(repeating: 1)])
        let recipe = try Recipe(form: .refine(source: .cube(), levels: 3),
                                relief: .init(map: white, displacement: 0.01))
        let mesh = try recipe.build()
        XCTAssertEqual(Set(mesh.vertices.map(\.position)).count, 9 * 9 * 9 - 7 * 7 * 7)
        let corner = mesh.vertices.filter { $0.position == mesh.vertices[0].position }
        XCTAssertEqual(corner.count, 3)
        XCTAssertEqual(Set(corner.map(\.normal)).count, 3)
        let blank = Mesh(vertices: Mesh.cube().vertices.map { Vertex(position: $0.position, normal: $0.normal, uv: .zero) },
                         indices: Mesh.cube().indices)
        XCTAssertThrowsError(try Recipe(form: .refine(source: blank, levels: 1),
                                        relief: .init(map: white, displacement: 0.01)))
    }
}
