import XCTest
@testable import Meridian

final class CameraObstructionTests: XCTestCase {
    private let pivot = D3(0, 1.44, 0)
    private let arm = D3(0.46, 0, 3.55)

    private func ball(_ id: String, x: Double, z: Double, diameter: Float = 0.14) -> Entity {
        Entity(id: id, position: D3(x, 1.44, z), scale: V3(repeating: diameter),
               body: Body(kind: .kinematic, shape: .sphere))
    }

    func testPumpTurnClearsStandpipeWithoutChangingCameraDistance() {
        // Breakwater's walkthrough. At tick 1922 the sightline clears the
        // corner by just 40 mm, while the camera itself is two metres away.
        let pipe = Entity(id: "pipe", position: D3(4.102, 1.092, -9.204),
                          scale: V3(0.377, 0.909, 0.469), yaw: 1.5708, solid: true)
        var player = CharacterController(mode: .thirdPerson, feet: D3(2.79299532, 0, -9.140018))
        var camera = Camera(yaw: -0.08285761, pitch: -0.25173903, fovY: 0.881, near: 0.028)
        for tick in 1900...1955 {
            if (1901...1922).contains(tick) {
                camera.yaw -= 4.0246352 / 60
                camera.pitch += 0.3156522 / 60
            }
            let input = Input(move: V3(0, 0, tick > 1922 ? 2.2676326 : 0))
            player.update(input: input, camera: &camera, dt: Game.timeStep,
                          ground: { _, _ in 0 }, obstacles: [pipe])
            let aim = player.feet + pivot
            let fullArm = D3(camera.right) * 0.46 - D3(camera.forward) * 3.55
            XCTAssertLessThan((camera.position - aim - fullArm).norm, 1e-10, "tick \(tick)")
        }
    }

    func testTrueSightlineContactRetractsImmediatelyForBoxesAndSpheres() {
        let wall = Entity(id: "wall", position: D3(0.2, 1.44, 1.5),
                          scale: V3(2, 1.3, 0.02), yaw: 0.4, solid: true, pitch: 0.2)
        for obstacle in [wall, ball("post", x: 0.2, z: 1.5)] {
            var player = CharacterController(mode: .thirdPerson, feet: .zero)
            var camera = Camera(near: 0.2)
            player.update(input: Input(), camera: &camera, dt: 0, ground: { _, _ in 0 }, obstacles: [])
            XCTAssertEqual(camera.position, pivot + arm)
            player.update(input: Input(), camera: &camera, dt: Game.timeStep,
                          ground: { _, _ in 0 }, obstacles: [obstacle])
            let shape = CharacterObstacle(obstacle)
            let allowed = shape.entry(from: pivot, along: arm, margin: 1.6 * Double(camera.near))
            XCTAssertLessThan(allowed, 0.5)
            XCTAssertLessThan((camera.position - pivot - arm * allowed).norm, 1e-10)
        }
    }

    func testOverlappingEyeClearancesAreIndependentOfObstacleOrder() {
        let a = ball("a", x: 0.58, z: 3.55), b = ball("b", x: 0.57, z: 3.3)
        for order in [[a, b], [b, a]] {
            var player = CharacterController(mode: .thirdPerson, feet: .zero)
            var camera = Camera()
            player.update(input: Input(), camera: &camera, dt: 0, ground: { _, _ in 0 }, obstacles: order)
            XCTAssertEqual(camera.position.z, 3.1257, accuracy: 0.0001)
            for obstacle in order {
                XCTAssertGreaterThanOrEqual((camera.position - obstacle.position).norm, 0.24 - 1e-7)
            }
        }
    }

    func testLongFrameDoesNotExtendThroughAPaddedEdge() {
        let wall = Entity(id: "wall", position: D3(0, 1.44, 1), scale: V3(1, 1, 0.1), solid: true)
        let edge = ball("edge", x: 0.36, z: 1.6, diameter: 0.12)
        var player = CharacterController(mode: .thirdPerson, feet: .zero)
        var camera = Camera()
        player.update(input: Input(), camera: &camera, dt: 0, ground: { _, _ in 0 }, obstacles: [wall])
        XCTAssertLessThan(camera.position.z, 1)
        player.update(input: Input(), camera: &camera, dt: 1, ground: { _, _ in 0 }, obstacles: [edge])
        XCTAssertEqual(camera.position.z, 1.44776, accuracy: 0.0001)
        player.update(input: Input(), camera: &camera, dt: Game.timeStep, ground: { _, _ in 0 }, obstacles: [])
        XCTAssertGreaterThan(camera.position.z, 1.45)
        XCTAssertLessThan(camera.position.z, arm.z)
    }
}
