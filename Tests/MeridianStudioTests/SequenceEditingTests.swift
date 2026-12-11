#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class SequenceEditingTests: XCTestCase {
    @MainActor func testMovieShutterStartsSharpAndFollowsOutputCadence() throws {
        for (fps, minimum) in [(24, 144.0), (25, 150.0), (30, 180.0), (60, 360.0)] {
            let selection = MovieShutterSelection(fps: fps)
            XCTAssertEqual(selection.degrees, 0)
            XCTAssertEqual(selection.angles, minimum...360)
            selection.enabled = true
            XCTAssertEqual(selection.degrees, fps == 60 ? 360 : 180)
            for angle in [minimum, 360] {
                selection.angle = angle
                XCTAssertEqual(selection.degrees, angle)
                try MovieShutter.validate(selection.degrees, fps: fps)
            }
            selection.enabled = false
            XCTAssertEqual(selection.degrees, 0)
        }
    }

    @MainActor func testOpeningIsPreservedAcrossEditingPreviewAndSave() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".scene.json")
        defer { try? FileManager.default.removeItem(at: url) }
        let game = Game(terrain: false)
        game.camera.position = D3(1, 2, 4)
        try game.upsert(Entity(id: "actor", position: D3(0, 0, -2)))
        let shot = Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: D3(-2, 1, 1), target: "actor")],
                            actors: ["actor": [ActorKey(tick: 0, position: .zero)]])
        try game.setCutscene(shot, named: "Intro")
        try game.playCutscene("Intro", at: 14)
        try game.save().write(to: url)
        let editor = try Editor(url: url)
        XCTAssertNil(editor.game.playback)
        XCTAssertEqual(editor.game.camera, game.camera)
        XCTAssertEqual(editor.opening, game.playback)
        editor.toggleDirector()
        let original = try editor.game.save()
        editor.previewSequence(at: 38, paused: true)
        await editor.sequenceSeek?.value
        XCTAssertTrue(editor.playing)
        XCTAssertEqual(editor.game.playback?.tick, 38)
        XCTAssertEqual(editor.game.tick,38)
        editor.game.step(ticks: 10)
        XCTAssertEqual(editor.game.playback?.tick, 38)
        editor.playOrPauseSequence()
        editor.game.step(ticks: 12)
        XCTAssertEqual(editor.game.playback?.tick, 50)
        editor.togglePlay()
        XCTAssertFalse(editor.dirty)
        XCTAssertEqual(original, try editor.game.save())
        editor.rename("actor", to: "Dancer")
        XCTAssertEqual(editor.sequence?.actors?["Dancer"]?.count, 1)
        XCTAssertEqual(editor.sequence?.cameras.first?.target, "Dancer")
        editor.undo()
        XCTAssertEqual(editor.sequence?.cameras.first?.target, "actor")
        editor.redo()
        XCTAssertTrue(editor.save())
        let runtime = Game()
        try runtime.openScene(at: url)
        XCTAssertEqual(runtime.playback, game.playback)
        XCTAssertEqual(runtime.presentedEntity("Dancer")?.position, .zero)
    }

    @MainActor func testTimelineSeeksRewindMotionAndWaterFromANonzeroWorldTick() async throws {
        let editor = try Editor(url:nil)
        try editor.newScene(.blank)
        editor.mode = .fly
        editor.toggleDirector()
        editor.newSequence("Shore")
        editor.updateSequence { $0.duration = 840 }
        let wave = Ocean.Breaker(center:.zero,direction:V2(0,1),width:2.35,height:1.32,
                                 firstTick:91,duration:0.91,seed:401)
        editor.game.environment.ocean = Ocean(height:0,breakers:[wave])
        try editor.game.upsert(Entity(id:"Sill",position:D3(0,0.49,0.3),scale:V3(2.66,0.24,1.98)))
        try editor.game.upsert(Entity(id:"Carrier",position:D3(4,0,2),velocity:D3(0,0,-0.33)))
        editor.game.step(ticks:15)
        let baseline = try editor.game.save()
        let dirty = editor.dirty
        editor.previewSequence(at:0,paused:true)
        let start = try editor.game.fork()
        for t in [648,646,197,140,0,197] {
            editor.previewSequence(at:t,paused:true)
            XCTAssertEqual(editor.game.playback?.tick,t)
            await editor.sequenceSeek?.value
            let expected = try start.fork()
            expected.pauseCutscene(false)
            expected.step(ticks:t)
            expected.pauseCutscene()
            XCTAssertEqual(editor.game.tick,15+t)
            XCTAssertEqual(try editor.game.save(),try expected.save())
            XCTAssertEqual(editor.game.oceanSample(x:0,z:1.53,includeContact:true),
                           expected.oceanSample(x:0,z:1.53,includeContact:true))
        }
        editor.playOrPauseSequence()
        editor.game.step(ticks:7)
        XCTAssertEqual(editor.game.tick,219)
        XCTAssertEqual(editor.game.playback?.tick,204)
        editor.togglePlay()
        XCTAssertEqual(try editor.game.save(),baseline)
        XCTAssertEqual(editor.dirty,dirty)
    }

    @MainActor func testNewDragAndStopSupersedePendingSimulation() async throws {
        let editor = try Editor(url:nil)
        try editor.newScene(.blank)
        editor.toggleDirector()
        editor.newSequence("Chart")
        let baseline = try editor.game.save()
        editor.previewSequence(at:211,paused:true,dragging:true)
        let stale = try XCTUnwrap(editor.sequenceSeek)
        editor.previewSequence(at:73,paused:true)
        editor.playOrPauseSequence()
        await editor.sequenceSeek?.value
        await stale.value
        XCTAssertTrue(stale.isCancelled)
        XCTAssertEqual(editor.game.tick,73)
        XCTAssertEqual(editor.game.playback?.paused,false)
        editor.previewSequence(at:301,paused:true,dragging:true)
        let interrupted = try XCTUnwrap(editor.sequenceSeek)
        editor.togglePlay()
        await interrupted.value
        XCTAssertTrue(interrupted.isCancelled)
        XCTAssertNil(editor.sequenceSeek)
        XCTAssertNil(editor.resumeAfterSeek)
        XCTAssertFalse(editor.playing)
        XCTAssertEqual(try editor.game.save(),baseline)
        editor.sequenceTick = 51
        editor.togglePlay()
        await editor.sequenceSeek?.value
        XCTAssertEqual(editor.game.tick,51)
        XCTAssertEqual(editor.game.playback?.paused,false)
        editor.togglePlay()
        XCTAssertEqual(try editor.game.save(),baseline)
    }

    @MainActor func testHighWaterAtTheRockMatchesContinuousPlayback() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_VERIFY_MARA"] == "1",
                          "Set MERIDIAN_VERIFY_MARA=1 to load the complete project")
        let folder = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Breakwater")
        let editor = try Editor(url:folder)
        editor.toggleDirector()
        editor.sequenceName = "High Water"
        let original = try editor.game.save()
        let direct = try editor.game.fork()
        try direct.playCutscene("High Water")
        editor.previewSequence(at:832,paused:true)
        let pending = try XCTUnwrap(editor.sequenceSeek)
        XCTAssertEqual(editor.game.playback?.tick,832)
        XCTAssertEqual(editor.game.tick,0)
        await pending.value
        XCTAssertEqual(editor.game.tick,832)
        XCTAssertNil(editor.resumeAfterSeek)
        direct.step(ticks:832)
        direct.pauseCutscene()
        XCTAssertEqual(editor.game.viewCamera,direct.viewCamera)
        XCTAssertEqual(try editor.game.save(),try direct.save())
        let point = try XCTUnwrap(editor.game.oceanSample(x:5.24,z:-15.22,includeContact:true))
        XCTAssertEqual(point,direct.oceanSample(x:5.24,z:-15.22,includeContact:true))
        XCTAssertTrue(point.runoff?.contains { $0.film?.entity == "Sea Skerry 108" } == true)
        editor.previewSequence(at:814,paused:true)
        await editor.sequenceSeek?.value
        XCTAssertEqual(editor.game.tick,814)
        let film = try XCTUnwrap(editor.game.oceanSample(x:5.24,z:-15.22,includeContact:true)?.runoff?.first?.film)
        XCTAssertGreaterThan(film.depth,0.04)
        editor.togglePlay()
        XCTAssertEqual(try editor.game.save(),original)
        XCTAssertFalse(editor.dirty)
    }

    @MainActor func testRecordingRollbackAndPlayheadBounds() throws {
        let editor = try Editor(url: nil)
        try editor.newScene(.blank)
        editor.toggleDirector()
        editor.newSequence("Arrival")
        editor.setOpening(true)
        editor.sequenceTick = 90
        editor.navigate(Camera(position: D3(1, 2, 3)))
        editor.captureCamera()
        XCTAssertEqual(editor.sequence?.cameras.map(\.tick), [0, 90])
        editor.addCue(caption: "One", sound: nil, duration: 30, source: nil)
        let before = try editor.game.save()
        editor.addCue(caption: "Overlap", sound: nil, duration: 10, source: nil)
        XCTAssertNotNil(editor.message)
        XCTAssertEqual(try editor.game.save(), before)
        editor.message = nil
        editor.updateSequence { $0.duration = 40 }
        XCTAssertEqual(try editor.game.save(), before)
        editor.sequenceTick = 360
        editor.previewSequence(at: 360, paused: true)
        XCTAssertEqual(editor.game.playback?.tick, 359)
        editor.togglePlay()
        editor.removeSequence()
        XCTAssertNil(editor.opening)
        XCTAssertNil(editor.sequence)
        editor.undo()
        XCTAssertEqual(editor.sequenceName, "Arrival")
        XCTAssertEqual(editor.opening?.name, "Arrival")
    }
}
#endif
