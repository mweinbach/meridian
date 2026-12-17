import XCTest
@_spi(MeridianShaders) @testable import Meridian

/// Forked bark baked into one set of coordinates and maps, as one-set readers
/// see it: no slip at the forks, and what they read matches the live mix.
final class ForkBakeTests: XCTestCase {
    private static let side = 64
    private static let tree = #"{"seed":3,"triangleBudget":12000,"trunk":{"length":2,"radius":0.15,"randomness":0.1},"levels":[{"count":2,"start":0.4,"length":0.5,"angle":0.9,"radius":0.7,"randomness":0.05}],"bark":{"material":"Striped","tile":[0.4,0.8]}}"#

    private static func map(_ pixel: (Float, Float) -> V4) throws -> Texture2D {
        try Texture2D(width: side, height: side, pixels: (0..<(side * side)).map { i in
            pixel((Float(i % side) + 0.5) / Float(side), (Float(i / side) + 0.5) / Float(side))
        })
    }

    private static func stripes(_ u: Float, _ v: Float) -> (Float, Float, Float) {
        (0.5 + 0.36 * cosf(2 * .pi * u), 0.5 + 0.36 * cosf(2 * .pi * (u + 1.0 / 3)),
         0.5 + 0.36 * sinf(2 * .pi * v))
    }

    private static func sets() throws -> (albedo: Texture2D, normal: Texture2D, orm: Texture2D, emission: Texture2D) {
        let albedo = try map { u, v in let w = stripes(u, v); return V4(w.0, w.1, w.2, 1) }
        let normal = try map { u, v in
            let n = normalized(V3(0.6 * sinf(2 * .pi * u), 0.35 * cosf(2 * .pi * v), 1)) * 0.5 + V3(repeating: 0.5)
            return V4(n, 1)
        }
        let orm = try map { u, v in let w = stripes(v, u); return V4(1, 0.4 + 0.6 * w.0, w.1 * 0.5, 1) }
        let emission = try map { u, v in let w = stripes(u + 0.3, v + 0.1); return V4(w.0, w.1 * 0.8, w.2, 1) }
        return (albedo, normal, orm, emission)
    }

    private struct Fixture {
        let game: Game
        let live: Draw
    }

    /// A small grown tree with a striped bark set, mounted at the origin.
    private static func buildTree(seed: Int = 3) throws -> Fixture {
        let json = seed == 3 ? tree : tree.replacingOccurrences(of: "\"seed\":3", with: "\"seed\":\(seed)")
        let recipe = try JSONDecoder().decode(GrowthRecipe.self, from: Data(json.utf8))
        let maps = try sets()
        let built = try recipe.build(texture: { key in
            switch key {
            case "Striped/color": maps.albedo
            case "Striped/normal": maps.normal
            case "Striped/orm": maps.orm
            default: nil
            }
        }, threads: 4)
        var bark = built.parts[0]
        bark.material.emissionMap = maps.emission
        bark.material.emission = V3(repeating: 1)
        XCTAssertTrue(bark.material.forked)
        XCTAssertTrue(bark.mesh.vertices.contains { $0.liquid != .zero })
        let game = Game(terrain: false)
        game.register(model: Model(parts: [.init(mesh: bark.mesh, material: bark.material)]), as: "tree")
        try game.upsert(Entity(id: "tree", mesh: "tree", position: .zero))
        let entity = try XCTUnwrap(game.presentedEntity("tree"))
        let live = try XCTUnwrap(game.draws(for: entity, eye: .zero).first)
        XCTAssertTrue(live.material.forked)
        return Fixture(game: game, live: live)
    }

    nonisolated(unsafe) private static let shared = Result { try buildTree() }

    private func tree() throws -> Fixture { try Self.shared.get() }

    private struct Gap {
        var colour = (worst: Float(0), mean: Float(0)), orm = (worst: Float(0), mean: Float(0))
        var emission = (worst: Float(0), mean: Float(0))
        /// Cosine of the widest angle between normals, and its mean, at triangle centres.
        var normal = (worst: Float(1), mean: Float(0))
        var count = 0
    }

    /// What a re-imported one-set draw reads at the corners and centre of
    /// every triangle near a fork, against the live two-set mix there.
    private func compare(_ file: Draw, with live: Draw, _ label: String) throws -> Gap {
        let liveAlbedo = try XCTUnwrap(live.material.albedo), liveNormal = try XCTUnwrap(live.material.normalMap)
        let liveORM = try XCTUnwrap(live.material.orm), liveEmission = try XCTUnwrap(live.material.emissionMap)
        let fileAlbedo = try XCTUnwrap(file.material.albedo), fileNormal = try XCTUnwrap(file.material.normalMap)
        let fileORM = try XCTUnwrap(file.material.orm), fileEmission = try XCTUnwrap(file.material.emissionMap)
        XCTAssertFalse(file.material.forked, "\(label): baked draw is still marked forked")
        XCTAssertTrue(file.mesh.vertices.allSatisfy { $0.liquid == .zero }, "\(label): baked mesh keeps fork data")
        let liveVertices = live.mesh.vertices, liveIndices = live.mesh.indices
        let fileVertices = file.mesh.vertices, fileIndices = file.mesh.indices
        XCTAssertEqual(fileIndices.count, liveIndices.count, "\(label): same triangles")
        var gap = Gap()
        var normalCount = 0
        func add(_ x: Float, to entry: inout (worst: Float, mean: Float)) {
            entry.worst = max(entry.worst, x)
            entry.mean += x
        }
        let weights = [V3(1, 0, 0), V3(0, 1, 0), V3(0, 0, 1), V3(repeating: 1.0 / 3)]
        for t in stride(from: 0, to: liveIndices.count, by: 3) {
            let la = liveVertices[Int(liveIndices[t])], lb = liveVertices[Int(liveIndices[t + 1])]
            let lc = liveVertices[Int(liveIndices[t + 2])]
            guard la.liquid != .zero || lb.liquid != .zero || lc.liquid != .zero else { continue }
            let fa = fileVertices[Int(fileIndices[t])], fb = fileVertices[Int(fileIndices[t + 1])]
            let fc = fileVertices[Int(fileIndices[t + 2])]
            let pa = file.transform(fa.position), pb = file.transform(fb.position), pc = file.transform(fc.position)
            let livePa = live.transform(la.position), livePb = live.transform(lb.position), livePc = live.transform(lc.position)
            XCTAssertLessThan(length(pa - livePa), 1e-4, "\(label): triangle \(t / 3) corner moved")
            XCTAssertLessThan(length(pb - livePb), 1e-4, "\(label): triangle \(t / 3) corner moved")
            XCTAssertLessThan(length(pc - livePc), 1e-4, "\(label): triangle \(t / 3) corner moved")
            let s = fb.uv - fa.uv, u = fc.uv - fa.uv
            let det = s.x * u.y - s.y * u.x
            guard det != 0 else { continue }
            let ab = pb - pa, ac = pc - pa
            let along = (ab * u.y - ac * s.y) / det, down = (ac * s.x - ab * u.x) / det
            for w in weights {
                guard let fork = ForkTaps(live, triangle: t, at: w, dx: .zero, dy: .zero) else { continue }
                let uv = fa.uv * w.x + fb.uv * w.y + fc.uv * w.z
                let isCentre = w == V3(repeating: 1.0 / 3)
                let n = normalized(live.transformNormal(la.normal * w.x + lb.normal * w.y + lc.normal * w.z))
                let colour = fileAlbedo.sample(uv, lod: 0) - fork.sample(liveAlbedo)
                add(max(abs(colour.x), abs(colour.y), abs(colour.z)), to: &gap.colour)
                let surface = fileORM.sample(uv, lod: 0) - fork.sample(liveORM)
                add(max(abs(surface.x), abs(surface.y), abs(surface.z)), to: &gap.orm)
                let glow = fileEmission.sample(uv, lod: 0) - fork.sample(liveEmission)
                add(max(abs(glow.x), abs(glow.y), abs(glow.z)), to: &gap.emission)
                let texel = fileNormal.sample(uv, lod: 0)
                let m = V3(texel.x, texel.y, texel.z) * 2 - V3(repeating: 1)
                let tangent = normalized(along - n * dot(n, along)), bitangent = cross(n, tangent)
                let hand: Float = dot(bitangent, down) < 0 ? -1 : 1
                let turned = normalized(tangent * m.x + bitangent * (m.y * hand) + n * m.z)
                let cosine = dot(turned, fork.mapped(liveNormal, around: n).normal)
                if isCentre {
                    gap.normal.worst = min(gap.normal.worst, cosine)
                    gap.normal.mean += cosine
                    normalCount += 1
                }
                gap.count += 1
            }
        }
        let count = Float(max(1, gap.count)), centres = Float(max(1, normalCount))
        gap.colour.mean /= count
        gap.orm.mean /= count
        gap.emission.mean /= count
        gap.normal.mean /= centres
        print("fork bake \(label): \(gap.count) samples, maps \(file.material.albedo?.levels[0].width ?? 0), colour worst \(gap.colour.worst) mean \(gap.colour.mean), ORM worst \(gap.orm.worst) mean \(gap.orm.mean), emission worst \(gap.emission.worst) mean \(gap.emission.mean), normal worst \(gap.normal.worst) mean \(gap.normal.mean)")
        return gap
    }

    private func assertCarriesTheFork(_ file: Draw, of live: Draw, _ label: String,
                                      file path: StaticString = #filePath, line: UInt = #line) throws {
        let gap = try compare(file, with: live, label)
        XCTAssertGreaterThan(gap.count, 0, "\(label): no fork triangles sampled", file: path, line: line)
        // Eight-bit maps, read between texels.
        XCTAssertLessThan(gap.colour.worst, 0.015, "\(label) colour", file: path, line: line)
        XCTAssertLessThan(gap.colour.mean, 0.004, "\(label) colour", file: path, line: line)
        XCTAssertLessThan(gap.orm.worst, 0.015, "\(label) ORM", file: path, line: line)
        XCTAssertLessThan(gap.orm.mean, 0.004, "\(label) ORM", file: path, line: line)
        XCTAssertLessThan(gap.emission.worst, 0.015, "\(label) emission", file: path, line: line)
        XCTAssertLessThan(gap.emission.mean, 0.004, "\(label) emission", file: path, line: line)
        // Eight-bit maps, read between texels. Sliver margins are clamped and
        // straddling forked texels are tuned by the filtering-aware bake pass
        // without adding charts or seams, keeping centres well above 0.9995.
        XCTAssertGreaterThan(gap.normal.worst, 0.9995, "\(label) normal", file: path, line: line)
        XCTAssertGreaterThan(gap.normal.mean, 0.9999, "\(label) normal", file: path, line: line)
    }

    func testForkedBarkIsBakedForGLTFAndUSD() throws {
        let fixture = try tree()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-fork-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let model = try Model(data: fixture.game.exportGLB(entity: "tree"), baseURL: folder)
        let glbPart = try XCTUnwrap(model.parts.first)
        let glbDraw = Draw(mesh: glbPart.mesh, material: glbPart.material, offset: .zero)
        try assertCarriesTheFork(glbDraw, of: fixture.live, "glTF")

        // Asked not to bake, the textured file keeps _FORK and Meridian reads
        // the second set back.
        let raw = try XCTUnwrap(Model(data: fixture.game.exportGLB(entity: "tree", bakeBlend: false), baseURL: folder).parts.first)
        XCTAssertTrue(raw.material.forked)
        XCTAssertEqual(raw.mesh.vertices.map(\.liquid), fixture.live.mesh.vertices.map(\.liquid))

        let package = try fixture.game.exportUSD()
        let url = folder.appendingPathComponent("export/tree.usda"), project = folder.appendingPathComponent("project")
        for directory in [url.deletingLastPathComponent(), project] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try package.write(to: url)
        let fresh = Game(seed: 5, terrain: false)
        let report = try fresh.importUSD(from: url, assetRoot: project, options: USDImportOptions(name: "Tree"))
        XCTAssertTrue(report.warnings.isEmpty, "\(report.warnings)")
        let back = try XCTUnwrap(fresh.presentedEntity("tree"))
        let usdDraw = try XCTUnwrap(fresh.draws(for: back, eye: .zero).first)
        try assertCarriesTheFork(usdDraw, of: fixture.live, "USD")
    }

    /// A seed whose narrow crotch triangle straddles a sharp carried-tangent
    /// jump stays above 0.9995 after 8-bit GLB export without cutting extra
    /// charts or seams or shifting texel density.
    func testNarrowForkedTriangleStaysAlignedWithoutExtraSeams() throws {
        let fixture = try Self.buildTree(seed: 30)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-fork-s30-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let part = try XCTUnwrap(Model(data: fixture.game.exportGLB(entity: "tree"), baseURL: folder).parts.first)
        let baked = Draw(mesh: part.mesh, material: part.material, offset: .zero)
        let gap = try compare(baked, with: fixture.live, "glTF seed 30")
        XCTAssertGreaterThan(gap.normal.worst, 0.9995)
        XCTAssertGreaterThan(gap.normal.mean, 0.9999)

        let size = try XCTUnwrap(baked.material.normalMap?.levels[0].width)
        let bakedMetrics = try baked.mesh.unwrapMetrics(resolution: size)
        let plain = try fixture.live.mesh.uvUnwrapped(MeshUnwrapOptions(angle: 40, maximumStretch: 1.6, resolution: size, margin: 4, projected: true))
        XCTAssertEqual(bakedMetrics.charts, plain.metrics.charts)
        XCTAssertEqual(bakedMetrics.seamEdges, plain.metrics.seamEdges)
        XCTAssertEqual(bakedMetrics.texelsPerMeter, plain.metrics.texelsPerMeter, accuracy: 1e-3)
    }

    /// The old single set slips across edges where the two sets ease into
    /// one; the baked map reads the same colour from both sides of those
    /// edges, and from both sides of every edge near a fork.
    func testBakedLayoutHasNoSlipAcrossForkEdges() throws {
        let fixture = try tree()
        let baked = try XCTUnwrap(BoxBlendBake.baked(fixture.live)).draw
        let old = fixture.live.mesh, layout = baked.mesh
        let oldMap = try XCTUnwrap(fixture.live.material.albedo), bakedMap = try XCTUnwrap(baked.material.albedo)
        XCTAssertEqual(layout.indices.count, old.indices.count)
        struct Edge: Hashable { var a, b: SIMD3<UInt32> }
        func key(_ p: V3) -> SIMD3<UInt32> { SIMD3(p.x.bitPattern, p.y.bitPattern, p.z.bitPattern) }
        func before(_ a: SIMD3<UInt32>, _ b: SIMD3<UInt32>) -> Bool { a.x != b.x ? a.x < b.x : a.y != b.y ? a.y < b.y : a.z < b.z }
        /// The triangle and the two corners of an edge, from one side.
        struct Side { let triangle: Int; let first, second: Int }
        var seen: [Edge: Side] = [:]
        func forked(_ triangle: Int) -> Bool {
            let i = triangle * 3
            return (0..<3).contains { old.vertices[Int(old.indices[i + $0])].liquid != .zero }
        }
        func sample(_ mesh: Mesh, _ map: Texture2D, _ triangle: Int, _ first: Int, _ second: Int, _ t: Float) -> V4 {
            let i = triangle * 3
            let a = mesh.vertices[Int(mesh.indices[i + first])], b = mesh.vertices[Int(mesh.indices[i + second])]
            return map.sample(a.uv * (1 - t) + b.uv * t, lod: 0)
        }
        func difference(_ a: V4, _ b: V4) -> Float { max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z)) }
        var worst: Float = 0, oldWorst: Float = 0, edges = 0
        for triangle in 0..<(old.indices.count / 3) {
            for corner in 0..<3 {
                let i = triangle * 3
                let first = corner, second = (corner + 1) % 3
                let va = old.vertices[Int(old.indices[i + first])], vb = old.vertices[Int(old.indices[i + second])]
                let a = key(va.position), b = key(vb.position)
                let edge = before(b, a) ? Edge(a: b, b: a) : Edge(a: a, b: b)
                let side = before(b, a) ? Side(triangle: triangle, first: second, second: first)
                    : Side(triangle: triangle, first: first, second: second)
                guard let other = seen[edge] else {
                    seen[edge] = side
                    continue
                }
                guard forked(triangle) || forked(other.triangle) else { continue }
                edges += 1
                for t: Float in [0.25, 0.5, 0.75] {
                    let mine = sample(layout, bakedMap, side.triangle, side.first, side.second, t)
                    let theirs = sample(layout, bakedMap, other.triangle, other.first, other.second, t)
                    worst = max(worst, difference(mine, theirs))
                    let wasMine = sample(old, oldMap, side.triangle, side.first, side.second, t)
                    let wasTheirs = sample(old, oldMap, other.triangle, other.first, other.second, t)
                    oldWorst = max(oldWorst, difference(wasMine, wasTheirs))
                }
            }
        }
        print("fork bake slip: \(edges) fork edges, worst baked \(worst), before \(oldWorst)")
        XCTAssertGreaterThan(edges, 0, "the tree has no fork edges")
        XCTAssertGreaterThan(oldWorst, 0.05, "the old single-set layout shows no slip")
        XCTAssertLessThan(worst, 0.015, "the baked layout still slips across fork edges")
    }

    /// A draw with neither a blended projection nor fork data is left as is.
    func testDrawsWithoutBlendOrForkAreReturnedUnchanged() throws {
        let plain = Draw(mesh: .cube(), material: Material(color: V3(repeating: 0.5)), offset: .zero)
        XCTAssertNil(BoxBlendBake.baked(plain))
        let only = plain.coordinatesOnly
        XCTAssertTrue(only.mesh === plain.mesh)
        XCTAssertEqual(only.material.color, plain.material.color)

        // A forked flag alone, with no vertex carrying a second set, is not
        // fork data to bake.
        var marked = Material(color: V3(repeating: 0.5))
        marked.forked = true
        let noData = Draw(mesh: .cube(), material: marked, offset: .zero)
        XCTAssertNil(BoxBlendBake.baked(noData))
    }
}
