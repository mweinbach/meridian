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
