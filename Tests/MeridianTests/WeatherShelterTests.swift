import XCTest
@testable import Meridian

final class WeatherShelterTests: XCTestCase {
    private let storm = Weather(wind: V3(-3.1, 0.08, -1.32), rain: 1, wetness: 0.68)

    private func room(at center: D3, scale: V3 = V3(5.28, 3.1, 6.55)) -> Entity {
        var room = Entity(id: "interior", position: center, scale: scale, hidden: true)
        room.reverb = ReverbZone(blend: 0.86, outdoorGain: 0.48, shelter: true)
        return room
    }

    private func rain(_ game: Game) -> Mesh? {
        game.scene(indirect: false).allDraws.first { $0.material.kind == .rain }?.mesh
    }

    func testBoathouseStopsStreaksInsideAndKeepsRainThroughTheDoorway() throws {
        let game = Game(terrain: false)
        let eye = D3(-6.55, 1.55, -8.7)
        game.camera = Camera(position: eye, yaw: .pi / 2)
        game.environment.weather = Weather(wind: storm.wind, rain: 0.45, wetness: 0.19)
        game.environment.weatherSystem = WeatherSystem(seed: 295813, gustSpeed: 5.8, gustPeriod: 3.65,
                                                       soakSeconds: 8, drySeconds: 55)
        try game.upsert(room(at: eye))
        // An open east wall with solid jambs and no collider across the doorway.
        for side in [-1.0, 1.0] {
            try game.upsert(Entity(id: side > 0 ? "south" : "north", position: eye + D3(2.735, 0, side * 2.132),
                                   scale: V3(0.238, 3.11, 2.508), solid: true))
            try game.upsert(Entity(id: side > 0 ? "east roof" : "west roof",
                                   position: eye + D3(side * 1.53178, 2.42739, 0),
                                   scale: V3(3.68981, 0.13, 7.53), hidden: true, solid: true,
                                   roll: -Float(side) * 0.54774))
        }
        try game.upsert(Entity(id: "lintel", position: eye + D3(2.734, 1.296, 0),
                               scale: V3(0.236, 0.632, 1.775), solid: true))
        try game.upsert(Entity(id: "floor", position: eye - D3(0, 1.65, 0), scale: V3(30, 0.2, 30), solid: true))
        for _ in 0..<3 {
            game.step(ticks: 9)
            let mesh = try XCTUnwrap(rain(game))
            XCTAssertTrue(mesh === rain(game))
            let points = mesh.vertices.map(\.position)
            XCTAssertFalse(points.contains { abs($0.x) < 2.64 && abs($0.y) < 1.55 && abs($0.z) < 3.275 })
            // Project exterior drops onto the open doorway in the plane of
            // the jambs. A camera-wide switch would leave this aperture empty.
            let through = points.filter { p in
                guard p.x > 3.2 && p.x < 8 else { return false }
                let crossing = p * (2.735 / p.x)
                return abs(crossing.z) < 0.81 && abs(crossing.y) < 0.85
            }
            XCTAssertGreaterThan(through.count, 6)
        }
        XCTAssertTrue(game.weatherReport.sheltered)
        XCTAssertEqual(game.weatherReport.rain, 0)
        XCTAssertEqual(game.weatherReport.wind, .zero)
        XCTAssertEqual(game.weatherReport.gust, .zero)
        XCTAssertEqual(game.weatherReport.wetness, 0)
        XCTAssertEqual(game.scene().weather?.rain, 0.45)
        XCTAssertEqual(SoundScene(game).rain, 0.45 * 0.22, accuracy: 1e-6)
        let outside = eye + D3(2.8, 0, 0)
        XCTAssertNotNil(game.room(at: outside))
        XCTAssertEqual(game.room(at: outside)?.shelter, false)
        XCTAssertEqual(game.weather(at: outside), game.currentEnvironment.weather)

        // Compare the same storm with and without only its particle draw.
        // Holding the sky and surface lighting fixed isolates visible rain.
        let settings = try RenderSettings(width: 320, height: 180)
        func visibleDropsInAperture() -> Int {
            let scene = game.scene(indirect: false)
            func pixels(_ draws: [Draw]) -> [V3] {
                var frame = RenderScene(camera: scene.camera, draws: draws, weather: scene.weather)
                frame.cloudCover = scene.cloudCover
                return SoftwareRenderer().render(frame, settings: settings).pixels
            }
            let wet = pixels(scene.allDraws), clear = pixels(scene.allDraws.filter { $0.material.kind != .rain })
            var changed = 0
            for y in 50..<130 {
                for x in 120..<200 {
                    let i = y * 320 + x
                    if length(wet[i] - clear[i]) > 0.0001 { changed += 1 }
                }
            }
            return changed
        }
        XCTAssertGreaterThan(visibleDropsInAperture(), 0)
        try game.upsert(Entity(id: "door", position: eye + D3(2.63, 0, 0), scale: V3(0.1, 3, 2)))
        XCTAssertEqual(visibleDropsInAperture(), 0)
    }

    func testWindDrivenTailsAndSplashEdgesCannotCrossThinWalls() {
        let zone = WeatherShelter(room(at: .zero, scale: V3(0.15, 2, 2)), relativeTo: .zero)
        XCTAssertTrue(zone.intersects(V3(-0.2, 0, 0), V3(0.2, 0.1, 0), radius: 0.001))
        XCTAssertTrue(zone.intersects(V3(0.08, 0, 0), V3(0.12, 0.1, 0), radius: 0.01))
        XCTAssertFalse(zone.intersects(V3(0.09, 0, 0), V3(0.12, 0.1, 0), radius: 0.01))
    }

    func testOptInAndPausedEditsInvalidateOnlyTheRelevantRainGeometry() throws {
        let game = Game(terrain: false)
        game.environment.weather = storm
        let initial = try XCTUnwrap(rain(game))
        var booth = room(at: .zero, scale: V3(repeating: 30))
        try game.upsert(booth)
        XCTAssertNil(rain(game))
        XCTAssertTrue(game.remove(booth.id))
        XCTAssertEqual(try XCTUnwrap(rain(game)).vertices.map(\.position), initial.vertices.map(\.position))
        booth.reverb?.shelter = false
        try game.upsert(booth)
        XCTAssertEqual(game.weather(at: .zero), storm)
        XCTAssertEqual(try XCTUnwrap(rain(game)).vertices.map(\.position), initial.vertices.map(\.position))
        let legacy = try JSONDecoder().decode(ReverbZone.self, from: Data(#"{"wet":0.25}"#.utf8))
        XCTAssertFalse(legacy.shelter)
        let stored = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any]
        XCTAssertNil(stored?["shelter"])
    }

    func testOrientedShelterFollowsItsParentAtLargeCoordinatesAndReloads() throws {
        let game = Game(terrain: false)
        let eye = D3(1e12, 4, -1e12)
        game.camera.position = eye
        game.environment.weather = storm
        var parent = Entity(id: "carrier", position: eye, scale: V3(1.5, 2, 0.9), yaw: .pi / 2, hidden: true)
        try game.upsert(parent)
        var booth = room(at: .zero, scale: V3(2, 2, 6))
        booth.parent = parent.id
        try game.upsert(booth)
        XCTAssertTrue(game.isWeatherSheltered(at: eye + D3(2.1, 0, 0)))
        XCTAssertFalse(game.isWeatherSheltered(at: eye + D3(0, 0, 2.1)))
        let mesh = try XCTUnwrap(rain(game))
        XCTAssertFalse(mesh.vertices.contains { p in
            abs(p.position.x) < 2.69 && abs(p.position.y) < 1.99 && abs(p.position.z) < 1.49
        })
        let copy = Game()
        try copy.load(game.save())
        XCTAssertTrue(copy.isWeatherSheltered(at: eye))
        XCTAssertEqual(try XCTUnwrap(rain(copy)).vertices.map(\.position), mesh.vertices.map(\.position))
        parent.position.x += 20
        try game.upsert(parent)
        XCTAssertFalse(game.isWeatherSheltered(at: eye))
        XCTAssertTrue(game.isWeatherSheltered(at: parent.position))
        XCTAssertFalse(mesh === rain(game))
    }

    func testIndoorHairFabricAndGarmentStayDryRegardlessOfCamera() throws {
        let game = Game(terrain: false)
        game.camera.position = D3(8, 1, 0)
        game.environment.weather = Weather(wind: V3(5, 0, 4), rain: 1, wetness: 0.6)
        // The root pivot lies below the volume. The garment band, hair and
        // cloth are inside it, and must be sampled at their own positions.
        let shelter = room(at: D3(0, 1.2, 0), scale: V3(4, 1.6, 4))
        try game.upsert(shelter)
        let hair = ShapeRecipe(kind: "hair", radius: 0.08, height: 0.42, thickness: 0.018, segments: 4,
                               profile: [V2(0.02, 0), V2(0.08, -0.02)])
        try game.modelShape(hair, as: "locks")
        try game.modelShape(ShapeRecipe(kind: "plane", radius: 0.25, height: 0.45, segments: 4), as: "sheet")
        let tube = try ShapeRecipe(kind: "cylinder", radius: 0.2, height: 0.2, segments: 20).build()
        var vertices = tube.vertices
        for i in vertices.indices { vertices[i].position.y += 0.9 }
        let coat = Model.Part(mesh: Mesh(vertices: vertices, indices: tube.indices), material: Material())
        game.register(model: Model(parts: [coat]), as: "coat")
        for id in ["in", "out"] {
            var actor = Entity(id: id, mesh: "coat", position: D3(id == "in" ? 0 : 8, 0, 0))
            actor.garment = GarmentSettings(parts: [0], pinY: 1.01, hemY: 0.79)
            try game.upsert(actor)
            var tuft = Entity(id: id + "Hair", mesh: "locks", position: D3(0, 1.6, 0), parent: id)
            tuft.hair = HairSettings(gravity: 0)
            try game.upsert(tuft)
            var sheet = Entity(id: id + "Cape", mesh: "sheet", position: D3(0, 1, 0), parent: id, pitch: .pi / 2)
            sheet.cloth = ClothSettings(gravity: 0, fabric: .init(preset: .cotton))
            try game.upsert(sheet)
        }
        XCTAssertEqual(game.clothReport("inCape")?.saturation, 0)
        game.step(ticks: 24)
        XCTAssertEqual(game.clothSaturation("inCape"), 0)
        XCTAssertGreaterThan(try XCTUnwrap(game.clothSaturation("outCape")), 0.6)
        XCTAssertEqual(game.garments.motion["in"]?.saturation, 0)
        XCTAssertGreaterThan(try XCTUnwrap(game.garments.motion["out"]?.saturation), 0.6)
        let rest = try XCTUnwrap(game.groomRigs["locks"]?.points.last)
        let inside = try XCTUnwrap(game.groomMotion["inHair"]?.particles?.last?.point)
        let outside = try XCTUnwrap(game.groomMotion["outHair"]?.particles?.last?.point)
        XCTAssertLessThan(length(inside - rest), 0.0001)
        XCTAssertGreaterThan(length(outside - rest), 0.005)
        XCTAssertTrue(game.remove(shelter.id))
        game.step(ticks: 10)
        let wet = try XCTUnwrap(game.clothSaturation("inCape"))
        XCTAssertGreaterThan(wet, 0)
        try game.upsert(shelter)
        game.step(ticks: 10)
        let drying = try XCTUnwrap(game.clothSaturation("inCape"))
        XCTAssertGreaterThan(drying, 0)
        XCTAssertLessThan(drying, wet)
    }

    func testFootstepsUseTheContactPointAndPreserveWaterSurfaces() throws {
        let game = Game(terrain: false)
        game.environment.weather = storm
        try game.upsert(room(at: D3(0, 1.55, 0)))
        var deck = Entity(id: "deck", position: D3(0, -0.5, 0), scale: V3(25, 1, 25), solid: true, surface: .wood)
        try game.upsert(deck)
        func step(at x: Double) throws -> Float {
            game.setView(.firstPerson, at: D3(x, 0, 0))
            game.step(Input(move: V3(0, 0, 4)))
            return try XCTUnwrap(game.lastFootfall?.wetness)
        }
        XCTAssertEqual(try step(at: 0), 0)
        XCTAssertEqual(try step(at: 6), storm.wetness)
        deck.surface = .water
        try game.upsert(deck)
        XCTAssertEqual(try step(at: 0), 1)
    }
}
