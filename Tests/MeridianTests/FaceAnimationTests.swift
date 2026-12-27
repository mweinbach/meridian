import XCTest
@testable import Meridian

/// A bound tube has real skinned shape keys without an external capture file.
final class FaceAnimationTests: XCTestCase {
    private func performance() throws -> Game {
        let game = try RigFixture.game()
        try game.modelShape(RigFixture.tube(radius: 0.25), as: "wide")
        try game.modelShape(RigFixture.tube(radius: 0.15), as: "narrow")
        try game.setShapeKey("open", on: "arm", from: .shape("wide"))
        try game.setShapeKey("close", on: "arm", from: .shape("narrow"))
        try game.setFaceMap([
            FaceBinding(control: "AA", shape: "open"), FaceBinding(control: "AA", joint: "upper", gain: 0.4),
            FaceBinding(control: "M", shape: "close"), FaceBinding(control: "blink", shape: "close"),
            FaceBinding(control: "look", joint: "upper", axis: .yaw, gain: 0.2)
        ], on: "hero")
        try game.setPoseClip(RigFixture.bend(), named: "Body")
        return game
    }

    func testPlaybackUsesRealSkinnedMorphWeights() throws {
        let game = try performance()
        try game.setFaceMap([FaceBinding(control: "open", shape: "open")], on: "hero")
        try game.setPoseClip(PoseClip(model: "arm", duration: 60, loop: false), named: "Test")
        let take = FaceTake(samples: [
            FaceSample(time: 0, weights: ["open": 0]),
            FaceSample(time: 0.5, weights: ["open": 1]),
            FaceSample(time: 1, weights: ["open": 0])
        ])
        try game.applyFaceTake(take, to: "Test", for: "hero")
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.animation = "Test"
        try game.upsert(hero)
        let neutral = try RigFixture.posed(game).map(\.position)
        game.step(Input(), ticks: 30)
        let open = try RigFixture.posed(game).map(\.position)
        XCTAssertGreaterThan(try XCTUnwrap(zip(open, neutral).map { length($0 - $1) }.max()), 0.04)
        game.step(Input(), ticks: 30)
        XCTAssertEqual(try RigFixture.posed(game).map(\.position), neutral)
    }

    func testDistinctAdjacentPhonesAndSilenceAt60Hz() throws {
        let game = try performance()
        let take = FaceTake(cues: [
            FaceCue(start: 0, end: 0.1, control: "sil"), FaceCue(start: 0.1, end: 0.3, control: "AA"),
            FaceCue(start: 0.3, end: 0.5, control: "M"), FaceCue(start: 0.5, end: 0.8, control: "sil")
        ], blend: 2)
        let body = try XCTUnwrap(game.poseClips["Body"])
        let preview = try game.faceBake(take, for: "hero", clip: "Body")
        XCTAssertEqual(game.poseClips["Body"], body)
        let takeA = try game.applyFaceTake(take, to: "Body", for: "hero")
        XCTAssertEqual(takeA.clip, preview.clip)
        XCTAssertEqual(takeA.clip.joints.first, body.joints.first)
        let values = try XCTUnwrap(takeA.clip.morphs)
        let a = try XCTUnwrap(values.first { $0.target == 0 }?.curve)
        let m = try XCTUnwrap(values.first { $0.target == 1 }?.curve)
        for t in [0.0, 5, 6, 30, 40, 60] {
            XCTAssertEqual(a.value(at: t), 0, accuracy: 1e-8)
            XCTAssertEqual(m.value(at: t), 0, accuracy: 1e-8)
        }
        XCTAssertEqual(a.value(at: 14), 1, accuracy: 1e-8)
        XCTAssertEqual(a.value(at: 18), 0.5, accuracy: 1e-8)
        XCTAssertEqual(m.value(at: 18), 0.5, accuracy: 1e-8)
        XCTAssertEqual(m.value(at: 22), 1, accuracy: 1e-8)
        let jaw = try XCTUnwrap(takeA.clip.joints.first { $0.joint == "upper" }?.rotation)
        XCTAssertEqual(jaw[1].value(at: 18), 0.2, accuracy: 1e-6)
        XCTAssertEqual(jaw[0].keys.map(\.tick), jaw[1].keys.map(\.tick))
        XCTAssertLessThan(a.keys.count, 12, "a straight hold needs no dense keys")
        XCTAssertEqual(try game.faceBake(take, for: "hero", clip: "Body").clip, takeA.clip)
    }

    func testSparseCaptureStrengthOffsetSmoothingAndMissingChannels() throws {
        let game = try performance()
        var take = FaceTake(samples: [
            FaceSample(time: 0, weights: ["blink": 0, "look": -1]),
            FaceSample(time: 0.1, weights: ["blink": 1, "other": 0.3]),
            FaceSample(time: 0.2, weights: ["blink": 0, "look": 1])
        ], offset: 12, strength: 0.5)
        let report = try game.faceBake(take, for: "hero", clip: "Body")
        XCTAssertEqual(report.unmapped, ["other"])
        XCTAssertEqual(report.controls, ["blink", "look"])
        XCTAssertEqual(report.from, 12)
        XCTAssertEqual(report.through, 24)
        let blink = try XCTUnwrap(report.clip.morphs?.first?.curve)
        XCTAssertEqual(blink.value(at: 11), 0)
        XCTAssertEqual(blink.value(at: 18), 0.5, accuracy: 1e-8)
        XCTAssertEqual(blink.value(at: 25), 0)
        let eyes = try XCTUnwrap(report.clip.joints.first { $0.joint == "upper" }?.rotation)
        XCTAssertEqual(eyes[0].value(at: 12), -0.1, accuracy: 1e-6)
        XCTAssertEqual(eyes[0].value(at: 18), 0, accuracy: 1e-6)
        XCTAssertEqual(eyes[0].value(at: 24), 0.1, accuracy: 1e-6)
        XCTAssertNil(report.clip.morphs?.first { $0.target == 0 })
        take.offset = -6
        take.smoothing = 1
        let cropped = try game.faceBake(take, for: "hero", clip: "Body")
        XCTAssertEqual(cropped.from, 0)
        XCTAssertEqual(cropped.through, 6)
        XCTAssertEqual(try XCTUnwrap(cropped.clip.morphs?.first?.curve.value(at: 0)), 4.0 / 9, accuracy: 1e-8)
        take.offset = 61
        XCTAssertThrowsError(try game.applyFaceTake(take, to: "Body", for: "hero"))
        XCTAssertEqual(game.poseClips["Body"], RigFixture.bend())
    }

    func testPunchInLeavesOtherCurvesAndManualCorrectionsAlone() throws {
        let game = try performance()
        let old = Curve(keys: [CurveKey(tick: 0, value: 0.25, interpolation: .linear),
                               CurveKey(tick: 60, value: 0.75, interpolation: .linear)])
        let other = MorphCurve(node: "arm", target: 1, curve: Curve(constant: 0.4))
        var body = RigFixture.bend()
        body.morphs = [other, MorphCurve(node: "arm", target: 0, curve: old)]
        body.joints.append(JointCurves(joint: "upper", translation: [old, old, old]))
        try game.setPoseClip(body, named: "Body")
        let take = FaceTake(cues: [FaceCue(start: 0, end: 0.2, control: "AA")], offset: 20, blend: 0)
        var clip = try game.applyFaceTake(take, to: "Body", for: "hero").clip
        XCTAssertEqual(clip.joints[0], body.joints[0])
        XCTAssertEqual(clip.joints[1].translation, body.joints[1].translation)
        XCTAssertEqual(clip.morphs?.first, other)
        let open = try XCTUnwrap(clip.morphs?.last?.curve)
        for tick in [0.0, 3, 19, 33, 40, 60] { XCTAssertEqual(open.value(at: tick), old.value(at: tick), accuracy: 1e-8) }
        XCTAssertEqual(open.value(at: 20), 1, accuracy: 1e-8)
        XCTAssertEqual(open.value(at: 32), 0, accuracy: 1e-8)
        clip.morphs![1].curve.setKey(CurveKey(tick: 25, value: 0.6, interpolation: .linear))
        try game.setPoseClip(clip, named: "Body")
        let data = try game.save()
        let loaded = Game(terrain: false)
        try loaded.load(data, assetRoot: FileManager.default.temporaryDirectory)
        XCTAssertEqual(loaded.entities["hero"]?.faceMap, game.entities["hero"]?.faceMap)
        XCTAssertEqual(loaded.poseClips["Body"], clip)
        XCTAssertEqual(try loaded.save(), data)
        XCTAssertEqual(try game.fork().entities["hero"]?.faceMap, game.entities["hero"]?.faceMap)
        let original = try RigFixture.game().save()
        XCTAssertFalse(String(decoding: original, as: UTF8.self).contains("faceMap"))
    }

    func testRejectMissingTargetsBadTimesAndShadowedShapesAtomically() throws {
        let game = try performance()
        let savedMap = game.entities["hero"]?.faceMap
        XCTAssertThrowsError(try game.setFaceMap([FaceBinding(control: "AA", shape: "absent")], on: "hero"))
        XCTAssertThrowsError(try game.setFaceMap([FaceBinding(control: "AA", joint: "notJaw")], on: "hero"))
        XCTAssertThrowsError(try game.setFaceMap([FaceBinding(control: "AA", shape: "open", joint: "upper")], on: "hero"))
        XCTAssertEqual(game.entities["hero"]?.faceMap, savedMap)
        for take in [
            FaceTake(cues: [FaceCue(start: 0, end: 0.25, control: "missing")]),
            FaceTake(cues: [FaceCue(start: 0, end: 1, control: "AA"), FaceCue(start: 0.5, end: 1, control: "M")]),
            FaceTake(samples: [FaceSample(time: 0.1, weights: ["blink": 2])]),
            FaceTake(samples: [FaceSample(time: 0.1, weights: ["look": 1]), FaceSample(time: 0.1, weights: ["look": 0])])
        ] { XCTAssertThrowsError(try game.applyFaceTake(take, to: "Body", for: "hero")) }
        try game.setShapeKeyValue("open", 0, on: "arm", entity: "hero")
        let vowel = FaceTake(cues: [FaceCue(start: 0, end: 0.2, control: "AA")])
        XCTAssertThrowsError(try game.applyFaceTake(vowel, to: "Body", for: "hero"))
        XCTAssertEqual(game.poseClips["Body"], RigFixture.bend())
        try game.setShapeKeyValue("open", nil, on: "arm", entity: "hero")
        try game.renameShapeKey("open", to: "part", on: "arm")
        XCTAssertEqual(game.entities["hero"]?.faceMap?.first?.shape, "part")
        XCTAssertNotNil(try game.applyFaceTake(vowel, to: "Body", for: "hero").clip.morphs)
    }

    func testAudioEnvelopeIsNeutralInSilenceAndDrivesOnlyMappedJaw() throws {
        let game = try performance()
        try game.setFaceMap([FaceBinding(control: "jawOpen", joint: "upper", gain: 0.6)], on: "hero")
        let silent = try AudioClip(sampleRate: 12000, frames: Array(repeating: .zero, count: 6000))
        let rest = try game.applyFaceTake(.jawEnvelope(silent), to: "Body", for: "hero").clip
        XCTAssertTrue(try XCTUnwrap(rest.joints.last?.rotation?[1]).keys.allSatisfy { $0.value == 0 })
        var signal = silent.frames
        for i in 2000..<4000 { signal[i] = V2(0.3, -0.3) }
        let sound = try AudioClip(sampleRate: 12000, frames: signal)
        let result = try game.applyFaceTake(.jawEnvelope(sound), to: "Body", for: "hero").clip
        let jaw = try XCTUnwrap(result.joints.last?.rotation?[1])
        XCTAssertEqual(jaw.value(at: 15), 0.6, accuracy: 1e-6)
        XCTAssertEqual(jaw.value(at: 27), 0, accuracy: 1e-6)
        XCTAssertNil(result.morphs)
        XCTAssertEqual(result.joints.first, RigFixture.bend().joints.first)
    }
}
