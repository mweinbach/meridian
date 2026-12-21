import Foundation
import XCTest
@testable import Meridian

final class DeformableFaceContactTests: XCTestCase {
    private func makeGridMesh(width: Float, depth: Float, segments: Int) -> Mesh {
        let count = segments + 1
        var verts = [Vertex]()
        verts.reserveCapacity(count * count)
        for iz in 0..<count {
            let vz = Float(iz) / Float(segments)
            let z = (vz - 0.5) * depth
            for ix in 0..<count {
                let vx = Float(ix) / Float(segments)
                let x = (vx - 0.5) * width
                verts.append(Vertex(position: V3(x, 0, z), normal: V3(0, 1, 0), uv: V2(vx, vz)))
            }
        }
        var indices = [UInt32]()
        indices.reserveCapacity(segments * segments * 6)
        for iz in 0..<segments {
            for ix in 0..<segments {
                let a = UInt32(iz * count + ix)
                let b = a + 1
                let c = a + UInt32(count)
                let d = c + 1
                indices += [a, c, b, b, c, d]
            }
        }
        return Mesh(vertices: verts, indices: indices)
    }

    private func makeSoftCubeScene() throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0),
                               scale: V3(20, 1, 20), color: V3(0.32, 0.34, 0.36), roughness: 0.85, solid: true))
        var soft = Entity(id: "softCube", mesh: "cube", position: D3(0, 0.76, 0),
                          scale: V3(repeating: 1.5), color: V3(0.25, 0.72, 0.45), roughness: 0.5)
        soft.deformable = Deformable(kind: .soft, density: 400, stiffness: 0.35)
        try game.upsert(soft)
        // Small 0.2 m dynamic box dropped onto the center of the 8-vertex 1.5 m soft cube.
        try game.upsert(Entity(id: "smallBox", mesh: "cube", position: D3(0.15, 1.85, -0.1),
                               scale: V3(repeating: 0.2), color: V3(0.88, 0.32, 0.18), roughness: 0.4,
                               body: Body(kind: .dynamic, mass: 2.0, restitution: 0.05, friction: 0.6)))
        return game
    }

    private func makeHammockScene(useSphere: Bool) throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0),
                               scale: V3(20, 1, 20), color: V3(0.32, 0.34, 0.36), roughness: 0.85, solid: true))
        let mesh = makeGridMesh(width: 2.0, depth: 2.0, segments: 2)
        game.register(mesh: mesh, as: "hammock2x2")
        // 3x3 vertices: corners are 0, 2, 6, 8.
        var cloth = Entity(id: "hammock", mesh: "hammock2x2", position: D3(0, 1.5, 0),
                           color: V3(0.28, 0.52, 0.86), roughness: 0.75)
        cloth.deformable = Deformable(
            kind: .cloth,
            density: 1.0,
            stretchCompliance: 0.0005,
            bendCompliance: 0.2,
            damping: 1.2,
            substeps: 12,
            pins: [DeformablePin(vertices: [0, 2, 6, 8])]
        )
        try game.upsert(cloth)
        // Drop the 0.2 m object off-center so it lands squarely on an open triangle face
        // (not directly on the center vertex (0, 1.5, 0)).
        let obj = Entity(
            id: "payload",
            mesh: useSphere ? "sphere" : "cube",
            position: D3(0.32, 1.72, 0.32),
            scale: V3(repeating: 0.2),
            color: V3(0.95, 0.72, 0.16),
            roughness: 0.35,
            body: Body(kind: .dynamic, mass: 0.4, restitution: 0.0, friction: 0.7,
                       shape: useSphere ? .sphere : .box)
        )
        try game.upsert(obj)
        return game
    }

    func testSmallBoxRestsOn8VertexSoftCube() throws {
        let game = try makeSoftCubeScene()
        let report0 = try XCTUnwrap(game.deformableReport("softCube"))
        XCTAssertEqual(report0.particles, 8, "Built-in cube must have 8 deformable particles")

        game.step(ticks: 240)
        let box = try XCTUnwrap(game.entities["smallBox"])
        let report = try XCTUnwrap(game.deformableReport("softCube"))
        print(String(format: "[FaceContact softCube] boxY=%.4f velY=%.4f cubeTop=%.4f",
                     box.position.y, box.velocity.y, report.high.y))
        // Without face collision the box falls straight through to y ~ 0.1.
        XCTAssertGreaterThan(box.position.y, report.high.y - 0.05, "Small box fell through the 8-vertex soft cube")
        XCTAssertLessThan(box.position.y, report.high.y + 0.25, "Small box bounced unreasonably high")
        XCTAssertLessThan(abs(box.velocity.y), 0.25, "Small box should rest stably on top")
    }

    func testSmallBoxAndSphereRestInCoarse2x2ClothHammock() throws {
        for useSphere in [false, true] {
            let game = try makeHammockScene(useSphere: useSphere)
            let report0 = try XCTUnwrap(game.deformableReport("hammock"))
            XCTAssertEqual(report0.particles, 9, "Coarse 2x2 cloth must have 9 particles")
            game.step(ticks: 180)
            let payload = try XCTUnwrap(game.entities["payload"])
            let report = try XCTUnwrap(game.deformableReport("hammock"))
            print(String(format: "[FaceContact hammock %@] y=%.4f vy=%.4f clothLow=%.4f",
                         useSphere ? "sphere" : "box", payload.position.y, payload.velocity.y, report.low.y))
            // Floor is at y = 0; hammock starts at y = 1.5 and sags modestly.
            XCTAssertGreaterThan(payload.position.y, 0.85,
                                 "Payload (\(useSphere ? "sphere" : "box")) fell through coarse 2x2 hammock")
            XCTAssertGreaterThan(payload.position.y, report.low.y - 0.08,
                                 "Payload dropped below the hammock fabric")
        }
    }

    func testStaticPegAndCapsuleAndDeterministicReplay() throws {
        // Static thin peg poking upward into a falling coarse 2x2 cloth center.
        let pegGame = Game(terrain: false)
        try pegGame.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0),
                                  scale: V3(20, 1, 20), solid: true))
        try pegGame.upsert(Entity(id: "peg", mesh: "cube", position: D3(0.35, 0.6, 0.35),
                                  scale: V3(0.18, 1.2, 0.18), solid: true))
        pegGame.register(mesh: makeGridMesh(width: 2.0, depth: 2.0, segments: 2), as: "sheet2x2")
        var sheet = Entity(id: "sheet", mesh: "sheet2x2", position: D3(0, 1.6, 0))
        sheet.deformable = Deformable(kind: .cloth, density: 0.5, stretchCompliance: 0.001, substeps: 8)
        try pegGame.upsert(sheet)
        pegGame.step(ticks: 150)
        let r = try XCTUnwrap(pegGame.deformableReport("sheet"))
        XCTAssertGreaterThan(r.high.y, 1.0, "Falling cloth should catch on the thin static peg instead of passing through")

        // Capsule resting on 8-vertex soft cube.
        let capGame = try makeSoftCubeScene()
        capGame.remove("smallBox")
        try capGame.upsert(Entity(id: "cap", mesh: "cube", position: D3(0.1, 1.85, 0),
                                  scale: V3(0.2, 0.5, 0.2),
                                  body: Body(kind: .dynamic, mass: 1.5, shape: .capsule)))
        capGame.step(ticks: 150)
        let cap = try XCTUnwrap(capGame.entities["cap"])
        let capCube = try XCTUnwrap(capGame.deformableReport("softCube"))
        XCTAssertGreaterThan(cap.position.y, capCube.high.y - 0.05, "Capsule should rest on top of the 8-vertex soft cube")

        // Deterministic replay across runs.
        let runA = try makeSoftCubeScene()
        let runB = try makeSoftCubeScene()
        runA.step(ticks: 90)
        runB.step(ticks: 90)
        XCTAssertEqual(try runA.save(), try runB.save())
    }

    func testCompoundHullAndTriangleFaceKeysDoNotCollide() throws {
        // Previously `(m << 40) ^ (ti << 8) ^ (hi << 6) ^ (vi & 0xff)` collided on
        // `(ti: 0, hi: 4, vi: 0)` vs `(ti: 1, hi: 0, vi: 0)`, `(hi: 1, vi: 0)` vs `(hi: 0, vi: 64)`,
        // and any vertex index differing by 256.
        XCTAssertNotEqual(
            DeformableFaceKey(mass: 0, triangle: 0, part: 4, feature: 0),
            DeformableFaceKey(mass: 0, triangle: 1, part: 0, feature: 0)
        )
        XCTAssertNotEqual(
            DeformableFaceKey(mass: 0, triangle: 0, part: 1, feature: 0),
            DeformableFaceKey(mass: 0, triangle: 0, part: 0, feature: 64)
        )
        XCTAssertNotEqual(
            DeformableFaceKey(mass: 0, triangle: 0, part: 0, feature: 0),
            DeformableFaceKey(mass: 0, triangle: 0, part: 0, feature: 256)
        )

        func boxHull(center: D3, half: D3) throws -> ConvexHull {
            var pts = [D3]()
            for sx in [-1.0, 1.0] {
                for sy in [-1.0, 1.0] {
                    for sz in [-1.0, 1.0] {
                        pts.append(center + D3(sx * half.x, sy * half.y, sz * half.z))
                    }
                }
            }
            return try XCTUnwrap(ConvexHull.build(pts, budget: 16)).hull
        }

        // 1x1 cloth at y = 0: triangle 0 covers (-x, -z) corner, triangle 1 covers (+x, +z) corner.
        // Place hull 0 onto triangle 1 and hull 4 onto triangle 0 so their old packed keys collide.
        let half = D3(0.1, 0.1, 0.1)
        let hulls: [ConvexHull] = [
            try boxHull(center: D3(0.8, 0.09, 0.8), half: half),   // hull 0 -> triangle 1
            try boxHull(center: D3(0.0, 3.0, 0.0), half: half),
            try boxHull(center: D3(0.0, 4.0, 0.0), half: half),
            try boxHull(center: D3(0.0, 5.0, 0.0), half: half),
            try boxHull(center: D3(-0.8, 0.09, -0.8), half: half), // hull 4 -> triangle 0
            try boxHull(center: D3(0.0, 6.0, 0.0), half: half),
        ]
        let compoundShape = ColliderShape(
            form: .compound(hulls), half: D3(2.0, 7.0, 2.0),
            gyration: D3(repeating: 1.0), volume: 0.048
        )

        func runOnce() throws -> (strikes: [DeformableFaceStrike], rubs: [(strike: DeformableFaceStrike, press: Double)],
                                  index: [DeformableFaceKey: Int], kick: D3) {
            let game = Game(terrain: false)
            game.register(mesh: makeGridMesh(width: 4.0, depth: 4.0, segments: 1), as: "quad1x1")
            var cloth = Entity(id: "cloth", mesh: "quad1x1", position: .zero)
            let settings = Deformable(kind: .cloth, density: 1.0, pins: [DeformablePin(vertices: [0, 1, 2, 3])])
            cloth.deformable = settings
            try game.upsert(cloth)

            let rig = try XCTUnwrap(game.deformableRig(cloth, settings))
            let state = game.deformableState("cloth", rig, settings, at: cloth)
            var solver = DeformableSolver(rig, settings, state: state)

            let entity = Entity(id: "comp", mesh: "cube", position: .zero,
                                body: Body(kind: .dynamic, mass: 2.0, friction: 0.8))
            let body = RigidBody(entity, shape: compoundShape)
            let motion = RigidMotion(linear: D3(0, -1.0, 0), angular: .zero)
            var frame = DeformableFrame()
            frame.masses = [DeformableMass(id: "comp", body: body, linear: motion.linear, angular: .zero)]
            frame.colliders = [DeformableCollider(id: "comp", body: body, motion: motion,
                                                  friction: 0.8, mass: 0, exempt: nil)]
            let _ = solver.beginTick(&frame, steps: 1)
            solver.faceColliderStamp = [UInt32](repeating: 0, count: solver.x.count)
            solver.collideFaces(&frame, h: Game.timeStep, stampBase: 1)
            let strikes = solver.faceStruck
            solver.exchangeFaces(&frame, h: Game.timeStep)
            return (strikes, solver.faceRubs, solver.faceRubIndex, frame.masses[0].kick)
        }

        let a = try runOnce()
        let b = try runOnce()
        let hull0OnTri1 = a.strikes.filter { $0.key.part == 0 && $0.key.triangle == 1 }
        let hull4OnTri0 = a.strikes.filter { $0.key.part == 4 && $0.key.triangle == 0 }
        XCTAssertEqual(hull0OnTri1.count, 4, "Hull 0 bottom vertices should hit triangle 1")
        XCTAssertEqual(hull4OnTri0.count, 4, "Hull 4 bottom vertices should hit triangle 0")
        XCTAssertEqual(a.rubs.count, a.strikes.count, "Distinct compound hull contacts must not merge in faceRubIndex")
        XCTAssertEqual(a.index.count, a.rubs.count)
        let matchedFeatures = Set(hull0OnTri1.map(\.key.feature)).intersection(hull4OnTri0.map(\.key.feature))
        XCTAssertEqual(matchedFeatures.count, 4)
        for vi in matchedFeatures {
            let idx0 = try XCTUnwrap(a.index[DeformableFaceKey(mass: 0, triangle: 1, part: 0, feature: vi)])
            let idx4 = try XCTUnwrap(a.index[DeformableFaceKey(mass: 0, triangle: 0, part: 4, feature: vi)])
            XCTAssertNotEqual(idx0, idx4)
        }
        XCTAssertEqual(a.rubs.map(\.strike.key), b.rubs.map(\.strike.key))
        XCTAssertEqual(a.rubs.map(\.press), b.rubs.map(\.press))
        XCTAssertEqual(a.kick, b.kick)
    }

    func testOptionalVisualCapture() throws {
        guard let outDir = ProcessInfo.processInfo.environment["MERIDIAN_FACE_CONTACT_OUT"] else { return }
        let outURL = URL(fileURLWithPath: outDir, isDirectory: true)
        try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)
        let settings = try RenderSettings(width: 640, height: 400)

        let combined = Game(terrain: false)
        var env = SceneEnvironment()
        env.sunColor = V3(2.8, 2.7, 2.5)
        env.sunDirection = normalized(V3(0.5, 0.85, 0.4))
        env.fogDensity = 0
        combined.environment = env
        try combined.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0),
                                   scale: V3(24, 1, 24), color: V3(0.32, 0.34, 0.38), roughness: 0.85, solid: true))

        // Left: 8-vertex 1.5 m soft cube with 0.2 m red rigid box resting on top.
        var soft = Entity(id: "softCube", mesh: "cube", position: D3(-1.4, 0.76, 0),
                          scale: V3(repeating: 1.5), color: V3(0.24, 0.72, 0.45), roughness: 0.5)
        soft.deformable = Deformable(kind: .soft, density: 400, stiffness: 0.35)
        try combined.upsert(soft)
        try combined.upsert(Entity(id: "smallBox", mesh: "cube", position: D3(-1.25, 1.82, -0.1),
                                   scale: V3(repeating: 0.2), color: V3(0.90, 0.28, 0.16), roughness: 0.35,
                                   body: Body(kind: .dynamic, mass: 2.0, restitution: 0.05, friction: 0.6)))

        // Right: coarse 2x2 pinned cloth hammock holding a 0.2 m gold rigid sphere.
        combined.register(mesh: makeGridMesh(width: 2.0, depth: 2.0, segments: 2), as: "hammock2x2")
        for (idx, (px, pz)) in [(-1.0, -1.0), (1.0, -1.0), (-1.0, 1.0), (1.0, 1.0)].enumerated() {
            try combined.upsert(Entity(id: "post\(idx)", mesh: "cube",
                                       position: D3(1.5 + px, 0.8, pz), scale: V3(0.08, 1.6, 0.08),
                                       color: V3(0.45, 0.42, 0.38), roughness: 0.6))
        }
        var cloth = Entity(id: "hammock", mesh: "hammock2x2", position: D3(1.5, 1.5, 0),
                           color: V3(0.26, 0.52, 0.88), roughness: 0.7)
        cloth.deformable = Deformable(kind: .cloth, density: 1.0, stretchCompliance: 0.0005,
                                      bendCompliance: 0.2, damping: 1.2, substeps: 12,
                                      pins: [DeformablePin(vertices: [0, 2, 6, 8])])
        try combined.upsert(cloth)
        try combined.upsert(Entity(id: "payload", mesh: "sphere", position: D3(1.82, 1.72, 0.32),
                                   scale: V3(repeating: 0.2), color: V3(0.96, 0.74, 0.14), roughness: 0.3,
                                   body: Body(kind: .dynamic, mass: 0.4, restitution: 0.0, friction: 0.7, shape: .sphere)))

        combined.step(ticks: 180)
        combined.camera = Camera(position: D3(0.05, 3.0, 4.9), yaw: 0, pitch: -0.40, fovY: 0.82)
        let scene = combined.scene(indirect: false)
        #if canImport(MetalKit)
        let frame = try MetalRenderer().render(scene, settings: settings)
        #else
        let frame = SoftwareRenderer().render(scene, settings: settings)
        #endif
        let dest = outURL.appendingPathComponent("deformable_face_contact.png")
        try frame.png(settings: settings).write(to: dest)
        print("[FaceContact PNG] \(dest.path)")
    }
}
