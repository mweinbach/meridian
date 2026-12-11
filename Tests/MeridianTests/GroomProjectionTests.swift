import XCTest
@testable import Meridian

final class GroomProjectionTests: XCTestCase {
    private struct Edge: Hashable {
        let a, b: V3
    }

    func testLockMotionCannotTearRootCapsOrUVSeams() throws {
        for guide in [[V2](), Array(repeating: V2.zero, count: 6)] {
            let recipe = ShapeRecipe(kind: "hair", segments: 3, profile: guide)
            let mesh = try recipe.build()
            var displaced: [V3: V3] = [:]
            var locks: Set<Int> = []
            for (i, vertex) in mesh.vertices.enumerated() {
                let weight = recipe.hairWeight(at: i, uv: vertex.uv)
                let lock = recipe.hairLock(at: i)
                if vertex.uv.y == 0 {
                    XCTAssertEqual(weight, 1)
                    locks.insert(lock)
                }
                if vertex.uv.y == 1 { XCTAssertEqual(weight, 0) }
                let point = vertex.position + V3(Float(lock + 1), 0, -1) * weight
                if let other = displaced.updateValue(point, forKey: vertex.position) {
                    XCTAssertEqual(point, other)
                }
            }
            XCTAssertEqual(locks, Set(0..<recipe.segments))
        }
    }

    func testInflectedGroomHasClosedTapersAndContinuousFrames() throws {
        let recipe = ShapeRecipe(kind: "hair", radius: 0.32, thickness: 0.08, segments: 3,
                                 profile: [V2(0.5, 0), V2(-0.4, 0.12), V2(0.5, 0.04)])
        let mesh = try recipe.build()
        var edges: [Edge: Int] = [:]
        var tips: Set<V3> = []
        var seams: [V3: V3] = [:]
        for v in mesh.vertices {
            XCTAssertEqual(length(v.normal), 1, accuracy: 1e-5)
            XCTAssertTrue((0...1).contains(v.uv.x) && (0...1).contains(v.uv.y))
            if v.uv.y == 0 { tips.insert(v.position) }
            if v.uv.x == 1 { seams[v.position] = v.normal }
        }
        XCTAssertEqual(tips.count, recipe.segments * 7)
        var previous: Vertex?
        for v in mesh.vertices where v.uv.x == 0 {
            XCTAssertEqual(seams[v.position], v.normal)
            if let previous, v.uv.y < 1 {
                XCTAssertLessThan(v.uv.y, previous.uv.y)
                XCTAssertGreaterThan(dot(v.normal, previous.normal), 0, "Frame flipped at an inflection")
            }
            previous = v
        }
        XCTAssertNotNil(previous)
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = mesh.vertices[Int(mesh.indices[i])], b = mesh.vertices[Int(mesh.indices[i + 1])]
            let c = mesh.vertices[Int(mesh.indices[i + 2])]
            let area = cross(b.position - a.position, c.position - a.position)
            XCTAssertGreaterThan(dot(area, a.normal + b.normal + c.normal), 0)
            let u = b.uv - a.uv, v = c.uv - a.uv
            XCTAssertNotEqual(u.x * v.y - u.y * v.x, 0)
            edges[Edge(a: a.position, b: b.position), default: 0] += 1
            edges[Edge(a: b.position, b: c.position), default: 0] += 1
            edges[Edge(a: c.position, b: a.position), default: 0] += 1
        }
        for (edge, count) in edges {
            XCTAssertEqual(count, 1)
            XCTAssertEqual(edges[Edge(a: edge.b, b: edge.a)], 1, "Missing cap or cracked seam")
        }
    }

    func testCombGuideDisplacesTipsWithoutRandomizingTheGroom() throws {
        var recipe = ShapeRecipe(kind: "hair", segments: 5, profile: [.zero])
        func tips(_ mesh: Mesh) -> [V3] {
            mesh.vertices.compactMap { $0.uv.y == 0 ? $0.position : nil }
        }
        let straight = tips(try recipe.build())
        recipe.profile = [V2(0.3, -0.1)]
        let combed = tips(try recipe.build())
        XCTAssertFalse(straight.isEmpty)
        XCTAssertEqual(straight.count, combed.count)
        for (a, b) in zip(straight, combed) {
            XCTAssertLessThan(length(b - a - V3(0.3, 0, -0.1)), 1e-5)
        }
        recipe.profile = Array(repeating: .zero, count: 9)
        XCTAssertThrowsError(try recipe.build())
    }

    func testBoxSplitsSharedVerticesByFaceAndPreservesShading() {
        let positions = [V3(0.5, -0.5, 0.5), V3(0.5, 0.5, 0.5), V3(-0.5, 0.5, 0.5), V3(0.5, -0.5, -0.5)]
        let vertices = positions.map { Vertex(position: $0, normal: normalized($0), uv: V2(1, 0.5)) }
        let source = Mesh(vertices: vertices, indices: [0, 1, 2, 0, 3, 1])
        let scale = V3(2, 3, 4)
        let box = source.mapped(UVMapping(projection: .box), scale: scale)
        let corners = box.indices.map { box.vertices[Int($0)] }
        XCTAssertEqual(corners[0].uv, V2(1.5, 2))
        XCTAssertEqual(corners[3].uv, V2(-1.5, 2))
        for (i, v) in zip(source.indices, corners) {
            XCTAssertEqual(v.position, vertices[Int(i)].position)
            XCTAssertEqual(v.normal, vertices[Int(i)].normal)
        }
        let plane = source.mapped(UVMapping(projection: .planar), scale: scale)
        XCTAssertEqual(plane.vertices[0].uv, V2(1.5, 2.5))
        XCTAssertTrue(source.mapped(UVMapping(), scale: scale) === source)
        let uv = UVMapping(scale: V2(2, 1), offset: V2(0.125, -0.25), rotation: .pi / 2)
        let transformed = source.mapped(uv, scale: scale).vertices[0].uv
        XCTAssertEqual(transformed.x, 0.625, accuracy: 1e-6)
        XCTAssertEqual(transformed.y, 1.25, accuracy: 1e-6)
        XCTAssertEqual(source.vertices[0].uv, V2(1, 0.5))
    }

    func testCylindricalPolesUseWedgeMidpointAndCapsRetainArea() throws {
        let mapping = try JSONDecoder().decode(UVMapping.self, from: Data(#"{"projection":"cylindrical"}"#.utf8))
        XCTAssertTrue(mapping.isValid)
        XCTAssertFalse(UVMapping(scale: V2(0, 1)).isValid)
        XCTAssertFalse(UVMapping(rotation: .nan).isValid)
        XCTAssertFalse(UVMapping(offset: V2(.infinity, 0)).isValid)
        let scale = V3(repeating: 1)
        let sphere = Mesh.sphere(segments: 7).mapped(mapping, scale: scale)
        for i in stride(from: 0, to: sphere.indices.count, by: 3) {
            let a = sphere.vertices[Int(sphere.indices[i])], b = sphere.vertices[Int(sphere.indices[i + 1])]
            let c = sphere.vertices[Int(sphere.indices[i + 2])]
            let low = min(a.uv.x, b.uv.x, c.uv.x), high = max(a.uv.x, b.uv.x, c.uv.x)
            XCTAssertEqual(high - low, 1 / Float(7), accuracy: 1e-5, "Seam spans the texture")
            for v in [a, b, c] where abs(v.position.y) == 1 {
                XCTAssertEqual(v.uv.x, (low + high) * 0.5, accuracy: 1e-6)
            }
        }
        let cylinder = try ShapeRecipe(kind: "cylinder", segments: 7).build().mapped(mapping, scale: scale)
        for i in stride(from: 0, to: cylinder.indices.count, by: 3) {
            let p = cylinder.vertices[Int(cylinder.indices[i])].uv
            let u = cylinder.vertices[Int(cylinder.indices[i + 1])].uv - p
            let v = cylinder.vertices[Int(cylinder.indices[i + 2])].uv - p
            XCTAssertGreaterThan(abs(u.x * v.y - u.y * v.x), 1e-5)
        }
    }
}
