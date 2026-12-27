#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

/// Window-independent geometry behind the viewport's camera drawing and picking.
final class CameraGuidesTests: XCTestCase {
    func testPortraitCropStaysInsideTheDeliveryFrame() {
        for aspect in [2.39, 16.0 / 9, 0.42] {
            let frame = CameraGuides.frame(in: CGSize(width: 1280, height: 720), aspect: aspect)
            let crop = CameraGuides.portraitCrop(frame)
            XCTAssertEqual(crop.midX, frame.midX, accuracy: 1e-6)
            XCTAssertEqual(crop.midY, frame.midY, accuracy: 1e-6)
            XCTAssertEqual(crop.width / crop.height, 9.0 / 16, accuracy: 1e-6)
            XCTAssertLessThanOrEqual(crop.width, frame.width + 1e-6)
            XCTAssertLessThanOrEqual(crop.height, frame.height + 1e-6)
        }
    }
    func testOutputFrameFitsTheTighterSideWithAPassepartout() {
        let wide = CameraGuides.frame(in: CGSize(width: 1000, height: 400), aspect: 16.0 / 9, margin: 0.05)
        XCTAssertEqual(wide.height, 360, accuracy: 1e-6, "a wide view is limited by its height")
        XCTAssertEqual(wide.width, 640, accuracy: 1e-6)
        XCTAssertEqual(wide.midX, 500, accuracy: 1e-6)
        XCTAssertEqual(wide.midY, 200, accuracy: 1e-6)
        let tall = CameraGuides.frame(in: CGSize(width: 400, height: 1000), aspect: 2.39, margin: 0)
        XCTAssertEqual(tall.width, 400, accuracy: 1e-6)
        XCTAssertEqual(tall.height, 400 / 2.39, accuracy: 1e-6)
        XCTAssertEqual(CameraGuides.frame(in: .zero, aspect: 1), .zero)
    }

    func testViewFieldOfViewShowsTheCameraFieldInsideTheFrame() {
        let size = CGSize(width: 1000, height: 500)
        let frame = CameraGuides.frame(in: size, aspect: 16.0 / 9, margin: 0.05)
        let fov: Float = 0.6
        let widened = CameraGuides.viewFOV(fov, frame: frame, in: size)
        // The frame's top edge in the widened view sits where the camera's field ends.
        var eye = Camera(position: .zero, yaw: 0, pitch: 0)
        eye.fovY = widened
        let edge = eye.position + D3(eye.forward) * 10 + D3(eye.up) * (10 * Double(tanf(fov / 2)))
        let p = try! XCTUnwrap(CameraGuides.project(edge, eye: eye, size: size))
        XCTAssertEqual(Double(p.y), Double(frame.minY), accuracy: 1e-3)
        XCTAssertEqual(CameraGuides.viewFOV(fov, frame: CGRect(origin: .zero, size: size), in: size), fov, accuracy: 1e-6)
    }

    func testSafeAreasAndThirds() {
        let frame = CGRect(x: 10, y: 20, width: 300, height: 150)
        let action = CameraGuides.inset(frame, keeping: CameraGuides.actionSafe)
        XCTAssertEqual(action.width, 279, accuracy: 1e-9)
        XCTAssertEqual(action.midX, frame.midX, accuracy: 1e-9)
        let lines = CameraGuides.thirds(frame)
        XCTAssertEqual(lines.count, 4)
        XCTAssertEqual(lines[0].0.x, 110, accuracy: 1e-9)
        XCTAssertEqual(lines[1].0.y, 70, accuracy: 1e-9)
        XCTAssertEqual(lines[3].1.y, 120, accuracy: 1e-9)
    }

    func testFrustumProjectsBackOntoTheCamerasOwnFrame() throws {
        var eye = Camera(position: D3(1, 2, 3), yaw: 0.4, pitch: -0.2)
        eye.fovY = 0.8
        eye.roll = 0.3
        let size = CGSize(width: 1600, height: 900)
        let corners = CameraGuides.frustum(eye, aspect: 16.0 / 9, distance: 4)
        let projected = try corners.map { try XCTUnwrap(CameraGuides.project($0, eye: eye, size: size)) }
        XCTAssertEqual(Double(projected[0].x), 0, accuracy: 1e-3, "top left")
        XCTAssertEqual(Double(projected[0].y), 0, accuracy: 1e-3)
        XCTAssertEqual(Double(projected[2].x), 1600, accuracy: 1e-3, "bottom right")
        XCTAssertEqual(Double(projected[2].y), 900, accuracy: 1e-3)
        XCTAssertNil(CameraGuides.project(eye.position - D3(eye.forward), eye: eye, size: size), "behind the camera")
        XCTAssertEqual(CameraGuides.gizmoDistance(V3(2, 1, 1)), 3, accuracy: 1e-9)
    }

    func testGizmoHitTestingPicksTheNearestOutline() {
        let outlines: [(id: String, points: [CGPoint])] = [
            ("a", [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100)]),
            ("b", [CGPoint(x: 0, y: 10), CGPoint(x: 100, y: 10)]),
        ]
        XCTAssertEqual(CameraGuides.nearest(CGPoint(x: 50, y: 3), outlines: outlines), "a")
        XCTAssertEqual(CameraGuides.nearest(CGPoint(x: 50, y: 8), outlines: outlines), "b")
        XCTAssertEqual(CameraGuides.nearest(CGPoint(x: 103, y: 50), outlines: outlines), "a")
        XCTAssertNil(CameraGuides.nearest(CGPoint(x: 50, y: 60), outlines: outlines), "the frame's inside is not a hit")
        XCTAssertEqual(CameraGuides.distance(CGPoint(x: -3, y: 4), toSegment: .zero, CGPoint(x: 10, y: 0)), 5, accuracy: 1e-9)
    }

    func testAimingKeepsRoll() {
        var eye = Camera(position: .zero, yaw: 0, pitch: 0)
        eye.roll = 0.2
        let aimed = CameraGuides.aiming(eye, at: D3(5, 5, 0))
        XCTAssertEqual(aimed.roll, 0.2)
        XCTAssertEqual(Meridian.dot(aimed.forward, V3(Float(1 / 2.0.squareRoot()), Float(1 / 2.0.squareRoot()), 0)), 1, accuracy: 1e-5)
    }
}
#endif
