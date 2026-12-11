import Foundation
import XCTest
@testable import Meridian

final class CharacterTests: XCTestCase {
    func testPitchDoesNotChangeWalkSpeedAndGradesLimitAscent() {
        var player = CharacterController(mode: .firstPerson, feet: .zero)
        var camera = Camera(yaw: .pi / 2, pitch: .pi / 2)
        player.update(input: Input(move: V3(0, 0, 3)), camera: &camera, dt: 1,
                      ground: { x, _ in x * 0.5 }, obstacles: [])
        XCTAssertEqual(player.feet.x, 3, accuracy: 1e-5)
        XCTAssertEqual(player.feet.y, 1.5, accuracy: 1e-5)
        XCTAssertTrue(player.grounded)
        XCTAssertEqual(camera.position.y, 3.2, accuracy: 0.02)
        XCTAssertEqual(camera.pitch, .pi / 2)
        XCTAssertTrue(player.draws(camera: camera).isEmpty)

        player = CharacterController(mode: .firstPerson, feet: .zero)
        camera = Camera()
        player.update(input: Input(move: V3(3, 0, 2)), camera: &camera, dt: 1,
                      ground: { x, _ in 2 * x }, obstacles: [])
        XCTAssertEqual(player.feet.x, 0, accuracy: 1e-6)
        XCTAssertEqual(player.feet.z, -2, accuracy: 1e-6)
    }

    func testThinDiagonalWallRedirectsSprintAtLargeWorldCoordinates() {
        let origin = D3(1e12, 0, -1e12)
        let wall = Entity(id: "wall", position: origin + D3(0, 1, -1), scale: V3(9, 2, 0.04), yaw: .pi / 4, solid: true)
        var player = CharacterController(mode: .firstPerson, feet: origin)
        var camera = Camera()
        player.update(input: Input(move: V3(0, 0, 35)), camera: &camera, dt: 0.1,
                      ground: { _, _ in 0 }, obstacles: [wall])
        let relative = player.feet - wall.position
        let normalDistance = (relative.z - relative.x) / sqrt(2.0)
        XCTAssertEqual(normalDistance, 0.33, accuracy: 0.003)
        XCTAssertLessThan(relative.x, -1)
        XCTAssertTrue(player.grounded)
    }

    func testStepRequiresHeadroom() {
        let step = Entity(id: "step", position: D3(0, 0.12, -1.5), scale: V3(2, 0.24, 1), solid: true)
        let beam = Entity(id: "beam", position: D3(0, 2.11, -1.5), scale: V3(2, 0.2, 1), solid: true)
        var player = CharacterController(mode: .firstPerson, feet: .zero)
        var camera = Camera()
        let walk = Input(move: V3(0, 0, 2))
        player.update(input: walk, camera: &camera, dt: 0.6, ground: { _, _ in 0 }, obstacles: [step, beam])
        XCTAssertGreaterThan(player.feet.z, -0.7)
        XCTAssertEqual(player.feet.y, 0)
        player.update(input: walk, camera: &camera, dt: 0.3, ground: { _, _ in 0 }, obstacles: [step])
        XCTAssertEqual(player.feet.y, 0.24, accuracy: 1e-6)
        XCTAssertLessThan(player.feet.z, -1)
    }

    func testJumpHitsCeilingDoesNotRepeatAndFallsWhenPlatformIsRemoved() throws {
        let boxes = [Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(6, 1, 6), solid: true),
                     Entity(id: "roof", position: D3(0, 2.2, 0), scale: V3(6, 0.2, 6), solid: true)]
        var player = CharacterController(mode: .firstPerson, feet: .zero)
        var camera = Camera()
        let jump = Input(move: V3(0, 1, 0))
        player.update(input: jump, camera: &camera, dt: 0.05, ground: { _, _ in nil }, obstacles: boxes)
        XCTAssertFalse(player.grounded)
        XCTAssertEqual(player.feet.y, 0.24, accuracy: 1e-5)
        let encoded = try JSONEncoder().encode(player)
        var restored = try JSONDecoder().decode(CharacterController.self, from: encoded)
        for _ in 0..<60 {
            restored.update(input: jump, camera: &camera, dt: Game.timeStep, ground: { _, _ in nil }, obstacles: boxes)
            XCTAssertEqual(restored.feet.x, 0)
            XCTAssertEqual(restored.feet.z, 0)
            XCTAssertLessThanOrEqual(restored.feet.y, 0.241)
        }
        XCTAssertTrue(restored.grounded)
        restored.update(input: Input(), camera: &camera, dt: 0.2, ground: { _, _ in nil }, obstacles: [])
        XCTAssertFalse(restored.grounded)
        XCTAssertLessThan(restored.feet.y, -0.3)
    }

    func testShoulderCameraStopsBeforeRidgeAndThinWallThenEasesOut() {
        var player = CharacterController(mode: .thirdPerson, feet: .zero)
        var camera = Camera()
        func ridge(_ x: Double, _ z: Double) -> Double? { (1.5...2).contains(z) ? 2.5 : 0 }
        player.update(input: Input(), camera: &camera, dt: 0, ground: ridge, obstacles: [])
        XCTAssertEqual(camera.position.z, 1.5, accuracy: 0.01)
        let wall = Entity(id: "wall", position: D3(0, 1, 0.8), scale: V3(4, 2, 0.04), solid: true)
        player.update(input: Input(), camera: &camera, dt: Game.timeStep, ground: ridge, obstacles: [wall])
        XCTAssertLessThan(camera.position.z, 0.65)
        XCTAssertTrue(player.draws(camera: camera).isEmpty)
        let close = camera.position.z
        player.update(input: Input(), camera: &camera, dt: Game.timeStep, ground: ridge, obstacles: [])
        XCTAssertGreaterThan(camera.position.z, close)
        XCTAssertLessThan(camera.position.z, 1.5)
    }

    func testSwimAtSurfaceThenWalkOutOnShallowBank() {
        var player = CharacterController(mode: .firstPerson, feet: D3(0, -1.25, 0))
        var camera = Camera()
        func bank(_ x: Double, _ z: Double) -> Double? { x * 0.5 - 2 }
        let swim = Input(move: V3(5, 0, 0))
        player.update(input: swim, camera: &camera, dt: 0.5, ground: bank, obstacles: [], waterLevel: 0)
        XCTAssertTrue(player.swimming)
        XCTAssertFalse(player.grounded)
        XCTAssertGreaterThan(camera.position.y, 0)
        XCTAssertEqual(player.feet.y, -1.25, accuracy: 1e-6)
        player.update(input: swim, camera: &camera, dt: 0.4, ground: bank, obstacles: [], waterLevel: 0)
        XCTAssertFalse(player.swimming)
        XCTAssertTrue(player.grounded)
        XCTAssertEqual(player.feet.y, player.feet.x * 0.5 - 2, accuracy: 1e-6)
    }

    func testWalkCyclePlantsOneBootAndLiftsTheOther() {
        var player = CharacterController(mode: .thirdPerson, feet: .zero)
        var camera = Camera()
        player.update(input: Input(move: V3(0, 0, 5)), camera: &camera, dt: 8 * Game.timeStep,
                      ground: { _, _ in 0 }, obstacles: [])
        var left = Float.infinity, right = Float.infinity
        for draw in player.draws(camera: camera) {
            for v in draw.mesh.vertices {
                let p = draw.transform(v.position) + V3(camera.position - player.feet)
                if p.x < 0 { left = min(left, p.y) } else { right = min(right, p.y) }
            }
        }
        XCTAssertEqual(min(left, right), 0, accuracy: 0.005)
        XCTAssertTrue(max(left, right).isFinite)
        XCTAssertGreaterThan(abs(right - left), 0.08)
    }
}

extension CharacterTests {
    func testSpawnSelectsHighestReachableSurfaceAndTriggersUseFullBody() {
        let landing = Entity(id: "landing", position: D3(0, 1, 0), scale: V3(4, 0.5, 0.5), yaw: .pi / 2, solid: true)
        let roof = Entity(id: "roof", position: D3(0, 4, 0), scale: V3(4, 0.5, 4), solid: true)
        let floor = Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(8, 1, 8), solid: true)
        let boxes = [roof, landing, floor]
        XCTAssertEqual(CharacterController.spawnHeight(under: D3(0.4, 3, 1.5), obstacles: boxes), 1.25)
        XCTAssertEqual(CharacterController.spawnHeight(under: D3(1.5, 3, 0), obstacles: boxes), 0)
        let player = CharacterController(mode: .firstPerson, feet: D3(0.4, 1.25, 1.5))
        let head = Entity(id: "sensor", position: D3(0, 3, 1.5), scale: V3(0.25, 0.1, 0.25))
        XCTAssertTrue(player.overlapsTrigger(head))
        XCTAssertFalse(player.overlapsTrigger(roof))
        XCTAssertFalse(player.overlapsTrigger(landing))
    }
}
