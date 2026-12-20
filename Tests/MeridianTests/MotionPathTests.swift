import Foundation
import XCTest
@testable import Meridian

final class MotionPathTests: XCTestCase {
    private func makeAnimatedGame() throws -> Game {
        let game = Game(terrain: false)
        game.usesRecordedAudio = false
        try game.modelShape(RigFixture.tube(), as: "tube")
        let rig = Skeleton(joints: [
            SkeletonJoint(name: "upper", tail: V3(0, 1, 0)),
            SkeletonJoint(name: "lower", parent: "upper", position: V3(0, 1, 0), tail: V3(0, 0.8, 0)),
            SkeletonJoint(name: "hand", parent: "lower", position: V3(0, 0.8, 0), tail: V3(0, 0.2, 0)),
        ])
        try game.setSkeleton(rig, named: "rig")
        _ = try game.bind(shape: "tube", to: "rig", as: "arm", weights: AutoWeights(method: .distance))
        try game.upsert(Entity(id: "hero", mesh: "arm", position: .zero))
        try game.upsert(Entity(id: "ball", mesh: "sphere", position: .zero))

        var shot = Cutscene(duration: 120, cameras: [CameraKey(tick: 0, position: D3(0, 1.5, 5))])
        shot.tracks = [
            PropertyTrack(target: .entity("ball"), path: "position", keys: [
                (0, [0, 0, 0]), (60, [6, 0, 0]), (120, [6, 3, 0])
            ], interpolation: .linear)
        ]
        let rot = PoseClipTests.linear([(0, [0, 0, 0]), (30, [0, 0.8, 0]), (60, [0, 0, 0])])
        shot.poses = [
            "hero": PoseStack(joints: [JointTrack(joint: "upper", rotation: rot)])
        ]
        try game.setCutscene(shot, named: "move")
        return game
    }

    func testEntityAndJointMotionPathKeyframesVelocityAndNonMutation() throws {
        let game = try makeAnimatedGame()
        let beforeSnap = try game.save()

        let entityPath = try game.sampleMotionPath(entity: "ball", joint: nil, startTick: 0, endTick: 60, step: 15, sequence: "move")
        XCTAssertEqual(entityPath.samples.count, 5)
        XCTAssertEqual(entityPath.samples[0].tick, 0)
        XCTAssertEqual(entityPath.samples[0].isKeyframe, true)
        XCTAssertEqual(entityPath.samples[2].tick, 30)
        XCTAssertEqual(entityPath.samples[2].time, 0.5, accuracy: 1e-12)
        XCTAssertEqual(entityPath.samples[2].position.x, 3.0, accuracy: 1e-6)
        XCTAssertEqual(entityPath.samples[2].velocity.x, 6.0, accuracy: 1e-6)
        XCTAssertEqual(entityPath.samples[2].isKeyframe, false)
        XCTAssertEqual(entityPath.samples[4].isKeyframe, true)

        // Joint path tracks arc and marks joint keyframes.
        let jointPath = try game.sampleMotionPath(entity: "hero", joint: "hand", startTick: 0, endTick: 60, step: 10, sequence: "move")
        XCTAssertEqual(jointPath.samples.count, 7)
        let moved = (jointPath.samples[3].position - jointPath.samples[0].position).norm
        XCTAssertGreaterThan(moved, 0.5)

        // Determinism: identical JSON bytes across runs.
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let jointPath2 = try game.sampleMotionPath(entity: "hero", joint: "hand", startTick: 0, endTick: 60, step: 10, sequence: "move")
        XCTAssertEqual(try enc.encode(jointPath), try enc.encode(jointPath2))

        // Live scene untouched.
        let afterSnap = try game.save()
        XCTAssertEqual(beforeSnap, afterSnap)
        XCTAssertEqual(game.tick, 0)
        XCTAssertNil(game.playback)
    }

    func testValidationAndSampleCap() throws {
        let game = try makeAnimatedGame()
        XCTAssertThrowsError(try game.sampleMotionPath(entity: "missing", joint: nil, startTick: 0, endTick: 10, step: 1))
        XCTAssertThrowsError(try game.sampleMotionPath(entity: "hero", joint: "nope", startTick: 0, endTick: 10, step: 1))
        XCTAssertThrowsError(try game.sampleMotionPath(entity: "ball", joint: nil, startTick: 0, endTick: 10, step: 0))
        XCTAssertThrowsError(try game.sampleMotionPath(entity: "ball", joint: nil, startTick: 10, endTick: 5, step: 1))
        XCTAssertThrowsError(try game.sampleMotionPath(entity: "ball", joint: nil, startTick: -1, endTick: 5, step: 1))
        XCTAssertThrowsError(try game.sampleMotionPath(entity: "ball", joint: nil, startTick: 0, endTick: 4096, step: 1)) { err in
            XCTAssertTrue("\(err)".contains("4096"), "\(err)")
        }
        // Exactly 4096 samples succeeds (0...4095 step 1).
        let maxPath = try game.sampleMotionPath(entity: "ball", joint: nil, startTick: 0, endTick: 4095, step: 1)
        XCTAssertEqual(maxPath.samples.count, 4096)
    }

    func testOnionSkinSamplingBoundsAndNonMutation() throws {
        let game = try makeAnimatedGame()
        let beforeSnap = try game.save()

        // At tick 1, offset -2 goes to -1 and is skipped.
        let edge = try game.sampleOnionSkin(entity: "hero", offsets: [-2, -1, 1, 2], tick: 1, sequence: "move")
        XCTAssertEqual(edge.map(\.tickOffset), [-1, 1, 2])
        XCTAssertEqual(edge.map(\.tick), [0, 2, 3])
        XCTAssertEqual(edge[0].segments.count, 3)

        // At tick 30, all 4 offsets present and poses differ across offsets.
        let mid = try game.sampleOnionSkin(entity: "hero", offsets: [10, -10, 5, -5], tick: 30, sequence: "move")
        XCTAssertEqual(mid.map(\.tickOffset), [-10, -5, 5, 10])
        let h0 = try XCTUnwrap(mid[0].segments.first { $0.joint == "hand" }?.head)
        let h1 = try XCTUnwrap(mid[1].segments.first { $0.joint == "hand" }?.head)
        XCTAssertGreaterThan((h1 - h0).norm, 0.05)

        // More than 16 offsets rejected.
        XCTAssertThrowsError(try game.sampleOnionSkin(entity: "hero", offsets: Array(1...17)))
        // Unrigged entity rejected.
        XCTAssertThrowsError(try game.sampleOnionSkin(entity: "ball", offsets: [-1, 1]))

        // Determinism and non-mutation.
        let mid2 = try game.sampleOnionSkin(entity: "hero", offsets: [10, -10, 5, -5], tick: 30, sequence: "move")
        XCTAssertEqual(mid, mid2)
        XCTAssertEqual(beforeSnap, try game.save())
    }

    func testMotionPathReleaseSpeedBenchmark() throws {
        let game = try makeAnimatedGame()
        let clock = ContinuousClock()
        let runs = 20
        let elapsed = try clock.measure {
            for _ in 0..<runs {
                _ = try game.sampleMotionPath(entity: "hero", joint: "hand", startTick: 0, endTick: 120, step: 1, sequence: "move")
            }
        }
        let ms = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) * 1e-15
        print(String(format: "MOTION_PATH_BENCH_MS: %.3f ms per 121-sample joint path (%d runs)", ms / Double(runs), runs))
    }
}
