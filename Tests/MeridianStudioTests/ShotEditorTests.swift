#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

@MainActor enum ShotFixture {
    /// A scene with two shots, a camera entity and the timeline open on the sequence.
    static func editor() throws -> Editor {
        let editor = try Editor(url: nil)
        try editor.newScene(.blank)
        let game = editor.game
        try game.upsert(Entity(id: "hero", position: D3(0, 1, -5)))
        try game.upsert(Entity(id: "prop", position: D3(3, 1, -8)))
        var rig = Entity(id: "cam A", position: D3(0, 1.5, 1))
        rig.camera = CameraRig(focalLength: 35, fStop: 2.8, focusTarget: "hero")
        try game.upsert(rig)
        var sequence = Cutscene(duration: 120, cameras: [CameraKey(tick: 0, position: D3(0, 2, 6)), CameraKey(tick: 119, position: D3(1, 2, 6))])
        sequence.shots = [Shot(name: "wide", start: 0, end: 60), Shot(name: "close", start: 60, end: 120, camera: "cam A")]
        try game.setCutscene(sequence, named: "scene")
        editor.sequenceName = "scene"
        editor.toggleTimeline()
        return editor
    }
}

final class ShotEditorTests: XCTestCase {
    private func sequence(_ shots: [Shot], duration: Int = 120) -> Cutscene {
        var s = Cutscene(duration: duration, cameras: [CameraKey(tick: 0, position: .zero)])
        s.shots = shots
        return s
    }

    func testAddAndSplitKeepShotsOrderedAndNonOverlapping() throws {
        var s = sequence([Shot(name: "a", start: 20, end: 50)])
        var (next, name) = try ShotOperations.adding(at: 60, camera: "cam", to: s)
        XCTAssertEqual(next.shots?.map(\.name), ["a", name])
        XCTAssertEqual(next.shots?[1].range, 60..<120)
        XCTAssertEqual(next.shots?[1].camera, "cam")
        (next, _) = try ShotOperations.adding(at: 5, camera: nil, to: next)
        XCTAssertEqual(next.shots?[0].range, 5..<20, "a new shot runs to the next one")
        XCTAssertThrowsError(try ShotOperations.adding(at: 30, camera: nil, to: next))
        XCTAssertEqual(try ShotOperations.adding(at: 70, camera: nil, to: sequence([])).0.shots?[0].range, 0..<120,
                       "the first shot covers the sequence")

        s = sequence([Shot(name: "Shot 1", start: 0, end: 100, camera: "cam")])
        s.shots![0].exposure = 1
        let (split, second) = try ShotOperations.splitting(at: 40, in: s)
        XCTAssertEqual(split.shots?.map(\.range), [0..<40, 40..<100])
        XCTAssertEqual(split.shots?[1].name, second)
        XCTAssertEqual(split.shots?[1].camera, "cam", "the second half keeps the camera and look")
        XCTAssertEqual(split.shots?[1].exposure, 1)
        XCTAssertThrowsError(try ShotOperations.splitting(at: 0, in: s), "not on an edge")
    }

    func testRenameReorderAndRemove() throws {
        let s = sequence([Shot(name: "a", start: 0, end: 30), Shot(name: "b", start: 40, end: 100, camera: "cam")])
        XCTAssertThrowsError(try ShotOperations.renaming("a", to: "b", in: s))
        XCTAssertThrowsError(try ShotOperations.renaming("a", to: "  ", in: s))
        XCTAssertEqual(try ShotOperations.renaming("a", to: " open ", in: s).shots?[0].name, "open")
        let swapped = try ShotOperations.moving("b", by: -1, in: s)
        XCTAssertEqual(swapped.shots?.map(\.name), ["b", "a"])
        XCTAssertEqual(swapped.shots?.map(\.range), [0..<60, 70..<100], "lengths and the gap are kept")
        XCTAssertEqual(swapped.shots?[0].camera, "cam")
        XCTAssertEqual(try ShotOperations.moving("a", by: -1, in: s), s, "the first shot cannot move earlier")
        XCTAssertNil(ShotOperations.removing("a", from: sequence([Shot(name: "a", start: 0, end: 30)])).shots)
    }

    func testEdgesMoveWithinNeighboursAndCutsRoll() {
        let s = sequence([Shot(name: "a", start: 0, end: 50), Shot(name: "b", start: 50, end: 80), Shot(name: "c", start: 90, end: 120)])
        let rolled = ShotOperations.moving(.cut(0), to: 30, in: s)
        XCTAssertEqual(rolled.shots?.map(\.range), [0..<30, 30..<80, 90..<120])
        XCTAssertEqual(ShotOperations.moving(.cut(0), to: 200, in: s, minimum: 2).shots?[1].range, 78..<80, "a cut keeps a frame in each shot")
        XCTAssertEqual(ShotOperations.moving(.end(1), to: 100, in: s).shots?[1].range, 50..<90, "an end stops at the next shot")
        XCTAssertEqual(ShotOperations.moving(.start(2), to: 85, in: s).shots?[2].range, 85..<120)
        XCTAssertEqual(ShotOperations.moving(.start(2), to: 60, in: s).shots?[2].range, 80..<120)
    }

    func testEdgeDragsSnapToKeysThenFrames() {
        var s = sequence([Shot(name: "a", start: 0, end: 60)])
        s.tracks = [PropertyTrack(target: .entity("x"), path: "position", keys: [(37, [0, 0, 0])])]
        let targets = ShotOperations.snapTicks(s)
        XCTAssertTrue(targets.contains(37))
        let rate = FrameRate(fps: 24)
        XCTAssertEqual(ShotOperations.snap(38.6, to: targets, radius: 3, rate: rate), 37, "a key within reach wins")
        XCTAssertEqual(ShotOperations.snap(44.2, to: targets, radius: 3, rate: rate), 45, "otherwise the nearest 24 fps frame")
    }

    func testShotLaneHitTesting() {
        let shots = [Shot(name: "a", start: 0, end: 60), Shot(name: "b", start: 60, end: 100), Shot(name: "c", start: 110, end: 120)]
        let lane = ShotLaneLayout(shots: shots, axis: TimeAxis(start: 0, ticksPerPoint: 1))
        XCTAssertEqual(lane.hit(CGPoint(x: 61, y: 10)), .edge(.cut(0)), "touching shots share one cut")
        XCTAssertEqual(lane.hit(CGPoint(x: 0, y: 10)), .edge(.start(0)))
        XCTAssertEqual(lane.hit(CGPoint(x: 102, y: 10)), .edge(.end(1)))
        XCTAssertEqual(lane.hit(CGPoint(x: 108, y: 10)), .edge(.start(2)))
        XCTAssertEqual(lane.hit(CGPoint(x: 30, y: 10)), .shot(0))
        XCTAssertNil(lane.hit(CGPoint(x: 105, y: 10)))
        XCTAssertNil(lane.hit(CGPoint(x: 30, y: 40)))
    }

    @MainActor func testShotEditsAreSingleUndoSteps() throws {
        let editor = try ShotFixture.editor()
        let steps = editor.history.undo.count
        editor.setPlayhead(30)
        editor.splitShot()
        XCTAssertEqual(editor.shotList.map(\.range), [0..<30, 30..<60, 60..<120])
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        editor.moveShot("close", by: -1)
        XCTAssertEqual(editor.shotList.map(\.name)[1], "close")
        editor.updateShot("close", label: "Hide") { $0.hide = ["prop"] }
        XCTAssertEqual(editor.sequence?.shot(named: "close")?.hide, ["prop"])
        editor.deleteShot("wide")
        XCTAssertNil(editor.sequence?.shot(named: "wide"))
        XCTAssertEqual(editor.history.undo.count, steps + 4)
        for _ in 0..<4 { editor.undo() }
        XCTAssertEqual(editor.shotList.map(\.name), ["wide", "close"])

        // A drag of a cut is one step however many changes it makes.
        editor.dragShotEdge(.cut(0), to: 40)
        editor.dragShotEdge(.cut(0), to: 45)
        editor.endShotDrag()
        XCTAssertEqual(editor.shotList.map(\.range), [0..<45, 45..<120])
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        XCTAssertEqual(editor.history.undo.last?.label, "Retime shot")
    }

    @MainActor func testRenamingAShotFollowsInEditsAndThePin() throws {
        let editor = try ShotFixture.editor()
        try editor.game.setEdit(Edit(clips: [EditClip(sequence: "scene", shot: "close"), EditClip(sequence: "scene", shot: "wide")]), named: "cut")
        editor.pin("close")
        editor.renameShot("close", to: "tight")
        XCTAssertEqual(editor.game.edits["cut"]?.clips.map(\.shot), ["tight", "wide"])
        XCTAssertEqual(editor.shots.pinned, "tight")
        editor.undo()
        XCTAssertEqual(editor.game.edits["cut"]?.clips.map(\.shot), ["close", "wide"])
        editor.deleteShot("wide")
        XCTAssertNotNil(editor.message, "an edit still cuts to the shot")
        XCTAssertNotNil(editor.sequence?.shot(named: "wide"))
    }

    @MainActor func testPinHoldsTheShotAndActivatingMovesThePlayhead() throws {
        let editor = try ShotFixture.editor()
        editor.activateShot("close")
        XCTAssertEqual(editor.sequenceTick, 60)
        XCTAssertEqual(editor.activeShot?.name, "close")
        editor.setPlayhead(10)
        XCTAssertEqual(editor.steeredCamera, nil, "the wide shot uses the sequence camera")
        editor.timeline.lookThrough = true
        editor.pin("close")
        XCTAssertEqual(editor.sequenceTick, 60, "pinning outside the shot moves to it")
        editor.setPlayhead(10)
        XCTAssertEqual(editor.activeShot?.name, "close")
        XCTAssertEqual(editor.steeredCamera, "cam A")
        let staged = try XCTUnwrap(editor.stagedGame())
        XCTAssertEqual(staged.viewCamera.position, try XCTUnwrap(editor.game.cameraView("cam A")).position, "the pin holds the shot's camera")
        editor.pin("close")
        XCTAssertNil(editor.shots.pinned)
        XCTAssertEqual(editor.sequenceTick, 10, "unpinning keeps the playhead")
        XCTAssertNotEqual(try XCTUnwrap(editor.stagedGame()).viewCamera.position, editor.game.cameraView("cam A")!.position)
    }
}
#endif
