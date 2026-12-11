import XCTest
@testable import Meridian

final class ClothHemTests: XCTestCase {
    private let thickness: Float = 0.006

    private func stage(_ n: Int = 6, hem: Bool? = true) throws -> Game {
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(kind: "plane", radius: 0.15, height: 0.6, segments: n), as: "tail")
        var sheet = Entity(id: "scarf", mesh: "tail", position: .zero)
        sheet.cloth = ClothSettings(fabric: .init(preset: .wool, thickness: thickness), closedHem: hem)
        try game.upsert(sheet)
        return game
    }

    private func draw(_ game: Game) throws -> Draw {
        try XCTUnwrap(game.scene(indirect: false).allDraws.first { $0.material.kind == .fabric })
    }

    func testWatertightWindingAndRoundedEdgesUseOneDraw() throws {
        let game = try stage()
        let sheet = try draw(game)
        XCTAssertTrue(game.clothMotion.isEmpty)
        XCTAssertTrue(sheet.mesh === (try draw(game)).mesh)
        XCTAssertEqual(game.scene().allDraws.count, 1)
        XCTAssertTrue(sheet.material.kind.castsShadow)
        let vertices = sheet.mesh.vertices, indices = sheet.mesh.indices
        let n = 6, count = (n + 1) * (n + 1)
        XCTAssertEqual(vertices.count, 2 * count + 12 * n)
        XCTAssertEqual(indices.count / 3, 4 * n * n + 32 * n)
        var uses = [SIMD2<UInt32>: Int](), orientation = [SIMD2<UInt32>: Int]()
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = vertices[Int(indices[i])], b = vertices[Int(indices[i + 1])], c = vertices[Int(indices[i + 2])]
            let area = cross(b.position - a.position, c.position - a.position)
            XCTAssertGreaterThan(dot(area, a.normal + b.normal + c.normal), 0)
            for j in 0..<3 {
                let x = indices[i + j], y = indices[i + (j + 1) % 3]
                let edge = SIMD2(min(x, y), max(x, y))
                uses[edge, default: 0] += 1
                orientation[edge, default: 0] += x < y ? 1 : -1
            }
        }
        XCTAssertTrue(uses.values.allSatisfy { $0 == 2 })
        XCTAssertTrue(orientation.values.allSatisfy { $0 == 0 })
        XCTAssertEqual(vertices.count - uses.count + indices.count / 3, 2)
        let outer = vertices[2 * count + 4 * n + n / 2]
        XCTAssertEqual(outer.position.x, -0.15 - thickness / 2, accuracy: 1e-6)
        XCTAssertEqual(outer.normal, V3(-1, 0, 0))
        XCTAssertTrue(vertices.allSatisfy { abs(length($0.normal) - 1) < 1e-5 })
        for i in 0..<count {
            XCTAssertEqual(vertices[i].uv, vertices[i + count].uv)
            XCTAssertEqual(vertices[i].normal, -vertices[i + count].normal)
        }
    }

    func testWorldThicknessAndTopologySurviveNonuniformScaleMotionAndRestore() throws {
        let game = try stage(12)
        try game.upsert(Entity(id: "actor", position: D3(1e12, 1.2, -1e12), scale: V3(1.8, 0.45, 1.25),
                               yaw: 0.71, spin: 0.28, hidden: false))
        var scarf = game.entities["scarf"]!
        scarf.parent = "actor"
        scarf.pitch = 1.12
        scarf.roll = 0.24
        try game.upsert(scarf)
        game.camera.position = game.entities["actor"]!.position
        game.environment.weather = Weather(wind: V3(3, 0.1, 2), wetness: 0.3)
        let rest = try draw(game)
        game.step(ticks: 26)
        let posed = try draw(game)
        XCTAssertTrue(posed.mesh.topology === rest.mesh.topology)
        XCTAssertFalse(posed.mesh === rest.mesh)
        XCTAssertTrue(posed.mesh === (try draw(game)).mesh)
        let particles = try XCTUnwrap(game.clothMotion["scarf"]?.particles)
        XCTAssertEqual(particles.count, 169)
        for i in particles.indices {
            let a = posed.mesh.vertices[i], b = posed.mesh.vertices[i + particles.count]
            let front = posed.transform(a.position), back = posed.transform(b.position)
            XCTAssertEqual(length(front - back), thickness, accuracy: 1e-5)
            XCTAssertEqual(dot(front - back, posed.transformNormal(a.normal)), thickness, accuracy: 1e-5)
            XCTAssertLessThan(length((front + back) * 0.5 - particles[i].point), 1e-5)
        }
        XCTAssertTrue(posed.mesh.vertices.allSatisfy { abs(length($0.normal) - 1) < 1e-5 })
        let reload = Game()
        try reload.load(game.save())
        let restored = try draw(reload)
        XCTAssertEqual(restored.mesh.indices, posed.mesh.indices)
        XCTAssertEqual(restored.mesh.vertices.map(\.position), posed.mesh.vertices.map(\.position))
        reload.step()
        XCTAssertTrue(try draw(reload).mesh.topology === restored.mesh.topology)
    }

    func testSwitchingTheHemKeepsVelocityAndRetainedWater() throws {
        let game = try stage(8, hem: nil)
        game.environment.weather = Weather(wind: V3(0, 3, 1), rain: 0.6, wetness: 0.25)
        game.step(ticks: 15)
        let reference = try game.fork()
        let flat = try draw(game)
        let midpoints = try XCTUnwrap(game.clothMotion["scarf"]?.particles)
        var scarf = game.entities["scarf"]!
        scarf.cloth?.closedHem = true
        try game.upsert(scarf)
        XCTAssertEqual(game.clothMotion["scarf"]?.particles.map(\.prior), midpoints.map(\.prior))
        XCTAssertEqual(game.clothSaturation("scarf"), reference.clothSaturation("scarf"))
        XCTAssertGreaterThan(try draw(game).mesh.vertices.count, flat.mesh.vertices.count)
        game.step(ticks: 20)
        reference.step(ticks: 20)
        scarf.cloth?.closedHem = nil
        try game.upsert(scarf)
        XCTAssertTrue(try draw(game).mesh.topology === flat.mesh.topology)
        XCTAssertEqual(try game.save(), try reference.save())
    }

    func testMaximumResolutionAddsOnlyThreePerimeterRings() throws {
        let game = try stage(32)
        let before = try draw(game)
        XCTAssertEqual(before.mesh.vertices.count, 2_562)
        XCTAssertEqual(before.mesh.indices.count / 3, 5_120)
        game.step()
        XCTAssertEqual(game.clothMotion["scarf"]?.particles.count, 1_089)
        XCTAssertTrue(try draw(game).mesh.topology === before.mesh.topology)
    }

    func testMaskedFringeStaysOpenForCameraAndShadowRays() throws {
        let game = try stage()
        let initial = try draw(game)
        let pixels = (0..<1024).map { V4(0.58, 0.14, 0.07, $0 >= 960 ? 0 : 1) }
        game.register(texture: try Texture2D(width: 32, height: 32, pixels: pixels), as: "fringe")
        var scarf = game.entities["scarf"]!
        scarf.texture = "fringe"
        scarf.alphaCutoff = 0.4
        try game.upsert(scarf)
        let cut = try draw(game)
        XCTAssertFalse(cut.mesh === initial.mesh)
        XCTAssertEqual(cut.material.alphaCutoff, 0.4)
        XCTAssertEqual(cut.mesh.indices.count / 3, 4 * 6 * 6 + 3 * 8 * 6)
        XCTAssertEqual(cut.mesh.vertices[48].uv.y, 1 - 1.5 / 32, accuracy: 1e-6)
        let alpha = try XCTUnwrap(cut.material.albedo)
        XCTAssertGreaterThan(alpha.sample(V2(0.5, 1), lod: 0).w, 0.4)
        let tips = cut.mesh.vertices.filter { $0.position.z >= 0.2999 }
        XCTAssertFalse(tips.isEmpty)
        XCTAssertTrue(tips.allSatisfy { alpha.sample($0.uv, lod: 0).w < 0.4 })
        let world = RayCache().world([cut])
        for sign: Float in [1, -1] {
            let ray = V3(0, -sign, 0)
            let opaque = V3(0, sign, 0), hole = V3(0, sign, 0.298)
            let hit = try XCTUnwrap(world.hit(origin: opaque, direction: ray, minimum: 0, maximum: 2))
            XCTAssertEqual(hit.distance, 1 - thickness / 2, accuracy: 1e-5)
            XCTAssertEqual(dot(hit.normal, ray), -1, accuracy: 1e-5)
            XCTAssertNil(world.hit(origin: hole, direction: ray, minimum: 0, maximum: 2))
            XCTAssertFalse(world.occluded(origin: hole, direction: ray, minimum: 0, maximum: 2))
            XCTAssertTrue(world.occluded(origin: opaque, direction: ray, minimum: 0, maximum: 2))
        }
        XCTAssertFalse(world.occluded(origin: V3(0, 0, 0.5), direction: V3(0, 0, -1), minimum: 0, maximum: 0.25))
        XCTAssertTrue(world.occluded(origin: V3(0, 0, -0.5), direction: V3(0, 0, 1), minimum: 0, maximum: 0.25))

        // A texture can be replaced in place during a paused editor preview.
        let solid = try Texture2D(width: 32, height: 32, pixels: [V4](repeating: V4(repeating: 1), count: 1024))
        game.register(texture: solid, as: "fringe")
        let whole = try draw(game)
        XCTAssertEqual(whole.mesh.indices, initial.mesh.indices)
        XCTAssertFalse(whole.mesh === cut.mesh)
    }

    func testEdgeOnSilhouetteAndLegacyFallback() throws {
        let game = try stage(6, hem: nil)
        var scarf = game.entities["scarf"]!
        scarf.cloth = ClothSettings()
        scarf.color = .zero
        scarf.emission = V3(3, 0.1, 0.1)
        try game.upsert(scarf)
        game.camera.position = D3(0, 0, 0.44)
        let settings = try RenderSettings(width: 192, height: 108)
        let renderer = SoftwareRenderer()
        func pixels(_ draws: [Draw]) -> [V3] {
            let scene = RenderScene(camera: game.camera, draws: draws, sunColor: .zero, fogDensity: 0)
            return renderer.render(scene, settings: settings).pixels
        }
        let background = pixels([])
        func visible() -> Int {
            let frame = pixels(game.scene(indirect: false).allDraws)
            return zip(frame, background).filter { $0.x - $1.x > 1 }.count
        }
        XCTAssertEqual(visible(), 0)
        scarf.cloth?.closedHem = true
        try game.upsert(scarf)
        let legacy = try draw(game)
        XCTAssertEqual(legacy.mesh.vertices[0].position.y * 2, FabricSettings().thickness, accuracy: 1e-6)
        scarf.cloth?.fabric = FabricSettings(preset: .wool, thickness: thickness)
        try game.upsert(scarf)
        XCTAssertGreaterThan(visible(), 100)
    }
}
