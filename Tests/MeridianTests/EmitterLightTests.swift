import XCTest
@_spi(MeridianShaders) @testable import Meridian

/// The lights the real-time renderers make of emitting surfaces: what one
/// delivers to a point, which shapes a surface is fitted with, and which are
/// kept when a scene has more than its budget.
final class EmitterLightTests: XCTestCase {
    private func rectangle(center: V3, u: V3, v: V3, half: V2, kind: Float = SurfaceLight.rectangle) -> SurfaceLight {
        SurfaceLight(center: V4(center, kind), u: V4(u, half.x), v: V4(v, half.y), radiance: V4(1, 1, 1, -1),
                     range: V4(0, 0, 1, 0))
    }

    /// Share of the hemisphere's cosine a light fills, by adding up many small
    /// pieces of it: the cosine at the point, the cosine at the piece and the
    /// inverse square of the distance.
    private func summed(_ corner: V3, _ u: V3, _ v: V3, normal n: V3, steps: Int = 400) -> Float {
        let face = normalized(cross(u, v)), piece = length(cross(u, v)) / Float(steps * steps)
        var total = 0.0
        for i in 0..<steps {
            for j in 0..<steps {
                let p = corner + u * ((Float(i) + 0.5) / Float(steps)) + v * ((Float(j) + 0.5) / Float(steps))
                let d2 = dot(p, p), toward = p / d2.squareRoot()
                total += Double(max(0, dot(n, toward)) * abs(dot(face, toward)) / d2 * piece)
            }
        }
        return Float(total / .pi)
    }

    func testRectangleUnderItsCentreMatchesTheClosedForm() throws {
        let light = rectangle(center: V3(0, 0, EmissionRoom.height), u: V3(1, 0, 0), v: V3(0, -1, 0), half: V2(0.5, 0.5))
        let g = try XCTUnwrap(EmitterMath.gather(light, at: .zero, normal: V3(0, 0, 1), reflected: V3(0, 0, 1)))
        let expected = EmissionRoom.lambert / (EmissionRoom.reflectance * EmissionRoom.radiance)
        XCTAssertEqual(g.form, expected, accuracy: expected * 1e-4)
        XCTAssertEqual(g.toward.z, 1, accuracy: 1e-5)
        // Its back gives nothing, and a sheet gives the same from both sides.
        XCTAssertNil(EmitterMath.gather(light, at: V3(0, 0, 5), normal: V3(0, 0, -1), reflected: V3(0, 0, -1)))
        var sheet = light
        sheet.center.w = SurfaceLight.sheet
        let behind = try XCTUnwrap(EmitterMath.gather(sheet, at: V3(0, 0, 2 * EmissionRoom.height), normal: V3(0, 0, -1),
                                                      reflected: V3(0, 0, -1)))
        XCTAssertEqual(behind.form, expected, accuracy: expected * 1e-4)
    }

    /// A rectangle seen off to one side and tilted is exact, and so is one
    /// the horizon cuts, whichever way its corners wind.
    func testRectangleOffAxisIsExactAndCutByTheHorizonIsClose() throws {
        let u = normalized(V3(1, 0.3, 0.2)), v = normalized(cross(V3(0.2, -0.4, 1), u))
        let light = rectangle(center: V3(0.8, 0.5, 1.6), u: u, v: v, half: V2(0.7, 0.4), kind: SurfaceLight.sheet)
        let corner = light.position - u * 0.7 - v * 0.4
        let n = V3(0, 0, 1)
        let g = try XCTUnwrap(EmitterMath.gather(light, at: .zero, normal: n, reflected: n))
        let exact = summed(corner, u * 1.4, v * 0.8, normal: n)
        XCTAssertEqual(g.form, exact, accuracy: exact * 0.002)

        let low = rectangle(center: V3(1.5, 0, 0.1), u: V3(0, 1, 0), v: V3(0, 0, 1), half: V2(0.6, 0.5), kind: SurfaceLight.sheet)
        let cut = try XCTUnwrap(EmitterMath.gather(low, at: .zero, normal: n, reflected: n))
        let whole = summed(V3(1.5, -0.6, -0.4), V3(0, 1.2, 0), V3(0, 0, 1), normal: n)
        XCTAssertEqual(cut.form, whole, accuracy: whole * 0.003)
        let wound = rectangle(center: V3(1.5, 0, 0.1), u: V3(0, 0, 1), v: V3(0, 1, 0), half: V2(0.5, 0.6), kind: SurfaceLight.sheet)
        XCTAssertEqual(try XCTUnwrap(EmitterMath.gather(wound, at: .zero, normal: n, reflected: n)).form, whole, accuracy: whole * 0.003)
        // A floor that runs on under a wall standing on it fills half of what the wall sees.
        let ground = rectangle(center: V3(0, 0, 0), u: V3(1, 0, 0), v: V3(0, 0, 1), half: V2(400, 400), kind: SurfaceLight.sheet)
        let wall = try XCTUnwrap(EmitterMath.gather(ground, at: V3(0, 0.5, 0), normal: V3(0, 0, 1), reflected: V3(0, 0, 1)))
        XCTAssertEqual(wall.form, 0.5, accuracy: 0.002)
    }

    func testSphereMatchesItsClosedFormAboveAndAcrossTheHorizon() throws {
        var ball = rectangle(center: V3(0, 1.2, 1.6), u: V3(1, 0, 0), v: V3(0, 1, 0), half: V2(0.5, 0.5), kind: SurfaceLight.sphere)
        let n = V3(0, 0, 1)
        let above = try XCTUnwrap(EmitterMath.gather(ball, at: .zero, normal: n, reflected: n))
        XCTAssertEqual(above.form, 0.25 / 4 * 0.8, accuracy: 1e-6)
        XCTAssertEqual(above.solid, .pi * 0.25 / 4, accuracy: 1e-6)
        // Half under the horizon: the ball's centre on it. Adding up the cap
        // of directions gives what the closed form does.
        ball.center = V4(2, 0, 0, SurfaceLight.sphere)
        let across = try XCTUnwrap(EmitterMath.gather(ball, at: .zero, normal: n, reflected: n))
        var total = 0.0
        let steps = 600, sine: Float = 0.25, cosine = (1 - sine * sine).squareRoot()
        for i in 0..<steps {
            for j in 0..<steps {
                // Even over the cap about +x.
                let z = 1 - (Float(i) + 0.5) / Float(steps) * (1 - cosine), angle = (Float(j) + 0.5) / Float(steps) * 2 * .pi
                let r = (1 - z * z).squareRoot()
                total += Double(max(0, r * sinf(angle)))
            }
        }
        let expected = Float(total) / Float(steps * steps) * 2 * (1 - cosine)
        XCTAssertEqual(across.form, expected, accuracy: expected * 0.01)
        ball.center = V4(2, 0, -0.6, SurfaceLight.sphere)
        XCTAssertNil(EmitterMath.gather(ball, at: .zero, normal: n, reflected: n))
    }

    private func power(_ set: EmitterLights) -> Float { set.lights.reduce(0) { $0 + $1.range.z } }

    func testFlatPanelBulbTubeAndBoxAreFittedWithTheirOwnShapes() throws {
        let glow = Material(color: .zero, roughness: 1, emission: V3(4, 2, 1))
        func lights(_ mesh: Mesh, scale: V3 = V3(repeating: 1)) -> [SurfaceLight] {
            let draw = Draw(mesh: mesh, material: glow, offset: V3(0, 0, -4), scale: scale)
            return EmitterLights(RenderScene(camera: Camera(), draws: [draw])).lights
        }
        let panel = lights(EmissionRoom.quad(V3(-1, -0.5, 0), V3(1, -0.5, 0), V3(1, 0.5, 0), V3(-1, 0.5, 0), normal: V3(0, 0, 1)))
        XCTAssertEqual(panel.count, 1)
        // An open sheet gives its light off both of its faces.
        XCTAssertEqual(panel[0].center.w, SurfaceLight.sheet)
        XCTAssertEqual(min(panel[0].u.w, panel[0].v.w), 0.5, accuracy: 1e-5)
        XCTAssertEqual(max(panel[0].u.w, panel[0].v.w), 1, accuracy: 1e-5)
        XCTAssertEqual(panel[0].range.z, .pi * rayLuminance(V3(4, 2, 1)) * 2 * 2, accuracy: 1e-3)
        XCTAssertLessThan(length(panel[0].color - V3(4, 2, 1)), 1e-5)

        // The unit sphere has a radius of one.
        let bulb = lights(Mesh.sphere(), scale: V3(repeating: 0.3))
        XCTAssertEqual(bulb.count, 1)
        XCTAssertEqual(bulb[0].center.w, SurfaceLight.sphere)
        XCTAssertEqual(bulb[0].u.w, 0.3, accuracy: 0.01)
        XCTAssertLessThan(length(bulb[0].position - V3(0, 0, -4)), 1e-5)

        let tube = lights(Mesh.sphere(), scale: V3(0.1, 3, 0.1))
        XCTAssertEqual(tube.count, 1)
        XCTAssertEqual(tube[0].center.w, SurfaceLight.tube)
        XCTAssertEqual(abs(tube[0].first.y), 1, accuracy: 1e-3)
        XCTAssertEqual(tube[0].v.w, 0.1, accuracy: 0.015)

        // A box is six faces, each lighting its own side only.
        let box = lights(Mesh.cube(), scale: V3(2, 1, 0.5))
        XCTAssertEqual(box.count, 6)
        XCTAssertTrue(box.allSatisfy { $0.center.w == SurfaceLight.rectangle })
        XCTAssertEqual(box.reduce(0) { $0 + $1.range.z }, .pi * rayLuminance(V3(4, 2, 1)) * 7, accuracy: 0.05)
    }

    /// A panel dark but for one corner lights from that corner, with the
    /// power of its texels and no more.
    func testMostlyDarkMapLightsFromWhereItIsBright() throws {
        let side = 64
        let pixels = (0..<(side * side)).map { i -> V4 in
            let x = i % side, y = i / side
            return x >= 48 && y < 16 ? V4(40, 10, 2, 1) : V4(0, 0, 0, 1)
        }
        var sign = Material(color: .zero, roughness: 1, emission: V3(repeating: 1))
        sign.emissionMap = try Texture2D(width: side, height: side, pixels: pixels)
        let mesh = EmissionRoom.quad(V3(-2, -2, 0), V3(2, -2, 0), V3(2, 2, 0), V3(-2, 2, 0), normal: V3(0, 0, 1))
        let set = EmitterLights(RenderScene(camera: Camera(), draws: [Draw(mesh: mesh, material: sign, offset: V3(0, 0, -6))]))
        XCTAssertGreaterThanOrEqual(set.lights.count, 1)
        // The bright corner is u in 0.75...1 and v in 0...0.25: x in 1...2, y in -2...-1.
        var centre = V3.zero
        for light in set.lights { centre += light.position * (light.range.z / power(set)) }
        XCTAssertEqual(centre.x, 1.5, accuracy: 0.1)
        XCTAssertEqual(centre.y, -1.5, accuracy: 0.1)
        XCTAssertEqual(set.lights.count, 1, "An evenly lit corner is one light")
        XCTAssertEqual(power(set), .pi * rayLuminance(V3(40, 10, 2)) * 1 * 2, accuracy: power(set) * 0.03)
        let brightest = try XCTUnwrap(set.lights.max { $0.range.z < $1.range.z })
        XCTAssertLessThan(max(brightest.u.w, brightest.v.w), 0.75)
        XCTAssertEqual(brightest.color.x / brightest.color.z, 20, accuracy: 0.5)
    }

    /// A narrow piece of a large mapped sign is many texels of its tile
    /// wide for each cell the map is read in. Every texel a cell lies over
    /// takes its light: no texel inside the lit part of a row is a hole
    /// between two lit ones. Sixteen points a cell left most columns empty,
    /// and the wall beside the sign drew those gaps as streaks.
    func testNarrowMappedPieceCoversEveryTexelOfItsTile() throws {
        let width = 256, height = 64
        let pixels = (0..<(width * height)).map { i -> V4 in
            let x = i % width
            // Two glowing bars across a dark sign, like the strokes of a neon letter.
            return (40..<56).contains(x) || (180..<200).contains(x) ? V4(6, 9, 10, 1) : V4(0.02, 0.02, 0.02, 1)
        }
        var sign = Material(color: .zero, roughness: 1, emission: V3(repeating: 1))
        sign.emissionMap = try Texture2D(width: width, height: height, pixels: pixels)
        let mesh = EmissionRoom.quad(V3(-1.6, -0.4, 0), V3(1.6, -0.4, 0), V3(1.6, 0.4, 0), V3(-1.6, 0.4, 0), normal: V3(0, 0, 1))
        let set = EmitterLights(RenderScene(camera: Camera(), draws: [Draw(mesh: mesh, material: sign, offset: V3(0, 0, -6))]))
        let tiles = set.tiles.compactMap { $0 }
        XCTAssertGreaterThanOrEqual(tiles.count, 1)
        let side = EmitterTile.side
        for (k, tile) in tiles.enumerated() {
            let texels = tile.levels[0].map { rayLuminance(V3($0.x, $0.y, $0.z)) }
            var holes = 0
            for y in 0..<side {
                for x in 1..<(side - 1) {
                    let here = texels[y * side + x], left = texels[y * side + x - 1], right = texels[y * side + x + 1]
                    if min(left, right) > 0.2, here < 0.25 * min(left, right) { holes += 1 }
                }
            }
            XCTAssertEqual(holes, 0, "tile \(k) has texels its cells left empty")
        }
    }

    private func row(_ count: Int, budget: Int = EmitterLights.most) -> RenderScene {
        let ball = Mesh.sphere()
        let draws = (0..<count).map { i in
            Draw(mesh: ball, material: Material(color: .zero, emission: V3(repeating: 1 + Float(i % 5))),
                 offset: V3(Float(i) * 0.7 - 10, 0, -6 - Float(i % 3)), scale: V3(repeating: 0.2))
        }
        var scene = RenderScene(camera: Camera(), draws: draws)
        scene.emitterBudget = budget
        return scene
    }

    func testOverBudgetKeepsTheStrongestMergesTheRestAndLosesNoPower() throws {
        let few = EmitterLights(row(20))
        XCTAssertEqual(few.report, EmitterReport(found: 20, kept: 20, merged: 0, shadowed: EmitterLights.shadowed))
        let scene = row(50)
        let set = EmitterLights(scene)
        XCTAssertEqual(set.report, EmitterReport(found: 50, kept: 32, merged: 26, shadowed: EmitterLights.shadowed))
        XCTAssertEqual(set.lights.count, 32)
        XCTAssertEqual(set.lights, EmitterLights(scene).lights)
        XCTAssertEqual(set.slots, EmitterLights(scene).slots)
        XCTAssertEqual(scene.emitterReport, set.report)
        var all = scene
        all.emitterBudget = 1000
        XCTAssertEqual(EmitterLights(all).report.kept, 32)
        // Every watt is still given off, by its own light or a merged one.
        // A ball of radius 0.2 gives off π times its radiance times its area.
        func watts(_ i: Int) -> Float {
            let area: Float = 4 * .pi * 0.04
            return .pi * (1 + Float(i % 5)) * area
        }
        var single: Float = 0
        for i in 0..<50 { single += watts(i) }
        XCTAssertEqual(power(set), single, accuracy: single * 0.02)
        // Kept lights stay in scene order and outrank every merged one by power over distance.
        func score(_ light: SurfaceLight) -> Float {
            let d = max(0, length(light.position) - light.u.w)
            return light.range.z / (1 + d * d)
        }
        let kept = set.lights.prefix(24), merged = set.lights.suffix(8)
        XCTAssertTrue(merged.allSatisfy { $0.center.w == SurfaceLight.sphere && $0.radiance.w < 0 })
        let weakest = try XCTUnwrap(kept.map(score).min())
        let alone = scene.draws.enumerated().filter { item in
            !kept.contains { length($0.position - item.element.offset) < 1e-3 }
        }
        XCTAssertEqual(alone.count, 26)
        for item in alone {
            let d = max(0, length(item.element.offset) - 0.2)
            XCTAssertLessThanOrEqual(watts(item.offset) / (1 + d * d), weakest * 1.02)
        }

        var small = scene
        small.emitterBudget = 8
        XCTAssertEqual(EmitterLights(small).report, EmitterReport(found: 50, kept: 8, merged: 44, shadowed: EmitterLights.shadowed))
        XCTAssertEqual(power(EmitterLights(small)), single, accuracy: single * 0.02)
        small.emitterBudget = 0
        XCTAssertTrue(EmitterLights(small).isEmpty)
        XCTAssertEqual(EmitterLights(small).report, EmitterReport())
    }

    func testEmitterTakesNoLightFromItselfAndTheLargestFewCastShadows() throws {
        let scene = row(6)
        let set = EmitterLights(scene)
        XCTAssertEqual(set.slots.count, EmitterLights.shadowed)
        XCTAssertEqual(set.lights.filter { $0.radiance.w >= 0 }.count, EmitterLights.shadowed)
        for (i, draw) in scene.draws.enumerated() { XCTAssertEqual(set.own(draw), 1 << UInt32(i)) }
        XCTAssertEqual(set.own(Draw(mesh: Mesh.cube(), material: Material(), offset: .zero)), 0)
        // A mirrored view asks for none.
        XCTAssertTrue(EmitterLights(scene, shadows: false).slots.isEmpty)
        // The shadowed ones are those that give the eye most.
        let ranked = scene.draws.indices.sorted { a, b in
            func score(_ i: Int) -> Float { (1 + Float(i % 5)) / (1 + powf(max(0, length(scene.draws[i].offset) - 0.2), 2)) }
            return score(a) > score(b)
        }
        XCTAssertEqual(Set(set.slots.map(\.draw)), Set(ranked.prefix(EmitterLights.shadowed)))
    }

    /// Each frame reads the entity as it stands: where it is, its emission
    /// and strength, and whether its glow is to light the scene.
    func testLightsFollowTheEntityEachFrameAndTheSwitches() throws {
        let game = Game(terrain: false)
        var lamp = Entity(id: "lamp", mesh: "sphere", position: D3(0, 2, -5), scale: V3(repeating: 0.4), emission: V3(2, 1, 0.5))
        try game.upsert(lamp)
        try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, -5), scale: V3(10, 1, 10)))
        func set() -> EmitterLights { EmitterLights(game.scene(from: Camera(), aspect: 1)) }
        let first = try XCTUnwrap(set().lights.first)
        XCTAssertEqual(set().lights.count, 1)
        XCTAssertLessThan(length(first.position - V3(0, 2, -5)), 1e-5)
        XCTAssertLessThan(length(first.color - V3(2, 1, 0.5)), 1e-5)

        lamp.position = D3(3, 1, -4)
        lamp.emission = V3(0, 1, 3)
        lamp.emissionStrength = 2.5
        try game.upsert(lamp)
        let moved = try XCTUnwrap(set().lights.first)
        XCTAssertLessThan(length(moved.position - V3(3, 1, -4)), 1e-5)
        XCTAssertLessThan(length(moved.color - V3(0, 2.5, 7.5)), 1e-5)
        XCTAssertEqual(moved.range.z / first.range.z, rayLuminance(V3(0, 2.5, 7.5)) / rayLuminance(V3(2, 1, 0.5)), accuracy: 1e-3)

        lamp.emissionLight = false
        try game.upsert(lamp)
        XCTAssertTrue(set().isEmpty)
        XCTAssertEqual(game.scene(from: Camera(), aspect: 1).draws.first { $0.material.emission != .zero }?.material.emission,
                       V3(0, 2.5, 7.5), "The surface still glows")
        // A fixture's own light stands in for its glow until the entity says otherwise.
        lamp.emissionLight = nil
        lamp.light = PointLight(position: .zero, intensity: 4, radius: 5)
        try game.upsert(lamp)
        XCTAssertFalse(lamp.lightsFromEmission)
        XCTAssertTrue(set().isEmpty)
        lamp.emissionLight = true
        try game.upsert(lamp)
        XCTAssertEqual(set().lights.count, 1)

        game.environment.emitterBudget = 0
        XCTAssertTrue(set().isEmpty)
        game.environment.emitterBudget = nil
        XCTAssertEqual(set().lights.count, 1)
        game.environment.emitterBudget = 33
        XCTAssertFalse(game.environment.isValid)
        let stored = try JSONDecoder().decode(Entity.self, from: JSONEncoder().encode(lamp))
        XCTAssertEqual(stored.emissionLight, true)
    }
}
