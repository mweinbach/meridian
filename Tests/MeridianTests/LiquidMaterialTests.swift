import XCTest
#if canImport(MetalKit)
import MetalKit
#endif
@_spi(MeridianShaders) @testable import Meridian

final class LiquidMaterialTests: XCTestCase {
    private let center = D3(1e12, 0, -1e12)

    private func map(_ color: V4) throws -> Texture2D {
        try Texture2D(width: 1, height: 1, pixels: [color])
    }

    private func tank(_ velocity: V3 = .zero) throws -> Game {
        let game = Game(terrain: false)
        var e = Entity(id: "tank", position: center, color: V3(repeating: 0.93), roughness: 0.3)
        e.liquid = LiquidSettings(size: V3(1.44, 0.72, 0.96), fillMax: V3(1, 0.5, 1),
                                  initialVelocity: velocity, aeration: 1)
        try game.upsert(e)
        game.camera = Camera(position: center + D3(0, 1.35, 0), pitch: -.pi / 2, fovY: 0.5)
        return game
    }

    func testMappedCurrentUsesChartAxesAndPreservesAirAndParticleState() throws {
        XCTAssertEqual(MemoryLayout<Vertex>.stride, 48)
        XCTAssertEqual(MemoryLayout<Vertex>.offset(of: \.liquid), 40)
        let velocity = V3(0.4, -1.1, -0.2)
        let game = try tank(velocity)
        let original = try XCTUnwrap(game.liquidMesh("tank"))
        let fluid = game.liquidState("tank")
        game.register(texture: try map(V4(0.5, 0.5, 1, 1)), as: "normals")
        var item = try XCTUnwrap(game.entities["tank"])
        item.uv = UVMapping(scale: V2(2, -3), offset: V2(2, 4), rotation: .pi / 2)
        item.normalMap = "normals"
        try game.upsert(item)
        let mapped = try XCTUnwrap(game.liquidMesh("tank"))
        XCTAssertFalse(original === mapped)
        XCTAssertEqual(original.indices, mapped.indices)
        XCTAssertEqual(mapped.vertices.map(\.position), original.vertices.map(\.position))
        XCTAssertEqual(game.liquidState("tank"), fluid)
        XCTAssertTrue(zip(original.vertices, mapped.vertices).allSatisfy { old, new in
            let sample = new.liquidSample
            return abs(sample.x - old.uv.x) <= 0.0016 && sample.y == 0 &&
                abs(new.uv.x - (2.5 + 3 * (new.position.z - 0.5))) < 0.0001 &&
                abs(new.uv.y - (4.5 + 2 * (new.position.x - 0.5))) < 0.0001
        })
        let flow = try XCTUnwrap(mapped.vertices.map(\.liquidSample).max { $0.x < $1.x })
        let speed: Float = Meridian.length(velocity)
        XCTAssertEqual(flow.x, speed, accuracy: 0.002)
        XCTAssertEqual(flow.z, 0)
        XCTAssertEqual(flow.w, 0)
        // With no common translation, all velocity belongs to local shear.
        let mapping = try XCTUnwrap(item.uv)
        let isolated = LiquidSurface.chart(original, mapping: mapping) { _ in velocity }
        let current = try XCTUnwrap(isolated.vertices.first).liquidSample
        XCTAssertEqual(current.z, -0.6, accuracy: 0.001)
        XCTAssertEqual(current.w, 0.8, accuracy: 0.001)

        try game.stirLiquid("tank", at: center + D3(0.3, 0, 0), velocity: V3(0, -4, 0), radius: 0.27)
        let stirred = try XCTUnwrap(game.liquidMesh("tank"))
        XCTAssertTrue(stirred.vertices.contains { $0.liquidSample.y > 0.1 })
        item.normalMap = nil
        try game.upsert(item)
        let bare = try XCTUnwrap(game.liquidMesh("tank"))
        XCTAssertTrue(zip(bare.vertices, stirred.vertices).allSatisfy { abs($0.uv.y - $1.liquidSample.y) < 0.00002 })
    }

    func testTranslatingParcelCarriesItsChartAcrossFourPhaseResets() throws {
        let settings = LiquidSettings(size: V3(2, 1, 1), spacing: 0.1,
                                      fillMin: V3(0.25, 0.4, 0.4), fillMax: V3(0.30, 0.5, 0.5),
                                      initialVelocity: V3(0.3, 0, -0.12), gravity: .zero)
        var state = LiquidState(settings: settings)
        XCTAssertEqual(state.positions.count, 1)
        let start = try XCTUnwrap(state.positions.first)
        for _ in 0..<4 {
            for _ in 0..<15 { state.step(settings: settings) }
            let shift = state.positions[0] - start
            let shell = LiquidSurface.mesh(state: state, settings: settings, quality: .live, mapping: UVMapping())
            XCTAssertFalse(shell.vertices.isEmpty)
            for v in shell.vertices {
                XCTAssertEqual(v.uv.x, v.position.x - shift.x, accuracy: 0.00001)
                XCTAssertEqual(v.uv.y, v.position.z - shift.z, accuracy: 0.00001)
                XCTAssertEqual(v.liquidSample.z, 0)
                XCTAssertEqual(v.liquidSample.w, 0)
            }
        }
    }

    func testVerticalFlowUsesUVJacobianOnSplitCharts() throws {
        let settings = LiquidSettings(size: V3(1.2, 1.2, 1.2), fillMax: V3(1, 0.8, 1),
                                      initialVelocity: V3(0, -1.8, 0))
        let state = LiquidState(settings: settings)
        for projection in UVMapping.Projection.allCases {
            let mesh = LiquidSurface.mesh(state: state, settings: settings, quality: .live,
                                          mapping: UVMapping(projection: projection))
            let side = mesh.vertices.filter { abs($0.normal.y) < 0.05 }
            XCTAssertFalse(side.isEmpty)
            let downward = try XCTUnwrap(side.map { $0.liquidSample.w }.max())
            if projection == .box || projection == .cylindrical {
                XCTAssertGreaterThan(downward, 1.6)
            } else {
                XCTAssertEqual(downward, 0)
            }
        }
    }

    func testWaterBoxProjectionAgreesWithOrdinaryMeshChartsAtEveryCorner() throws {
        let game = try tank()
        let shell = try XCTUnwrap(game.liquidMesh("tank"))
        let mapping = UVMapping(projection: .box, scale: V2(-1.27, 0.71), offset: V2(0.13, 0.06),
                                rotation: 0.37)
        let reference = shell.mapped(mapping, scale: V3(repeating: 1))
        let mapped = LiquidSurface.chart(shell, mapping: mapping) { _ in .zero }
        XCTAssertEqual(reference.indices.count, mapped.indices.count)
        // Water picks a chart for each triangle alone, every time its surface is rebuilt. An ordinary mesh
        // settles its charts once, as a whole, so the two part where a triangle leans halfway between charts.
        let own = BoxCharts.labels(shell.vertices.map(\.position), shell.indices)
        var agreeing = 0
        for t in 0..<own.count {
            let corner = (0..<3).map { shell.vertices[Int(shell.indices[t * 3 + $0])].position }
            let same = BoxChart(corner[0], corner[1], corner[2]).label == own[t]
            if same { agreeing += 1 }
            for k in t * 3..<t * 3 + 3 {
                let a = reference.vertices[Int(reference.indices[k])], b = mapped.vertices[Int(mapped.indices[k])]
                XCTAssertTrue(a.position == b.position && a.normal == b.normal && b.liquidSample == .zero)
                if same { XCTAssertEqual(a.uv, b.uv) }
            }
        }
        XCTAssertGreaterThan(agreeing * 10, own.count * 8)
    }

    func testPhaseResetsAreContinuousAndTheMapMovesWithTheCurrent() throws {
        let image = try Texture2D(width: 8, height: 1, pixels: (0..<8).map { V4(Float($0) / 8, 0, 0, 1) })
        let uv = SoftwareUV(uv: V2(0.45, 0.5), dx: .zero, dy: .zero)
        func pixel(_ time: Float, _ speed: Float) -> Float {
            LiquidCoordinates(uv, velocity: V2(speed, 0), seconds: time).sample(image).x
        }
        let still = pixel(0, 0)
        XCTAssertEqual(still, pixel(0.15, 0))
        XCTAssertLessThan(pixel(0.04, 1), still - 0.01)
        XCTAssertGreaterThan(pixel(0.04, -1), still + 0.01)
        for t: Float in [0.25, 0.5, 0.75, 1.0] {
            XCTAssertEqual(pixel(t - 0.00001, 1), pixel(t + 0.00001, 1), accuracy: 0.00005)
        }
    }

    func testRippleMaterialIsSeededPeriodicAndKeepsWhitecapsOutOfTheMaps() throws {
        let recipe = MaterialRecipe(pattern: .waterRipple, size: 128, seed: 44, heightMap: true)
        var other = recipe
        other.seed = 45
        let a = recipe.texel(0.25, 0.875), b = recipe.texel(1.25, -0.125)
        XCTAssertEqual(recipe.surface, .water)
        XCTAssertEqual(a.height, b.height)
        XCTAssertEqual(a.base, b.base)
        XCTAssertNotEqual(a.height, other.texel(0.25, 0.875).height)
        let maps = try recipe.generate()
        XCTAssertNotNil(maps.height)
        let orm = try Texture2D(data: maps.orm, sRGB: false)
        XCTAssertTrue(orm.levels[0].pixels.allSatisfy { $0.x == 1 && $0.z == 0 && $0.y < 0.2 })
        let normals = try Texture2D(data: maps.normal, sRGB: false)
        XCTAssertTrue(normals.levels[0].pixels.contains { abs($0.y - 0.5) > 0.02 })
    }

    func testMappedFlowSurvivesAColdSceneReloadAndAUVEditDoesNotReseed() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let game = try tank(V3(0.7, -0.3, 0.2))
        let layers = try MaterialRecipe(pattern: .waterRipple, size: 64).generate()
        for (key, bytes) in [("texture", layers.color), ("normal", layers.normal), ("orm", layers.orm)] {
            let name = key + ".png"
            try bytes.write(to: directory.appendingPathComponent(name))
            try game.register(SceneAsset(kind: key, path: name), as: key, assetRoot: directory)
        }
        var e = try XCTUnwrap(game.entities["tank"])
        e.texture = "texture"
        e.normalMap = "normal"
        e.orm = "orm"
        try game.upsert(e)
        game.step(ticks: 4)
        let old = try XCTUnwrap(game.liquidMesh("tank", quality: .detail))
        let state = game.liquidState("tank")
        e.uv = UVMapping(projection: .box, scale: V2(1.5, 2.5), rotation: 0.42)
        try game.upsert(e)
        XCTAssertEqual(game.liquidState("tank"), state)
        XCTAssertFalse(old === game.liquidMesh("tank", quality: .detail))
        let restored = Game(terrain: false)
        try restored.load(game.save(), assetRoot: directory)
        let output = try RenderSettings(width: 96, height: 56)
        let renderer = SoftwareRenderer()
        for _ in 0..<2 {
            XCTAssertEqual(restored.liquidState("tank"), game.liquidState("tank"))
            XCTAssertEqual(renderer.render(game.scene(), settings: output).pixels,
                           renderer.render(restored.scene(), settings: output).pixels)
            game.step()
            restored.step()
        }
    }

    func testDispersionTracksWorldGravityDensityAndLocalOverrides() throws {
        let game = try tank()
        func rates() throws -> V4 { try XCTUnwrap(game.scene().draws.first).material.liquidFrequencies }
        let earth = try rates()
        game.physics.gravity = 0
        let capillary = try rates()
        XCTAssertGreaterThan(capillary.min(), 0)
        XCTAssertLessThan(capillary.x, earth.x * 0.15)
        XCTAssertGreaterThan(capillary.w, earth.w * 0.5)
        game.physics.waterDensity = 4000
        let dense = try rates()
        XCTAssertEqual(dense.w, capillary.w * 0.5, accuracy: 0.001)
        var e = try XCTUnwrap(game.entities["tank"])
        e.liquid?.surfaceTension = 0
        try game.upsert(e)
        XCTAssertEqual(try rates(), .zero)
        e.liquid?.surfaceTension = 0.073
        e.liquid?.gravity = V3(0, -9.80665, 0)
        e.liquid?.density = 1000
        try game.upsert(e)
        XCTAssertEqual(try rates(), earth)
    }

    func testNormalAndORMMapsChangeTheInterfaceWithoutMetalOrArtificialFoam() throws {
        let game = try tank()
        game.register(texture: try map(V4(0.8, 0.5, 0.9, 1)), as: "ripple")
        game.register(texture: try map(V4(0.26, 0.5, 1, 1)), as: "finish")
        var e = try XCTUnwrap(game.entities["tank"])
        e.normalMap = "ripple"
        e.orm = "finish"
        e.metallic = 1
        e.uv = UVMapping(offset: V2(4, 1))
        try game.upsert(e)
        let scene = game.scene(), draw = try XCTUnwrap(scene.draws.first)
        XCTAssertEqual(draw.material.metallic, 0)
        let ray = V3(0, -1, 0)
        let world = RayCache().world([draw])
        let hit = try XCTUnwrap(world.hit(origin: .zero, direction: ray, minimum: 0.01, maximum: 2))
        let light = SoftwareLighting(scene, extent: V2(repeating: 1), shadows: nil, reflection: nil)
        let finish = SoftwareSurface.traced(hit, draw: draw, view: -ray, position: ray * hit.distance,
                                            footprint: 0.001, lighting: light)
        XCTAssertGreaterThan(finish.normal.x, 0.55)
        XCTAssertEqual(finish.roughness, 0.15, accuracy: 0.001)
        XCTAssertEqual(finish.occlusion, 0.26, accuracy: 0.001)
        XCTAssertEqual(finish.seaFoam, 0)
        let glb = try game.exportGLB(entity: "tank")
        let model = try Model(data: glb, baseURL: FileManager.default.temporaryDirectory)
        let exported = try XCTUnwrap(model.parts.first)
        XCTAssertNotNil(exported.material.normalMap)
        XCTAssertNotNil(exported.material.orm)
        XCTAssertTrue(exported.mesh.vertices.allSatisfy { abs($0.uv.x - $0.position.x - 4) < 0.0001 })
    }

    private func tintedTank(_ color: V4) throws -> RenderScene {
        let game = try tank()
        game.register(texture: try map(color), as: "dye")
        var e = try XCTUnwrap(game.entities["tank"])
        e.texture = "dye"
        try game.upsert(e)
        let white = Material(color: .zero, metallic: 1, emission: V3(repeating: 0.8))
        let bed = Draw(mesh: .cube(), material: white, offset: V3(0, -1.74, 0), scale: V3(3, 0.02, 3))
        let tank = try XCTUnwrap(game.scene().draws.first)
        return RenderScene(camera: game.camera, draws: [tank, bed], sunColor: .zero, fogDensity: 0)
    }

    private func checkDye(_ capture: (RenderScene, RenderSettings) throws -> HDRFrame) throws {
        let settings = try RenderSettings(width: 20, height: 12)
        func mean(_ dye: V4) throws -> V3 {
            let frame = try capture(tintedTank(dye), settings)
            return frame.pixels.reduce(V3.zero, +) / Float(frame.pixels.count)
        }
        let red = try mean(V4(1, 0.02, 0.02, 1)), blue = try mean(V4(0.02, 0.02, 1, 1))
        XCTAssertGreaterThan(red.x, blue.x + 0.12)
        XCTAssertGreaterThan(blue.z, red.z + 0.12)

        // Hold the geometry, tint, clock, initial UV and speed fixed. Only
        // the sign of the fourth vertex attribute can change the sampled dye.
        let colors = [V4](repeating: V4(1, 0.02, 0.02, 1), count: 4)
            + [V4](repeating: V4(0.02, 0.02, 1, 1), count: 4)
        let map = try Texture2D(width: 8, height: 1, pixels: colors)
        let slab = Mesh.cube()
        func moving(_ rate: Float) throws -> V3 {
            var vertices = slab.vertices
            for i in vertices.indices {
                vertices[i].uv = V2(repeating: 0.5)
                vertices[i].liquidSample = V4(0.1, 0, rate, 0)
            }
            let front = Draw(mesh: Mesh(deforming: slab, vertices: vertices),
                             material: Material(albedo: map, kind: .liquid),
                             offset: V3(0, 0, -1.3), scale: V3(3, 3, 0.45))
            let light = Draw(mesh: slab, material: Material(color: .zero, emission: V3(repeating: 1)),
                             offset: V3(0, 0, -2), scale: V3(5, 5, 0.01))
            let scene = RenderScene(camera: Camera(fovY: 0.35), draws: [front, light],
                                    sunColor: .zero, fogDensity: 0, time: 0.05)
            let pixels = try capture(scene, settings).pixels
            return pixels.reduce(V3.zero, +) / Float(pixels.count)
        }
        let forward = try moving(3), backward = try moving(-3)
        XCTAssertGreaterThan(forward.x, backward.x + 0.12)
        XCTAssertGreaterThan(backward.z, forward.z + 0.12)
    }

    func testMappedTransmissionInSoftwareAndCPUTrace() throws {
        let raster = SoftwareRenderer(), trace = RayRenderer()
        try checkDye { raster.render($0, settings: $1) }
        try checkDye { try trace.render($0, settings: $1, samples: 8, bounces: 3) }
    }

    func testThinSheetAbsorptionEndsAtExitOrTheFirstOpaqueIntersection() throws {
        let pigment = try map(V4(0.02, 0.5, 1, 1))
        let water = Material(albedo: pigment, kind: .liquid)
        let white = Material(color: .zero, metallic: 1, emission: V3(repeating: 1))
        let black = try Texture2D(width: 2, height: 1, pixels: [.zero, .zero])
        let probe = EnvironmentProbe(panorama: black)
        let output = try RenderSettings(width: 1, height: 1)
        func sample(thickness: Float, bed: Float) -> V3 {
            let sheet = Draw(mesh: .cube(), material: water, offset: V3(0, 0, -1 - thickness / 2),
                             scale: V3(3, 3, thickness))
            let panel = Draw(mesh: .cube(), material: white, offset: V3(0, 0, -bed - 0.01),
                             scale: V3(4, 4, 0.02))
            var scene = RenderScene(camera: Camera(), draws: [sheet, panel], sunColor: .zero, fogDensity: 0)
            scene.imageLighting = ImageLighting(probe: probe, sky: SkyLight(map: "black"))
            return SoftwareRenderer().render(scene, settings: output).pixels[0]
        }
        let thin = sample(thickness: 0.03, bed: 3)
        let deeper = sample(thickness: 0.32, bed: 3)
        XCTAssertGreaterThan(thin.x, deeper.x + 0.3)
        XCTAssertEqual(thin.x, sample(thickness: 0.03, bed: 6).x, accuracy: 0.0001)
        XCTAssertEqual(thin.x, sample(thickness: 0.32, bed: 1.03).x, accuracy: 0.0001)
    }

    func testFastBreakingWaterKeepsAirAcrossAnOpenBasin() throws {
        let game = Game(terrain: false)
        var basin = Entity(id: "channel", position: D3(0, -1, -2))
        basin.basin = BasinSettings(columns: 8, rows: 8, cellSize: 0.25, level: 0.5)
        try game.upsert(basin)
        let scene = game.scene()
        let draw = try XCTUnwrap(scene.draws.first)
        XCTAssertTrue(draw.material.liquidIsOpen)
        let light = SoftwareLighting(scene, extent: V2(repeating: 1), shadows: nil, reflection: nil)
        func coverage(_ open: Bool, speed: Float, chord: Float) -> Float {
            var water = draw.material
            water.liquidIsOpen = open
            let sheet = Draw(mesh: draw.mesh, material: water, offset: .zero)
            let uv = SoftwareUV(uv: V2(speed, 0.95), dx: .zero, dy: .zero)
            return light.liquidFinish(sheet, triangle: 0, uv: uv, normal: V3(0, 1, 0), view: V3(0, 1, 0),
                                      position: .zero, footprint: 0.0001, chord: chord,
                                      mappedNormal: { n, _ in n }).seaFoam
        }
        let breaker = coverage(true, speed: 4, chord: 0.04)
        XCTAssertGreaterThan(breaker, 0.8)
        XCTAssertEqual(breaker, coverage(true, speed: 0.5, chord: 0.04))
        XCTAssertEqual(breaker, coverage(false, speed: 4, chord: .infinity))
        XCTAssertLessThan(coverage(false, speed: 4, chord: 0.04), 0.5)
    }

    private func layeredWater(_ includeDrop: Bool) -> RenderScene {
        let cube = Mesh.cube()
        var vertices = cube.vertices
        for i in vertices.indices { vertices[i].uv = V2(3.2, 0.8) }
        let shell = Mesh(deforming: cube, vertices: vertices)
        var basin = Material(color: .zero, kind: .liquid)
        basin.liquidIsOpen = true
        let front = Draw(mesh: shell, material: basin, offset: V3(0, 0, -1.04), scale: V3(3, 3, 0.08))
        let drop = Draw(mesh: shell, material: Material(kind: .liquid),
                        offset: V3(0, 0, -1.10), scale: V3(0.75, 0.75, 0.02))
        let panel = Draw(mesh: cube, material: Material(color: .zero, emission: V3(repeating: 1)),
                         offset: V3(0, 0, -2), scale: V3(4, 4, 0.01))
        return RenderScene(camera: Camera(fovY: 0.4), draws: includeDrop ? [front, drop, panel] : [front, panel],
                           sunColor: .zero, fogDensity: 0)
    }

    func testOpenSurfaceIgnoresClosedLiquidExitBehindIt() throws {
        let settings = try RenderSettings(width: 27, height: 27), renderer = SoftwareRenderer()
        let isolated = renderer.render(layeredWater(false), settings: settings)
        let mixed = renderer.render(layeredWater(true), settings: settings)
        XCTAssertEqual(isolated.pixels, mixed.pixels)
    }

    #if canImport(MetalKit)
    @MainActor func testOpenBasinsSkipMetalExitPassAndIgnoreUnrelatedExits() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        let settings = try RenderSettings(width: 27, height: 27)
        let alone = layeredWater(false), mixed = layeredWater(true)
        XCTAssertEqual(MetalFrame(alone, width: 27, height: 27).closedLiquids.count, 0)
        XCTAssertEqual(MetalFrame(mixed, width: 27, height: 27).closedLiquids.count, 1)
        for backend in [AppleRenderer.Backend.classic, .automatic] {
            let renderer = try AppleRenderer(backend: backend)
            let a = try renderer.render(alone, settings: settings)
            let b = try renderer.render(mixed, settings: settings)
            XCTAssertLessThan(zip(a.pixels, b.pixels).map { Meridian.length($0 - $1) }.max()!, 0.001)
        }
    }

    @MainActor func testMappedTransmissionOnMetal() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        for backend in [AppleRenderer.Backend.classic, .automatic] {
            let renderer = try AppleRenderer(backend: backend)
            try checkDye { try renderer.render($0, settings: $1) }
        }
    }

    @MainActor func testRefractionLocatesASubmergedStripeAtTheSnellIntersection() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        let camera = Camera(pitch: -0.46, fovY: 0.55)
        let plane = try ShapeRecipe(kind: "plane", radius: 4, height: 8, segments: 4).build()
        let clear = Material(color: V3(repeating: 0.5), albedo: try map(V4(repeating: 1)), kind: .liquid)
        let top = Draw(mesh: plane, material: clear, offset: V3(0, -0.85, -3))
        let bed = Draw(mesh: plane, material: Material(color: .zero, metallic: 1), offset: V3(0, -1.052, -3))
        let stripe = Draw(mesh: plane, material: Material(color: .zero, emission: V3(repeating: 1)),
                          offset: V3(0, -1.05, -2), scale: V3(1, 1, 0.17 / 8))
        var scene = RenderScene(camera: camera, draws: [top, bed, stripe], sunColor: .zero, fogDensity: 0)
        let black = try Texture2D(width: 2, height: 1, pixels: [.zero, .zero])
        scene.imageLighting = ImageLighting(probe: EnvironmentProbe(panorama: black), sky: SkyLight(map: "black"))
        let width = 15, height = 192, settings = try RenderSettings(width: width, height: height)
        let expected = (0..<height).filter { row in
            let direction = camera.ray(through: V2(0.5, (Float(row) + 0.5) / Float(height)),
                                       aspect: Float(width) / Float(height))
            let entryZ = direction.z * (-0.85 / direction.y)
            let transmittedZ = 0.75 * direction.z
            let exitZ = entryZ + 0.2 * transmittedZ / sqrtf(1 - transmittedZ * transmittedZ)
            return abs(exitZ + 2) < 0.085
        }
        XCTAssertGreaterThan(expected.count, 6)
        for backend in [AppleRenderer.Backend.classic, .automatic] {
            let renderer = try AppleRenderer(backend: backend)
            let frame = try renderer.render(scene, settings: settings)
            let measured = (0..<height).filter { frame.pixels[$0 * width + width / 2].x > 0.5 }
            let low = try XCTUnwrap(measured.first), high = try XCTUnwrap(measured.last)
            XCTAssertEqual(measured.count, high - low + 1, "A single stripe must not split into two images.")
            XCTAssertLessThanOrEqual(abs(low - (try XCTUnwrap(expected.first))), 2)
            XCTAssertLessThanOrEqual(abs(high - (try XCTUnwrap(expected.last))), 2)
        }
    }
    #endif

    #if os(macOS)
    func testMappedTransmissionOnMetalRay() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsRaytracing,
              device.argumentBuffersSupport == .tier2, device.readWriteTextureSupport == .tier2 else {
            throw XCTSkip("No ray-tracing Metal device")
        }
        let renderer = try MetalRayRenderer()
        try checkDye { try renderer.render($0, settings: $1, samples: 8, bounces: 3) }
    }
    #endif
}
