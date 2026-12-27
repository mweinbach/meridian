import Foundation
import XCTest
@testable import Meridian

final class BVHMotionTests: XCTestCase {
    private let hips = "mixamorig:Hips", ankle = "mixamorig:LeftFoot"

    private func take(_ rows: String, time: String = "0.033333333", count: Int = 2,
                      root: String = "Hips", child: String = "Head") throws -> BVHMotion {
        try BVHMotion(data: Data("""
        HIERARCHY
        ROOT \(root) {
          OFFSET 0 100 0
          CHANNELS 6 Zposition Xposition Yposition Yrotation Zrotation Xrotation
          JOINT \(child) {
            OFFSET 0 50 0
            CHANNELS 3 Zrotation Xrotation Yrotation
            End Site { OFFSET 0 8 0 }
          }
        }
        MOTION
        Frames: \(count)
        Frame Time: \(time)
        \(rows)
        """.utf8))
    }

    private let neutral = "0 0 0 0 0 0 0 0 0"
    private let moved = "50 0 0 0 0 0 0 0 0"
    private func landing() throws -> BVHMotion {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Interchange/Landing.bvh")
        return try BVHMotion(data: Data(contentsOf: file))
    }

    private func pose(_ take: BVHTake, on model: Model, _ tick: Double, cycles: Double = 0) throws -> [GLTFPose] {
        let scene = try XCTUnwrap(model.scene)
        var local = scene.poses
        try AuthoredClip(take.clip, scene: scene).apply(at: tick, cycles: cycles, to: &local)
        return local
    }

    func testHierarchyOrderHandednessAndScale() throws {
        let motion = try take(neutral + "\r\n50 10 20 90 0 90 90 90 0")
        XCTAssertEqual(motion.joints.map(\.parent), [-1, 0])
        XCTAssertEqual(motion.joints[1].offset, D3(0, 50, 0))
        XCTAssertEqual(motion.joints[1].endSite, D3(0, 8, 0))
        let model = try XCTUnwrap(PoseClipTests.game().model("courier"))
        let binding = try BVHBinding(motion, model, BVHOptions())
        let local = motion.frame(1, BVHOptions(), base: binding.base)
        // Intrinsic Y-Z-X at the root and Z-X-Y on the child are different.
        let up = D3(0, 1, 0)
        XCTAssertLessThan(norm(TrackRotation(local[0].rotation).rotate(up) - D3(1, 0, 0)), 1e-5)
        XCTAssertLessThan(norm(TrackRotation(local[1].rotation).rotate(up) - D3(0, 0, 1)), 1e-5)
        XCTAssertEqual(local[0].translation.y, 1.2, accuracy: 0.00001)
        var settings = BVHOptions()
        settings.metersPerUnit = 1
        settings.handedness = .left
        settings.up = .z
        let flipped = try BVHBinding(motion, model, settings)
        let converted = motion.frame(1, settings, base: flipped.base)
        XCTAssertEqual(converted[0].translation, V3(10, 50, 120))
        // X is unchanged by the reflection and the Z-up basis change.
        XCTAssertLessThan(norm(TrackRotation(converted[1].rotation).rotate(D3(0, 0, -1)) - D3(0, -1, 0)), 1e-5)
    }

    func testRatesEndpointsShortArcAndProjectClock() throws {
        let game = try PoseClipTests.game(), target = try XCTUnwrap(game.model("courier"))
        let rig = try XCTUnwrap(target.scene?.rig)
        let node = rig.links[try XCTUnwrap(rig.byName[hips])].node
        let rest = try XCTUnwrap(target.scene?.poses[node])
        for (rate, dt, count) in [(24, "0.0416666667", 25), (30, "0.0333333333", 31), (120, "0.00833333333", 121)] {
            let rows = (0..<count).map { i in
                "\(100 + 100.0 * Double(i) / Double(rate)) 0 0 0 0 0 0 0 0"
            }.joined(separator: "\n")
            let source = try take(rows, time: dt, count: count)
            let result = try source.bake(on: target, model: "courier", name: "Rate\(rate)")
            XCTAssertEqual(result.clip.duration, 60)
            for tick in [0.0, 1, 30, 59, 60] {
                let root = try pose(result, on: target, tick)[node]
                XCTAssertEqual(Double(root.translation.z - rest.translation.z), tick / 60, accuracy: 0.0001)
            }
        }
        let cross = try take("0 0 0 179 0 0 0 0 0\n0 0 0 -179 0 0 0 0 0")
        let result = try cross.bake(on: target, model: "courier", name: "Cross")
        let q = TrackRotation(try pose(result, on: target, 1)[node].rotation)
        XCTAssertLessThan(norm(q.rotate(D3(0, 0, 1)) - D3(0, 0, -1)), 0.0001)
        var first = BVHOptions()
        first.rest = .firstFrame
        let aligned = try cross.bake(on: target, model: "courier", name: "Aligned", options: first)
        let end = TrackRotation(try pose(aligned, on: target, 2)[node].rotation)
        XCTAssertEqual(end.angle, 2 * Double.pi / 180, accuracy: 0.0001)
        XCTAssertEqual(game.tick, 0)
        XCTAssertTrue(game.poseClips.isEmpty)
    }

    func testMissingJointsEditableMapAndAncestry() throws {
        let model = try XCTUnwrap(PoseClipTests.game().model("courier"))
        let absent = try take(neutral + "\n" + moved, root: "WaistMarker", child: "SkullMarker")
        let initial = try absent.preview(on: model)
        XCTAssertEqual(initial.unmatchedSource, ["WaistMarker", "SkullMarker"])
        XCTAssertNotNil(initial.problem)
        XCTAssertThrowsError(try absent.bake(on: model, model: "courier", name: "Empty"))
        var options = BVHOptions()
        options.bones["WaistMarker"] = hips
        let preview = try absent.preview(on: model, options: options)
        XCTAssertEqual(preview.bones["WaistMarker"], hips)
        XCTAssertEqual(preview.unmatchedSource, ["SkullMarker"])
        XCTAssertFalse(preview.warnings.isEmpty)
        XCTAssertNil(preview.problem)
        options.bones["SkullMarker"] = "Missing"
        XCTAssertThrowsError(try absent.preview(on: model, options: options))
        options.bones["SkullMarker"] = hips
        XCTAssertThrowsError(try absent.preview(on: model, options: options))
        options.bones = ["WaistMarker": ankle, "SkullMarker": hips]
        XCTAssertNotNil(try absent.preview(on: model, options: options).problem)
        XCTAssertThrowsError(try absent.bake(on: model, model: "courier", name: "Crossed", options: options))
        let mapped = try take(neutral + "\n" + moved)
        options.bones = [:]
        options.ignore = ["Head"]
        let skipped = try mapped.preview(on: model, options: options)
        XCTAssertEqual(skipped.bones, ["Hips": hips])
    }

    func testBadCountsHierarchyAndNumbers() throws {
        let pair = neutral + "\n" + moved
        XCTAssertThrowsError(try take(pair, count: 3))
        XCTAssertThrowsError(try take(pair, count: 1))
        XCTAssertThrowsError(try take(neutral + "\n1 2 3"))
        XCTAssertThrowsError(try take(neutral + " 0\n" + moved))
        XCTAssertThrowsError(try take(pair, time: "0"))
        XCTAssertThrowsError(try take(pair, time: "nan"))
        XCTAssertThrowsError(try take(neutral + "\nnan 0 0 0 0 0 0 0 0"))
        XCTAssertThrowsError(try take(pair, child: "Hips"))
        let prefix = "HIERARCHY ROOT Hips { OFFSET 0 0 0 CHANNELS "
        for broken in ["3 Xrotation Yrotation", "2 Xrotation Xrotation }", "1 Wrotation }", "6 Xposition }",
                       "1 Xrotation JOINT { OFFSET 0 0 0 CHANNELS 0 } }"] {
            XCTAssertThrowsError(try BVHMotion(data: Data((prefix + broken + " MOTION Frames: 1 Frame Time: 0.01\n0").utf8)))
        }
    }

    func testSmoothingBoundsAndRootPlayback() throws {
        let target = try XCTUnwrap(PoseClipTests.game().model("courier"))
        let source = try take(neutral + "\n0 20 0 0 0 0 0 0 0\n0 40 0 0 0 0 0 0 0", count: 3)
        var options = BVHOptions()
        options.root = .inPlace
        let still = try source.bake(on: target, model: "courier", name: "InPlace", options: options)
        let rig = try XCTUnwrap(target.scene?.rig), i = try XCTUnwrap(rig.byName[hips])
        let node = rig.links[i].node
        XCTAssertEqual(try pose(still, on: target, 4)[node].translation.x, 0, accuracy: 1e-5)
        options.root = .accumulate
        let loop = try source.bake(on: target, model: "courier", name: "Travel", options: options)
        XCTAssertEqual(try pose(loop, on: target, 2, cycles: 2)[node].translation.x, 1, accuracy: 0.0001)
        var samples = JointSamples()
        samples.translation = [.zero, D3(1, 0, 0), .zero]
        samples.rotation = [.identity, TrackRotation(axis: D3(1, 0, 0), angle: .pi / 2), .identity]
        samples.smoothBVH(1)
        XCTAssertEqual(samples.rotation[1].angle, 85 * .pi / 180, accuracy: 1e-6)
        XCTAssertEqual(samples.translation[1].x, 0.98, accuracy: 1e-6)
        XCTAssertEqual(samples.translation[0], .zero)
    }

    func testAutomaticContactsOnAPartialSkeletonAndManualReplacement() throws {
        let target = try XCTUnwrap(PoseClipTests.game().model("courier"))
        let rows = [0, 0.5, 1, 1.5, 2].map { "\($0) 0 0 0 0 0 0 0 0" }.joined(separator: "\n")
        let source = try take(rows, count: 5, child: "LeftUpLeg")
        var options = BVHOptions()
        options.detectContacts = true
        let auto = try source.bake(on: target, model: "courier", name: "Auto", options: options)
        let plant = try XCTUnwrap(auto.report.contacts.first)
        XCTAssertEqual(plant.interval, BVHFootLock(foot: ankle, from: 0, through: 8))
        XCTAssertEqual(plant.before, 0.02, accuracy: 0.0001)
        XCTAssertLessThan(plant.after, 0.001)
        options.locks = [.init(foot: ankle, from: 2, through: 5)]
        let manual = try source.bake(on: target, model: "courier", name: "Manual", options: options)
        XCTAssertEqual(manual.report.contacts.map(\.interval), options.locks)
    }

    func testRetargetLandingAndReplayFromStoredKeys() throws {
        let game = try PoseClipTests.game(), motion = try landing()
        var options = BVHOptions()
        options.locks = [BVHFootLock(foot: ankle, from: 2, through: 8)]
        let result = try game.importBVH(motion, model: "courier", as: "Landing", options: options)
        let contact = try XCTUnwrap(result.contacts.first)
        XCTAssertGreaterThan(contact.before, 0.04)
        XCTAssertLessThan(contact.after, 0.001)
        let baked = try XCTUnwrap(game.poseClips["Landing"])
        let again = try XCTUnwrap(game.model("courier"))
        let scene = try XCTUnwrap(again.scene), rig = try XCTUnwrap(scene.rig)
        let foot = try XCTUnwrap(rig.byName[ankle])
        let stored = try AuthoredClip(baked, scene: scene)
        var anchor: D3?
        for tick in 2...8 {
            var local = scene.poses
            stored.apply(at: Double(tick), cycles: 0, to: &local)
            let position = D3(PoseFrames(rig, local: local).frames[foot].t)
            if let anchor { XCTAssertLessThan(norm(position - anchor), 0.001, "tick \(tick)") }
            else { anchor = position }
        }
        XCTAssertEqual(try motion.bake(on: again, model: "courier", name: "Second", options: options).clip, baked)
        XCTAssertThrowsError(try game.importBVH(motion, model: "courier", as: "Landing"))
        options.locks.append(.init(foot: ankle, from: 6, through: 10))
        XCTAssertThrowsError(try game.importBVH(motion, model: "courier", as: "Bad", options: options))
        XCTAssertNil(game.poseClips["Bad"])
        XCTAssertEqual(try baked.trimmed(from: 2, through: 8).duration, 6)
        let reloaded = Game(terrain: false)
        try reloaded.load(game.save(), assetRoot: PoseClipTests.folder)
        XCTAssertEqual(reloaded.poseClips["Landing"], baked)
    }
}
