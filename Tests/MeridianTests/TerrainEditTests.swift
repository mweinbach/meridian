import Foundation
import XCTest
@testable import Meridian

final class TerrainEditTests: XCTestCase {
    func testVegetationClearingPreservesGroundAndUndoRestoresCoverage() throws {
        let terrain = TerrainStream(seed: 1)
        let eye = D3(0, 24, 0)
        func foliage() -> Int {
            terrain.draws(around: eye).filter { $0.material.kind == .foliage }.reduce(0) { $0 + $1.mesh.vertices.count }
        }
        let before = foliage()
        let ground = try XCTUnwrap(terrain.draws(around: eye).first?.mesh)
        let stamp = TerrainEdit(center: .zero, radius: 48, mode: .clear, value: 1, falloff: 0)
        terrain.replaceEdits([stamp])
        let cleared = foliage()
        XCTAssertLessThan(cleared, before)
        XCTAssertTrue(terrain.draws(around: eye).first?.mesh === ground)
        terrain.replaceEdits([stamp, stamp])
        XCTAssertEqual(foliage(), cleared)
        terrain.replaceEdits([])
        XCTAssertEqual(foliage(), before)
    }

    func testOrderedReplayAndSmoothingAtRemoteCoordinates() throws {
        let stream = TerrainStream(seed: 13)
        let center = SIMD2(-1_000_000_000_000.25, 1_000_000_000_000.5)
        func height(_ offset: Double = 0) -> Double { stream.height(x: center.x + offset, z: center.y) }
        let original = height()
        let level = TerrainEdit(center: center, radius: 8, mode: .flatten, value: -1, falloff: 0)
        let mound = TerrainEdit(center: center, radius: 4, mode: .raise, value: 8)
        stream.replaceEdits([level, mound])
        XCTAssertEqual(height(), 7)
        XCTAssertEqual(height(3), 3)
        XCTAssertEqual(height(4), -1)
        stream.replaceEdits([mound, level])
        XCTAssertEqual(height(), -1)

        let spike = TerrainEdit(center: center, radius: 0.5, mode: .raise, value: 8)
        let smooth = TerrainEdit(center: center, radius: 4, mode: .smooth, value: 0.75)
        stream.replaceEdits([level, spike, smooth])
        XCTAssertEqual(height(), 1, accuracy: 1e-10)
        let saved = try JSONEncoder().encode(stream.edits)
        stream.replaceEdits([level, spike])
        XCTAssertEqual(height(), 7)
        stream.replaceEdits([])
        XCTAssertEqual(height(), original)
        stream.replaceEdits(try JSONDecoder().decode([TerrainEdit].self, from: saved))
        XCTAssertEqual(height(), 1, accuracy: 1e-10)
    }

    func testSubcellPitUpdatesPickAndLakeWithoutRebuildingDistantGround() throws {
        let stream = TerrainStream(seed: 1)
        // Between all four original samples, close to a corner of four tiles.
        let eye = D3(12.375, 80, -11.625)
        func pick(_ maximum: Double) -> D3? {
            stream.surfacePoint(origin: eye, direction: D3(0, -2, 0), maximum: maximum)
        }
        func distantGround(_ draws: [Draw]) throws -> Mesh {
            let draw = draws.prefix(stream.residentCount).first {
                let center = D3($0.offset) + eye
                return center.x == -24 && center.z == -24
            }
            return try XCTUnwrap(draw).mesh
        }
        let initial = try XCTUnwrap(pick(80))
        let before = stream.draws(around: eye)
        let distant = try distantGround(before)
        let pit = TerrainEdit(center: SIMD2(eye.x, eye.z), radius: 0.5, mode: .flatten, value: -2)
        for _ in 0..<2 {
            stream.replaceEdits([pit])
            XCTAssertEqual(stream.height(x: eye.x, z: eye.z), -2)
            XCTAssertNil(pick(81))
            XCTAssertEqual(try XCTUnwrap(pick(83)).y, -2, accuracy: 1e-5)
            let after = stream.draws(around: eye)
            XCTAssertTrue(try distantGround(after) === distant)
            let lake = try XCTUnwrap(after.first { $0.material.kind == .water })
            XCTAssertTrue(lake.mesh.indices.contains { index in
                let vertex = lake.mesh.vertices[Int(index)]
                let p = lake.transform(vertex.position)
                return abs(p.x) < 0.1 && abs(p.z) < 0.1 && abs(vertex.normal.y - 2) < 1e-5
            })
            stream.replaceEdits([])
            XCTAssertEqual(try XCTUnwrap(pick(80)), initial)
            let restored = stream.draws(around: eye)
            XCTAssertTrue(try distantGround(restored) === distant)
            let originalLake = try XCTUnwrap(before.first { $0.material.kind == .water })
            let restoredLake = try XCTUnwrap(restored.first { $0.material.kind == .water })
            XCTAssertEqual(originalLake.mesh.indices, restoredLake.mesh.indices)
        }
    }

    func testRimAcrossRefinementBoundaryStitchesAndDependentSmoothRefreshes() throws {
        let stream = TerrainStream(seed: 29)
        let camera = D3(12, 80, -12)
        let center = SIMD2(60.0, -12.0)
        let ridge = TerrainEdit(center: center, radius: 1.25, mode: .raise, value: 6)
        stream.replaceEdits([ridge])
        let draws = stream.draws(around: camera)
        // A regular and a double-resolution tile meet at world X = 60.
        var open = [V2: (V2, V3, V3)]()
        var ridgeHeight: Double?
        for draw in draws.prefix(stream.residentCount) {
            let indices = draw.mesh.indices, vertices = draw.mesh.vertices
            for i in stride(from: 0, to: indices.count, by: 3) {
                for j in 0..<3 {
                    let a = vertices[Int(indices[i + j])], b = vertices[Int(indices[i + (j + 1) % 3])]
                    let p = draw.transform(a.position), q = draw.transform(b.position)
                    guard p.x == 48, q.x == 48, abs(p.z + q.z) <= 8 else { continue }
                    if p.z == 0 { ridgeHeight = camera.y + Double(p.y) }
                    if let opposite = open.removeValue(forKey: V2(q.z, p.z)) {
                        XCTAssertEqual(p.y, opposite.0.y, accuracy: 0.0001)
                        XCTAssertEqual(q.y, opposite.0.x, accuracy: 0.0001)
                        XCTAssertEqual(a.normal, opposite.2)
                        XCTAssertEqual(b.normal, opposite.1)
                    } else {
                        open[V2(p.z, q.z)] = (V2(p.y, q.y), a.normal, b.normal)
                    }
                }
            }
        }
        XCTAssertTrue(open.isEmpty, "A brush left a T-junction across the LOD boundary")
        XCTAssertEqual(try XCTUnwrap(ridgeHeight), stream.height(x: center.x, z: center.y), accuracy: 0.0001)

        // Change only an earlier stroke, several tiles away, that contributes
        // to the fit. The shared suffix must not leave a stale rendered plane.
        let smooth = TerrainEdit(center: center, radius: 60, mode: .smooth, value: 1)
        var remote = TerrainEdit(center: SIMD2(11.25, -12), radius: 1, mode: .raise, value: 8)
        func picked() throws -> Double {
            let origin = D3(center.x, camera.y, center.y)
            return try XCTUnwrap(stream.surfacePoint(origin: origin, direction: D3(0, -1, 0), maximum: 200)).y
        }
        stream.replaceEdits([remote, smooth])
        let old = try picked()
        remote.value = 24
        stream.replaceEdits([remote, smooth])
        XCTAssertEqual(try picked(), old + 1, accuracy: 1e-4)
    }
}
