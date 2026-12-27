import Foundation
import XCTest
@testable import Meridian

final class CameraCalibrationTests: XCTestCase {
    private let cloud = [
        D3(-1,-1,-4), D3(1,-1,-4), D3(-1,1,-4), D3(1,1,-4),
        D3(-1,-1,-8), D3(1,-1,-8), D3(-1,1,-8), D3(1,1,-8),
        D3(0.2, 0.4, -3), D3(-0.2, 0.5, -7)
    ]

    private func fixture() throws -> (Camera, CameraPlate) {
        var eye = Camera(position: D3(14, 3, -23), yaw: -0.63, pitch: 0.31, fovY: 0.81,
                         lens: CameraLens(fStop: 2.8, focusDistance: 8, sensorHeightMM: 18))
        eye.roll = -0.45
        let points = cloud.map { p in
            let side = D3(eye.right) * p.x + D3(eye.up) * p.y
            return eye.position + side - D3(eye.forward) * p.z
        }
        let pixels = try points.map { point in
            let hit = try XCTUnwrap(eye.project(point, aspect: 1.6))
            return SIMD2<Double>(hit.uv) * SIMD2<Double>(1600, 1000)
        }
        return (eye, CameraPlate(width: 1600, height: 1000, world: points, pixels: pixels))
    }

    func testKnownCameraRecoveryAndResidualsThroughRendererProjection() throws {
        let (eye, plate) = try fixture()
        var reference = Camera()
        reference.lens = eye.lens
        let result = try plate.solve(from: reference)
        XCTAssertEqual(result, try plate.solve(from: reference))
        XCTAssertLessThan((result.camera.position - eye.position).norm, 1e-4)
        XCTAssertLessThan(length(result.camera.forward - eye.forward), 1e-5)
        XCTAssertLessThan(length(result.camera.up - eye.up), 1e-5)
        XCTAssertEqual(result.camera.fovY, eye.fovY, accuracy: 1e-5)
        XCTAssertEqual(try XCTUnwrap(result.camera.roll), -0.45, accuracy: 1e-5)
        XCTAssertEqual(result.camera.lens, eye.lens)
        XCTAssertEqual(result.optics.sensorHeightMM, 18)
        XCTAssertEqual(result.residuals.count, cloud.count)
        XCTAssertLessThan(result.maxPixels, 0.002)
        XCTAssertLessThanOrEqual(result.rmsPixels, result.maxPixels)

        var pixels = plate.pixels
        pixels[0].x += 12
        let noisy = CameraPlate(width: 1600, height: 1000, world: plate.world, pixels: pixels)
        let fit = try noisy.solve()
        XCTAssertGreaterThan(fit.maxPixels, 2)
        XCTAssertLessThan(fit.residuals[0].x, -2)
        let game = try ShotTests.staged(), before = game.cutscenes["scene"]
        XCTAssertThrowsError(try game.solveCamera(noisy, in: "scene", at: 11, apply: true))
        XCTAssertEqual(game.cutscenes["scene"], before, "error threshold failure is atomic")
    }

    func testPlaneLineCoincidentImageMissingAndInvalidPairsAreRejected() throws {
        let (_, plate) = try fixture()
        let pixels = plate.pixels
        for points in [cloud.map { D3($0.x, $0.y, 1) }, cloud.map { D3($0.x, 0, 0) },
                       Array(repeating: .zero, count: cloud.count), Array(cloud.prefix(5))] {
            XCTAssertThrowsError(try CameraPlate(width: 1600, height: 1000, world: points, pixels: pixels).solve())
        }
        let flat = Array(repeating: SIMD2<Double>(900, 450), count: cloud.count)
        XCTAssertThrowsError(try CameraPlate(width: 1600, height: 1000, world: cloud, pixels: flat).solve())
        var bad = pixels
        bad[0].y = .nan
        XCTAssertThrowsError(try CameraPlate(width: 1600, height: 1000, world: cloud, pixels: bad).solve())
        XCTAssertThrowsError(try plate.solve(from: Camera(orthographicHeight: 2)))
        XCTAssertThrowsError(try CameraPlate(width: 0, height: 1000, world: cloud, pixels: pixels).solve())
    }

    func testApplyAtDirectorAndRigTicksPreservesUnitsOpticsAndShotTrims() throws {
        let game = try ShotTests.staged(), (_, plate) = try fixture()
        var sequence = try XCTUnwrap(game.cutscenes["scene"])
        sequence.shots?[1].cameraOffset = D3(0.3, -0.2, 0.08)
        sequence.shots?[1].rollOffset = 0.13
        try game.setCutscene(sequence, named: "scene")
        let before = game.cutscenes["scene"]
        let preview = try game.solveCamera(plate, in: "scene", at: 20)
        XCTAssertEqual(before, game.cutscenes["scene"])
        for tick in [20, 80] {
            let solved = try game.solveCamera(plate, in: "scene", at: tick, apply: true)
            let view = try game.posed(sequence: "scene", at: tick).viewCamera
            XCTAssertLessThan((view.position - preview.camera.position).norm, 1e-4)
            XCTAssertEqual(view.fovY, solved.camera.fovY, accuracy: 1e-5)
            XCTAssertLessThan(length(view.right - solved.camera.right), 1e-5)
            XCTAssertEqual(view.lens?.fStop, solved.camera.lens?.fStop)
            XCTAssertEqual(view.metadata(aspect: 1.6).sensorHeightMM, solved.optics.sensorHeightMM)
        }
        XCTAssertEqual(game.cutscenes["scene"]?.cameras.map(\.tick), [0, 20, 119])
        XCTAssertTrue(game.cutscenes["scene"]?.tracks?.contains { $0.path == "camera.focalLength" } == true)
    }
}
