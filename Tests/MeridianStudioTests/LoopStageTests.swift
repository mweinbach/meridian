#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class LoopStageTests: XCTestCase {
    @MainActor func testLoopsPoseAtThePlayheadOnACopyAndPlay() throws {
        let editor = try Editor(url: nil)
        try editor.newScene(.blank)
        try editor.game.upsert(Entity(id: "Buoy", position: .zero))
        try editor.game.upsert(Entity(id: "Flag", position: .zero))
        let bob = PropertyTrack(target: .entity("Buoy"), path: "position", keys: [(0, [0, 0, 0]), (60, [0, 6, 0])], interpolation: .linear)
        try editor.game.setLoop(SceneLoop(duration: 60, tracks: [bob]), named: "bob")
        let wave = PropertyTrack(target: .entity("Flag"), path: "position", keys: [(0, [0, 0, 0]), (30, [3, 0, 0])], interpolation: .linear)
        try editor.game.setLoop(SceneLoop(duration: 30, tracks: [wave], offset: 7), named: "wave")
        let saved = try editor.game.save()
        editor.toggleTimeline()
        editor.chooseLoop("bob")
        XCTAssertTrue(editor.posing, "a loop poses without any sequence")
        editor.setPlayhead(30)
        let staged = try XCTUnwrap(editor.stagedGame())
        XCTAssertEqual(staged.presentedEntity("Buoy")?.position.y ?? 0, 3, accuracy: 1e-6, "the open loop is at the playhead")
        // The wave keeps its place relative to the bob: world time t - 7 into its 30-tick cycle.
        XCTAssertEqual(try XCTUnwrap(staged.presentedEntity("Flag")).position.x, 2.3, accuracy: 1e-6)
        editor.setPlayhead(35)
        XCTAssertEqual(try XCTUnwrap(editor.stagedGame()?.presentedEntity("Buoy")).position.y, 3.5, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(editor.stagedGame()?.presentedEntity("Flag")).position.x, 2.8, accuracy: 1e-6,
                       "other loops keep in step with the world clock")
        XCTAssertEqual(try editor.game.save(), saved, "posing never touches the document")

        editor.toggleLoopPlayback()
        XCTAssertTrue(editor.shots.playingLoop)
        editor.advanceLoop(by: 30)
        XCTAssertEqual(editor.timeline.loopTick, 5, "play wraps at the loop's end")
        editor.toggleLoopPlayback()
        editor.stopTransport()
        XCTAssertFalse(editor.shots.playingLoop)

        // Back on a sequence the copy is posed afresh, without the loop offsets.
        try editor.game.setCutscene(Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: .zero)]), named: "S")
        editor.chooseSequenceTimeline("S")
        let sequenceStage = try XCTUnwrap(editor.stagedGame())
        XCTAssertEqual(sequenceStage.animations["wave"]?.offset, 7)
    }
}
#endif
