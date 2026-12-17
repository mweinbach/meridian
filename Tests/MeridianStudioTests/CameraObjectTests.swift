#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class CameraObjectTests: XCTestCase {
    @MainActor func testAddingACameraIsOneStepAtTheView() throws {
        let editor = try Editor(url: nil)
        try editor.newScene(.blank)
        editor.game.camera = Camera(position: D3(1, 2, 3), yaw: 0.5, pitch: -0.1)
        let steps = editor.history.undo.count
        editor.addCamera()
        let item = try XCTUnwrap(editor.cameraEntity)
        XCTAssertEqual(item.position, D3(1, 2, 3))
        XCTAssertEqual(item.camera?.focalLength, 35)
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        let view = try XCTUnwrap(editor.game.cameraView(item.id))
        XCTAssertEqual(view.yaw, 0.5, accuracy: 1e-6)
        XCTAssertEqual(view.pitch, -0.1, accuracy: 1e-6)
        editor.undo()
        XCTAssertTrue(editor.game.cameraIDs.isEmpty)
    }

    @MainActor func testPictureInPictureShowsTheSelectedCameraOnlyFromElsewhere() throws {
        let editor = try ShotFixture.editor()
        editor.setSelection([.entity("cam A")])
        XCTAssertEqual(editor.pictureCamera, "cam A")
        editor.lookThrough("cam A")
        XCTAssertNil(editor.pictureCamera, "not while looking through it")
        editor.lookThrough(nil)
        try editor.game.setEdit(Edit(clips: [EditClip(sequence: "scene", shot: "wide")]), named: "cut")
        editor.openEditNamed("cut")
        XCTAssertNotNil(editor.previewedEdit)
        XCTAssertNil(editor.pictureCamera, "not over an edit preview")
    }

    @MainActor func testLookingThroughSyncsTheViewAndRestoresTheFreeCamera() throws {
        let editor = try ShotFixture.editor()
        editor.showingTimeline = false
        let free = Camera(position: D3(9, 9, 9), yaw: 1, pitch: 0)
        editor.game.camera = free
        editor.lookThrough("cam A")
        let shown = try XCTUnwrap(editor.presented.camera)
        XCTAssertEqual(shown.position, D3(0, 1.5, 1))
        XCTAssertEqual(editor.game.camera.position, D3(0, 1.5, 1), "picking and gizmos use the camera's view")
        XCTAssertTrue(editor.lookingThrough)
        XCTAssertEqual(editor.steeredCamera, "cam A")
        editor.lookThrough(nil)
        _ = editor.presented
        XCTAssertEqual(editor.game.camera, free)

        // Navigating without the lock leaves the camera for the free view at its place.
        editor.lookThrough("cam A")
        _ = editor.presented
        var moved = editor.game.camera
        moved.position.x += 1
        editor.navigate(moved)
        XCTAssertNil(editor.shots.camera)
        XCTAssertEqual(editor.game.entities["cam A"]?.position, D3(0, 1.5, 1))
    }

    @MainActor func testLockedNavigationFliesTheCameraAsOneStep() throws {
        let editor = try ShotFixture.editor()
        editor.showingTimeline = false
        editor.lookThrough("cam A")
        editor.shots.lockToView = true
        _ = editor.presented
        let steps = editor.history.undo.count
        for i in 1...3 {
            var view = editor.game.camera
            view.position.x = Double(i)
            view.yaw = 0.1 * Float(i)
            editor.navigate(view)
        }
        editor.finishGesture(label: "Fly camera")
        XCTAssertEqual(editor.game.entities["cam A"]?.position.x ?? 0, 3, accuracy: 1e-6)
        XCTAssertEqual(editor.game.entities["cam A"]?.yaw ?? 0, 0.3, accuracy: 1e-5)
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        XCTAssertEqual(editor.shots.camera, "cam A", "the lock keeps looking through")
    }

    @MainActor func testLensChangesKeyThroughTheTimelineWhenAnimated() throws {
        let editor = try ShotFixture.editor()
        editor.setSelection([.entity("cam A")])
        editor.updateRig("cam A") { $0.fStop = 4 }
        XCTAssertEqual(editor.game.entities["cam A"]?.camera?.fStop, 4)
        editor.setLensMode("cam A", focal: false)
        let rig = try XCTUnwrap(editor.game.entities["cam A"]?.camera)
        XCTAssertNil(rig.focalLength)
        XCTAssertEqual(rig.fovY ?? 0, 2 * atan(12 / 35), accuracy: 1e-5, "switching mode keeps the view")
        editor.updateRig("cam A") { $0.fStop = 0.01 }
        XCTAssertNotNil(editor.message, "the core rejects an impossible stop")

        editor.toggleKey(.entity("cam A"), "camera.fStop")
        editor.setPlayhead(60)
        editor.updateRig("cam A") { $0.fStop = 11 }
        XCTAssertEqual(editor.game.entities["cam A"]?.camera?.fStop, 4, "the stored rig stays")
        XCTAssertEqual(editor.sequence?.track(.entity("cam A"), "camera.fStop")?.channels[0].keys.map(\.tick), [0, 60])

        editor.shots.pickingFocus = "cam A"
        editor.updateRig("cam A") { $0.focusTarget = nil; $0.focusDistance = 3 }
        XCTAssertEqual(editor.game.entities["cam A"]?.camera?.focusDistance, 3)
    }

    @MainActor func testFramingPlacesTheCameraInOneStep() throws {
        let editor = try ShotFixture.editor()
        editor.showingTimeline = false
        let steps = editor.history.undo.count
        editor.frame(["prop", "cam A"], with: "cam A")
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        let eye = try XCTUnwrap(editor.game.cameraView("cam A"))
        let visible = editor.game.visibleEntities(from: eye).first { $0.id == "prop" }
        XCTAssertNotNil(visible, "the subject is in frame")
        XCTAssertLessThan(abs(visible!.x), 0.05)
        XCTAssertLessThan(abs(visible!.y), 0.05)
        editor.frame(["cam A"], with: "cam A")
        XCTAssertNotNil(editor.message, "framing needs a subject besides the camera")
    }

    @MainActor func testCameraMovesBakeAsOneStepWithAPathPreview() throws {
        let editor = try ShotFixture.editor()
        editor.setSelection([.entity("cam A")])
        editor.setPlayhead(70)
        XCTAssertEqual(editor.moveRange, 60..<120, "the active shot's range")
        editor.shots.move.kind = .dolly
        editor.shots.move.distance = 2
        editor.shots.previewMove = true
        let path = try XCTUnwrap(editor.movePath())
        XCTAssertEqual(path.count, 65)
        let d = path.last! - path.first!
        XCTAssertEqual((d * d).sum().squareRoot(), 2, accuracy: 1e-3)
        let steps = editor.history.undo.count
        editor.applyMove()
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        XCTAssertNotNil(editor.sequence?.track(.entity("cam A"), "position"))
        XCTAssertEqual(editor.game.entities["cam A"]?.position, D3(0, 1.5, 1), "the scene keeps its stored camera")

        editor.shots.move.kind = .orbit
        editor.shots.move.target = nil
        editor.applyMove()
        XCTAssertNotNil(editor.message)
        XCTAssertEqual(editor.history.undo.count, steps + 1)
    }

    @MainActor func testShotReportListsWhatTheCameraSeesAndFocus() throws {
        let editor = try ShotFixture.editor()
        let report = try XCTUnwrap(editor.shotReport("cam A", subject: "hero"))
        XCTAssertEqual(report.visible.first?.id, "hero")
        XCTAssertFalse(report.visible.contains { $0.id == "cam A" })
        XCTAssertEqual(report.focus?.inFocus, true, "cam A focuses on the hero")
        XCTAssertEqual(try XCTUnwrap(editor.shotReport("cam A", subject: "prop")).focus?.subject, "prop")
    }

    @MainActor func testCameraGizmosArePickableOutlines() throws {
        let editor = try ShotFixture.editor()
        editor.showingTimeline = false
        editor.game.camera = Camera(position: D3(0, 3, 8), yaw: 0, pitch: -0.2)
        let size = CGSize(width: 800, height: 450)
        let outline = try XCTUnwrap(editor.cameraOutlines(size: size).first)
        XCTAssertEqual(outline.id, "cam A")
        XCTAssertEqual(editor.cameraHit(outline.points[0], size: size), "cam A")
        XCTAssertNil(editor.cameraHit(CGPoint(x: 5, y: 5), size: size))
        editor.lookThrough("cam A")
        XCTAssertTrue(editor.cameraOutlines(size: size).isEmpty, "the camera you look through has no gizmo")
    }
}
#endif
