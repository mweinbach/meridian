import XCTest
@testable import Meridian

/// Bark at a fork: a branch's texture coordinates start as its parent's, so
/// the texture does not break in a ring where the branch leaves.
final class GrowthBarkJoinTests: XCTestCase {
    static let tree = #""seed":3,"triangleBudget":60000,"trunk":{"length":3,"radius":0.2,"randomness":0.2},"levels":[{"count":5,"start":0.3,"length":0.6,"angle":1.0},{"count":4,"start":0.2,"length":0.5,"angle":0.8}]"#

    private func wood(_ bark: String) throws -> Mesh {
        let recipe = try JSONDecoder().decode(GrowthRecipe.self, from: Data("{\(Self.tree),\"bark\":\(bark)}".utf8))
        return try recipe.build(threads: 4).parts[0].mesh
    }

    /// Metres of edge across which the texture jumps by more than a
    /// twentieth of a repeat, and the worst stretch of the texture over any triangle.
    static func breaks(_ mesh: Mesh) -> (length: Float, edges: Int, total: Float) {
        struct Edge: Hashable { var a, b: SIMD3<UInt32> }
        func key(_ p: V3) -> SIMD3<UInt32> { SIMD3(p.x.bitPattern, p.y.bitPattern, p.z.bitPattern) }
        func before(_ a: SIMD3<UInt32>, _ b: SIMD3<UInt32>) -> Bool { a.x != b.x ? a.x < b.x : a.y != b.y ? a.y < b.y : a.z < b.z }
        var seen: [Edge: (V2, V2)] = [:]
        var length: Float = 0, edges = 0, total: Float = 0
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            for e in 0..<3 {
                var a = mesh.vertices[Int(mesh.indices[t + e])], b = mesh.vertices[Int(mesh.indices[t + (e + 1) % 3])]
                if before(key(b.position), key(a.position)) { swap(&a, &b) }
                let edge = Edge(a: key(a.position), b: key(b.position))
                guard let other = seen[edge] else { seen[edge] = (a.uv, b.uv); continue }
                var jump: Float = 0
                for (mine, theirs) in [(a.uv, other.0), (b.uv, other.1)] {
                    let d = mine - theirs
                    jump = max(jump, abs(d.x - d.x.rounded()), abs(d.y - d.y.rounded()))
                }
                let span = Meridian.length(a.position - b.position)
                total += span
                if jump > 0.05 { length += span; edges += 1 }
            }
        }
        return (length, edges, total)
    }

    /// The share of the wood's area whose texture is turned over, and the
    /// share where it is stretched or squeezed more than four times from the tile.
    static func strain(_ mesh: Mesh, tile: V2) -> (flipped: Float, strained: Float) {
        var area: Float = 0, flipped: Float = 0, strained: Float = 0
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            let v = (0..<3).map { mesh.vertices[Int(mesh.indices[t + $0])] }
            let world = Meridian.length(cross(v[1].position - v[0].position, v[2].position - v[0].position)) * 0.5
            let a = v[1].uv - v[0].uv, b = v[2].uv - v[0].uv, mapped = (a.x * b.y - a.y * b.x) * 0.5
            area += world
            if mapped < 0 { flipped += world }
            let density = abs(mapped) * tile.x * tile.y / max(world, 1e-12)
            if density < 0.25 || density > 4 { strained += world }
        }
        return (flipped / area, strained / area)
    }

    func testBarkRunsOnAcrossAFork() throws {
        let tile = V2(0.4, 0.8)
        let hard = try wood(#"{"tile":[0.4,0.8],"blend":0}"#), eased = try wood(#"{"tile":[0.4,0.8]}"#)
        let before = Self.breaks(hard), after = Self.breaks(eased)
        // With a hard join the texture breaks in a ring round the foot of every branch.
        XCTAssertGreaterThan(before.length, 5, "metres of broken edge with a hard join")
        // Eased, what is left is one short break in each crotch.
        XCTAssertLessThan(after.length * 5, before.length, "\(after.length) m of \(before.length) m still broken")
        // Only the coordinates differ: the wood is the same triangles with the same normals.
        XCTAssertEqual(hard.indices.count, eased.indices.count)
        XCTAssertEqual(hard.indices.map { hard.vertices[Int($0)].position }, eased.indices.map { eased.vertices[Int($0)].position })
        XCTAssertEqual(hard.indices.map { hard.vertices[Int($0)].normal }, eased.indices.map { eased.vertices[Int($0)].normal })
        // Easing does not fold the texture over or smear it: hardly more of the wood is strained than before.
        let was = Self.strain(hard, tile: tile), now = Self.strain(eased, tile: tile)
        XCTAssertLessThan(now.flipped, 0.02)
        XCTAssertLessThan(now.strained, was.strained + 0.02)
    }

    func testTheBlendIsCheckedAndATrunkAloneIsUnchanged() throws {
        XCTAssertThrowsError(try wood(#"{"blend":-1}"#))
        XCTAssertThrowsError(try wood(#"{"blend":50}"#))
        let trunk = #"{"triangleBudget":8000,"trunk":{"length":2,"radius":0.1},"bark":{"tile":[0.2,0.5]BLEND}}"#
        func build(_ blend: String) throws -> Mesh {
            let json = trunk.replacingOccurrences(of: "BLEND", with: blend)
            return try JSONDecoder().decode(GrowthRecipe.self, from: Data(json.utf8)).build(threads: 2).parts[0].mesh
        }
        let hard = try build(#","blend":0"#), eased = try build("")
        XCTAssertEqual(hard.indices, eased.indices)
        XCTAssertEqual(hard.vertices.map(\.uv), eased.vertices.map(\.uv), "with no fork there is nothing to ease")
    }
}
