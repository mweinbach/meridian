import Foundation
import XCTest
@testable import Meridian
#if canImport(Dispatch)
import Dispatch
#endif

final class CellFractureTests: XCTestCase {
    private func makeLBracket() throws -> PolyMesh {
        // Non-convex L-shaped prism (1x1 outer footprint, 0.5x0.5 notch removed, height 0.6).
        let profile: [V2] = [
            V2(-0.5, -0.5),
            V2(0.5, -0.5),
            V2(0.5, 0.0),
            V2(0.0, 0.0),
            V2(0.0, 0.5),
            V2(-0.5, 0.5)
        ]
        let recipe = ShapeRecipe(kind: "extrude", height: 0.6, profile: profile)
        let mesh = try recipe.build()
        return try PolyMesh(mesh, recoverQuads: false)
    }

    private func makeUBracket() throws -> PolyMesh {
        // Deep U-shape so a single Voronoi cell spanning the top easily splits into 2 disjoint arms.
        let profile: [V2] = [
            V2(-1.0, -0.5),
            V2(1.0, -0.5),
            V2(1.0, 0.5),
            V2(0.5, 0.5),
            V2(0.5, 0.0),
            V2(-0.5, 0.0),
            V2(-0.5, 0.5),
            V2(-1.0, 0.5)
        ]
        let recipe = ShapeRecipe(kind: "extrude", height: 0.5, profile: profile)
        return try PolyMesh(try recipe.build(), recoverQuads: false)
    }

    private func assertValidResult(_ result: CellFractureResult, label: String, volumeTolerance: Double = 0.005,
                                   file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThan(result.sourceVolume, 0, "\(label): sourceVolume", file: file, line: line)
        XCTAssertFalse(result.shards.isEmpty, "\(label): shards empty", file: file, line: line)
        let relErr = abs(result.fragmentVolume - result.sourceVolume) / result.sourceVolume
        XCTAssertLessThan(relErr, volumeTolerance,
                          "\(label): volume mismatch \(result.fragmentVolume) vs \(result.sourceVolume) (rel \(relErr))",
                          file: file, line: line)
        for (i, shard) in result.shards.enumerated() {
            XCTAssertEqual(shard.index, i, file: file, line: line)
            XCTAssertTrue(shard.mesh.isClosed, "\(label) shard \(i) must be closed", file: file, line: line)
            XCTAssertFalse(shard.mesh.twins.contains(-1), "\(label) shard \(i) has open edge", file: file, line: line)
            XCTAssertGreaterThan(shard.volume, 0, "\(label) shard \(i) volume", file: file, line: line)
            XCTAssertTrue(shard.volume.isFinite, file: file, line: line)
            XCTAssertTrue(shard.originOffset.x.isFinite && shard.originOffset.y.isFinite && shard.originOffset.z.isFinite,
                          file: file, line: line)
            XCTAssertGreaterThanOrEqual(shard.hullVertices.count, 4, "\(label) shard \(i) hull vertices", file: file, line: line)
            XCTAssertGreaterThanOrEqual(shard.hullFaceCount, 4, "\(label) shard \(i) hull faces", file: file, line: line)
            for p in shard.mesh.positions {
                XCTAssertTrue(p.x.isFinite && p.y.isFinite && p.z.isFinite, "\(label) shard \(i) NaN position", file: file, line: line)
            }
            for uv in shard.mesh.uvs {
                XCTAssertTrue(uv.x.isFinite && uv.y.isFinite, "\(label) shard \(i) NaN UV", file: file, line: line)
            }
            if shard.interiorFaceCount > 0 {
                XCTAssertTrue(shard.mesh.groups.contains { $0.name == shard.interiorPart && $0.element == .face },
                              "\(label) shard \(i) missing interior face group", file: file, line: line)
            }
        }
        for bond in result.bonds {
            XCTAssertLessThan(bond.a, bond.b, file: file, line: line)
            XCTAssertGreaterThan(bond.area, 0, file: file, line: line)
            XCTAssertEqual(bond.normal.norm, 1.0, accuracy: 1e-4, file: file, line: line)
            XCTAssertTrue(bond.center.x.isFinite && bond.center.y.isFinite && bond.center.z.isFinite, file: file, line: line)
        }
    }

    func testClosedConvexMeshesFractureWatertight() throws {
        let cube = try PolyMesh(Mesh.cube(), recoverQuads: false)
        let cubeRes = try cube.cellFracture(CellFractureOptions(count: 16, seed: 7))
        assertValidResult(cubeRes, label: "cube")
        XCTAssertEqual(cubeRes.shards.count, 16)
        XCTAssertEqual(cubeRes.sourceVolume, 1.0, accuracy: 1e-5)
        XCTAssertGreaterThan(cubeRes.bonds.count, 15)

        let sphere = try PolyMesh(Mesh.sphere(segments: 18), recoverQuads: false)
        let sphereRes = try sphere.cellFracture(CellFractureOptions(count: 16, seed: 11))
        assertValidResult(sphereRes, label: "sphere")
        XCTAssertEqual(sphereRes.shards.count, 16)

        let cylMesh = try ShapeRecipe(kind: "cylinder", radius: 0.5, height: 1.5, segments: 20).build()
        let cyl = try PolyMesh(cylMesh, recoverQuads: false)
        let cylRes = try cyl.cellFracture(CellFractureOptions(count: 12, seed: 3))
        assertValidResult(cylRes, label: "cylinder")
        XCTAssertEqual(cylRes.shards.count, 12)
    }

    func testNonConvexMeshesFractureWatertight() throws {
        let lBracket = try makeLBracket()
        let lRes = try lBracket.cellFracture(CellFractureOptions(count: 16, seed: 5))
        assertValidResult(lRes, label: "L-bracket")
        XCTAssertEqual(lRes.sourceVolume, 0.75 * 0.6, accuracy: 1e-4)
        XCTAssertGreaterThan(lRes.bonds.count, 10)

        let torusMesh = try ShapeRecipe(kind: "torus", radius: 0.8, thickness: 0.25, segments: 16).build()
        let torus = try PolyMesh(torusMesh, recoverQuads: false)
        let torusRes = try torus.cellFracture(CellFractureOptions(count: 12, seed: 19))
        assertValidResult(torusRes, label: "torus")
        XCTAssertGreaterThan(torusRes.bonds.count, 8)
    }

    func testNonConvexDisconnectedComponentsSplitIntoSeparateShards() throws {
        let uBracket = try makeUBracket()
        // Site 0 at (0, 0, -0.35) is on the base bar; site 1 at (0, 0, 0.45) is between the two top tips.
        // The bisector at z = 0.05 slices across both arms, producing two disconnected tips for site 1!
        let opts = CellFractureOptions(sites: [D3(0, 0, -0.35), D3(0, 0, 0.45)])
        let res = try uBracket.cellFracture(opts)
        assertValidResult(res, label: "U-bracket split")
        XCTAssertEqual(res.shards.count, 3, "U-bracket should split into 1 base + 2 separate arm tips")
        XCTAssertEqual(res.bonds.count, 2, "Base should bond to each arm tip independently")
    }

    func testDistributionsRelaxationMarginAndInteriorUVs() throws {
        let cube = try PolyMesh(Mesh.cube(), recoverQuads: false)

        let clustered = try cube.cellFracture(CellFractureOptions(
            count: 20, seed: 42, distribution: .clustered,
            impact: D3(0.3, 0.2, 0.1), clusterRadius: 0.25, clusterRatio: 0.75
        ))
        assertValidResult(clustered, label: "clustered")
        // Average distance of shards to impact should be noticeably smaller than to the opposite corner.
        let nearDist = clustered.shards.map { ($0.originOffset - D3(0.3, 0.2, 0.1)).norm }.reduce(0, +) / Double(clustered.shards.count)
        let farDist = clustered.shards.map { ($0.originOffset - D3(-0.4, -0.4, -0.4)).norm }.reduce(0, +) / Double(clustered.shards.count)
        XCTAssertLessThan(nearDist, farDist)

        let paneMesh = try ShapeRecipe(kind: "box", radius: 1.0, height: 0.08).build()
        let pane = try PolyMesh(paneMesh, recoverQuads: false)
        let radial = try pane.cellFracture(CellFractureOptions(
            count: 18, seed: 9, distribution: .radial, impact: D3(0.1, 0, -0.1), axis: D3(0, 1, 0)
        ))
        assertValidResult(radial, label: "radial")

        let explicit = try cube.cellFracture(CellFractureOptions(
            sites: [D3(-0.25, 0, 0), D3(0.25, 0, 0)],
            interiorPart: "cut_face", uvScale: 2.0
        ))
        assertValidResult(explicit, label: "explicit")
        XCTAssertEqual(explicit.shards.count, 2)
        XCTAssertEqual(explicit.shards[0].volume, 0.5, accuracy: 1e-4)
        XCTAssertEqual(explicit.shards[1].volume, 0.5, accuracy: 1e-4)
        XCTAssertEqual(explicit.bonds.count, 1)
        XCTAssertEqual(explicit.bonds[0].area, 1.0, accuracy: 1e-4)
        XCTAssertEqual(explicit.shards[0].interiorPart, "cut_face")
        // Interior planar UVs should span roughly 2.0 (uvScale 2 on a 1x1 face), non-degenerate.
        let shard0 = explicit.shards[0]
        var minU = Float.infinity, maxU = -Float.infinity, minV = Float.infinity, maxV = -Float.infinity
        for f in 0..<shard0.mesh.faceCount where shard0.mesh.parts[f] == shard0.interiorPartIndex {
            for h in shard0.mesh.face(f) {
                let uv = shard0.mesh.uvs[h]
                minU = min(minU, uv.x); maxU = max(maxU, uv.x)
                minV = min(minV, uv.y); maxV = max(maxV, uv.y)
            }
        }
        XCTAssertEqual(maxU - minU, 2.0, accuracy: 1e-3)
        XCTAssertEqual(maxV - minV, 2.0, accuracy: 1e-3)

        // Lloyd relaxation should decrease volume variance compared to unrelaxed.
        let raw = try cube.cellFracture(CellFractureOptions(count: 24, seed: 13, relaxIterations: 0))
        let relaxed = try cube.cellFracture(CellFractureOptions(count: 24, seed: 13, relaxIterations: 4))
        assertValidResult(relaxed, label: "relaxed")
        func variance(_ xs: [Double]) -> Double {
            let m = xs.reduce(0, +) / Double(xs.count)
            return xs.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(xs.count)
        }
        XCTAssertLessThan(variance(relaxed.shards.map(\.volume)), variance(raw.shards.map(\.volume)))

        // Margin should slightly shrink volume while preserving bond count and closedness.
        let gapped = try cube.cellFracture(CellFractureOptions(count: 8, seed: 4, margin: 0.01))
        XCTAssertLessThan(gapped.fragmentVolume, gapped.sourceVolume)
        XCTAssertGreaterThan(gapped.fragmentVolume, gapped.sourceVolume * 0.9)
        XCTAssertEqual(gapped.shards.count, 8)
        XCTAssertTrue(gapped.shards.allSatisfy { $0.mesh.isClosed })
        XCTAssertGreaterThan(gapped.bonds.count, 0)
    }

    func testScaleInvariance() throws {
        let baseCube = Mesh.cube()
        let opts = CellFractureOptions(count: 14, seed: 23, relaxIterations: 1, margin: 0.002)
        let r1 = try PolyMesh(baseCube, recoverQuads: false).cellFracture(opts)
        let small = try PolyMesh(baseCube.applyingTransform(scale: V3(repeating: 0.01), pitch: 0, roll: 0), recoverQuads: false).cellFracture(opts)
        let large = try PolyMesh(baseCube.applyingTransform(scale: V3(repeating: 100), pitch: 0, roll: 0), recoverQuads: false).cellFracture(opts)

        XCTAssertEqual(small.shards.count, r1.shards.count)
        XCTAssertEqual(large.shards.count, r1.shards.count)
        XCTAssertEqual(small.bonds.count, r1.bonds.count)
        XCTAssertEqual(large.bonds.count, r1.bonds.count)
        for i in 0..<r1.shards.count {
            XCTAssertEqual(small.shards[i].volume / 1e-6, r1.shards[i].volume, accuracy: r1.shards[i].volume * 1e-4)
            XCTAssertEqual(large.shards[i].volume / 1e6, r1.shards[i].volume, accuracy: r1.shards[i].volume * 1e-4)
            XCTAssertEqual(small.shards[i].mesh.faceCount, r1.shards[i].mesh.faceCount)
            XCTAssertEqual(large.shards[i].mesh.faceCount, r1.shards[i].mesh.faceCount)
        }
        for i in 0..<r1.bonds.count {
            XCTAssertEqual(small.bonds[i].a, r1.bonds[i].a)
            XCTAssertEqual(small.bonds[i].b, r1.bonds[i].b)
            XCTAssertEqual(large.bonds[i].a, r1.bonds[i].a)
            XCTAssertEqual(large.bonds[i].b, r1.bonds[i].b)
        }
    }

    func testDeterminismAcrossRunsAndThreads() throws {
        let lBracket = try makeLBracket()
        let opts = CellFractureOptions(count: 16, seed: 99, relaxIterations: 2, interiorMaterial: "gold")
        struct Digest: Encodable {
            let meshes: [PolyMesh]
            let offsets: [D3]
            let volumes: [Double]
            let bonds: [CellFractureBond]
        }

        @Sendable func encodeResult(_ r: CellFractureResult) throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(Digest(
                meshes: r.shards.map(\.mesh),
                offsets: r.shards.map(\.originOffset),
                volumes: r.shards.map(\.volume),
                bonds: r.bonds
            ))
        }

        let reference = try encodeResult(try lBracket.cellFracture(opts))
        let second = try encodeResult(try lBracket.cellFracture(opts))
        XCTAssertEqual(reference, second)

        #if canImport(Dispatch)
        let runs = 6
        let outputs = UnsafeMutablePointer<Data?>.allocate(capacity: runs)
        outputs.initialize(repeating: nil, count: runs)
        defer { outputs.deinitialize(count: runs); outputs.deallocate() }
        nonisolated(unsafe) let ptr = outputs
        DispatchQueue.concurrentPerform(iterations: runs) { idx in
            ptr[idx] = try? encodeResult(try lBracket.cellFracture(opts))
        }
        for idx in 0..<runs {
            XCTAssertEqual(outputs[idx], reference, "Thread run \(idx) diverged")
        }
        #endif
    }

    func testRefusalsAndRollbackOnFailure() throws {
        let plane = try PolyMesh(try ShapeRecipe(kind: "plane", radius: 1, height: 1, segments: 3).build(), recoverQuads: false)
        XCTAssertThrowsError(try plane.cellFracture(CellFractureOptions(count: 4)))

        let empty = try PolyMesh(positions: [], faces: [])
        XCTAssertThrowsError(try empty.cellFracture(CellFractureOptions(count: 4)))

        let cube = try PolyMesh(Mesh.cube(), recoverQuads: false)
        XCTAssertThrowsError(try cube.cellFracture(CellFractureOptions(count: 1)))
        XCTAssertThrowsError(try cube.cellFracture(CellFractureOptions(count: 257)))
        XCTAssertThrowsError(try cube.cellFracture(CellFractureOptions(count: 4, margin: -0.001)))
        XCTAssertThrowsError(try cube.cellFracture(CellFractureOptions(count: 4, margin: 0.06)))
        XCTAssertThrowsError(try cube.cellFracture(CellFractureOptions(sites: [D3.zero, D3.zero])))
        XCTAssertThrowsError(try cube.cellFracture(CellFractureOptions(count: 4, relaxIterations: 6)))
        XCTAssertThrowsError(try cube.cellFracture(CellFractureOptions(count: 4, uvScale: 0)))

        // Failed fractureEntity must leave the scene untouched.
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(kind: "plane", radius: 1, height: 1, segments: 3), as: "sheet")
        try game.upsert(Entity(id: "openObj", mesh: "sheet", position: D3(0, 1, 0), solid: true))
        let before = try game.save()
        XCTAssertThrowsError(try game.fractureEntity("openObj", options: CellFractureOptions(count: 4)))
        XCTAssertThrowsError(try game.fractureEntity("missing", options: CellFractureOptions(count: 4)))
        XCTAssertEqual(try game.save(), before)
    }

    func testGluedPillarStandsUnderGravityAndBreaksOnImpact() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
        try game.upsert(Entity(id: "pillar", mesh: "cube", position: D3(0, 1.5, 0), scale: V3(0.6, 3.0, 0.6), solid: true))

        // 12 glued shards with strong bonds (2 MPa) that easily hold gravity (mass ~ 1080 kg, weight ~ 10.6 kN).
        let res = try game.fractureEntity(
            "pillar",
            options: CellFractureOptions(count: 12, seed: 3, relaxIterations: 2, interiorMaterial: "gold"),
            density: 1000,
            bondStrength: 2.0e6,
            bondTorque: 2.0e6
        )
        XCTAssertNil(game.entities["pillar"])
        XCTAssertEqual(res.shards.count, 12)
        XCTAssertGreaterThan(res.joints.count, 10)

        // Verify save/load round-trip preserves shards, joints, and per-part materials.
        let saved = try game.save()
        let reloaded = Game(terrain: false)
        try reloaded.load(saved)
        XCTAssertEqual(reloaded.bodyJoints.count, res.joints.count)
        let firstShard = try XCTUnwrap(reloaded.entities[res.shards[0]])
        XCTAssertEqual(reloaded.sculptMaterials(firstShard.mesh).count, 2)

        // Let the pillar stand for 30 ticks under gravity: no bonds should break.
        game.step(ticks: 30)
        XCTAssertEqual(game.bodyJoints.count, res.joints.count, "Strong glued pillar should stand intact under gravity")

        // Launch a heavy fast wrecking ball into the middle of the pillar.
        var ball = Entity(id: "ball", mesh: "sphere", position: D3(-3.0, 1.5, 0), scale: V3(repeating: 0.9), velocity: D3(48, 0, 0))
        ball.body = Body(kind: .dynamic, mass: 1800, restitution: 0.2, friction: 0.5, gravity: 0, shape: .sphere)
        try game.upsert(ball)
        game.step(ticks: 25)

        XCTAssertLessThan(game.bodyJoints.count, res.joints.count, "Wrecking ball should snap glue bonds on impact")
    }

    func testImpactTriggeredFractureThresholdAndDeterminism() throws {
        func runScenario(dropSpeed: Double) throws -> (intact: Bool, snapshot: Data) {
            let game = Game(terrain: false)
            game.physics.gravity = 0
            try game.upsert(Entity(id: "wall", mesh: "cube", position: D3(3, 0, 0), scale: V3(1, 4, 4), solid: true))
            var crate = Entity(id: "crate", mesh: "cube", position: D3(0, 0, 0), scale: V3(repeating: 0.8), velocity: D3(dropSpeed, 0, 0))
            crate.body = Body(kind: .dynamic, mass: 10, restitution: 0.1, friction: 0.5, gravity: 0)
            crate.cellFracture = CellFractureTrigger(
                options: CellFractureOptions(count: 8, seed: 12, distribution: .clustered),
                threshold: 50,
                density: 500
            )
            try game.upsert(crate)
            game.step(ticks: 35)
            return (game.entities["crate"] != nil, try game.save())
        }

        // Gentle tap: impulse ~ 10 * 2 = 20 N·s < 50 -> stays intact.
        let gentle = try runScenario(dropSpeed: 2.0)
        XCTAssertTrue(gentle.intact, "Gentle tap below threshold must not shatter entity")

        // Hard hit: impulse ~ 10 * 18 = 180 N·s >= 50 -> shatters deterministically.
        let hardA = try runScenario(dropSpeed: 18.0)
        let hardB = try runScenario(dropSpeed: 18.0)
        XCTAssertFalse(hardA.intact, "Hard hit above threshold must shatter entity")
        XCTAssertEqual(hardA.snapshot, hardB.snapshot, "Impact-triggered fracture must be bit-identical across runs")
    }

    func testBenchmark32ShardCubeAndLBracket() throws {
        let cube = try PolyMesh(Mesh.cube(), recoverQuads: false)
        let lBracket = try makeLBracket()
        let opts = CellFractureOptions(count: 32, seed: 7, relaxIterations: 1)

        // Warmup.
        _ = try cube.cellFracture(CellFractureOptions(count: 8, seed: 1))

        let t0 = Date()
        let cubeRes = try cube.cellFracture(opts)
        let cubeMs = Date().timeIntervalSince(t0) * 1000.0

        let t1 = Date()
        let lRes = try lBracket.cellFracture(opts)
        let lMs = Date().timeIntervalSince(t1) * 1000.0

        let cubeRounded = (cubeMs * 100).rounded() / 100
        let lRounded = (lMs * 100).rounded() / 100
        print("BENCHMARK_CELL_FRACTURE cube32=\(cubeRounded)ms (shards=\(cubeRes.shards.count), bonds=\(cubeRes.bonds.count)) lBracket32=\(lRounded)ms (shards=\(lRes.shards.count), bonds=\(lRes.bonds.count))")
        assertValidResult(cubeRes, label: "bench-cube32")
        assertValidResult(lRes, label: "bench-lBracket32")
        XCTAssertLessThan(cubeMs, 5000)
        XCTAssertLessThan(lMs, 15000)
    }
}
