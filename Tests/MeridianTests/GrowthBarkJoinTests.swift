import XCTest
@_spi(MeridianShaders) @testable import Meridian

/// Bark at a fork: a branch's texture coordinates start as its parent's, so
/// the texture does not break in a ring where the branch leaves.
final class GrowthBarkJoinTests: XCTestCase {
    static let tree = #""seed":3,"triangleBudget":60000,"trunk":{"length":3,"radius":0.2,"randomness":0.2},"levels":[{"count":5,"start":0.3,"length":0.6,"angle":1.0},{"count":4,"start":0.2,"length":0.5,"angle":0.8}]"#
    static let oak = #"{"seed":3,"triangleBudget":80000,"trunk":{"length":4,"radius":0.26,"taper":0.3,"randomness":0.2,"flare":0.7},"levels":[{"count":8,"start":0.35,"length":0.75,"falloff":0.5,"angle":1.05,"randomness":0.35,"phototropism":0.5,"gravity":0.25},{"count":7,"start":0.15,"length":0.5,"angle":0.8,"randomness":0.45,"phototropism":0.3}],"envelope":{"kind":"ellipsoid","size":[8,7,8],"center":[0,3.8,0]},"bark":{"tile":[0.5,1]BLEND}}"#

    /// Counts forked triangles whose carried (first) or own (second) UV set is mirrored.
    static func mirrored(_ mesh: Mesh) -> (first: Int, second: Int, forked: Int) {
        var first = 0, second = 0, forked = 0
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            let v0 = mesh.vertices[Int(mesh.indices[t])]
            let v1 = mesh.vertices[Int(mesh.indices[t + 1])]
            let v2 = mesh.vertices[Int(mesh.indices[t + 2])]
            guard v0.liquid != .zero || v1.liquid != .zero || v2.liquid != .zero else { continue }
            forked += 1
            let s0 = v0.fork.sets(v0.uv), s1 = v1.fork.sets(v1.uv), s2 = v2.fork.sets(v2.uv)
            if GrowthBarkLayout.area(s0.first, s1.first, s2.first) < 0 { first += 1 }
            if GrowthBarkLayout.area(s0.second, s1.second, s2.second) < 0 { second += 1 }
        }
        return (first, second, forked)
    }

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
        func build(_ blend: String) throws -> Mesh {
            let json = Self.oak.replacingOccurrences(of: "BLEND", with: blend)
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

        // Unbaked, a textured bark with the default identity UV mapping keeps its `_FORK` data across GLB.
        var textured = bark.material
        textured.albedo = try Texture2D(width: 2, height: 2, pixels: [V4](repeating: V4(1, 1, 1, 1), count: 4))
        game.register(model: Model(parts: [.init(mesh: bark.mesh, material: textured)]), as: "texturedTree")
        try game.upsert(Entity(id: "texturedTree", mesh: "texturedTree", position: .zero))
        let texturedModel = try Model(data: game.exportGLB(entity: "texturedTree", bakeBlend: false), baseURL: FileManager.default.temporaryDirectory)
        let readTextured = try XCTUnwrap(texturedModel.parts.first)
        XCTAssertTrue(readTextured.material.forked, "an identity-mapped texture must keep _FORK")
        XCTAssertEqual(readTextured.mesh.vertices.map(\.liquid), bark.mesh.vertices.map(\.liquid))
    }

    func testCarriedBarkHasNoMirroredTriangles() throws {
        let simple = try wood(#"{"tile":[0.4,0.8]}"#)
        let simpleMirrored = Self.mirrored(simple)
        XCTAssertGreaterThan(simpleMirrored.forked, 0)
        XCTAssertEqual(simpleMirrored.first, 0, "test tree has \(simpleMirrored.first) mirrored carried triangles")

        let oakRecipe = try JSONDecoder().decode(GrowthRecipe.self, from: Data(Self.oak.replacingOccurrences(of: "BLEND", with: "").utf8))
        let oakMesh = try oakRecipe.build(threads: 8).parts[0].mesh
        let oakMirrored = Self.mirrored(oakMesh)
        XCTAssertGreaterThan(oakMirrored.forked, 0)
        XCTAssertEqual(oakMirrored.first, 0, "oak tree has \(oakMirrored.first) mirrored carried triangles")
        let oakSlip = Self.slips(oakMesh, mixed: true)
        XCTAssertEqual(oakSlip.length, 0, "oak tree has \(oakSlip.length) m of slip (worst \(oakSlip.worst))")
    }

    func testThreeWayJunctionDoesNotSlip() throws {
        let json = #"{"seed":7,"triangleBudget":30000,"trunk":{"length":2.5,"radius":0.2,"randomness":0},"levels":[{"count":4,"start":0.45,"end":0.45,"length":0.6,"radius":0.7,"angle":1.15,"arrangement":"whorl","whorl":4,"randomness":0}],"bark":{"tile":[0.3,0.6]}}"#
        let recipe = try JSONDecoder().decode(GrowthRecipe.self, from: Data(json.utf8))
        let mesh = try recipe.build(threads: 4).parts[0].mesh

        let branches = try recipe.skeleton()
        let layout = GrowthBarkLayout(branches, floor: 0.005, junction: recipe.junction ?? 0.6, tile: V2(0.3, 0.6), blend: 2.5)
        var ownersAtPlace: [SIMD3<UInt32>: Set<Int>] = [:]
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            let p0 = mesh.vertices[Int(mesh.indices[t])].position
            let p1 = mesh.vertices[Int(mesh.indices[t + 1])].position
            let p2 = mesh.vertices[Int(mesh.indices[t + 2])].position
            let owner = layout.owner((p0 + p1 + p2) / 3)
            for p in [p0, p1, p2] {
                ownersAtPlace[SIMD3(p.x.bitPattern, p.y.bitPattern, p.z.bitPattern), default: []].insert(owner)
            }
        }
        let threeWay = ownersAtPlace.values.filter { $0.count >= 3 }.count
        XCTAssertGreaterThan(threeWay, 0, "whorl test tree must contain at least one three-way junction")

        let m = Self.mirrored(mesh)
        XCTAssertGreaterThan(m.forked, 0)
        XCTAssertEqual(m.first, 0, "whorl tree has \(m.first) mirrored carried triangles")
        let slip = Self.slips(mesh, mixed: true)
        XCTAssertEqual(slip.length, 0, "\(slip.length) m of edge slips at the whorl (worst \(slip.worst))")
        XCTAssertLessThan(slip.worst, 0.05)
    }

    func testZeroBlendGivesHardJoinWithNoForkData() throws {
        let recipe = try JSONDecoder().decode(GrowthRecipe.self, from: Data("{\(Self.tree),\"bark\":{\"tile\":[0.4,0.8],\"blend\":0}}".utf8))
        let part = try recipe.build(threads: 4).parts[0]
        XCTAssertFalse(part.material.forked)
        XCTAssertTrue(part.mesh.vertices.allSatisfy { $0.liquid == .zero })
        let mixed = Self.slips(part.mesh, mixed: true)
        let single = Self.slips(part.mesh, mixed: false)
        XCTAssertEqual(mixed.length, single.length)
        XCTAssertGreaterThan(mixed.length, 5)
    }

    func testSeparateRootStemsBlendWithoutSlip() throws {
        let json = #"{"seed":7,"triangleBudget":40000,"junction":0.9,"trunk":{"length":0.25,"radius":0.05,"taper":0.8,"segments":4,"count":6,"spread":0.9,"randomness":0.3,"flare":0.8},"levels":[{"count":3,"start":0.6,"end":1,"length":1.4,"falloff":0,"radius":0.8,"taper":0.7,"angle":0.55,"arrangement":"opposite","segments":6,"randomness":0.5,"phototropism":1.5}],"bark":{"tile":[0.1,0.1]}}"#
        let recipe = try JSONDecoder().decode(GrowthRecipe.self, from: Data(json.utf8))
        let mesh = try recipe.build(threads: 4).parts[0].mesh
        let m = Self.mirrored(mesh)
        XCTAssertGreaterThan(m.forked, 0)
        XCTAssertEqual(m.first, 0, "multi-stem coral has \(m.first) mirrored carried triangles")
        let slip = Self.slips(mesh, mixed: true)
        XCTAssertEqual(slip.length, 0, "multi-stem coral has \(slip.length) m of slip (worst \(slip.worst))")
        let base = Self.densityStrain(mesh, tile: V2(0.1, 0.1)) { p, _ in p.y <= 0.18 && hypotf(p.x, p.z) <= 0.24 }
        let rest = Self.densityStrain(mesh, tile: V2(0.1, 0.1)) { p, _ in p.y > 0.22 }
        XCTAssertLessThanOrEqual(base.visible, rest.visible, "base visible strain \(base.visible) exceeds rest \(rest.visible)")
    }

    func testConiferWhorlsHaveNoSlipAndLowSingleSetStrain() throws {
        let json = #"{"seed":11,"triangleBudget":60000,"trunk":{"length":7,"radius":0.18,"taper":0.05,"segments":14,"randomness":0.04,"flare":0.4},"levels":[{"count":60,"start":0.1,"end":0.98,"length":0.36,"falloff":0.92,"radius":0.25,"taper":0.2,"angle":1.45,"arrangement":"whorl","whorl":4,"randomness":0.15,"gravity":0.35,"phototropism":0.1},{"count":12,"start":0.1,"length":0.3,"falloff":0.5,"radius":0.5,"angle":0.8,"arrangement":"alternate","randomness":0.3,"gravity":0.2}],"envelope":{"kind":"cone","size":[5,7.4,5],"center":[0,3.7,0]},"bark":{}}"#
        let recipe = try JSONDecoder().decode(GrowthRecipe.self, from: Data(json.utf8))
        let mesh = try recipe.build(threads: 4).parts[0].mesh
        let m = Self.mirrored(mesh)
        XCTAssertGreaterThan(m.forked, 0)
        XCTAssertEqual(m.first, 0, "conifer has \(m.first) mirrored carried triangles")
        let slip = Self.slips(mesh, mixed: true)
        XCTAssertEqual(slip.length, 0, "conifer has \(slip.length) m of slip (worst \(slip.worst))")
        let strain = Self.strain(mesh, tile: V2(0.3, 0.6))
        XCTAssertLessThanOrEqual(strain.strained, 0.053, "conifer single-set strain \(strain.strained)")
    }

    static func exampleRecipe(_ name: String) throws -> GrowthRecipe {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("Examples/Models/\(name).jsonl"), encoding: .utf8)
        let line = try XCTUnwrap(text.split(separator: "\n").first { $0.contains(#""op":"generateGrowth""#) })
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        object.removeValue(forKey: "op")
        object.removeValue(forKey: "name")
        object.removeValue(forKey: "lod")
        if var bark = object["bark"] as? [String: Any] {
            bark.removeValue(forKey: "material")
            object["bark"] = bark
        }
        return try JSONDecoder().decode(GrowthRecipe.self, from: JSONSerialization.data(withJSONObject: object))
    }

    static func buildMeasured(_ recipe: GrowthRecipe, threads: Int = 8) throws -> (mesh: Mesh, tile: V2, unfoldFallbacks: Int, packFallbacks: Int, layout: GrowthBarkLayout, shadedVertices: [Vertex], shadedIndices: [UInt32]) {
        let junction = recipe.junction ?? 0.6
        let budget = recipe.triangleBudget ?? 150_000
        let all = try recipe.skeleton()
        var detail: Float
        if let fixed = recipe.detail {
            detail = fixed
        } else {
            detail = (GrowthWood.area(all, floor: 0) * 2.2 / Float(budget)).squareRoot()
            for _ in 0..<6 {
                let wood = GrowthRecipe.thinned(all, under: detail * GrowthRecipe.hidden)
                detail = (GrowthWood.area(wood, floor: detail * 0.8) * 2.2 / Float(budget)).squareRoot()
            }
        }
        var wood = FormSurface(), kept: [GrowthBranch] = []
        for attempt in 0..<8 {
            kept = GrowthRecipe.thinned(all, under: detail * GrowthRecipe.hidden)
            let field = GrowthWood.field(kept, floor: detail * 0.8, junction: junction)
            (wood, _) = try GrowthWood.surface(field, detail: detail, threads: threads)
            let triangles = wood.indices.count / 3
            if triangles <= budget { break }
            if recipe.detail != nil || attempt == 7 { break }
            detail *= (Float(triangles) / Float(budget)).squareRoot() * 1.03
        }
        let shaded = FormShading.shade(wood, sharpAngle: 60, threads: threads)
        let tile = recipe.bark?.tile ?? V2(0.3, 0.6)
        let layout = GrowthBarkLayout(kept, floor: detail * 0.8, junction: junction, tile: tile, blend: recipe.bark?.blend ?? 2.5)
        let barked = layout.applyMeasured(shaded.vertices, shaded.indices, threads: threads)
        return (Mesh(vertices: barked.vertices, indices: barked.indices), tile, barked.unfoldFallbacks, barked.packFallbacks, layout, shaded.vertices, shaded.indices)
    }

    private struct MeasuredPreset: Sendable {
        let name: String
        let mesh: Mesh
        let tile: V2
        let unfoldFallbacks: Int
        let packFallbacks: Int
        var fallbacks: Int { unfoldFallbacks + packFallbacks }
    }

    private static let measuredPresets: Result<[MeasuredPreset], Error> = Result {
        let testTree = try JSONDecoder().decode(GrowthRecipe.self, from: Data("{\(tree),\"bark\":{\"tile\":[0.4,0.8]}}".utf8))
        let specs: [(String, GrowthRecipe)] = [
            ("test tree", testTree),
            ("Oak (250k)", try exampleRecipe("Oak")),
            ("Conifer", try exampleRecipe("Conifer")),
            ("Coral", try exampleRecipe("Coral")),
        ]
        let threads = ProcessInfo.processInfo.activeProcessorCount
        return try specs.map { name, recipe in
            let built = try buildMeasured(recipe, threads: threads)
            return MeasuredPreset(name: name, mesh: built.mesh, tile: built.tile,
                                  unfoldFallbacks: built.unfoldFallbacks, packFallbacks: built.packFallbacks)
        }
    }

    func testMeasurePresets() throws {
        for preset in try Self.measuredPresets.get() {
            let s = Self.strain(preset.mesh, tile: preset.tile)
            let sl = Self.slips(preset.mesh, mixed: true)
            let m = Self.mirrored(preset.mesh)
            print(String(format: "preset=%-10@ tris=%6d strain=%.5f flipped=%.5f slip=%.5f (worst=%.5f) mirrored=%d/%d (forked=%d) fallbacks=%d (unfold=%d pack=%d)",
                         preset.name as NSString, preset.mesh.indices.count / 3, s.strained, s.flipped, sl.length, sl.worst,
                         m.first, m.second, m.forked, preset.fallbacks, preset.unfoldFallbacks, preset.packFallbacks))
        }
    }

    func testOakAndPresetBarkBounds() throws {
        let bounds: [String: Float] = [
            "test tree": 0.1848,
            "Oak (250k)": 0.4790,
            "Conifer": 0.0475,
            // The shared base trunk under the six stems lifts the single eased set
            // slightly (0.0451 before); the live mix and the bake improve there.
            "Coral": 0.0472,
        ]
        for preset in try Self.measuredPresets.get() {
            let s = Self.strain(preset.mesh, tile: preset.tile)
            let sl = Self.slips(preset.mesh, mixed: true)
            let m = Self.mirrored(preset.mesh)
            let limit = try XCTUnwrap(bounds[preset.name])
            XCTAssertLessThanOrEqual(s.strained, limit, "\(preset.name) single-set strain \(s.strained) exceeds \(limit)")
            XCTAssertEqual(m.first, 0, "\(preset.name) has \(m.first) mirrored carried triangles")
            XCTAssertEqual(sl.length, 0, "\(preset.name) has \(sl.length) m of slip (worst \(sl.worst))")
            XCTAssertEqual(preset.fallbacks, 0, "\(preset.name) has \(preset.fallbacks) fallbacks (unfold \(preset.unfoldFallbacks), pack \(preset.packFallbacks))")
        }
    }

    /// Maximum intrinsic turn angle (degrees) of the along-coordinate grain
    /// direction across shared edges whose incident triangles both satisfy `include`
    /// and meet smoothly (`dot(n1, n2) >= minDot`).
    /// When `mixed` is true, each triangle blends the carried and own `v` gradients
    /// by its mean fork weight; otherwise it differentiates the single eased `uv.y`.
    static func chevron(_ mesh: Mesh, mixed: Bool = true, minDot: Float = -1,
                        include: (V3, V3) -> Bool) -> (max: Float, over15: Int, edges: Int) {
        struct Edge: Hashable { var a, b: SIMD3<UInt32> }
        func key(_ p: V3) -> SIMD3<UInt32> { SIMD3(p.x.bitPattern, p.y.bitPattern, p.z.bitPattern) }
        func before(_ a: SIMD3<UInt32>, _ b: SIMD3<UInt32>) -> Bool { a.x != b.x ? a.x < b.x : a.y != b.y ? a.y < b.y : a.z < b.z }
        func gradient(_ p0: V3, _ p1: V3, _ p2: V3, _ f0: Float, _ f1: Float, _ f2: Float) -> (V3, V3) {
            let e1 = p1 - p0, e2 = p2 - p0, n = cross(e1, e2), nn = dot(n, n)
            guard nn > 1e-20 else { return (.zero, .zero) }
            return ((cross(e2, n) * (f1 - f0) + cross(n, e1) * (f2 - f0)) / nn, n / nn.squareRoot())
        }
        func unpack(_ v: Vertex) -> (V2, V2, Float) {
            guard v.liquid != .zero else { return (v.uv, v.uv, 1) }
            let fork = v.fork, sets = fork.sets(v.uv)
            return (sets.first, sets.second, fork.weight)
        }
        var seen: [Edge: (V3, V3)] = [:]
        var worst: Float = 0
        var over15 = 0, edges = 0
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            let v0 = mesh.vertices[Int(mesh.indices[t])]
            let v1 = mesh.vertices[Int(mesh.indices[t + 1])]
            let v2 = mesh.vertices[Int(mesh.indices[t + 2])]
            let center = (v0.position + v1.position + v2.position) / 3
            let (baseGrad, normal) = gradient(v0.position, v1.position, v2.position, v0.uv.y, v1.uv.y, v2.uv.y)
            guard length(normal) > 0, include(center, normal) else { continue }
            let grain: V3
            if mixed {
                let s0 = unpack(v0), s1 = unpack(v1), s2 = unpack(v2)
                let (g1, _) = gradient(v0.position, v1.position, v2.position, s0.0.y, s1.0.y, s2.0.y)
                let (g2, _) = gradient(v0.position, v1.position, v2.position, s0.1.y, s1.1.y, s2.1.y)
                let w = (s0.2 + s1.2 + s2.2) / 3
                grain = g1 * (1 - w) + g2 * w
            } else {
                grain = baseGrad
            }
            let corners = [v0.position, v1.position, v2.position]
            for e in 0..<3 {
                var a = corners[e], b = corners[(e + 1) % 3]
                if before(key(b), key(a)) { swap(&a, &b) }
                let edge = Edge(a: key(a), b: key(b))
                guard let other = seen[edge] else { seen[edge] = (grain, normal); continue }
                guard dot(normal, other.1) >= minDot else { continue }
                let span = b - a, len = length(span)
                guard len > 1e-8, length(grain) > 1e-6, length(other.0) > 1e-6 else { continue }
                let eh = span / len, t1 = cross(normal, eh), t2 = cross(other.1, eh)
                let a1 = atan2f(dot(grain, t1), dot(grain, eh))
                let a2 = atan2f(dot(other.0, t2), dot(other.0, eh))
                var delta = (a1 - a2).truncatingRemainder(dividingBy: 2 * .pi)
                if delta > .pi { delta -= 2 * .pi } else if delta < -.pi { delta += 2 * .pi }
                let angle = abs(delta) * 180 / .pi
                worst = max(worst, angle)
                if angle > 15 { over15 += 1 }
                edges += 1
            }
        }
        return (worst, over15, edges)
    }

    /// Area-weighted texture-density strain over triangles matching `include`.
    /// `single` is the share where the eased `uv` set has density outside `0.25...4`;
    /// `visible` is the share where any active mixed set (`first` while `w < 0.95`,
    /// `second` while `w > 0.05`) falls outside `0.25...4`; `low` and `high` split
    /// that visible share into stretched (`< 0.25`) and compressed (`> 4`).
    /// `p99Ratio` and `maxRatio` report the 99th-percentile and maximum active density
    /// relative to the region's median.
    static func densityStrain(_ mesh: Mesh, tile: V2, include: (V3, V3) -> Bool = { _, _ in true })
        -> (single: Float, visible: Float, low: Float, high: Float, median: Float, p99Ratio: Float, maxRatio: Float) {
        let tileArea = tile.x * tile.y
        var area: Float = 0, single: Float = 0, visible: Float = 0, low: Float = 0, high: Float = 0
        var active: [Float] = []
        active.reserveCapacity(mesh.indices.count / 3)
        @inline(__always) func unpack(_ v: Vertex) -> (V2, V2, Float) {
            guard v.liquid != .zero else { return (v.uv, v.uv, 1) }
            let fork = v.fork, sets = fork.sets(v.uv)
            return (sets.first, sets.second, fork.weight)
        }
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            let v0 = mesh.vertices[Int(mesh.indices[t])]
            let v1 = mesh.vertices[Int(mesh.indices[t + 1])]
            let v2 = mesh.vertices[Int(mesh.indices[t + 2])]
            let n = cross(v1.position - v0.position, v2.position - v0.position)
            let w2 = length(n)
            guard w2 > 1e-12 else { continue }
            let center = (v0.position + v1.position + v2.position) / 3
            guard include(center, n / w2) else { continue }
            let world = w2 * 0.5
            let du = abs(GrowthBarkLayout.area(v0.uv, v1.uv, v2.uv)) * tileArea / w2
            let s0 = unpack(v0), s1 = unpack(v1), s2 = unpack(v2)
            let w = (s0.2 + s1.2 + s2.2) / 3
            let d1 = abs(GrowthBarkLayout.area(s0.0, s1.0, s2.0)) * tileArea / w2
            let d2 = abs(GrowthBarkLayout.area(s0.1, s1.1, s2.1)) * tileArea / w2
            let isLow = (w < 0.95 && d1 < 0.25) || (w > 0.05 && d2 < 0.25)
            let isHigh = (w < 0.95 && d1 > 4) || (w > 0.05 && d2 > 4)
            let peak = max(w < 0.95 ? d1 : 0, w > 0.05 ? d2 : 0)
            area += world
            if du < 0.25 || du > 4 { single += world }
            if isLow { low += world }
            if isHigh { high += world }
            if isLow || isHigh { visible += world }
            active.append(peak)
        }
        guard area > 0, !active.isEmpty else { return (0, 0, 0, 0, 1, 1, 1) }
        active.sort()
        let med = max(active[active.count / 2], 1e-6)
        let p99 = active[Int(Float(active.count - 1) * 0.99)]
        return (single / area, visible / area, low / area, high / area, med, p99 / med, active.last! / med)
    }

    func testMultiRootBaseHasNoChevron() throws {
        // Compact six-stemmed coral with one branch level so the test exercises the
        // shared base collar, flat top plateau, and nearby level-1 forks quickly in debug.
        let json = #"{"seed":7,"detail":0.01,"junction":0.9,"trunk":{"length":0.25,"radius":0.05,"taper":0.8,"segments":4,"count":6,"spread":0.9,"randomness":0.3,"flare":0.8},"levels":[{"count":2,"start":0.6,"end":1,"length":0.5,"radius":0.7,"taper":0.6,"angle":0.55,"segments":4}],"bark":{"tile":[0.1,0.1]}}"#
        let recipe = try JSONDecoder().decode(GrowthRecipe.self, from: Data(json.utf8))
        let detail: Float = 0.01
        let kept = GrowthRecipe.thinned(try recipe.skeleton(), under: detail * GrowthRecipe.hidden)
        let floor = detail * 0.8, junction = recipe.junction ?? 0.6, tile = V2(0.1, 0.1)
        let field = GrowthWood.field(kept, floor: floor, junction: junction)
        let (wood, _) = try GrowthWood.surface(field, detail: detail, threads: 8)
        let shaded = FormShading.shade(wood, sharpAngle: 60, threads: 8)

        let easedLayout = GrowthBarkLayout(kept, floor: floor, junction: junction, tile: tile, blend: 2.5)
        XCTAssertTrue(easedLayout.multiRoot)
        XCTAssertEqual(easedLayout.cap, 1)
        XCTAssertEqual(easedLayout.branches.count, kept.count + 2)
        let easedReport = easedLayout.applyReport(shaded.vertices, shaded.indices, threads: 8)
        XCTAssertEqual(easedReport.fallbacks, 0, "multi-stem coral has \(easedReport.fallbacks) fallback triangles")
        let eased = Mesh(vertices: easedReport.mesh.vertices, indices: easedReport.mesh.indices)

        let hardRaw = GrowthBarkLayout(kept, floor: floor, junction: junction, tile: tile, blend: 0).apply(shaded.vertices, shaded.indices, threads: 8)
        let hard = Mesh(vertices: hardRaw.vertices, indices: hardRaw.indices)

        // Filter out sharp coarse-mesh dihedral creases (> ~18°) so the metric tracks UV turns.
        let smooth: Float = 0.95
        let collar: (V3, V3) -> Bool = { p, _ in p.y >= -0.10 && p.y <= 0.04 }
        let wall: (V3, V3) -> Bool = { p, n in p.y >= -0.10 && p.y <= 0.065 && hypotf(p.x, p.z) <= 0.18 && abs(n.y) < 0.7 }
        let hardCollar = Self.chevron(hard, minDot: smooth, include: collar)
        let easedCollar = Self.chevron(eased, minDot: smooth, include: collar)
        let hardWall = Self.chevron(hard, minDot: smooth, include: wall)
        let easedWall = Self.chevron(eased, minDot: smooth, include: wall)
        print("coral base chevron: collar \(hardCollar.max)° -> \(easedCollar.max)° (\(easedCollar.over15)/\(easedCollar.edges) >15°), wall \(hardWall.max)° -> \(easedWall.max)° (\(easedWall.over15)/\(easedWall.edges) >15°)")
        XCTAssertGreaterThan(easedCollar.edges, 100)
        XCTAssertGreaterThan(easedWall.edges, 100)
        XCTAssertGreaterThan(hardCollar.max, 30, "hard join should show a sharp directional turn at the base")
        XCTAssertLessThan(easedCollar.max, 15, "base collar turns \(easedCollar.max)° (\(easedCollar.over15) edges >15°)")
        XCTAssertLessThan(easedWall.max, 15, "base wall turns \(easedWall.max)° (\(easedWall.over15) edges >15°)")

        // Base and inner plateau density strain stay low and near the hard-join / rest baseline
        // (no polar pinch on the plateau and no crotch smear from reparented forks).
        let baseRegion: (V3, V3) -> Bool = { p, _ in p.y <= 0.18 && hypotf(p.x, p.z) <= 0.24 }
        let baseStrain = Self.densityStrain(eased, tile: tile, include: baseRegion)
        let hardBaseStrain = Self.densityStrain(hard, tile: tile, include: baseRegion)
        let plateauStrain = Self.densityStrain(eased, tile: tile) { p, _ in p.y >= 0.10 && p.y <= 0.16 && hypotf(p.x, p.z) <= 0.10 }
        let restStrain = Self.densityStrain(eased, tile: tile) { p, _ in p.y > 0.22 }
        print("coral strain: base vis=\(baseStrain.visible) (hard \(hardBaseStrain.visible)) uv=\(baseStrain.single) p99/m=\(baseStrain.p99Ratio), plat10 vis=\(plateauStrain.visible) max/m=\(plateauStrain.maxRatio), rest vis=\(restStrain.visible) uv=\(restStrain.single) p99/m=\(restStrain.p99Ratio)")
        XCTAssertLessThan(baseStrain.visible, 0.08, "base visible strain \(baseStrain.visible) is elevated")
        XCTAssertLessThanOrEqual(baseStrain.visible, hardBaseStrain.visible + 0.05, "base visible strain \(baseStrain.visible) jumped far above hard join \(hardBaseStrain.visible)")
        XCTAssertLessThanOrEqual(baseStrain.p99Ratio, restStrain.p99Ratio + 0.5, "base p99 density ratio \(baseStrain.p99Ratio) exceeds rest \(restStrain.p99Ratio)")
        XCTAssertLessThanOrEqual(plateauStrain.visible, restStrain.visible, "plateau visible strain \(plateauStrain.visible) exceeds rest \(restStrain.visible)")
        XCTAssertLessThan(plateauStrain.visible, 0.02, "inner plateau has strained share \(plateauStrain.visible)")
        XCTAssertLessThan(plateauStrain.maxRatio, 10, "plateau density spikes to \(plateauStrain.maxRatio)x median")

        let mirrored = Self.mirrored(eased)
        XCTAssertEqual(mirrored.first, 0, "multi-stem coral has \(mirrored.first) mirrored carried triangles")
        let slip = Self.slips(eased, mixed: true)
        XCTAssertEqual(slip.length, 0, "multi-stem coral has \(slip.length) m of slip (worst \(slip.worst))")

        // Single-trunk growths never insert a virtual base trunk or cap.
        let singleRecipe = try JSONDecoder().decode(GrowthRecipe.self, from: Data("{\(Self.tree),\"bark\":{\"tile\":[0.4,0.8]}}".utf8))
        let singleKept = try singleRecipe.skeleton()
        let singleLayout = GrowthBarkLayout(singleKept, floor: 0.005, junction: 0.6, tile: V2(0.4, 0.8), blend: 2.5)
        XCTAssertFalse(singleLayout.multiRoot)
        XCTAssertEqual(singleLayout.cap, -1)
        XCTAssertEqual(singleLayout.branches.count, singleKept.count)
    }
}
