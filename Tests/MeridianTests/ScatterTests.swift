import XCTest
@testable import Meridian

final class ScatterTests: XCTestCase {
    /// A 10 m square of level ground at height 0 beside a 10 m by 4 m wall standing along its far edge.
    private var yard: ScatterSurface {
        func vertex(_ p: V3, _ n: V3, _ uv: V2) -> Vertex { Vertex(position: p, normal: n, uv: uv) }
        let up = V3(0, 1, 0), out = V3(0, 0, -1)
        let ground = Mesh(vertices: [vertex(V3(0, 0, 0), up, V2(0, 0)), vertex(V3(0, 0, 10), up, V2(0, 1)),
                                     vertex(V3(10, 0, 10), up, V2(1, 1)), vertex(V3(10, 0, 0), up, V2(1, 0))], indices: [0, 1, 2, 0, 2, 3])
        let wall = Mesh(vertices: [vertex(V3(0, 0, 10), out, V2(0, 0)), vertex(V3(0, 4, 10), out, V2(0, 1)),
                                   vertex(V3(10, 4, 10), out, V2(1, 1)), vertex(V3(10, 0, 10), out, V2(1, 0))], indices: [0, 1, 2, 0, 2, 3])
        return ScatterSurface([ground, wall])
    }

    private func recipe(_ json: String) throws -> ScatterRecipe { try JSONDecoder().decode(ScatterRecipe.self, from: Data(json.utf8)) }

    func testTheSameSeedGivesTheSamePlacementsAndAnotherSeedDoesNot() throws {
        let first = try recipe(#"{"count":200,"seed":4,"scale":[0.5,2],"tilt":0.3}"#).place(on: yard, sources: 3)
        let again = try recipe(#"{"count":200,"seed":4,"scale":[0.5,2],"tilt":0.3}"#).place(on: yard, sources: 3)
        let other = try recipe(#"{"count":200,"seed":5,"scale":[0.5,2],"tilt":0.3}"#).place(on: yard, sources: 3)
        XCTAssertEqual(first.placements.count, 200)
        XCTAssertEqual(first.placements, again.placements)
        XCTAssertNotEqual(first.placements, other.placements)
        XCTAssertEqual(first.measure, 140, accuracy: 1e-9)
        XCTAssertEqual(Set(first.placements.map(\.source)), [0, 1, 2])
        XCTAssertTrue(first.placements.allSatisfy { (0.5...2).contains($0.scale) && $0.orientation.isValid })
    }

    func testSlopeHeightBoxAndMaskLimitWhereCopiesLand() throws {
        let level = try recipe(#"{"count":300,"slope":[0,20]}"#).place(on: yard, sources: 1)
        XCTAssertEqual(level.placements.count, 300)
        XCTAssertTrue(level.placements.allSatisfy { abs($0.position.y) < 1e-9 })
        let cliff = try recipe(#"{"count":300,"slope":[60,90],"height":[1,3]}"#).place(on: yard, sources: 1)
        XCTAssertEqual(cliff.placements.count, 300)
        XCTAssertTrue(cliff.placements.allSatisfy { abs($0.position.z - 10) < 1e-9 && (1...3).contains($0.position.y) })
        let corner = try recipe(#"{"count":100,"lower":[0,-1,0],"upper":[2,1,3]}"#).place(on: yard, sources: 1)
        XCTAssertEqual(corner.placements.count, 100)
        XCTAssertTrue(corner.placements.allSatisfy { $0.position.x <= 2 && $0.position.z <= 3 && $0.position.y == 0 })
        // A mask that is white on the left half of the texture and black on the right.
        let masked = try recipe(#"{"density":2,"slope":[0,20]}"#).place(on: yard, mask: { $0.x < 0.5 ? 1 : 0 }, sources: 1)
        XCTAssertTrue(masked.placements.allSatisfy { $0.position.x < 5 })
        // Density thins with the limits: about two per square metre over the 50 m² that pass.
        XCTAssertEqual(Double(masked.placements.count), 100, accuracy: 30)
    }

    func testSpacingKeepsCopiesApartAndSaysWhenItRunsOutOfRoom() throws {
        let sparse = try recipe(#"{"count":40,"spacing":1,"slope":[0,20]}"#).place(on: yard, sources: 1)
        XCTAssertEqual(sparse.placements.count, 40)
        for (i, a) in sparse.placements.enumerated() {
            for b in sparse.placements[(i + 1)...] {
                let d = a.position - b.position
                XCTAssertGreaterThanOrEqual((d * d).sum().squareRoot(), 1)
            }
        }
        // A hundred square metres cannot hold a thousand copies three metres apart.
        let crowded = try recipe(#"{"count":1000,"spacing":3,"slope":[0,20]}"#).place(on: yard, sources: 1)
        XCTAssertLessThan(crowded.placements.count, 40)
        XCTAssertGreaterThan(crowded.placements.count, 8)
    }

    func testCopiesStandAlongTheSurfaceOrUprightAndLiftOffIt() throws {
        func upAxis(_ p: ScatterPlacement) -> D3 { p.orientation.rotate(D3(0, 1, 0)) }
        let along = try recipe(#"{"count":50,"slope":[60,90],"offset":0.25}"#).place(on: yard, sources: 1)
        XCTAssertTrue(along.placements.allSatisfy { upAxis($0).z < -0.999999 && abs($0.position.z - 9.75) < 1e-9 })
        let upright = try recipe(#"{"count":50,"slope":[60,90],"align":0}"#).place(on: yard, sources: 1)
        XCTAssertTrue(upright.placements.allSatisfy { upAxis($0).y > 0.999999 })
        let leaning = try recipe(#"{"count":50,"slope":[0,20],"tilt":0.5,"yaw":[0,0]}"#).place(on: yard, sources: 1)
        XCTAssertTrue(leaning.placements.allSatisfy { upAxis($0).y >= cos(0.5) - 1e-9 })
        XCTAssertTrue(leaning.placements.contains { upAxis($0).y < 0.99 })
    }

    func testFillsABoxWhenThereIsNoSurface() throws {
        let cloud = try recipe(#"{"density":0.5,"lower":[-2,1,-2],"upper":[2,5,2],"seed":9}"#).place(on: nil, sources: 2)
        XCTAssertEqual(cloud.placements.count, 32)
        XCTAssertEqual(cloud.measure, 64, accuracy: 1e-9)
        XCTAssertTrue(cloud.placements.allSatisfy { abs($0.position.x) <= 2 && (1...5).contains($0.position.y) && abs($0.position.z) <= 2 })
    }

    func testMergedCopiesAreTheSourcesMovedIntoPlace() throws {
        let rock = try FormTesting.recipe(#"{"form":{"kind":"sphere","radius":0.5},"resolution":10}"#).build().parts[0].mesh
        let result = try recipe(#"{"count":12,"slope":[0,20],"scale":[2,2],"spacing":2.5}"#).place(on: yard, sources: 1)
        let merged = try result.merged([[(rock, Material())]])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].mesh.indices.count, rock.indices.count * 12)
        let report = try merged[0].mesh.topologyReport()
        XCTAssertEqual(report.shells, 12)
        XCTAssertTrue(report.isClosed && report.isOriented)
        // Each copy is the unit sphere doubled: twelve spheres of radius 1.
        XCTAssertEqual(Double(report.volume), 12 * Double(try rock.topologyReport().volume) * 8, accuracy: 0.05)
    }

    func testRefusesRecipesThatMakeNoSense() throws {
        for (json, words) in [(#"{"count":5,"density":1}"#, "count or density"), (#"{}"#, "count or density"), (#"{"count":0}"#, "1..."),
                              (#"{"count":5,"slope":[40,20]}"#, "least, greatest"), (#"{"density":100000}"#, "the most is"),
                              (#"{"count":5,"lower":[0,0,0]}"#, "together"), (#"{"count":5,"spacing":0}"#, "spacing")] {
            XCTAssertThrowsError(try recipe(json).place(on: yard, sources: 1), json) { XCTAssertTrue("\($0)".contains(words), "\($0)") }
        }
        XCTAssertThrowsError(try recipe(#"{"count":5}"#).place(on: nil, sources: 1)) { XCTAssertTrue("\($0)".contains("lower and upper")) }
    }
}
