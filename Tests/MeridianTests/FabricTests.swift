import XCTest
@testable import Meridian

final class FabricTests: XCTestCase {
    private let origin = D3(1e12, 2, -1e12)
    private let recipe = ShapeRecipe(kind: "plane", radius: 0.5, height: 1, segments: 5)

    private func stage(_ settings: ClothSettings, pitch: Float = .pi / 2) throws -> Game {
        let game = Game(terrain: false)
        try game.modelShape(recipe, as: "sheet")
        var sheet = Entity(id: "sheet", mesh: "sheet", position: origin, pitch: pitch)
        sheet.cloth = settings
        try game.upsert(sheet)
        return game
    }

    func testPresetsOverridesAndValidation() throws {
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        let legacy = try decoder.decode(ClothSettings.self, from: Data(#"{"pins":"left","bend":0.2}"#.utf8))
        XCTAssertNil(legacy.fabric)
        let legacyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(legacy)) as? [String: Any])
        XCTAssertNil(legacyJSON["fabric"])
        for preset in FabricSettings.Preset.allCases {
            let material = FabricSettings(preset: preset)
            XCTAssertTrue(material.isValid)
            let saved = try encoder.encode(material)
            XCTAssertEqual(try decoder.decode([String: String].self, from: saved), ["preset": preset.rawValue])
            XCTAssertEqual(try decoder.decode(FabricSettings.self, from: saved), material)
        }
        let json = #"{"pins":"left","fabric":{"preset":"silk","substeps":4,"selfCollision":true,"drag":0.65}}"#
        let decoded = try decoder.decode(ClothSettings.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.fabric, FabricSettings(preset: .silk, substeps: 4, selfCollision: true, drag: 0.65))
        XCTAssertEqual(try decoder.decode(ClothSettings.self, from: encoder.encode(decoded)), decoded)
        XCTAssertThrowsError(try decoder.decode(FabricSettings.self, from: Data(#"{"preset":"unknown"}"#.utf8)))
        let game = try stage(decoded)
        let original = try game.save()
        for invalid in [FabricSettings(substeps: 0), .init(substeps: 5), .init(arealDensity: 0),
                        .init(warpCompliance: -0.1), .init(weftCompliance: 1.1), .init(shearCompliance: -1),
                        .init(bendCompliance: 1001), .init(drag: 4), .init(absorbency: 4),
                        .init(friction: -1), .init(thickness: 0)] {
            var bad = game.entities["sheet"]!
            bad.cloth?.fabric = invalid
            XCTAssertThrowsError(try game.upsert(bad))
        }
        XCTAssertEqual(try game.save(), original)
    }

    private func grid(_ fabric: FabricSettings, pins: ClothSettings.Pins = .top) throws -> FabricGrid {
        let cloth = ClothGrid(try recipe.build(), recipe: recipe, scale: V3(repeating: 1),
                              settings: ClothSettings(pins: pins, fabric: fabric))
        XCTAssertTrue(cloth.links.isEmpty)
        return try XCTUnwrap(cloth.fabric)
    }

    private func solve(_ material: FabricSettings, pins: ClothSettings.Pins = .top,
                       deform: (V3) -> V3) throws -> [V3] {
        let grid = try grid(material, pins: pins)
        var particles = try recipe.build().vertices.map { v in
            let p = deform(v.position)
            return ClothMotion.Particle(point: p, prior: p)
        }
        particles.withUnsafeMutableBufferPointer { points in
            grid.solve(points, density: material.arealDensity, dt: 1 / 120) { _ in }
        }
        return particles.map(\.point)
    }

    func testDirectionalStretchShearAndCurvatureAreIndependent() throws {
        let soft = FabricSettings(warpCompliance: 1, weftCompliance: 1, shearCompliance: 1, bendCompliance: 1000)
        var warp = soft, weft = soft, shear = soft, bend = soft
        warp.warpCompliance = 0
        weft.weftCompliance = 0
        shear.shearCompliance = 0
        bend.bendCompliance = 0
        func vertical(_ p: V3) -> V3 { p + V3(0, 0, 0.25 * (p.z + 0.5)) }
        func horizontal(_ p: V3) -> V3 { p + V3(0.25 * (p.x + 0.5), 0, 0) }
        let across = try solve(weft, pins: .left, deform: horizontal)
        let down = try solve(warp, deform: vertical)
        XCTAssertLessThan(across[5].x, try solve(warp, pins: .left, deform: horizontal)[5].x - 0.04)
        XCTAssertLessThan(down[30].z, try solve(weft, deform: vertical)[30].z - 0.04)

        func skew(_ p: V3) -> V3 { p + V3(0.4 * (p.z + 0.5), 0, 0) }
        let triangles = try grid(soft).triangles
        func distortion(_ points: [V3]) -> Float {
            var angularError: Float = 0
            for t in triangles {
                let u = points[t.b] - points[t.a], v = points[t.c] - points[t.a]
                angularError += abs(dot(normalized(u), normalized(v)))
            }
            return angularError / Float(triangles.count)
        }
        XCTAssertLessThan(distortion(try solve(shear, deform: skew)), distortion(try solve(soft, deform: skew)) * 0.5)
        func pleat(_ p: V3) -> V3 {
            let row = Int(((p.z + 0.5) * 5).rounded())
            return p + V3(0, row.isMultiple(of: 2) ? 0 : 0.09, 0)
        }
        func curvature(_ points: [V3]) -> Float {
            length(points[8] - 2 * points[14] + points[20])
        }
        XCTAssertLessThan(curvature(try solve(bend, deform: pleat)), curvature(try solve(soft, deform: pleat)) * 0.25)
    }

    func testDragRespondsToDirectionDryMassAndRainLoad() throws {
        func displacement(_ material: FabricSettings, wind: V3 = V3(0, 0, 6), wetness: Float = 0) throws -> V3 {
            let game = try stage(ClothSettings(gravity: 0, fabric: material))
            game.environment.weather = Weather(wind: wind, wetness: wetness)
            game.step(ticks: 3)
            let p = try XCTUnwrap(game.clothMotion["sheet"]?.particles[32].point)
            let rest = try recipe.build().vertices[32].position
            return p - V3(Basis(game.entities["sheet"]!).rotate(D3(rest)))
        }
        let light = FabricSettings(arealDensity: 0.06, absorbency: 2)
        var heavy = light, inert = light
        heavy.arealDensity = 0.6
        inert.drag = 0
        let dry = try displacement(light)
        XCTAssertGreaterThan(dry.z, 0.01)
        XCTAssertLessThan(try displacement(heavy).z, dry.z * 0.5)
        XCTAssertLessThan(try displacement(light, wetness: 1).z, dry.z * 0.75)
        XCTAssertLessThan(abs(try displacement(light, wind: V3(6, 0, 0)).z), dry.z * 0.2)
        XCTAssertEqual(try displacement(inert).z, 0, accuracy: 0.00001)
        XCTAssertEqual(light.arealDensity(at: 1), 0.18, accuracy: 1e-6)
        XCTAssertEqual(FabricSettings(absorbency: 0).saturation(after: nil, weather: Weather(rain: 1, wetness: 1)), 0)
    }

    func testWetMovingSeamResumesExactlyAndDries() throws {
        let material = FabricSettings(preset: .wool, substeps: 3, selfCollision: true)
        let game = try stage(ClothSettings(pins: .left, fabric: material))
        try game.upsert(Entity(id: "carrier", position: origin, velocity: D3(0, 0, 1.8), spin: 0.4))
        try game.reparent("sheet", to: "carrier")
        game.environment.weather = Weather(wind: V3(2, 0.2, 4), rain: 1, wetness: 0.12)
        XCTAssertNil(game.clothSaturation("sheet"))
        game.step(ticks: 30)
        let wet = try XCTUnwrap(game.clothSaturation("sheet"))
        XCTAssertGreaterThan(wet, 0.15)
        let saved = try game.save()
        let replay = Game()
        try replay.load(saved)
        for world in [game, replay] {
            world.environment.weather = Weather(wind: V3(0, 0, 1))
            world.step(ticks: 16)
        }
        XCTAssertEqual(try game.save(), try replay.save())
        XCTAssertLessThan(try XCTUnwrap(game.clothSaturation("sheet")), wet)
        let pose = try XCTUnwrap(game.presentedEntity("sheet"))
        let points = try XCTUnwrap(game.clothMotion["sheet"]?.particles)
        let mesh = try XCTUnwrap(game.mesh("sheet"))
        for i in stride(from: 0, to: points.count, by: 6) {
            let anchor = V3(Basis(pose).rotate(D3(mesh.vertices[i].position * pose.scale)))
            XCTAssertEqual(points[i].point, anchor)
        }
        let deformed = game.clothMesh(pose, rest: mesh)
        XCTAssertTrue(deformed.topology === mesh.topology)
        XCTAssertTrue(deformed.vertices.allSatisfy { abs(length($0.normal) - 1) < 1e-5 })
        var invalid = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        var motion = try XCTUnwrap(invalid["clothMotion"] as? [String: [String: Any]])
        motion["sheet"]?["saturation"] = 2
        invalid["clothMotion"] = motion
        XCTAssertThrowsError(try replay.load(JSONSerialization.data(withJSONObject: invalid)))
        XCTAssertEqual(try game.save(), try replay.save())
    }

    func testNylonFlagKeepsItsSeamAndFluttersInCoastalWind() throws {
        let game = Game(terrain: false)
        let shape = ShapeRecipe(kind: "plane", radius: 0.85, height: 0.92, segments: 12)
        try game.modelShape(shape, as: "flag")
        var flag = Entity(id: "flag", mesh: "flag", position: origin, yaw: .pi, pitch: .pi / 2)
        flag.cloth = ClothSettings(pins: .left, damping: 0.025, fabric: .init(preset: .nylon))
        try game.upsert(flag)
        // Breakwater's prevailing wind runs toward -X. The mast is on the
        // right in world space and the cloth billows downwind from it.
        game.environment.weather = Weather(wind: V3(-3.1, 0.08, -1.32), rain: 0.45, wetness: 0.19)
        game.environment.weatherSystem = WeatherSystem(seed: 295813, gustSpeed: 5.8, gustPeriod: 3.65,
                                                       soakSeconds: 8, drySeconds: 55)
        game.step(ticks: 60)
        let first = try XCTUnwrap(game.clothMotion["flag"]?.particles.last?.point)
        game.step(ticks: 24)
        let motion = try XCTUnwrap(game.clothMotion["flag"])
        XCTAssertTrue(motion.valid(for: shape))
        let points = motion.particles.map(\.point)
        XCTAssertGreaterThan(length(try XCTUnwrap(points.last) - first), 0.005)
        let side = shape.segments + 1
        var stretch: Float = 0, reach: Float = 0
        for i in points.indices {
            if i.isMultiple(of: side) {
                XCTAssertEqual(points[i].x, shape.radius, accuracy: 1e-6)
                reach += points[i].x - points[i + side - 1].x
            } else {
                stretch = max(stretch, length(points[i] - points[i - 1]) * Float(shape.segments) / (2 * shape.radius))
            }
            if i >= side {
                stretch = max(stretch, length(points[i] - points[i - side]) * Float(shape.segments) / shape.height)
            }
        }
        XCTAssertLessThan(stretch, 1.2)
        XCTAssertGreaterThan(reach / Float(side), 0.75)
    }

    func testSubstepsKeepTheSameTickDuration() throws {
        var falls = [Float]()
        for count in [1, 2, 4] {
            let cloth = ClothSettings(damping: 0, fabric: .init(substeps: count, drag: 0))
            let game = try stage(cloth, pitch: 0)
            game.step(ticks: 15)
            let lowerEdge = try XCTUnwrap(game.clothMotion["sheet"]?.particles.last?.point)
            falls.append(-lowerEdge.y)
        }
        let freeFall: Float = 0.5 * 9.80665 * 0.25 * 0.25
        for distance in falls { XCTAssertEqual(distance, freeFall, accuracy: 0.04) }
        XCTAssertLessThan(abs(falls[0] - falls[2]), 0.03)
    }

    func testHighWindTensionReachesThePinnedEdge() throws {
        let game = Game(terrain: false)
        let flag = ShapeRecipe(kind: "plane", radius: 0.85, height: 0.92, segments: 12)
        try game.modelShape(flag, as: "flag")
        var entity = Entity(id: "flag", mesh: "flag", position: origin, yaw: .pi, pitch: .pi / 2)
        entity.cloth = ClothSettings(pins: .left, damping: 0.025, fabric: .init(preset: .nylon))
        try game.upsert(entity)
        game.environment.weather = Weather(wind: V3(0, 0, 20))
        game.step(ticks: 180)
        let state = try XCTUnwrap(game.clothReport("flag"))
        XCTAssertLessThan(state.maxWeftStrain, 0.1)
        XCTAssertLessThan(state.maxWarpStrain, 0.1)
    }

    func testStraightBorderCanBeFullyInextensible() throws {
        let material = FabricSettings(warpCompliance: 0, weftCompliance: 0, shearCompliance: 0)
        let game = try stage(ClothSettings(pins: .border, gravity: 0, fabric: material))
        game.step(ticks: 3)
        let rest = try XCTUnwrap(game.clothReport("sheet"))
        XCTAssertLessThan(rest.maxWeftStrain, 0.0001)
        XCTAssertLessThan(rest.maxWarpStrain, 0.0001)
        game.environment.weather = Weather(wind: V3(0, 0, 5))
        game.step(ticks: 24)
        XCTAssertTrue(try XCTUnwrap(game.clothMotion["sheet"]).valid(for: recipe))
    }

    func testReportIncludesRestAreaRetainedMassAndMeasuredMotion() throws {
        let material = FabricSettings(preset: .cotton, substeps: 3, arealDensity: 0.4, absorbency: 0.8)
        let game = try stage(ClothSettings(pins: .corners, fabric: material))
        var sheet = game.entities["sheet"]!
        sheet.scale = V3(2, 3, 1.25)
        try game.upsert(sheet)
        game.environment.weather = Weather(wind: V3(0, 0, 4), rain: 0.6, wetness: 0.3)
        let rest = try XCTUnwrap(game.clothReport("sheet"))
        XCTAssertNil(game.clothReport("missing"))
        XCTAssertEqual(rest.particles, 36)
        XCTAssertEqual(rest.pinned, 2)
        XCTAssertEqual(rest.substeps, 3)
        XCTAssertEqual(rest.preset, .cotton)
        XCTAssertEqual(rest.peakSpeed, 0)
        XCTAssertEqual(rest.area, 2.5)
        XCTAssertEqual(try XCTUnwrap(rest.dryMass), 1, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(rest.wetMass), 1.24, accuracy: 1e-6)
        game.step(ticks: 5)
        let active = try XCTUnwrap(game.clothReport("sheet"))
        XCTAssertGreaterThan(active.peakSpeed, 0.1)
        XCTAssertGreaterThan(active.maxWarpStrain, 0)
        XCTAssertGreaterThan(active.maxWeftStrain, 0)
        XCTAssertEqual(active.saturation, game.clothSaturation("sheet"))
        XCTAssertGreaterThan(try XCTUnwrap(active.wetMass), 1.24)
        let loaded = Game()
        try loaded.load(game.save())
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(try encoder.encode(active), try encoder.encode(loaded.clothReport("sheet")))
        let legacy = try XCTUnwrap(stage(ClothSettings(pins: .border)).clothReport("sheet"))
        XCTAssertEqual(legacy.pinned, 20)
        XCTAssertEqual(legacy.substeps, 1)
        XCTAssertNil(legacy.dryMass)
        XCTAssertNil(legacy.wetMass)
        XCTAssertNil(legacy.saturation)
    }

    func testRigidSurfaceCarriesMotionFromItsParent() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "carrier", position: origin, velocity: D3(0.25, 0, 0.4), spin: 0.75))
        try game.upsert(Entity(id: "rail", position: D3(0.5, 0, 0.25), parent: "carrier", solid: true))
        let surface = try XCTUnwrap(game.clothObstacles(center: origin, radius: 1, surfaceMotion: true).first)
        XCTAssertEqual(surface.angular, V3(0, -0.75, 0))
        XCTAssertEqual(surface.velocity.x, 0.0625, accuracy: 1e-6)
        XCTAssertEqual(surface.velocity.z, 0.775, accuracy: 1e-6)
    }

    func testTerrainContactResamplesAfterSliding() throws {
        let game = Game(terrain: true)
        let terrain = try XCTUnwrap(game.terrain)
        let anchor = D3(15, terrain.height(x: 15, z: 9) + 0.25, 9)
        try game.modelShape(recipe, as: "sheet")
        var sheet = Entity(id: "sheet", mesh: "sheet", position: anchor)
        sheet.cloth = ClothSettings(fabric: .init(preset: .wool, thickness: 0.01))
        try game.upsert(sheet)
        game.step(ticks: 40)
        let points = try XCTUnwrap(game.clothMotion["sheet"]?.particles)
        let clearances = points.dropFirst(recipe.segments + 1).map { particle in
            let p = anchor + D3(particle.point)
            return p.y - terrain.height(x: p.x, z: p.z)
        }
        XCTAssertEqual(try XCTUnwrap(clearances.min()), 0.005, accuracy: 1e-4)
    }

    func testContactFrictionAndCapsules() throws {
        var sticky = ClothMotion.Particle(point: V3(0.03, -0.08, 0), prior: .zero)
        var slick = sticky
        let projected = V3(0.03, 0, 0), travel = V3(0.01, 0, 0)
        sticky.contact(projected, surfaceStep: travel, friction: 1)
        slick.contact(projected, surfaceStep: travel, friction: 0)
        XCTAssertEqual(sticky.point.x, 0.01, accuracy: 1e-6)
        XCTAssertEqual(slick.point.x, 0.03, accuracy: 1e-6)
        XCTAssertEqual(sticky.point.y - sticky.prior.y, 0, accuracy: 1e-6)

        let material = FabricSettings(preset: .canvas, thickness: 0.01)
        let cap = CollisionCapsule(start: V3(-0.25, -0.05, 0), end: V3(0.25, -0.05, 0), radius: 0.18)
        let game = try stage(ClothSettings(gravity: 0, collisions: false, capsules: [cap], fabric: material), pitch: 0)
        game.step()
        let points = try XCTUnwrap(game.clothMotion["sheet"]?.particles)
        XCTAssertTrue(points.allSatisfy { length(cap.project($0.point, padding: 0.005) - $0.point) < 1e-5 })
        XCTAssertGreaterThan(points[14].point.y, 0.04)
    }

    func testWorldDrapeAndSelfContact() throws {
        let material = FabricSettings(preset: .canvas, thickness: 0.01)
        let game = try stage(ClothSettings(fabric: material), pitch: 0)
        try game.upsert(Entity(id: "table", position: origin - D3(0, 0.45, 0),
                               scale: V3(4, 0.2, 4), solid: true))
        game.step(ticks: 40)
        let low = try XCTUnwrap(game.clothMotion["sheet"]?.particles.map { $0.point.y }.min())
        XCTAssertEqual(low, -0.345, accuracy: 0.0001)

        let grid = try grid(material)
        var particles = try recipe.build().vertices.map { ClothMotion.Particle(point: $0.position, prior: $0.position) }
        let rest = particles.map(\.point)
        particles.withUnsafeMutableBufferPointer { grid.separateFolds($0) }
        XCTAssertEqual(particles.map(\.point), rest)
        let face = grid.triangles[0], tip = particles.count - 1
        let center = (rest[face.a] + rest[face.b] + rest[face.c]) / 3
        particles[tip] = ClothMotion.Particle(point: center - V3(0, 0.006, 0), prior: center + V3(0, 0.01, 0))
        particles.withUnsafeMutableBufferPointer { grid.separateFolds($0) }
        let surface = (particles[face.a].point + particles[face.b].point + particles[face.c].point) / 3
        XCTAssertGreaterThanOrEqual(particles[tip].point.y - surface.y, material.thickness - 1e-5)
        for i in grid.pins { XCTAssertEqual(particles[i].point, rest[i]) }
    }
}
