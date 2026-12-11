import XCTest
@testable import Meridian

final class TerrainTests: XCTestCase {
    private struct Edge: Hashable {
        let a: V2
        let b: V2
    }

    func testNoOpenInteriorEdgesAcrossNestedLevels() {
        let stream = TerrainStream(seed: 13)
        let camera = D3(-108.25, 33, -36.5)
        let draws = stream.draws(around: camera)
        XCTAssertEqual(stream.residentCount, 225)
        var normals = [V2: V3]()
        var worstNormalGap: Float = 0
        var edges = [Edge: V2]()
        var minX = Float.infinity, maxX = -Float.infinity
        var minZ = Float.infinity, maxZ = -Float.infinity
        var largestGap: Float = 0
        for draw in draws.prefix(stream.residentCount) {
            let mesh = draw.mesh
            let points = mesh.vertices.map { draw.transform($0.position) }
            for (p, vertex) in zip(points, mesh.vertices) {
                let key = V2(p.x, p.z)
                if let neighbor = normals.updateValue(vertex.normal, forKey: key) {
                    worstNormalGap = max(worstNormalGap, length(vertex.normal - neighbor))
                }
            }
            for p in points {
                minX = min(minX, p.x)
                maxX = max(maxX, p.x)
                minZ = min(minZ, p.z)
                maxZ = max(maxZ, p.z)
            }
            for i in stride(from: 0, to: mesh.indices.count, by: 3) {
                for j in 0..<3 {
                    let p = points[Int(mesh.indices[i + j])]
                    let q = points[Int(mesh.indices[i + (j + 1) % 3])]
                    let a = V2(p.x, p.z), b = V2(q.x, q.z)
                    if let other = edges.removeValue(forKey: Edge(a: b, b: a)) {
                        largestGap = max(largestGap, abs(other.y - p.y), abs(other.x - q.y))
                    } else {
                        edges[Edge(a: a, b: b)] = V2(p.y, q.y)
                    }
                }
            }
        }
        XCTAssertLessThan(largestGap, 0.0001)
        XCTAssertLessThan(worstNormalGap, 0.0001, "LOD edges must not introduce a lighting seam")
        XCTAssertFalse(edges.isEmpty)
        XCTAssertTrue(edges.keys.allSatisfy { edge in
            (edge.a.x == edge.b.x && (edge.a.x == minX || edge.a.x == maxX)) ||
            (edge.a.y == edge.b.y && (edge.a.y == minZ || edge.a.y == maxZ))
        }, "Unmatched edges inside the outer perimeter are cracks or T-junctions")
    }

    func testSubmeterMotionAndDeterministicReturnAfterEviction() throws {
        let stream = TerrainStream(seed: 29)
        let remote = D3(1_000_000_000_000.125, 42, -1_000_000_000_000.375)
        let first = stream.draws(around: remote)
        let count = stream.residentCount
        let tile = try XCTUnwrap(first.first)
        let movement = D3(0.25, -0.5, 0.125)
        let shifted = try XCTUnwrap(stream.draws(around: remote + movement).first)
        XCTAssertEqual(shifted.offset, tile.offset - V3(movement))
        let local = try XCTUnwrap(tile.mesh.vertices.first)
        let point = tile.transform(local.position)
        let world = remote + D3(point)
        XCTAssertEqual(world.y, stream.height(x: world.x, z: world.z), accuracy: 0.0001)

        // At this distance converting absolute metres to Float before
        // assigning UVs would collapse a whole tile to a single texel.
        let phase = V2(Float(world.x.remainder(dividingBy: 2048)), Float(world.z.remainder(dividingBy: 2048)))
        let delta = local.uv * 8 - phase
        XCTAssertEqual(delta.x.remainder(dividingBy: 2048), 0, accuracy: 0.001)
        XCTAssertEqual(delta.y.remainder(dividingBy: 2048), 0, accuracy: 0.001)
        for vertex in tile.mesh.vertices {
            let p = vertex.position - local.position
            XCTAssertEqual((vertex.uv - local.uv) * 8, V2(p.x, p.z))
        }

        let home = stream.draws(around: .zero)
        XCTAssertEqual(stream.residentCount, count)
        XCTAssertTrue(home.contains { $0.material.emission.x > 1 })
        XCTAssertFalse(first.contains { $0.material.emission.x > 1 })
        let returned = stream.draws(around: remote)
        XCTAssertEqual(stream.residentCount, count)
        XCTAssertEqual(first.map(\.offset), returned.map(\.offset))
        XCTAssertEqual(tile.mesh.vertices.map(\.position), returned.first?.mesh.vertices.map(\.position))
    }

    func testWaterDepthCrossesZeroAtRenderedShore() throws {
        let stream = TerrainStream(seed: 1)
        let camera = D3(0, 18, -81)
        let draws = stream.draws(around: camera)
        let lake = try XCTUnwrap(draws.first { $0.material.kind == .water })
        var largestDepthError: Float = 0, largestUVError: Float = 0
        var submerged = false, exposed = false
        for index in Set(lake.mesh.indices) {
            let vertex = lake.mesh.vertices[Int(index)]
            let p = lake.transform(vertex.position) + V3(camera)
            guard abs(p.x) < 150, abs(p.z) < 220 else { continue }
            let bed = stream.height(x: Double(p.x), z: Double(p.z))
            let error = abs(vertex.normal.y + Float(bed))
            largestDepthError = max(largestDepthError, error, abs(p.y))
            let uv = vertex.uv * 48 - V2(p.x, p.z)
            largestUVError = max(largestUVError, abs(uv.x), abs(uv.y))
            submerged = submerged || bed < -1
            exposed = exposed || bed > 0
        }
        XCTAssertTrue(submerged && exposed, "Clamping dry vertices moves the foam line inland")
        XCTAssertLessThan(largestDepthError, 0.0001)
        XCTAssertLessThan(largestUVError, 0.0001)
    }

    func testSwimmerCanClimbTheBrokenShoreFromBothApproaches() {
        for seed in [UInt64(0), 1, 13, 29, .max] {
            let stream = TerrainStream(seed: seed)
            for bearing in [0.0, 0.54] {
                let start = D3(45 - 42 * bearing, -1.25, -128)
                var player = CharacterController(mode: .firstPerson, feet: start)
                var camera = Camera()
                let input = Input(move: V3(4 * Float(bearing), 0, 4))
                for _ in 0..<16 where player.feet.z > -160 {
                    player.update(input: input, camera: &camera, dt: 1,
                                  ground: { stream.height(x: $0, z: $1) }, obstacles: [], waterLevel: 0)
                }
                XCTAssertTrue(player.grounded)
                XCTAssertLessThanOrEqual(player.feet.z, -160)
                XCTAssertGreaterThan(player.feet.y, 7)
            }
        }
    }

    func testOpenChannelSeparatesObservatoryAndOverlook() {
        for seed in [UInt64(0), 1, 13, 29, .max] {
            let stream = TerrainStream(seed: seed)
            XCTAssertGreaterThan(stream.height(x: 45, z: -170), 0)
            XCTAssertGreaterThan(stream.height(x: 0, z: 0), 0)
            for z in stride(from: -240, through: -125, by: 5) {
                XCTAssertLessThan(stream.height(x: 0, z: Double(z)), 0)
            }
            for x in stride(from: 0, through: 90, by: 5) {
                XCTAssertLessThan(stream.height(x: Double(x), z: -125), 0)
                XCTAssertLessThan(stream.height(x: Double(x), z: -220), 0)
            }
        }
    }
}
