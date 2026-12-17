#if canImport(Metal)
import Metal
#endif
import XCTest
@_spi(MeridianShaders) @testable import Meridian

/// Every rasteriser that lights from emitting surfaces, by name.
enum Rasterisers {
    typealias Render = (RenderScene, RenderSettings) throws -> HDRFrame

    static func all() throws -> [(name: String, render: Render)] {
        let software = SoftwareRenderer()
        var list: [(String, Render)] = [("software", { scene, settings in software.render(scene, settings: settings) })]
        #if canImport(MetalKit)
        if MTLCreateSystemDefaultDevice() != nil {
            let metal = try MetalRenderer()
            list.append(("metal", { try metal.render($0, settings: $1) }))
            #if compiler(>=6.4) && canImport(MetalFX)
            if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
                let direct = try DirectMetalRenderer()
                list.append(("metal 4", { try direct.render($0, settings: $1) }))
            }
            #endif
        }
        #endif
        return list
    }
}

/// Frames lit by emitting surfaces, against the closed form `EmissionLightTests`
/// holds the path tracers to and against the CPU path tracer itself.
final class EmitterRenderTests: XCTestCase {
    private func luminance(_ frame: HDRFrame) -> [Float] { frame.pixels.map(rayLuminance) }

    private func without(_ scene: RenderScene) -> RenderScene {
        var dark = scene
        dark.emitterBudget = 0
        return dark
    }

    /// The panel's direct light on the floor under it is five percent or
    /// nearer the closed form in every rasteriser, for a plain panel and for
    /// one whose light a map carries. It is what the frame gains over the
    /// same frame with the budget at zero, which leaves the sky's light: a
    /// rasteriser does not know the room is closed unless `indirect` is on.
    func testFloorUnderPanelMatchesTheClosedFormInEveryRasteriser() throws {
        let settings = try RenderSettings(width: 16, height: 16)
        let expected = EmissionRoom.lambert
        for (label, panel) in [("plain", EmissionRoom.plain), ("mapped", try EmissionRoom.mapped())] {
            let scene = EmissionRoom.scene(walls: .zero, panel: panel)
            XCTAssertGreaterThanOrEqual(scene.emitterReport.found, 1)
            for (name, render) in try Rasterisers.all() {
                let lit = EmissionRoom.mean(try render(scene, settings)), dark = EmissionRoom.mean(try render(without(scene), settings))
                XCTAssertEqual(lit - dark, expected, accuracy: expected * 0.05, "\(name) \(label)")
                print("panel over floor, \(name) \(label): \(lit - dark) against \(expected), over \(dark) of sky")
            }
        }
    }

    /// The emitting surface is drawn as before: its own pixels are the same
    /// bytes whether or not it lights the scene, and other surfaces gain light.
    func testEmitterItselfLooksAsItDidAndLightsItsSurroundings() throws {
        let pixels = (0..<1024).map { i in i % 32 < 16 ? V4(4, 1, 0, 1) : V4(0, 1, 6, 1) }
        var sign = Material(color: V3(0.5, 0.5, 0.5), roughness: 0.6, emission: V3(repeating: 1))
        sign.emissionMap = try Texture2D(width: 32, height: 32, pixels: pixels)
        let face = EmissionRoom.quad(V3(-1, 0, -4), V3(1, 0, -4), V3(1, 1.5, -4), V3(-1, 1.5, -4), normal: V3(0, 0, 1))
        let floor = EmissionRoom.quad(V3(-4, -1, 0), V3(4, -1, 0), V3(4, -1, -8), V3(-4, -1, -8), normal: V3(0, 1, 0))
        let scene = RenderScene(camera: Camera(fovY: 0.9), draws: [
            Draw(mesh: face, material: sign, offset: .zero),
            Draw(mesh: floor, material: Material(color: V3(repeating: 0.7), roughness: 0.9), offset: .zero)],
                                sunColor: .zero, fogDensity: 0)
        let settings = try RenderSettings(width: 64, height: 48)
        let passes = PassTracer().render(scene, previous: nil, width: 64, height: 48, passes: [.emission, .depth])
        for (name, render) in try Rasterisers.all() {
            let lit = try render(scene, settings), dark = try render(without(scene), settings)
            var glowing = 0, gained: Float = 0, ground = 0
            for i in lit.pixels.indices {
                // Pixels well inside the sign, away from its filtered edge.
                let x = i % 64, y = i / 64
                let inside = [-65, -64, -63, -1, 1, 63, 64, 65].allSatisfy {
                    passes.emission.indices.contains(i + $0) && passes.emission[i + $0] != .zero
                }
                if passes.emission[i] != .zero, inside, (1..<63).contains(x), (1..<47).contains(y) {
                    glowing += 1
                    XCTAssertEqual(lit.pixels[i], dark.pixels[i], "\(name) at \(x),\(y)")
                } else if passes.emission[i] == .zero, passes.depth[i] < PassFrame.background {
                    ground += 1
                    gained += rayLuminance(lit.pixels[i]) - rayLuminance(dark.pixels[i])
                }
            }
            XCTAssertGreaterThan(glowing, 100, name)
            XCTAssertGreaterThan(gained / Float(max(1, ground)), 0.02, "\(name) lights the floor")
        }
    }

    /// A slab between the panel and the floor. Where the path tracer finds
    /// under 15% of the panel's light the rasterisers leave under 10%, where
    /// it finds all of it they have over 93%, and over the whole floor the
    /// share that arrives differs by under 0.06 on average, so the soft edge
    /// between is in the same place.
    func testSlabUnderThePanelCastsASoftShadowWhereThePathTracerPutsIt() throws {
        // Seen from a corner of the room, so the slab does not hide its own shadow.
        let room = EmissionRoom.scene(walls: .zero, panel: EmissionRoom.plain)
        let camera = Camera(position: D3(1.7, 1.7, 0.7), fovY: 1.2)
        let eye = V3(camera.position)
        let draws = room.draws.map { Draw(mesh: $0.mesh, material: $0.material, offset: $0.offset - eye) }
        let slabDraw = Draw(mesh: Mesh.cube(), material: Material(color: .zero, roughness: 1),
                            offset: V3(0.5, 0.4, -1) - eye, scale: V3(0.7, 0.7, 0.05))
        let open = RenderScene(camera: camera, draws: draws, sunColor: .zero, fogDensity: 0)
        let blocked = RenderScene(camera: camera, draws: draws + [slabDraw], sunColor: .zero, fogDensity: 0)
        XCTAssertEqual(blocked.emitterReport.shadowed, 1)
        let settings = try RenderSettings(width: 48, height: 48)
        let tracer = RayRenderer()
        let reference = (luminance(try tracer.render(open, settings: settings, samples: 48, bounces: 1)),
                         luminance(try tracer.render(blocked, settings: settings, samples: 48, bounces: 1)))
        let slab = PassTracer().render(blocked, previous: nil, width: 48, height: 48, passes: [.depth]).depth
        for (name, render) in try Rasterisers.all() {
            // What the emitter adds, over the sky's light a rasteriser gives a closed room.
            func added(_ scene: RenderScene) throws -> [Float] {
                zip(luminance(try render(scene, settings)), luminance(try render(without(scene), settings))).map { $0 - $1 }
            }
            let free = try added(open), shaded = try added(blocked)
            var dark: Float = 0, darks = 0, bright: Float = 0, brights = 0, error: Float = 0, count = 0
            for i in free.indices where slab[i] > 2.5 && reference.0[i] > 0.05 && free[i] > 0.05 {
                let expected = min(1, reference.1[i] / reference.0[i]), found = max(0, min(1, shaded[i] / free[i]))
                error += abs(found - expected)
                count += 1
                if expected < 0.15 { dark += found; darks += 1 }
                if expected > 0.97 { bright += found; brights += 1 }
            }
            XCTAssertGreaterThan(darks, 40, name)
            XCTAssertGreaterThan(brights, 200, name)
            XCTAssertLessThan(dark / Float(darks), 0.1, "\(name) keeps the shadow dark")
            XCTAssertGreaterThan(bright / Float(brights), 0.93, "\(name) leaves the open floor lit")
            XCTAssertLessThan(error / Float(count), 0.06, "\(name) mean difference in the share of light that arrives")
            print("slab shadow, \(name): \(dark / Float(darks)) in shadow over \(darks) pixels, \(bright / Float(brights)) in the open over \(brights), mean difference \(error / Float(count))")
        }
    }

    /// A white ball under a large panel turns away from the panel's centre
    /// while it still sees much of the panel. The Metal rasterisers cast
    /// shadows from that centre, and read the ball's own near side as a
    /// blocker there, which left a band across it where the software
    /// rasteriser's rays, cast at the whole panel, leave none. Every pixel
    /// of the ball now takes within 1.5% of the ball's brightest light of
    /// what the software rasteriser gives; before, one in eleven was further
    /// off than that, by up to 4.7%.
    func testRoundBodyUnderALargePanelHasNoBandInAnyRasteriser() throws {
        let n = normalized(V3(0.55, -0.75, 0.2))
        let t = normalized(cross(n, V3(0, 0, 1))), b = cross(n, t), c = V3(-0.8, 1.2, -3.4)
        let panel = EmissionRoom.quad(c - t * 0.7 - b * 0.5, c + t * 0.7 - b * 0.5, c + t * 0.7 + b * 0.5, c - t * 0.7 + b * 0.5,
                                      normal: n)
        let scene = RenderScene(camera: Camera(fovY: 0.5), draws: [
            Draw(mesh: panel, material: Material(color: .zero, roughness: 1, emission: V3(30, 28, 26)), offset: .zero),
            Draw(mesh: Mesh.sphere(), material: Material(color: V3(repeating: 0.8), roughness: 1),
                 offset: V3(0, -0.1, -4), scale: V3(repeating: 0.5))], sunColor: .zero, fogDensity: 0)
        XCTAssertEqual(scene.emitterReport.shadowed, 1)
        let size = 160, settings = try RenderSettings(width: size, height: size)
        let depth = PassTracer().render(scene, previous: nil, width: size, height: size, passes: [.depth]).depth
        // The ball's pixels, two pixels in from its outline.
        let ball = depth.indices.filter { i in
            let x = i % size, y = i / size
            return (3..<(size - 3)).contains(x) && (3..<(size - 3)).contains(y)
                && [0, -2 * size, 2 * size, -2, 2].allSatisfy { depth[i + $0] < 4.5 }
        }
        XCTAssertGreaterThan(ball.count, 3000)
        var reference = [Float]()
        for (name, render) in try Rasterisers.all() {
            let added = zip(luminance(try render(scene, settings)), luminance(try render(without(scene), settings))).map { $0 - $1 }
            guard !reference.isEmpty else { reference = added; continue }
            let peak = ball.map { reference[$0] }.max() ?? 1
            let gaps = ball.map { abs(added[$0] - reference[$0]) / peak }
            XCTAssertGreaterThan(peak, 0.5, name)
            XCTAssertLessThan(gaps.max() ?? 1, 0.015, "\(name) differs from the software rasteriser on the ball")
            print("ball under a panel, \(name): within \(gaps.max() ?? 1) of the software rasteriser's brightest light")
        }
    }

    /// With nothing emitting, the frame is the same bytes whatever the
    /// budget says, in every rasteriser, and no shadow view is drawn.
    func testSceneWithNoEmitterIsTheSameBytesWithLightsOnOrOff() throws {
        let checker = try Texture2D(width: 2, height: 2, pixels: [V4(0.9, 0.2, 0.1, 1), V4(0.1, 0.3, 0.8, 1),
                                                                  V4(0.2, 0.7, 0.3, 1), V4(0.8, 0.8, 0.7, 1)])
        let floor = EmissionRoom.quad(V3(-4, -1, 1), V3(4, -1, 1), V3(4, -1, -9), V3(-4, -1, -9), normal: V3(0, 1, 0))
        let wall = EmissionRoom.quad(V3(-2, -1, -6), V3(2, -1, -6), V3(2, 2, -6), V3(-2, 2, -6), normal: V3(0, 0, 1))
        let draws = [Draw(mesh: floor, material: Material(color: V3(0.6, 0.55, 0.5), roughness: 0.8), offset: .zero),
                     Draw(mesh: wall, material: Material(roughness: 0.6, albedo: checker), offset: .zero),
                     Draw(mesh: Mesh.sphere(), material: Material(color: V3(0.9, 0.7, 0.3), metallic: 1, roughness: 0.25),
                          offset: V3(0.8, -0.5, -3), scale: V3(repeating: 0.5))]
        let lamp = PointLight(position: D3(-1.5, 0.5, -2), color: V3(1, 0.8, 0.6), intensity: 12, radius: 20)
        let scene = RenderScene(camera: Camera(position: D3(0, 0.2, 0), fovY: 0.9), draws: draws, lights: [lamp])
        XCTAssertEqual(scene.emitterReport, EmitterReport())
        XCTAssertTrue(EmitterLights(scene).isEmpty)
        let settings = try RenderSettings(width: 48, height: 32)
        for (name, render) in try Rasterisers.all() {
            let on = try render(scene, settings), off = try render(without(scene), settings)
            XCTAssertEqual(on.pixels, off.pixels, name)
        }
    }

    /// A lamp carried across a floor: the brightest part of the floor is
    /// under wherever it now is, and its light follows its strength.
    func testFloorIsLitUnderTheLampWhereverItMovesAndByItsStrength() throws {
        let game = Game(terrain: false)
        game.environment.sunColor = .zero
        game.environment.fogDensity = 0
        try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, -6), scale: V3(12, 1, 8),
                               color: V3(repeating: 0.7), roughness: 1))
        var lamp = Entity(id: "lamp", mesh: "sphere", position: D3(-2, 0.8, -6), scale: V3(repeating: 0.3),
                          color: .zero, emission: V3(8, 6, 4))
        try game.upsert(lamp)
        let camera = Camera(position: D3(0, 6, -5.99), pitch: -.pi / 2 + 0.001, fovY: 0.9)
        let settings = try RenderSettings(width: 48, height: 24)
        func columns(_ render: Rasterisers.Render) throws -> [Float] {
            let scene = game.scene(from: camera, aspect: 2)
            let lit = luminance(try render(scene, settings)), dark = luminance(try render(without(scene), settings))
            return (0..<48).map { x in
                var sum: Float = 0
                for i in stride(from: x, to: 24 * 48, by: 48) { sum = sum + lit[i] - dark[i] }
                return sum
            }
        }
        for (name, render) in try Rasterisers.all() {
            lamp.position.x = -2
            lamp.emissionStrength = nil
            try game.upsert(lamp)
            let left = try columns(render)
            lamp.position.x = 2
            try game.upsert(lamp)
            let right = try columns(render)
            lamp.emissionStrength = 3
            try game.upsert(lamp)
            let strong = try columns(render)
            let peak = (left.indices.max { left[$0] < left[$1] }!, right.indices.max { right[$0] < right[$1] }!)
            XCTAssertLessThan(peak.0, 20, name)
            XCTAssertGreaterThan(peak.1, 27, name)
            XCTAssertEqual(peak.0 + peak.1, 47, accuracy: 3, "\(name) mirrors about the middle")
            // Floor a few metres from the lamp, well inside its range, past
            // which its light is faded out.
            let near = (12..<20).reduce(Float(0)) { $0 + right[$1] }, tripled = (12..<20).reduce(Float(0)) { $0 + strong[$1] }
            XCTAssertGreaterThan(near, 0, name)
            XCTAssertEqual(tripled / near, 3, accuracy: 0.1, name)
        }
    }
}
