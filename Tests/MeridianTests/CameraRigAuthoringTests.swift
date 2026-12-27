import Foundation
import XCTest
@testable import Meridian

final class CameraRigAuthoringTests: XCTestCase {
    func testDirectorRollWrapsThroughHalfTurnHoldsCutsAndConvertsToTracks() throws {
        let game = try ShotTests.staged()
        var sequence = try XCTUnwrap(game.cutscenes["scene"])
        let bank = Float.pi * 170 / 180
        sequence.cameras = [
            CameraKey(tick: 0, position: .zero, roll: bank),
            CameraKey(tick: 20, position: .zero, roll: -bank, interpolation: .cut),
            CameraKey(tick: 40, position: .zero)
        ]
        try game.setCutscene(sequence, named: "scene")
        let halfway = try game.posed(sequence: "scene", at: 10).viewCamera
        XCTAssertEqual(abs(try XCTUnwrap(halfway.roll)), .pi, accuracy: 1e-5)
        XCTAssertEqual(try game.posed(sequence: "scene", at: 39).viewCamera.roll, -bank)
        XCTAssertNil(try game.posed(sequence: "scene", at: 40).viewCamera.roll)
        let encoded = try JSONEncoder().encode(sequence)
        XCTAssertEqual(try JSONDecoder().decode(Cutscene.self, from: encoded), sequence)
        let converted = try game.convertCameraKeys(in: "scene")
        let curve = try XCTUnwrap(converted.tracks?.first { $0.path == "roll" })
        XCTAssertLessThan(abs(curve.channels[0].keys[1].value - Double(bank)), 0.4)
        let sampled = try game.posed(sequence: "scene", at: 10).viewCamera
        XCTAssertLessThan(length(sampled.right - halfway.right), 1e-5)
        sequence.cameras[0].roll = .infinity
        XCTAssertThrowsError(try game.setCutscene(sequence, named: "scene"))
        let old = try JSONDecoder().decode(CameraKey.self, from: Data(#"{"tick":0,"position":[1,2,3]}"#.utf8))
        XCTAssertNil(old.roll)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(old), as: UTF8.self).contains("roll"))
    }

    func testRailBankAndOffAxisFocusUseLocalKeysAndPhysicalDepth() throws {
        let game = try ShotTests.staged()
        var rig = try XCTUnwrap(game.entities["cam A"])
        rig.camera?.focusTarget = nil
        rig.roll = 170 * .pi / 180
        try game.upsert(rig)
        var rail = CameraMove(kind: .rail, from: 60, to: 100)
        rail.rail = [D3(0, 2, 1), D3(2, 2, 1), D3(2, 1.5, 1)]
        rail.easing = .linear
        try game.applyCameraMove(rail, in: "scene")
        var bank = CameraMove(kind: .bank, from: 60, to: 100)
        bank.degrees = 20
        try game.applyCameraMove(bank, in: "scene")
        let middle = try game.posed(sequence: "scene", at: 80).viewCamera
        XCTAssertLessThan((middle.position - D3(1, 1.875, 1)).norm, 1e-5)
        XCTAssertLessThan(length(middle.right + V3(1,0,0)), 1e-5)
        var pull = CameraMove(kind: .focusPull, from: 60, to: 100)
        pull.target = "prop"
        pull.offset = D3(3, 0, 1)
        try game.applyCameraMove(pull, in: "scene")
        let end = try game.posed(sequence: "scene", at: 100).viewCamera
        let point = try XCTUnwrap(game.entities["prop"]).position + D3(3, 0, 1)
        let axial = ((point - end.position) * D3(end.forward)).sum()
        XCTAssertEqual(Double(try XCTUnwrap(end.lens?.focusDistance)), axial, accuracy: 0.001)
        XCTAssertEqual(end.lens?.fStop, rig.camera?.fStop)
        rail.rail = [.zero]
        let saved = game.cutscenes["scene"]
        XCTAssertThrowsError(try game.applyCameraMove(rail, in: "scene"))
        XCTAssertEqual(saved, game.cutscenes["scene"])
    }

    func testHighFrequencyHandheldBakeRepeatsAndSamplesEveryTick() throws {
        func bake(_ hz: Double, _ seed: UInt64) throws -> [PropertyTrack] {
            let game = try ShotTests.staged()
            var shake = CameraMove(kind: .shake, from: 0, to: 59)
            shake.amplitude = 1
            shake.rollAmplitude = 0.35
            shake.frequency = hz
            shake.seed = seed
            try game.applyCameraMove(shake, in: "scene")
            return try XCTUnwrap(game.cutscenes["scene"]?.tracks)
        }
        let a = try bake(19, 123)
        XCTAssertEqual(a, try bake(19, 123))
        XCTAssertNotEqual(a, try bake(19, 124))
        XCTAssertNotEqual(a, try bake(13, 123))
        let bank = try XCTUnwrap(a.first { $0.path == "roll" })
        XCTAssertEqual(bank.channels[0].keys.count, 60)
        XCTAssertTrue(bank.channels[0].keys.allSatisfy { abs($0.value) <= 0.35 * .pi / 180 + 1e-6 })
        var alias = CameraMove(kind: .shake, from: 0, to: 59)
        alias.amplitude = 1
        alias.frequency = 20
        alias.step = 2
        XCTAssertNotNil(alias.problem)
    }

    func testPinnedOutputAndPreviewUseSameRollGateAndParallelProjection() throws {
        let game = try ShotTests.staged()
        var take = try XCTUnwrap(game.cutscenes["scene"]?.shot(named: "close"))
        take.cameraOffset = D3(0.25, -0.1, 0.5)
        take.rollOffset = 0.55
        try game.setShot(take, named: "close", in: "scene")
        var rig = try XCTUnwrap(game.entities["cam A"])
        rig.camera = CameraRig(focalLength: 50, sensorHeightMM: 16)
        try game.upsert(rig)
        for parallel in [false, true] {
            if parallel {
                rig.camera = CameraRig(orthographicHeight: 3.5)
                try game.upsert(rig)
            }
            let preview = try game.posed(sequence: "scene", at: 72).viewCamera
            let render = try game.posed(sequence: "scene", at: 72, shot: "close").scene(indirect: false, aspect: 1.5).camera
            XCTAssertEqual(preview.position, D3(0.25, 1.4, 1.5))
            XCTAssertEqual(try XCTUnwrap(render.roll), 0.55, accuracy: 1e-5)
            let meta = render.metadata(aspect: 1.5)
            var usd = USDCameraCurves(tolerance: nil, units: true, aspect: 1.5)
            usd.add(render, time: 72, placement: true)
            let vertical = try XCTUnwrap(usd.vertical.last?.first)
            let horizontal = try XCTUnwrap(usd.horizontal.last?.first)
            XCTAssertEqual(horizontal / vertical, 1.5, accuracy: 1e-6)
            XCTAssertEqual(usd.fStop.last?.first, 0)
            if parallel {
                XCTAssertNil(meta.focalLengthMM)
                XCTAssertEqual(meta.orthographicHeight, 3.5)
                XCTAssertEqual(vertical / 10, 3.5, accuracy: 1e-6)
            } else {
                let focal = try XCTUnwrap(usd.focal.last?.first)
                XCTAssertEqual(focal / 0.01, 50, accuracy: 1e-4)
                XCTAssertEqual(2 * atan(vertical / (2 * focal)), Double(preview.fovY), accuracy: 1e-6)
                XCTAssertEqual(try XCTUnwrap(meta.focalLengthMM), 50, accuracy: 1e-4)
                XCTAssertEqual(meta.sensorHeightMM, 16)
                XCTAssertNil(render.lens, "physical gate metadata preserves pinhole rendering")
            }
            for p in [D3(0.1, 1, -4), D3(-0.3, 2, -8)] {
                let a = try XCTUnwrap(preview.project(p, aspect: 1.5))
                let b = try XCTUnwrap(render.project(p, aspect: Float(horizontal / vertical)))
                XCTAssertEqual(a.uv, b.uv)
                let ray = render.viewRay(through: b.uv, aspect: 1.5)
                let point = render.position + D3(ray.origin) + D3(ray.direction) * Double(b.depth / dot(ray.direction, render.forward))
                XCTAssertLessThan((point - p).norm, 1e-4)
            }
        }
    }
}
