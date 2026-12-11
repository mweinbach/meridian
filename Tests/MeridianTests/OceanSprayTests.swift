import XCTest
@testable import Meridian

final class OceanSprayTests: XCTestCase {
    private func crossing(_ amount: Float? = 1, count: Int = 1) throws -> Game {
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(height: 0, spray: amount)
        game.environment.weather = Weather(wind: V3(2, 0, -0.5))
        game.camera.position = D3(0, 1, 4)
        for i in 0..<count {
            let p = D3(0, 0, -2 * Double(i))
            try game.upsert(Entity(id: "Float \(i)", position: p, velocity: D3(2, 0, 0),
                                   body: Body(shape: .sphere, buoyancy: 2)))
        }
        return game
    }

    func testOffByDefaultAndNoHistoryWhenDisabled() throws {
        XCTAssertFalse(Ocean(spray: -0.1).isValid)
        XCTAssertFalse(Ocean(spray: 1.01).isValid)
        let game = try crossing(nil)
        game.step(ticks: 5)
        XCTAssertTrue(game.oceanSpray.isEmpty)
        XCTAssertFalse(String(decoding: try game.save(), as: UTF8.self).contains("spray"))
        game.environment.ocean?.spray = 1
        game.step(ticks: 5)
        XCTAssertFalse(game.oceanSpray.isEmpty)
        let airborne = game.oceanSpray
        game.environment.ocean?.spray = 0.7
        XCTAssertEqual(game.oceanSpray, airborne)
        game.environment.ocean?.spray = 0
        XCTAssertTrue(game.oceanSpray.isEmpty)
        XCTAssertFalse(String(decoding: try game.save(), as: UTF8.self).contains("oceanSpray"))
    }

    func testRotatingRimLaunchesOnPlungingSideOnlyAtWaterline() throws {
        let field = WaveField(Ocean(height: 0), anchor: .zero, seconds: 0)
        var hull = RigidBody(Entity(id: "Float", position: .zero, roll: 0.23, body: Body(buoyancy: 2)))
        func launch() -> HullSplash? {
            HullSplash.launch(hull, rounded: true, field: field, tick: 2, wind: .zero)
        }
        XCTAssertNil(launch())
        hull.motion.angular.z = -2.6
        let splash = try XCTUnwrap(launch())
        XCTAssertGreaterThan(splash.point.x, 0.3)
        XCTAssertEqual(splash.point.y, 0, accuracy: 1e-6)
        let local = hull.basis.inverse(splash.point)
        XCTAssertEqual(hypot(local.x, local.z), 0.5, accuracy: 1e-5)
        hull.motion.angular.z = 2.6
        XCTAssertLessThan(try XCTUnwrap(launch()).point.x, -0.3)
        for y in [-1.0, 1.0] {
            hull.position.y = y
            XCTAssertNil(launch())
        }
    }

    func testSprayFollowsGravityWindAndActualImpact() throws {
        let game = try crossing()
        game.step(ticks: 7)
        let splash = try XCTUnwrap(game.oceanSpray.last)
        XCTAssertGreaterThan(splash.outward.x, 0.65)
        XCTAssertEqual(splash.point.y, 0, accuracy: 0.0001)
        let first = splash.flight(V3(0, 1, 0), drag: 1, time: 0.05)
        let last = splash.flight(V3(0, 1, 0), drag: 1, time: 0.3)
        XCTAssertGreaterThan(first.position.y, 0)
        XCTAssertLessThan(last.position.y, 0)
        XCTAssertGreaterThan(last.velocity.x, first.velocity.x)
        XCTAssertLessThan(last.velocity.z, 0)
        let draw = try XCTUnwrap(game.oceanSprayDraw(camera: game.camera))
        XCTAssertTrue(draw.mesh.vertices.contains { $0.position.y > -0.98 })
        XCTAssertTrue(draw.mesh.vertices.allSatisfy { abs(length($0.normal) - 1) < 0.0001 })
        XCTAssertNil(game.oceanSprayDraw(camera: Camera(position: D3(0, 2, 30))))
        game.remove("Float 0")
        game.step(ticks: HullSplash.lifetime)
        XCTAssertTrue(game.oceanSpray.isEmpty)
    }

    func testDropletsKeepTheirTrajectoriesWhenTheSheetDisperses() throws {
        let splash = HullSplash(tick: 0, seed: 21, point: .zero, outward: V3(1, 0, 0),
                                drift: V3(0, 1.5, 0), wind: .zero, speed: 2, width: 0.2)
        let eye = Camera(position: D3(0, 1, 4))
        let field = WaveField(Ocean(height: 0), anchor: SIMD2(0, 4), seconds: 0)
        func drops(_ tick: Int) -> [V3] {
            var mesh = MeshBuilder(vertices: 120, triangles: 160)
            splash.append(to: &mesh, at: tick, camera: eye, field: field, amount: 1)
            return mesh.vertices.suffix(12 * 6).map(\.position)
        }
        let before = drops(19), after = drops(20)
        XCTAssertEqual(after.count, 12 * 6)
        for (a, b) in zip(before, after) {
            XCTAssertLessThan(length(b - a), 0.06)
            XCTAssertGreaterThan(b.x, a.x)
        }
    }

    func testSaveForkAndCameraSeekDoNotReseedOrAdvanceSpray() throws {
        let game = try crossing()
        game.step(ticks: 11)
        let clip = Cutscene(duration: 50, cameras: [
            CameraKey(tick: 0, position: D3(0, 1, 4), target: "Float 0"),
            CameraKey(tick: 25, position: D3(4, 2, 0), target: "Float 0")
        ])
        try game.setCutscene(clip, named: "orbit")
        try game.playCutscene("orbit")
        let saved = try game.save()
        let restored = Game()
        try restored.load(saved)
        let fork = try game.fork()
        let a = try XCTUnwrap(game.oceanSprayDraw(camera: game.viewCamera))
        try game.seekCutscene(to: 25)
        let b = try XCTUnwrap(game.oceanSprayDraw(camera: game.viewCamera))
        XCTAssertEqual(a.mesh.indices, b.mesh.indices)
        for (u, v) in zip(a.mesh.vertices, b.mesh.vertices) {
            XCTAssertLessThan(length(u.position - v.position - V3(4, 1, -4)), 1e-5)
        }
        try game.seekCutscene(to: 0)
        XCTAssertEqual(game.oceanSpray, restored.oceanSpray)
        game.step(ticks: 6)
        fork.step(ticks: 6)
        restored.step(ticks: 6)
        XCTAssertEqual(game.oceanSpray, fork.oceanSpray)
        XCTAssertEqual(game.oceanSpray, restored.oceanSpray)
        var snapshot = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        var events = try XCTUnwrap(snapshot["oceanSpray"] as? [[String: Any]])
        events[0]["tick"] = game.tick + 1
        snapshot["oceanSpray"] = events
        XCTAssertThrowsError(try restored.load(JSONSerialization.data(withJSONObject: snapshot)))
    }

    func testCrowdedWaterBoundsHistoryAndGeometry() throws {
        let game = try crossing(1, count: 20)
        game.step(ticks: 34)
        XCTAssertGreaterThan(game.oceanSpray.count, 20)
        XCTAssertLessThanOrEqual(game.oceanSpray.count, HullSplash.capacity)
        XCTAssertTrue(game.oceanSpray.allSatisfy { $0.valid(at: game.tick) })
        let draw = try XCTUnwrap(game.oceanSprayDraw(camera: game.camera))
        XCTAssertLessThanOrEqual(draw.mesh.vertices.count, HullSplash.capacity * 111)
    }
}
