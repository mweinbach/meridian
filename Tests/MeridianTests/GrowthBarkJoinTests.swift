import XCTest
@_spi(MeridianShaders) @testable import Meridian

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

    /// What a striped bark shows at a vertex: a repeat's worth of stripes
    /// round and along, read at the eased coordinates alone, or at both sets
    /// a forked vertex carries and mixed as the renderers mix them.
    static func stripes(_ v: Vertex, mixed: Bool) -> V4 {
        func read(_ uv: V2) -> V4 {
            V4(cosf(2 * .pi * uv.x), sinf(2 * .pi * uv.x), cosf(2 * .pi * uv.y), sinf(2 * .pi * uv.y))
        }
        guard mixed, v.liquid != .zero else { return read(v.uv) }
        let fork = v.fork, sets = fork.sets(v.uv)
        return read(sets.first) * (1 - fork.weight) + read(sets.second) * fork.weight
    }

    /// Metres of edge across which the stripes differ by more than a
    /// twentieth of a repeat's swing from one side to the other, and the
    /// largest difference: the slip in the crotch, as a viewer sees it.
    static func slips(_ mesh: Mesh, mixed: Bool) -> (length: Float, worst: Float) {
        struct Edge: Hashable { var a, b: SIMD3<UInt32> }
        func key(_ p: V3) -> SIMD3<UInt32> { SIMD3(p.x.bitPattern, p.y.bitPattern, p.z.bitPattern) }
        func before(_ a: SIMD3<UInt32>, _ b: SIMD3<UInt32>) -> Bool { a.x != b.x ? a.x < b.x : a.y != b.y ? a.y < b.y : a.z < b.z }
        var seen: [Edge: (V4, V4)] = [:]
        var length: Float = 0, worst: Float = 0
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            for e in 0..<3 {
                var a = mesh.vertices[Int(mesh.indices[t + e])], b = mesh.vertices[Int(mesh.indices[t + (e + 1) % 3])]
                if before(key(b.position), key(a.position)) { swap(&a, &b) }
                let edge = Edge(a: key(a.position), b: key(b.position))
                let mine = (stripes(a, mixed: mixed), stripes(b, mixed: mixed))
                guard let other = seen[edge] else { seen[edge] = mine; continue }
                // A slip of a twentieth of a repeat moves a stripe by about 0.3 of its swing.
                let jump = max((mine.0 - other.0).max(), (other.0 - mine.0).max(), (mine.1 - other.1).max(), (other.1 - mine.1).max())
                worst = max(worst, jump)
                if jump > 0.3 { length += Meridian.length(a.position - b.position) }
            }
        }
        return (length, worst)
    }

    func testTheCrotchDoesNotSlipWhenBothSetsAreRead() throws {
        let hard = try wood(#"{"tile":[0.4,0.8],"blend":0}"#), eased = try wood(#"{"tile":[0.4,0.8]}"#)
        let ring = Self.slips(hard, mixed: true), alone = Self.slips(eased, mixed: false), both = Self.slips(eased, mixed: true)
        // A hard join breaks in a ring; eased into one set, a short break is left in each crotch.
        XCTAssertGreaterThan(ring.length, 5)
        XCTAssertGreaterThan(alone.length, 0.05, "the single set still slips in the crotch")
        // Read at both sets and mixed, nothing breaks.
        XCTAssertEqual(both.length, 0, "\(both.length) m of edge still slips, by up to \(both.worst)")
        XCTAssertLessThan(both.worst, 0.05)
        print("slip: hard \(ring.length) m, eased \(alone.length) m (worst \(alone.worst)), mixed \(both.length) m (worst \(both.worst))")
    }

    /// A crowded crown, where branches of different limbs touch: the thinner
    /// eases out of the thicker's bark as a branch does out of its parent's.
    func testBranchesThatTouchRunOnToo() throws {
        let oak = #"{"seed":3,"triangleBudget":80000,"trunk":{"length":4,"radius":0.26,"taper":0.3,"randomness":0.2,"flare":0.7},"levels":[{"count":8,"start":0.35,"length":0.75,"falloff":0.5,"angle":1.05,"randomness":0.35,"phototropism":0.5,"gravity":0.25},{"count":7,"start":0.15,"length":0.5,"angle":0.8,"randomness":0.45,"phototropism":0.3}],"envelope":{"kind":"ellipsoid","size":[8,7,8],"center":[0,3.8,0]},"bark":{"tile":[0.5,1]BLEND}}"#
        func build(_ blend: String) throws -> Mesh {
            let json = oak.replacingOccurrences(of: "BLEND", with: blend)
            return try JSONDecoder().decode(GrowthRecipe.self, from: Data(json.utf8)).build(threads: 8).parts[0].mesh
        }
        let hard = Self.slips(try build(#","blend":0"#), mixed: true), eased = try build("")
        let alone = Self.slips(eased, mixed: false), both = Self.slips(eased, mixed: true)
        print("crown slip: hard \(hard.length) m, eased \(alone.length) m, mixed \(both.length) m")
        XCTAssertLessThan(both.length * 10, hard.length, "\(both.length) m of \(hard.length) m still slips")
        XCTAssertLessThan(both.length * 4, alone.length)
    }

    /// Each set alone is laid out undistorted: what the mix shows is never squeezed.
    func testNeitherSetIsSqueezed() throws {
        let tile = V2(0.4, 0.8)
        let hard = try wood(#"{"tile":[0.4,0.8],"blend":0}"#), eased = try wood(#"{"tile":[0.4,0.8]}"#)
        func set(_ second: Bool) -> Mesh {
            Mesh(vertices: eased.vertices.map { v in
                var v = v
                if v.liquid != .zero { v.uv = second ? v.fork.sets(v.uv).second : v.fork.sets(v.uv).first }
                return v
            }, indices: eased.indices)
        }
        let was = Self.strain(hard, tile: tile), single = Self.strain(eased, tile: tile)
        let own = Self.strain(set(true), tile: tile)
        print("strained: hard \(was.strained), eased \(single.strained), own set \(own.strained)")
        // The branch's own set is the hard join's coordinates: no more strained than they are.
        XCTAssertLessThan(own.strained, was.strained + 0.002)
        XCTAssertLessThan(own.flipped, was.flipped + 0.002)
        XCTAssertTrue(eased.vertices.contains { $0.liquid != .zero })
        XCTAssertFalse(hard.vertices.contains { $0.liquid != .zero }, "a hard join carries one set")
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

    func testForkedBarkSurvivesAGLBFileAndAUVMappingReadsOneSet() throws {
        let recipe = try JSONDecoder().decode(GrowthRecipe.self, from: Data("{\(Self.tree),\"bark\":{\"tile\":[0.4,0.8]}}".utf8))
        let bark = try recipe.build(threads: 4).parts[0]
        XCTAssertTrue(bark.material.forked)
        let game = Game(terrain: false)
        game.register(model: Model(parts: [.init(mesh: bark.mesh, material: bark.material)]), as: "tree")
        try game.upsert(Entity(id: "tree", mesh: "tree", position: .zero))
        XCTAssertEqual(game.scene().draws.first?.material.forked, true)

        let model = try Model(data: game.exportGLB(entity: "tree", bakeBlend: false), baseURL: FileManager.default.temporaryDirectory)
        let read = try XCTUnwrap(model.parts.first)
        XCTAssertTrue(read.material.forked)
        XCTAssertEqual(read.mesh.vertices.map(\.liquid), bark.mesh.vertices.map(\.liquid))
        XCTAssertEqual(read.mesh.vertices.map(\.uv), bark.mesh.vertices.map(\.uv))
        XCTAssertEqual(Self.slips(read.mesh, mixed: true).length, 0, accuracy: 0.01)

        var tiled = try XCTUnwrap(game.entities["tree"])
        tiled.uv = UVMapping(scale: V2(2, 2))
        try game.upsert(tiled)
        XCTAssertEqual(game.scene().draws.first?.material.forked, false, "a remapped tree reads its one eased set")
    }
}
