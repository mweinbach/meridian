import XCTest
@testable import Meridian

/// Growths: one closed piece of wood, bark that runs along each branch,
/// leaves on the last twigs, and the same model for any thread count.
final class GrowthTests: XCTestCase {
    static let shrub = #"{"seed":2,"triangleBudget":30000,"trunk":{"length":1.2,"radius":0.06,"randomness":0.2,"flare":0.5},"levels":[{"count":5,"start":0.3,"length":0.6,"angle":0.9},{"count":4,"length":0.5,"angle":0.7}],"leaves":{"count":6}}"#

    private func recipe(_ json: String) throws -> GrowthRecipe {
        try GrowthRecipe.check(try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]))
        return try JSONDecoder().decode(GrowthRecipe.self, from: Data(json.utf8))
    }

    func testTheWoodIsOneClosedSolidWithinItsBudget() throws {
        let build = try recipe(Self.shrub).build(threads: 4)
        XCTAssertEqual(build.parts.map(\.name), ["bark", "leaves"])
        let report = try build.parts[0].mesh.topologyReport()
        XCTAssertTrue(report.isClosed, "\(report.boundaryEdges) boundary edges")
        XCTAssertTrue(report.isOriented)
        XCTAssertEqual(report.nonManifoldEdges, 0)
        XCTAssertEqual(report.degenerateTriangles, 0)
        XCTAssertEqual(report.shells, 1)
        XCTAssertGreaterThan(report.volume, 0)
        XCTAssertLessThanOrEqual(build.woodTriangles, 30_000)
        XCTAssertGreaterThan(build.woodTriangles, 15_000, "the detail is chosen to use the budget")
        XCTAssertGreaterThanOrEqual(build.minimumQuality, 0.02)
        XCTAssertEqual(build.branches.count, 3)
        XCTAssertEqual(build.branches[0], 1)
    }

    func testTheResultDoesNotDependOnThreads() throws {
        let one = try recipe(Self.shrub).build(threads: 1), many = try recipe(Self.shrub).build(threads: 7)
        for (a, b) in zip(one.parts, many.parts) {
            XCTAssertEqual(a.mesh.indices, b.mesh.indices)
            XCTAssertEqual(a.mesh.vertices.map(\.position), b.mesh.vertices.map(\.position))
            XCTAssertEqual(a.mesh.vertices.map(\.uv), b.mesh.vertices.map(\.uv))
        }
        let other = try recipe(Self.shrub.replacingOccurrences(of: #""seed":2"#, with: #""seed":3"#)).build(threads: 4)
        XCTAssertNotEqual(other.parts[0].mesh.vertices.count, one.parts[0].mesh.vertices.count, "another seed grows another shrub")
    }

    func testBarkCoordinatesRunAlongTheTrunk() throws {
        // A straight trunk alone: v climbs with height at one metre a repeat, u wraps round a whole number of times.
        let build = try recipe(#"{"triangleBudget":8000,"trunk":{"length":2,"radius":0.1,"taper":1,"randomness":0},"bark":{"tile":[0.2,0.5]}}"#).build(threads: 2)
        let wood = build.parts[0].mesh
        var worst: Float = 0
        for v in wood.vertices where v.position.y > 0.1 && v.position.y < 1.9 { worst = max(worst, abs(v.uv.y - v.position.y / 0.5)) }
        XCTAssertLessThan(worst, 0.02)
        // Round the middle of the trunk u covers three repeats: 2π·0.1/0.2 rounded.
        let middle = wood.vertices.filter { $0.position.y > 0.1 && $0.position.y < 1.9 }.map { $0.uv.x.truncatingRemainder(dividingBy: 3) }
        XCTAssertEqual(middle.min()!, 0, accuracy: 0.05)
        XCTAssertEqual(middle.max()!, 3, accuracy: 0.1)
        // No triangle there spans the seam: each one's u covers well under half a turn.
        for t in stride(from: 0, to: wood.indices.count, by: 3) {
            let corners = (0..<3).map { wood.vertices[Int(wood.indices[t + $0])] }
            guard corners.allSatisfy({ $0.position.y > 0.1 && $0.position.y < 1.9 }) else { continue }
            let u = corners.map(\.uv.x)
            XCTAssertLessThan(u.max()! - u.min()!, 0.5)
        }
    }

    func testLeavesSitOnTheLastTwigsAndFaceOutward() throws {
        let build = try recipe(Self.shrub).build(threads: 4)
        let twigs = try XCTUnwrap(build.branches.last)
        XCTAssertEqual(build.leaves, twigs * 6)
        XCTAssertEqual(build.leafTriangles, build.leaves * 12)
        let leaves = build.parts[1]
        XCTAssertEqual(leaves.material.kind, .foliage)
        var low = V3(repeating: .infinity), high = -low
        for v in leaves.mesh.vertices { low = pointwiseMin(low, v.position); high = pointwiseMax(high, v.position) }
        let middle = (low + high) * 0.5
        let outward = leaves.mesh.vertices.filter { dot($0.normal, $0.position - middle) > 0 }.count
        XCTAssertGreaterThan(Float(outward) / Float(leaves.mesh.vertices.count), 0.85)
        XCTAssertGreaterThan(low.y, 0.2, "no leaves on the trunk's foot")
    }

    func testLighterCopiesAndRootsAndEnvelopes() throws {
        let full = try recipe(Self.shrub).build(threads: 4)
        let light = try recipe(Self.shrub).build(share: 0.25, threads: 4)
        XCTAssertLessThanOrEqual(light.woodTriangles, 7_500)
        XCTAssertLessThan(light.leaves, full.leaves)
        XCTAssertGreaterThan(light.leaves, full.leaves / 3)
        let rooted = try recipe(#"{"triangleBudget":20000,"trunk":{"length":1,"radius":0.08},"roots":{"count":5}}"#).build(threads: 4)
        XCTAssertEqual(rooted.roots, 5)
        XCTAssertLessThan(rooted.lower.y, -0.15, "roots reach down")
        XCTAssertEqual(try rooted.parts[0].mesh.topologyReport().shells, 1)
        let boxed = try recipe(#"{"triangleBudget":20000,"trunk":{"length":3},"levels":[{"count":6,"length":0.9,"angle":1.4}],"envelope":{"kind":"box","size":[1,2,1]}}"#).build(threads: 4)
        XCTAssertLessThan(boxed.upper.y, 2.25)
        XCTAssertLessThan(max(boxed.upper.x, -boxed.lower.x), 0.75)
    }

    func testMistakesAreRefused() throws {
        XCTAssertThrowsError(try recipe(#"{"trunk":{"lenght":2}}"#))
        XCTAssertThrowsError(try recipe(#"{"levels":[{"angel":1}]}"#))
        XCTAssertThrowsError(try recipe(#"{"levels":[{"arrangement":"zigzag"}]}"#).build(threads: 1))
        XCTAssertThrowsError(try recipe(#"{"leaves":{"shape":"frond"}}"#).build(threads: 1))
        XCTAssertThrowsError(try recipe(#"{"trunk":{"length":-1}}"#).build(threads: 1))
        XCTAssertThrowsError(try recipe(#"{"bark":{"material":"Missing"}}"#).build(threads: 1))
        XCTAssertThrowsError(try recipe(#"{"levels":[{},{},{},{},{},{},{}]}"#).build(threads: 1))
    }
}
