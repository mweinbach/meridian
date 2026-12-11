import XCTest
@testable import Meridian

final class SceneryTests: XCTestCase {
    func testReturningToAGrovePreservesItsSilhouetteAndFineDetail() throws {
        let field = TerrainField(seed: 11)
        let center = D3(60, 0, 36)
        func canopy(_ level: Int) throws -> Mesh {
            let tile = field.sceneryTile(center: center, lod: level)
            return try XCTUnwrap(tile.first { $0.material.kind == .foliage }?.mesh)
        }
        let close = try canopy(0), far = try canopy(3)
        let tallest = try XCTUnwrap(close.vertices.lazy.map(\.position.y).max())
        let distantTop = try XCTUnwrap(far.vertices.lazy.map(\.position.y).max())
        XCTAssertEqual(tallest, distantTop, accuracy: 1.5, "The tree line should not jump as branches simplify")
        XCTAssertLessThan(far.indices.count * 8, close.indices.count)
        let returned = try canopy(0)
        XCTAssertTrue(close.vertices.elementsEqual(returned.vertices) {
            $0.position == $1.position && $0.normal == $1.normal && $0.uv == $1.uv
        })
    }

    func testDistantSilhouettesSurviveMipFilteringWithoutOpaqueCardBorders() throws {
        let material = SceneryFoliage.material
        let atlas = try XCTUnwrap(material.albedo)
        for species in [SceneryFoliage.distantFir, .distantSpruce] {
            let (origin, size) = species.cell
            // Simulate a 16 by 32 pixel tree, not a full-resolution texture lookup.
            var visible = 0, edge = 0
            for y in 0..<32 {
                for x in 0..<16 {
                    let p = V2((Float(x) + 0.5) / 16, (Float(y) + 0.5) / 32)
                    let texel = atlas.sample((origin + size * p) / 1024, lod: 4)
                    if texel.w >= material.alphaCutoff {
                        visible += 1
                        if x == 0 || x == 15 { edge += 1 }
                    }
                }
            }
            XCTAssertGreaterThan(visible, 80, "Mip filtering erased the crown")
            XCTAssertLessThan(edge, 8, "An atlas neighbour or opaque backing is visible around the tree")
        }
    }

    func testIslandFoliageAndRocksLeaveTheLandingAndGalleryOpen() {
        let field = TerrainField(seed: 1)
        // The approach crosses the border between two scenery tiles. Include
        // neighbours whose trees can overhang the walkway, at both extremes.
        for lod in [0, 3] {
            var hasCanopy = false, hasShore = false
            for x in [12.0, 60.0] {
                for z in [-204.0, -156.0, -108.0] {
                    let tile = field.sceneryTile(center: D3(x, 0, z), lod: lod)
                    for part in tile {
                        let foliage = part.material.kind == .foliage
                        for vertex in part.mesh.vertices {
                            let p = part.center + D3(vertex.position) - D3(45, 0, -170)
                            if abs(p.x) <= 3 && (10...42).contains(p.z) {
                                return XCTFail("Jetty approach blocked at \(p), LOD \(lod)")
                            }
                            if foliage && abs(p.x) <= 22 && abs(p.z) <= 6.5 {
                                return XCTFail("Tree or shrub inside gallery at \(p), LOD \(lod)")
                            }
                            if abs(p.x) < 42 && abs(p.z) < 34 {
                                if foliage && p.y > 12 { hasCanopy = true }
                                if !foliage && p.y < 0 { hasShore = true }
                            }
                        }
                    }
                }
            }
            XCTAssertTrue(hasCanopy, "The island's canopy vanished")
            XCTAssertTrue(hasShore, "The rock apron no longer reaches the water")
        }
    }

    func testForecourtTreadsMeetTheWalkableGrade() {
        let field = TerrainField(seed: 29)
        var hall = [TerrainPart]()
        field.appendObservatory(around: .zero, to: &hall)
        var furthest: Float = 0
        for part in hall {
            let mesh = part.mesh
            for i in stride(from: 0, to: mesh.indices.count, by: 3) {
                let a = mesh.vertices[Int(mesh.indices[i])]
                guard a.normal.y > 0.999, a.position.z >= 6, a.position.y < 0.5 else { continue }
                let b = mesh.vertices[Int(mesh.indices[i + 1])].position
                let c = mesh.vertices[Int(mesh.indices[i + 2])].position
                // Only upward faces crossing the centerline, not column caps.
                guard min(a.position.x, b.x, c.x) < 0, max(a.position.x, b.x, c.x) > 0 else { continue }
                for z in [a.position.z, b.z, c.z] {
                    let walk = field.height(45, part.center.z + Double(z))
                    let gap = part.center.y + Double(a.position.y) - walk
                    XCTAssertGreaterThan(gap, 0, "Tread hidden under terrain")
                    XCTAssertLessThan(gap, 0.15, "The player sinks into the step")
                    furthest = max(furthest, z)
                }
            }
        }
        XCTAssertGreaterThan(furthest, 15, "No stair reaches the lower forecourt")
    }

    func testLandmarkIsAnchoredAcrossStreamingOriginsWithFiniteSurfaceNormals() throws {
        let field = TerrainField(seed: 83)
        var local = [TerrainPart](), remote = [TerrainPart]()
        field.appendObservatory(around: .zero, to: &local)
        field.appendObservatory(around: D3(-420, 91, 120), to: &remote)
        let anchor = try XCTUnwrap(local.first?.center)
        XCTAssertEqual(anchor.y, field.height(anchor.x, anchor.z))
        XCTAssertEqual(local.map(\.center), remote.map(\.center))
        for part in local {
            XCTAssertTrue(part.mesh.vertices.allSatisfy { abs(length($0.normal) - 1) < 0.0001 })
            if part.material.normalMap != nil {
                XCTAssertTrue(part.mesh.vertices.contains { $0.uv != .zero })
            }
        }
    }
}
