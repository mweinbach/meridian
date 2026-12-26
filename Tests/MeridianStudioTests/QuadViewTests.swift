#if os(macOS)
import AppKit
import Foundation
import Meridian
import XCTest
@testable import MeridianStudio

final class QuadViewTests: XCTestCase {
    func testQuadViewLayoutPartitionAndHitTesting() {
        XCTAssertTrue(QuadViewLayout.rects(in: .zero).isEmpty)
        let size = CGSize(width: 1001, height: 601)
        let rects = QuadViewLayout.rects(in: size)
        XCTAssertEqual(rects.count, 4)

        let top = rects[.top]!
        let persp = rects[.perspective]!
        let front = rects[.front]!
        let right = rects[.right]!

        XCTAssertEqual(top, CGRect(x: 0, y: 0, width: 500, height: 300))
        XCTAssertEqual(persp, CGRect(x: 500, y: 0, width: 501, height: 300))
        XCTAssertEqual(front, CGRect(x: 0, y: 300, width: 500, height: 301))
        XCTAssertEqual(right, CGRect(x: 500, y: 300, width: 501, height: 301))

        let totalArea = [top, persp, front, right].reduce(0.0) { $0 + $1.width * $1.height }
        XCTAssertEqual(totalArea, size.width * size.height, accuracy: 1e-6)

        XCTAssertEqual(QuadViewLayout.pane(at: CGPoint(x: 10, y: 10), in: size), .top)
        XCTAssertEqual(QuadViewLayout.pane(at: CGPoint(x: 600, y: 10), in: size), .perspective)
        XCTAssertEqual(QuadViewLayout.pane(at: CGPoint(x: 10, y: 400), in: size), .front)
        XCTAssertEqual(QuadViewLayout.pane(at: CGPoint(x: 600, y: 400), in: size), .right)
        XCTAssertEqual(QuadViewLayout.pane(at: CGPoint(x: 1001, y: 601), in: size), .right)
        XCTAssertNil(QuadViewLayout.pane(at: CGPoint(x: -1, y: 10), in: size))
    }

    func testQuadViewCameraOrientationsAndValidity() {
        let pivot = D3(3, 1, -2)
        let top = QuadViewCamera.camera(for: .top, around: pivot, distance: 12, aspect: 1.5)
        let front = QuadViewCamera.camera(for: .front, around: pivot, distance: 12, aspect: 1.5)
        let right = QuadViewCamera.camera(for: .right, around: pivot, distance: 12, aspect: 1.5)
        let custom = Camera(position: D3(5, 4, 8), yaw: 0.3, pitch: -0.2)
        let persp = QuadViewCamera.camera(for: .perspective, around: pivot, distance: 12, aspect: 1.5, perspective: custom)

        XCTAssertTrue(top.isValid)
        XCTAssertTrue(front.isValid)
        XCTAssertTrue(right.isValid)
        XCTAssertTrue(persp.isValid)

        XCTAssertLessThan(top.forward.y, -0.999)
        XCTAssertGreaterThan(top.position.y, pivot.y + 100)
        for camera in [top, front, right] {
            XCTAssertEqual(camera.orthographicHeight, 12)
            let rays = ViewRays(camera: camera, size: V2(600, 400))
            let start = V2(300, 200), end = V2(400, 160)
            let shift = rays.offset(from: start, to: end, pivot: pivot, constraint: .free, frame: .identity)
            XCTAssertEqual((shift * D3(camera.right)).sum(), 3, accuracy: 1e-4)
            XCTAssertEqual((shift * D3(camera.up)).sum(), 1.2, accuracy: 1e-4)
            let q = rays.project(pivot + shift + D3(camera.forward) * 50)
            XCTAssertEqual(q?.x ?? 0, end.x, accuracy: 0.001)
            XCTAssertEqual(q?.y ?? 0, end.y, accuracy: 0.001)
            let axis = rays.offset(from: start, to: end, pivot: pivot, constraint: .axis(0), frame: .identity)
            if abs(camera.right.x) > 0.99 { XCTAssertEqual(axis.x, 3, accuracy: 1e-4) }
        }

        XCTAssertLessThan(front.forward.z, -0.999)
        XCTAssertGreaterThan(front.position.z, pivot.z + 100)

        XCTAssertLessThan(right.forward.x, -0.999)
        XCTAssertGreaterThan(right.position.x, pivot.x + 100)

        XCTAssertEqual(persp, custom)
    }

    func testQuadViewZoomKeepsPivotAndPanTracksPointer() throws {
        let size = V2(640, 400), pivot = D3(10, 5, 11)
        var state = QuadViewState()
        state.distance = 10
        let p = V2(55, -27)
        for pane in QuadViewPane.allCases where pane.isOrthographic {
            let delta = QuadViewCamera.panOffset(for: pane, delta: p, paneHeight: 400, distance: state.distance)
            let camera = QuadViewCamera.camera(for: pane, around: pivot + delta, distance: state.distance, aspect: 1.6)
            let rays = ViewRays(camera: camera, size: size)
            let pixel = try XCTUnwrap(rays.project(pivot))
            XCTAssertEqual(pixel.x, 320 + p.x, accuracy: 0.001)
            XCTAssertEqual(pixel.y, 200 + p.y, accuracy: 0.001)
        }
        state.zoom(by: 0.5)
        let zoom = QuadViewCamera.camera(for: .front, around: pivot, distance: state.distance, aspect: 1.6)
        XCTAssertEqual(zoom.orthographicHeight, 5)
        let before = QuadViewCamera.camera(for: .front, around: pivot, distance: 10, aspect: 1.6)
        XCTAssertEqual(zoom.position, before.position, "Only the height changes on zoom")
        XCTAssertEqual(try XCTUnwrap(zoom.project(pivot, aspect: 1.6)).uv, V2(0.5, 0.5))
    }

    func testQuadViewZoomClampingAndPanOffset() {
        var state = QuadViewState()
        state.zoom(by: 0.0001)
        XCTAssertEqual(state.distance, QuadViewState.distanceRange.lowerBound)
        state.zoom(by: 1_000_000)
        XCTAssertEqual(state.distance, QuadViewState.distanceRange.upperBound)

        let pan = QuadViewCamera.panOffset(for: .front, delta: V2(100, -50), paneHeight: 500, distance: 10)
        XCTAssertEqual(pan.x, -2.0, accuracy: 1e-3)
        XCTAssertEqual(pan.y, -1.0, accuracy: 1e-3)
        XCTAssertEqual(QuadViewCamera.panOffset(for: .perspective, delta: V2(50, 50), paneHeight: 500, distance: 10), .zero)
    }

    @MainActor
    func testQuadViewToggleAndResourceCleanup() async throws {
        let editor = try Editor(url: nil, audioEnabled: false)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let game = Game(seed: 3, terrain: false)
        try game.upsert(Entity(id: "Anchor", mesh: "cube", position: D3(2, 1, -1)))
        editor.install(game, url: nil, root: root, name: "QuadTest", selection: .entity("Anchor"))

        XCTAssertFalse(editor.quadView)
        XCTAssertEqual(editor.activeQuadPane, .perspective)
        editor.toggleQuadView()
        XCTAssertTrue(editor.quadView)
        XCTAssertEqual(editor.quadViewState.pivot.x, 2, accuracy: 1e-6)

        if let renderer = try? AppleRenderer() {
            let stage = StageView(editor: editor, renderer: renderer)
            stage.frame = NSRect(x: 0, y: 0, width: 640, height: 400)
            stage.layoutSubtreeIfNeeded()
            let settings = try RenderSettings(width: 640, height: 400)
            let imgs = try stage.renderQuadImages(settings: settings)
            XCTAssertEqual(imgs.count, 4)
            stage.clearQuadImages()
            XCTAssertFalse(stage.hasQuadImages)
            stage.stop()
        }

        editor.toggleQuadView()
        XCTAssertFalse(editor.quadView)
    }
}
#endif
