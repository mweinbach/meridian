import XCTest
@testable import Meridian
#if canImport(MetalKit)
import func Metal.MTLCreateSystemDefaultDevice
#endif

final class CharacterRenderingTests: XCTestCase {
    func testTravelerTextureResidencyAcrossReverseShotsAndLeavingPlay() throws {
        let game = Game(terrain: false)
        game.setView(.firstPerson, at: .zero)
        XCTAssertTrue(game.scene().residentTextures.isEmpty)
        try game.setCutscene(Cutscene(duration: 12, cameras: [.init(tick: 0, position: D3(0, 1, 3))]), named: "Reverse")
        let live = game.scene()
        XCTAssertEqual(live.residentTextures.count, 3)
        XCTAssertTrue(live.allDraws.isEmpty)
        try game.playCutscene("Reverse")
        let reverse = game.scene()
        XCTAssertTrue(reverse.allDraws.contains { $0.material.albedo === live.residentTextures[0] })
        game.stopCutscene()
        game.setView(.fly)
        XCTAssertTrue(game.scene().residentTextures.isEmpty)
    }

    private func groom(count: Int = 12, hair: HairSettings = HairSettings()) throws -> Game {
        let game = Game(terrain: false)
        let shape = ShapeRecipe(kind: "hair", radius: 0.08, height: 0.42, thickness: 0.018, segments: count,
                                profile: [V2(0.02, 0), V2(0.08, -0.02)])
        try game.modelShape(shape, as: "locks")
        var tuft = Entity(id: "mane", mesh: "locks", position: D3(0, 0, -1), color: V3(0.22, 0.047, 0.009))
        tuft.hair = hair
        try game.upsert(tuft)
        game.environment.weather = Weather(wind: V3(6, 0, 0.5))
        return game
    }

    func testPinnedGuidesConserveLengthsAndSurviveSkippedRenders() throws {
        let game = try groom()
        game.step(ticks: 80)
        let rig = try XCTUnwrap(game.groomRigs["locks"])
        let particles = try XCTUnwrap(game.groomMotion["mane"]?.particles)
        XCTAssertEqual(particles.count, 12 * GroomRig.knots)
        for i in particles.indices {
            if i.isMultiple(of: GroomRig.knots) { XCTAssertEqual(particles[i].point, rig.points[i]) }
            else { XCTAssertEqual(length(particles[i].point - particles[i - 1].point), rig.lengths[i], accuracy: 0.00001) }
        }
        XCTAssertGreaterThan(length(particles.last!.point - rig.points.last!), 0.01)
        let bind = rig.rest, posed = game.scene().allDraws[0].mesh
        XCTAssertTrue(bind.topology === posed.topology)
        XCTAssertEqual(posed.vertices.count, bind.vertices.count)
        var same: [V3: V3] = [:]
        for (i, vertex) in posed.vertices.enumerated() {
            XCTAssertEqual(length(vertex.normal), 1, accuracy: 0.00001)
            let rest = bind.vertices[i]
            if rig.recipe.hairWeight(at: i, uv: rest.uv) == 0 { XCTAssertEqual(vertex.position, rest.position) }
            if let old = same.updateValue(vertex.position, forKey: rest.position) { XCTAssertEqual(old, vertex.position) }
        }
        let copy = Game()
        try copy.load(game.save())
        for _ in 0..<6 { game.step(); _ = game.scene() }
        copy.step(ticks: 6)
        XCTAssertEqual(try copy.save(), try game.save())
        XCTAssertEqual(copy.scene().allDraws[0].mesh.vertices.last?.position, game.scene().allDraws[0].mesh.vertices.last?.position)
    }

    func testCapsulesDeflectParticlesAndInvalidSettingsLeaveStateAlone() throws {
        let cap = HairCapsule(start: V3(0, 0.05, -0.04), end: V3(0, 0.05, 0.04), radius: 0.065)
        let game = try groom(hair: HairSettings(capsules: [cap]))
        game.step(ticks: 30)
        let state = try XCTUnwrap(game.groomMotion["mane"]?.particles)
        for (i, particle) in state.enumerated() where !i.isMultiple(of: GroomRig.knots) {
            let p = particle.point
            XCTAssertGreaterThanOrEqual(length(p - V3(0, 0.05, max(-0.04, min(p.z, 0.04)))), 0.06499)
        }
        let before = try game.save()
        var bad = try XCTUnwrap(game.entities["mane"])
        bad.hair?.damping = 1.5
        XCTAssertThrowsError(try game.upsert(bad))
        XCTAssertThrowsError(try game.modelShape(ShapeRecipe(kind: "box"), as: "locks"))
        XCTAssertEqual(try game.save(), before)
    }

    func testGroomDetailLowersUploadCostAndDoesNotChangeSimulation() throws {
        let game = try groom(count: 24)
        game.step(ticks: 10)
        let near = game.scene().allDraws[0]
        XCTAssertEqual(near.material.kind, .hair)
        XCTAssertTrue(near.mesh === game.scene().allDraws[0].mesh)
        let before = try game.save()
        game.camera.position.z = 14
        let mid = game.scene().allDraws[0]
        game.camera.position.z = 80
        let far = game.scene().allDraws[0]
        XCTAssertEqual(near.mesh.indices.count * 3, mid.mesh.indices.count * 7)
        XCTAssertEqual(near.mesh.vertices.count, far.mesh.vertices.count * 7)
        XCTAssertTrue(far.mesh.vertices.allSatisfy { length($0.normal).isFinite })
        game.camera.position.z = 0
        XCTAssertEqual(try game.save(), before)
    }

    func testCoveragePreservingMipsAndNormalVariance() throws {
        var pixels = [V4](repeating: V4(0, 1, 0, 0), count: 64)
        for row in 0..<8 { for col in 0..<3 { pixels[row * 8 + col] = V4(1, 0, 0, 1) } }
        let ordinary = try Texture2D(width: 8, height: 8, pixels: pixels)
        let boosted = ordinary.preservingCoverage(at: 0.7)
        XCTAssertEqual(boosted.levels[0].pixels, pixels)
        for level in boosted.levels.dropFirst() {
            for color in level.pixels where color.w > 0 {
                XCTAssertEqual(color.x, 1, accuracy: 0.00001)
                XCTAssertEqual(color.y, 0)
            }
        }
        let coords = SoftwareUV(uv: .zero, dx: .zero, dy: .zero)
        var surface = SoftwareSurface(Material(roughness: 0.1), V3(0, 1, 0), coords)
        surface.filterNormal(V3(0.5, 0.5, 1))
        XCTAssertEqual(surface.roughness, 0.1, accuracy: 0.00001)
        surface.filterNormal(V3(0.5, 0.5, 0.6))
        XCTAssertGreaterThan(surface.roughness, 0.4)
    }

    func testSkinWrapMaskAndHairLobesRespectStrandDirection() throws {
        let n = V3(0, 0, 1), base = V3(repeating: 0.45)
        let skin = CharacterLighting(kind: .skin, mask: 1)
        let rim = skin.response(.zero, base: base, normal: n, view: n, light: V3(1, 0, 0), roughness: 0.5)
        XCTAssertGreaterThan(rim.x, rim.y)
        XCTAssertGreaterThan(rim.y, rim.z)
        let off = CharacterLighting(kind: .skin, mask: 0)
        XCTAssertEqual(off.response(base, base: base, normal: n, view: n, light: -n, roughness: 0.5), base)
        var hair = CharacterLighting(kind: .hair, mask: 1)
        let light = normalized(V3(1, 0, 1))
        hair.orient(V3(0, 1, 0), normal: n)
        let transverse = hair.response(.zero, base: base, normal: n, view: n, light: light, roughness: 0.25)
        hair.orient(V3(1, 0, 0), normal: n)
        let longitudinal = hair.response(.zero, base: base, normal: n, view: n, light: light, roughness: 0.25)
        XCTAssertGreaterThan(transverse.x, longitudinal.x * 1.3)
        let game = Game(terrain: false)
        game.setView(.thirdPerson, at: .zero)
        let kinds = game.scene().allDraws.map(\.material.kind)
        XCTAssertTrue(kinds.contains(.hair))
        XCTAssertTrue(kinds.contains(.skin))
    }

    func testProfilesRenderDistinctFiniteLighting() throws {
        let game = Game(terrain: false)
        let settings = try RenderSettings(width: 64, height: 48)
        var person = Entity(id: "face", mesh: "sphere", position: D3(0, 0, -1.25),
                            color: V3(0.52, 0.22, 0.13), roughness: 0.38)
        game.environment.sunDirection = normalized(V3(1, 0.1, 0.1))
        var scenes: [RenderScene] = []
        for profile in [ShadingModel.standard, .skin, .hair, .fabric] {
            person.shading = profile
            try game.upsert(person)
            scenes.append(game.scene())
        }
        game.environment.weather = Weather(wetness: 1)
        scenes.append(game.scene())
        func compare(_ render: (RenderScene) throws -> HDRFrame) throws {
            let frames = try scenes.map(render)
            for (a, b) in zip(frames, frames.dropFirst()) {
                XCTAssertTrue(a.pixels.allSatisfy { length($0).isFinite })
                let error = zip(a.pixels, b.pixels).reduce(Float(0)) { $0 + length($1.0 - $1.1) }
                XCTAssertGreaterThan(error, 0.1)
            }
        }
        let software = SoftwareRenderer()
        try compare { software.render($0, settings: settings) }
        let rays = RayRenderer()
        try compare { try rays.render($0, settings: settings, samples: 1, bounces: 1) }
        #if canImport(MetalKit)
        if let gpu = MTLCreateSystemDefaultDevice() {
            let raster = try MetalRenderer()
            try compare { try raster.render($0, settings: settings) }
            if gpu.supportsRaytracing {
                let path = try MetalRayRenderer()
                try compare { try path.render($0, settings: settings, samples: 1, bounces: 1) }
            }
        }
        #endif
    }
}
