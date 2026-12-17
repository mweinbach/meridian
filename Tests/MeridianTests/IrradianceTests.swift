import XCTest
@testable import Meridian
#if canImport(MetalKit)
import MetalKit
#endif

final class IrradianceTests: XCTestCase {
    private let eye = D3(1e12, 3, -1e12)

    func testNearbyCameraCutsRetainThePlayersIndirectLightingRegion() throws {
        let cache = IrradianceCache(), env = environment(), material = Material()
        let mesh = panel()
        func cut(_ z: Float) -> Draw {
            let camera = Camera(position: eye + D3(0, 0, Double(z)))
            var draws = [Draw(mesh: mesh, material: material, offset: V3(0, 0, -4 - z), scale: V3(8, 8, 1))]
            cache.illuminate(&draws, camera: camera, environment: env, anchor: eye)
            return draws[0]
        }
        let first = try XCTUnwrap(cut(0).irradiance?.texture)
        XCTAssertTrue(cut(13).irradiance?.texture === first)
        XCTAssertEqual(cache.metrics.tracedPaths, 0)
        XCTAssertTrue(cut(0).irradiance?.texture === first)
        XCTAssertNil(cut(80).irradiance)
    }

    func testMovingLastSpotlightRetainsStaticLightVisibilityAndMatchesColdCache() throws {
        let cache = IrradianceCache(), camera = Camera(position: eye), mesh = panel()
        let receiver = Draw(mesh: mesh, material: Material(), offset: V3(0, 0, -1), scale: V3(0.3, 0.3, 1))
        let reflector = Draw(mesh: mesh, material: Material(), offset: .zero)
        var env = environment()
        env.lights = [PointLight(position: eye + D3(-2, 1, -1), intensity: 10)]
        env.lights += Array(repeating: PointLight(position: eye + D3(0, 0, 40), radius: 1), count: 30)
        env.lights.append(PointLight(position: eye + D3(3, 0, -1), intensity: 180, radius: 8))
        var values: [Float] = []
        for turn: Float in [-1, 1, -1] {
            env.lights[31].cone = SpotCone(direction: V3(turn, 0, 0.33), inner: 0.5, outer: 1)
            var a = [receiver, reflector], b = a
            cache.illuminate(&a, camera: camera, environment: env)
            IrradianceCache().illuminate(&b, camera: camera, environment: env)
            XCTAssertEqual(try sample(a[0]), try sample(b[0]))
            values.append(try sample(a[0]).x)
        }
        XCTAssertEqual(values[0], values[2])
        XCTAssertGreaterThan(values[0], values[1] + 0.3)
    }

    /// A closed grey room lit by a panel on its back wall. The ceiling and
    /// the front wall cannot see the panel and are lit only by its light
    /// bouncing. Carried on past its first bounce around a room whose every
    /// surface returns 0.6 of what it takes, that light sums to 1 / (1 - 0.6),
    /// two and a half times its first bounce. Moving the panel away and back
    /// gives the same light as a cache that never saw it move, and a room
    /// that lights nothing from emission is not touched to the bit.
    func testEmitterLightIsCarriedPastItsFirstBounceAndMatchesColdCache() throws {
        let game = Game(terrain: false)
        game.environment = environment()
        let grey = V3(repeating: 0.6)
        for (name, at, size) in [("floor", D3(0, -0.05, -3), V3(6.2, 0.1, 6.2)), ("ceiling", D3(0, 3.05, -3), V3(6.2, 0.1, 6.2)),
                                 ("back", D3(0, 1.5, -6.05), V3(6.2, 3, 0.1)), ("front", D3(0, 1.5, 0.05), V3(6.2, 3, 0.1)),
                                 ("left", D3(-3.05, 1.5, -3), V3(0.1, 3, 6.2)), ("right", D3(3.05, 1.5, -3), V3(0.1, 3, 6.2))] {
            try game.upsert(Entity(id: name, mesh: "cube", position: eye + at, scale: size, color: grey, roughness: 1))
        }
        var lamp = Entity(id: "lamp", mesh: "cube", position: eye + D3(0, 1.2, -5.95), scale: V3(1.6, 0.8, 0.1),
                          color: .zero, emission: V3(repeating: 12))
        try game.upsert(lamp)
        let camera = Camera(position: eye + D3(0, 1.5, -1), fovY: 1)
        func lit(_ cache: IrradianceCache) throws -> (ceiling: V3, wall: V3) {
            var draws = game.scene(indirect: false, from: camera, aspect: 1).allDraws
            cache.illuminate(&draws, camera: camera, environment: game.environment)
            func relative(_ p: D3) -> V3 {
                let gap = p - camera.position
                return V3(Float(gap.x), Float(gap.y), Float(gap.z))
            }
            func at(_ name: String, _ p: D3, _ normal: V3) throws -> V3 {
                let target: V3 = relative(try XCTUnwrap(game.entities[name]).position)
                var found: Draw?
                for d in draws {
                    let gap = d.offset - target
                    if (gap * gap).sum() < 1e-6 { found = d }
                }
                let draw = try XCTUnwrap(found)
                let field = try XCTUnwrap(draw.irradiance)
                return field.sample(draw, position: relative(eye + p), normal: normal, ambient: .zero)
            }
            return (try at("ceiling", D3(0.4, 3, -2.5), V3(0, -1, 0)), try at("front", D3(-1, 1.6, 0), V3(0, 0, -1)))
        }
        let once = IrradianceCache()
        once.bounces = 0
        let first = try lit(once), carried = try lit(IrradianceCache())
        XCTAssertGreaterThan(first.ceiling.x, 0.01)
        for (a, b) in [(first.ceiling, carried.ceiling), (first.wall, carried.wall)] {
            XCTAssertEqual(b.x / a.x, 2.5, accuracy: 0.35)
            print("closed room: \(b.x) carried against \(a.x) at the first bounce")
        }

        // Moved away and back, the light is the light of a cache that saw neither.
        let cache = IrradianceCache()
        let before = try lit(cache)
        lamp.position = eye + D3(-1.5, 2.2, -5.95)
        try game.upsert(lamp)
        let moved = try lit(cache)
        XCTAssertEqual(moved.ceiling, try lit(IrradianceCache()).ceiling)
        XCTAssertNotEqual(moved.ceiling, before.ceiling)
        lamp.position = eye + D3(0, 1.2, -5.95)
        try game.upsert(lamp)
        XCTAssertEqual(try lit(cache).ceiling, before.ceiling)
        XCTAssertEqual(try lit(cache).wall, before.wall)

        // A room lit by no emitter: the carrying changes nothing.
        game.remove("lamp")
        game.environment.lights = [PointLight(position: eye + D3(0, 2, -3), intensity: 20, radius: 12)]
        var plain = game.scene(indirect: false, from: camera, aspect: 1).allDraws, none = plain
        IrradianceCache().illuminate(&plain, camera: camera, environment: game.environment)
        once.illuminate(&none, camera: camera, environment: game.environment)
        for (a, b) in zip(plain, none) {
            XCTAssertEqual(a.irradiance?.texture.levels[0].pixels, b.irradiance?.texture.levels[0].pixels)
        }
        XCTAssertTrue(plain.contains { $0.irradiance != nil })
    }

    private func panel(twoSided: Bool = false) -> Mesh {
        var vertices = [Vertex](), indices = [UInt32]()
        let sides: [Float] = twoSided ? [1, -1] : [1]
        for side in sides {
            let first = UInt32(vertices.count)
            for p in [V2(-1, -1), V2(1, -1), V2(1, 1), V2(-1, 1)] {
                vertices.append(Vertex(position: V3(p.x, p.y, twoSided ? side * 0.04 : 0),
                                       normal: V3(0, 0, side), uv: p * 0.5 + V2(repeating: 0.5)))
            }
            indices += [first, first + 1, first + 2, first, first + 2, first + 3]
        }
        return Mesh(vertices: vertices, indices: indices)
    }

    private func environment() -> SceneEnvironment {
        var e = SceneEnvironment()
        e.indirect = 1
        e.sunColor = .zero
        e.fogDensity = 0
        return e
    }

    private func sample(_ draw: Draw, x: Float = 0, side: Float = 1) throws -> V3 {
        let field = try XCTUnwrap(draw.irradiance)
        return field.sample(draw, position: draw.transform(V3(x, 0, side * 0.04)),
                            normal: draw.transformNormal(V3(0, 0, side)), ambient: .zero)
    }

    func testAnimatedSunReusesPathsButMatchesColdLightingWithMovingBlockers() throws {
        let mesh = panel(), cache = IrradianceCache(), camera = Camera(position: eye)
        let receiver = Draw(mesh: mesh, material: Material(), offset: V3(0, 0, -1), scale: V3(0.3, 0.3, 1))
        let green = Draw(mesh: mesh, material: Material(color: V3(0.1, 0.9, 0.22)), offset: .zero)
        let blocker = Draw(mesh: mesh, material: Material(color: .zero), offset: V3(2, 0, -0.75),
                           scale: V3(0.5, 3, 1), yaw: .pi / 2)
        var env = environment(), values: [Float] = []
        for step in 0..<12 {
            let yaw = step == 11 ? -2.0 : 2.0 + Double(step) * 0.001
            env.sunDirection = V3(Float(yaw), 0.1, -1)
            env.sunColor = V3(repeating: Float(step) * 2)
            var warm = step < 3 || step == 9 ? [receiver, green, blocker] : [receiver, green]
            var cold = warm
            cache.illuminate(&warm, camera: camera, environment: env)
            IrradianceCache().illuminate(&cold, camera: camera, environment: env)
            for (old, fresh) in zip(warm, cold) {
                XCTAssertEqual(old.irradiance?.texture.levels[0].pixels, fresh.irradiance?.texture.levels[0].pixels)
            }
            values.append(try sample(warm[0]).y)
        }
        XCTAssertGreaterThan(values.max()! - values.min()!, 0.25)
    }

    func testOpeningAndReclosingOneSectionChangesOnlyExposedSideOfReceiver() throws {
        // With no emitter lights the gather carries the source's glow itself.
        var env = environment()
        env.emitterBudget = 0
        let cache = IrradianceCache(), camera = Camera(position: eye)
        let sheet = panel(), wall = panel(twoSided: true)
        let yaw: Float = 0.7
        let receiver = Draw(mesh: wall, material: Material(), offset: V3(0, 0, -2), scale: V3(6, 2, 1), yaw: yaw)
        let source = Draw(mesh: sheet, material: Material(color: .zero, emission: V3(4, 0, 0)),
                          offset: receiver.offset + receiver.rotate(V3(0, 0, 1)), scale: V3(12, 9, 1), yaw: yaw)
        func shutter(_ center: Float) -> Draw {
            Draw(mesh: sheet, material: Material(color: .zero),
                 offset: receiver.offset + receiver.rotate(V3(center, 0, 0.5)), scale: V3(6, 9, 1), yaw: yaw)
        }
        var closed = [receiver, source, shutter(-6), shutter(6)]
        cache.illuminate(&closed, camera: camera, environment: env)
        let dark = try sample(closed[0], x: 0.6)
        let back = try sample(closed[0], x: 0.6, side: -1)
        var open = [receiver, source, shutter(-6)]
        cache.illuminate(&open, camera: camera, environment: env)
        XCTAssertGreaterThan(try sample(open[0], x: 0.6).x, dark.x + 3)
        XCTAssertLessThan(try sample(open[0], x: -0.6).x, 0.1)
        XCTAssertEqual(try sample(open[0], x: 0.6, side: -1), back)
        // A surviving frame must not reference mutable cache storage.
        XCTAssertEqual(try sample(closed[0], x: 0.6), dark)
        cache.illuminate(&closed, camera: camera, environment: env)
        XCTAssertEqual(try sample(closed[0], x: 0.6), dark)
    }

    func testGameBreachExposesEmitterToRasterGIAndPortableTraceAfterReload() throws {
        let game = Game(terrain: false)
        game.camera = Camera(position: eye, fovY: 0.04)
        game.environment = environment()
        // With no emitter lights the gather carries the source's glow itself.
        game.environment.emitterBudget = 0
        game.register(mesh: panel(twoSided: true), as: "plaster")
        try game.upsert(Entity(id: "A", mesh: "plaster", position: eye + D3(0, 0, -2)))
        try game.upsert(Entity(id: "source", position: eye + D3(0, 0, 1), scale: V3(20, 20, 0.1),
                               color: .zero, emission: V3(6, 0, 0)))
        var screen = Entity(id: "partition", position: eye + D3(0, 0, -1), scale: V3(20, 20, 0.2), color: .zero, solid: true)
        screen.fracture = Fracture(columns: 1, rows: 1)
        try game.upsert(screen)
        let tracer = RayRenderer(), settings = try RenderSettings(width: 1, height: 1)
        func red() throws -> Float {
            try tracer.render(game.scene(indirect: false), settings: settings, samples: 32, bounces: 2).pixels[0].x
        }
        let closed = try sample(XCTUnwrap(game.scene().allDraws.first))
        let dark = try red()
        let center = V2(repeating: 0.5)
        XCTAssertEqual(game.pick(uv: center, aspect: 1), screen.id)
        let damage = try game.impact(uv: center, aspect: 1, energy: 1.5)
        XCTAssertEqual(damage.released, 1)
        game.step(ticks: 120)
        XCTAssertEqual(game.pick(uv: center, aspect: 1), "A")
        let open = try sample(XCTUnwrap(game.scene().allDraws.first))
        XCTAssertGreaterThan(open.x, closed.x + 2)
        let lit = try red()
        XCTAssertGreaterThan(lit, dark + 1)
        try game.load(game.save())
        XCTAssertEqual(try sample(XCTUnwrap(game.scene().allDraws.first)), open)
        XCTAssertEqual(try red(), lit)
    }

    func testOffAxisBlockerOnBounceToPointLightAndTextureChanges() throws {
        let cache = IrradianceCache(), mesh = panel(), camera = Camera(position: eye)
        let receiver = Draw(mesh: mesh, material: Material(), offset: V3(0, 0, -1), scale: V3(0.3, 0.3, 1))
        func reflector(_ color: V3) throws -> Draw {
            let tex = try Texture2D(width: 1, height: 1, pixels: [V4(color, 1)])
            return Draw(mesh: mesh, material: Material(albedo: tex), offset: .zero)
        }
        let green = try reflector(V3(0, 1, 0))
        let blocker = Draw(mesh: mesh, material: Material(color: .zero), offset: V3(2, 0, -0.75),
                           scale: V3(0.5, 3, 1), yaw: .pi / 2)
        var env = environment()
        env.lights = [PointLight(position: eye + D3(3, 0, -1), intensity: 200, radius: 10)]
        var draws = [receiver, green, blocker]
        cache.illuminate(&draws, camera: camera, environment: env)
        let shaded = try sample(draws[0])
        draws.removeLast()
        cache.illuminate(&draws, camera: camera, environment: env)
        let lit = try sample(draws[0])
        XCTAssertGreaterThan(lit.y, shaded.y + 0.3)
        draws[1] = try reflector(V3(1, 0, 0))
        cache.illuminate(&draws, camera: camera, environment: env)
        let red = try sample(draws[0])
        XCTAssertGreaterThan(red.x, lit.x + 0.3)
        XCTAssertLessThan(red.y, lit.y - 0.3)
        env.lights.removeAll()
        cache.illuminate(&draws, camera: camera, environment: env)
        XCTAssertLessThan(try sample(draws[0]).x, red.x - 0.3)
    }

    func testRebasingAndRemoteChangesPreserveLocalTextureAndMirroredLighting() throws {
        let mesh = panel(), cache = IrradianceCache()
        var env = environment()
        func scene(_ dx: Float, remote: Float) -> RenderScene {
            let camera = Camera(position: eye + D3(Double(dx), 0, 0))
            var draws = [Draw(mesh: mesh, material: Material(), offset: V3(-dx, 0, -2)),
                         Draw(mesh: mesh, material: Material(kind: .water), offset: V3(-dx, -1, -3)),
                         Draw(mesh: mesh, material: Material(), offset: V3(remote - dx, 0, -1))]
            cache.illuminate(&draws, camera: camera, environment: env)
            return RenderScene(camera: camera, draws: draws, waterLevel: eye.y - 1)
        }
        let initial = scene(0, remote: 24)
        let original = try XCTUnwrap(initial.allDraws[0].irradiance?.texture)
        let moved = scene(0.125, remote: 25)
        XCTAssertTrue(moved.allDraws[0].irradiance?.texture === original)
        let mirror = try XCTUnwrap(moved.reflection())
        XCTAssertEqual(try sample(moved.allDraws[0]), try sample(mirror.allDraws[0]))
        env.indirect = 2
        let boosted = scene(0.125, remote: 25)
        let expected = try sample(moved.allDraws[0]) * 2
        XCTAssertLessThan(Meridian.length(try sample(boosted.allDraws[0]) - expected), 0.0001)
        env.indirect = 0
        XCTAssertNil(scene(0, remote: 25).allDraws[0].irradiance)
    }

    private func backlitScene() throws -> RenderScene {
        let mesh = panel(), camera = Camera(), env = environment()
        let alpha = try Texture2D(width: 1, height: 1, pixels: [V4(1, 1, 1, 0)])
        var draws = [Draw(mesh: mesh, material: Material(roughness: 1), offset: V3(0, 0, -1)),
                     Draw(mesh: mesh, material: Material(color: .zero, albedo: alpha, alphaCutoff: 0.5),
                          offset: V3(0, 0, 0.2), scale: V3(16, 16, 1)),
                     Draw(mesh: mesh, material: Material(color: .zero, emission: V3(4, 0, 0)),
                          offset: V3(0, 0, 1), scale: V3(16, 16, 1))]
        IrradianceCache().illuminate(&draws, camera: camera, environment: env)
        return RenderScene(camera: camera, draws: draws, sunColor: .zero, fogDensity: 0)
    }

    private func check(_ frame: HDRFrame) {
        let center = frame.pixels[(frame.height / 2) * frame.width + frame.width / 2]
        XCTAssertGreaterThan(center.x, 3.8)
        XCTAssertLessThan(center.y + center.z, 0.05)
    }

    func testSoftwareReceivesOffscreenEmissionThroughCutout() throws {
        check(try SoftwareRenderer().render(backlitScene(), settings: RenderSettings(width: 9, height: 9)))
    }

    #if canImport(MetalKit)
    func testMetalReceivesOffscreenEmissionThroughCutout() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        let scene = try backlitScene(), settings = try RenderSettings(width: 9, height: 9)
        check(try MetalRenderer().render(scene, settings: settings))
        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
            check(try DirectMetalRenderer().render(scene, settings: settings))
        }
        #endif
    }
    #endif
}
