#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class TimelineEditorTests: XCTestCase {
    private let box = AnimationTarget.entity("Box")

    @MainActor private func animatingEditor() throws -> Editor {
        let editor = try Editor(url: nil)
        try editor.newScene(.blank)
        try editor.game.upsert(Entity(id: "Box", position: D3(0, 1, 0)))
        try editor.game.upsert(Entity(id: "Lamp", position: D3(2, 1, 0)))
        editor.game.environment.lights = [PointLight(position: D3(4, 3, 0))]
        editor.newSequence("Shot")
        editor.toggleTimeline()
        XCTAssertTrue(editor.keyingActive)
        editor.setSelection([.entity("Box")])
        return editor
    }

    @MainActor func testKeyPhysicsControlAndEditColliderTransform() throws {
        let editor = try animatingEditor()
        var item = try XCTUnwrap(editor.game.entities["Box"])
        item.body = Body(gravity: 0)
        try editor.game.upsert(item)
        XCTAssertTrue(editor.carriesCollider("Box"))
        editor.keyColliderControl("Box", driven: true)
        editor.insertKeys(.location)
        editor.setPlayhead(30)
        editor.modify { $0.position.x = 2 }
        editor.keyColliderControl("Box", driven: false)
        let gate = try XCTUnwrap(editor.sequence?.track(box, "physics.kinematic"))
        XCTAssertEqual(gate.sample(at: 29), [1])
        XCTAssertEqual(gate.sample(at: 30), [0])
        XCTAssertEqual(editor.sequence?.track(box, "position")?.sample(at: 30), [2, 1, 0])
        XCTAssertEqual(editor.game.entities["Box"]?.body, item.body)
        editor.undo()
        XCTAssertEqual(editor.sequence?.track(box, "physics.kinematic")?.sample(at: 30), [1])
    }

    @MainActor func testAnimatedPropertiesKeyWhileStoredValuesStay() throws {
        let editor = try animatingEditor()
        let steps = editor.history.undo.count
        editor.insertKeys(.location)
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        XCTAssertEqual(editor.sequence?.track(box, "position")?.sample(at: 0), [0, 1, 0])
        XCTAssertEqual(editor.keyState(box, "position"), .keyed)

        editor.setPlayhead(60)
        XCTAssertEqual(editor.keyState(box, "position"), .animated)
        editor.modify { $0.position = D3(3, 1, 0) }
        XCTAssertEqual(editor.sequence?.track(box, "position")?.channels[0].keys.map(\.tick), [0, 60])
        XCTAssertEqual(editor.game.entities["Box"]?.position, D3(0, 1, 0), "the scene keeps its stored value")
        XCTAssertEqual(editor.shown(editor.game.entities["Box"]!).position, D3(3, 1, 0))
        XCTAssertEqual(editor.history.undo.count, steps + 2)

        editor.modify { $0.metallic = 0.7 }
        XCTAssertEqual(editor.game.entities["Box"]?.metallic, 0.7, "unanimated properties edit the scene")
        XCTAssertNil(editor.sequence?.track(box, "metallic"))

        editor.timeline.autoKey = true
        editor.modify { $0.roughness = 0.2 }
        XCTAssertEqual(editor.sequence?.track(box, "roughness")?.sample(at: 60)?.first ?? 0, 0.2, accuracy: 1e-6)
        XCTAssertNotEqual(editor.game.entities["Box"]?.roughness, 0.2)
        editor.undo()
        XCTAssertNil(editor.sequence?.track(box, "roughness"))

        editor.toggleKey(box, "position")
        XCTAssertEqual(editor.sequence?.track(box, "position")?.channels[0].keys.map(\.tick), [0])
        editor.showingTimeline = false
        editor.modify { $0.position = D3(5, 1, 0) }
        XCTAssertEqual(editor.game.entities["Box"]?.position, D3(5, 1, 0), "with the timeline closed edits are plain")
    }

    @MainActor func testInsertKeysCoversEverySelectedObjectAndLight() throws {
        let editor = try animatingEditor()
        editor.setSelection([.entity("Box"), .entity("Lamp"), .light(0)])
        let steps = editor.history.undo.count
        editor.insertKeys(.all)
        XCTAssertEqual(editor.history.undo.count, steps + 1, "one undo step for the whole selection")
        let tracks = Set((editor.sequence?.tracks ?? []).map { "\($0.target).\($0.path)" })
        XCTAssertEqual(tracks, ["entity:Box.position", "entity:Box.rotation", "entity:Box.scale", "entity:Lamp.position",
                                "entity:Lamp.rotation", "entity:Lamp.scale", "light:0.position"])
        editor.setSelection([])
        editor.message = nil
        editor.insertKeys()
        XCTAssertNotNil(editor.message)
    }

    @MainActor func testTimelineEditsAndDragsAreSingleUndoSteps() throws {
        let editor = try animatingEditor()
        editor.timeline.autoKey = true
        for (tick, value) in [(0, Float(0.1)), (30, 1), (90, 0.5)] {
            editor.setPlayhead(tick)
            editor.modify { $0.metallic = value }
        }
        let lane = KeyLane.channel(box, "metallic", 0)
        XCTAssertEqual(editor.sequence?.ticks(in: lane), [0, 30, 90])
        let steps = editor.history.undo.count
        editor.timeline.selection = [KeyRef(lane: lane, tick: 30)]
        editor.moveKeys(by: 4)
        XCTAssertEqual(editor.sequence?.ticks(in: lane), [0, 34, 90])
        XCTAssertEqual(editor.timeline.selection, [KeyRef(lane: lane, tick: 34)])
        XCTAssertEqual(editor.history.undo.count, steps + 1)

        editor.beginTimelineDrag()
        for delta in [2.0, 8, 12] { editor.dragTimeline { doc, selection in try doc.moving(selection, by: delta) } }
        editor.dragTimeline { doc, selection in try doc.moving(selection, by: 56) } // lands on 90: skipped
        editor.endTimelineDrag("Move keys")
        XCTAssertEqual(editor.sequence?.ticks(in: lane), [0, 46, 90])
        XCTAssertEqual(editor.history.undo.count, steps + 2)
        XCTAssertEqual(editor.history.undo.last?.label, "Move keys")

        editor.beginTimelineDrag()
        editor.dragTimeline { doc, selection in try doc.moving(selection, by: 20) }
        editor.endTimelineDrag("Move keys", cancel: true)
        XCTAssertEqual(editor.sequence?.ticks(in: lane), [0, 46, 90])
        XCTAssertEqual(editor.history.undo.count, steps + 2)

        editor.copyKeys()
        editor.setPlayhead(150)
        editor.pasteKeys()
        XCTAssertEqual(editor.sequence?.ticks(in: lane), [0, 46, 90, 150])
        editor.timeline.selection = [KeyRef(lane: lane, tick: 90), KeyRef(lane: lane, tick: 150)]
        editor.setPlayhead(90)
        editor.scaleKeys(by: 2)
        XCTAssertEqual(editor.sequence?.ticks(in: lane), [0, 46, 90, 210])
        editor.deleteKeys()
        XCTAssertEqual(editor.sequence?.ticks(in: lane), [0, 46])
        XCTAssertEqual(editor.history.undo.count, steps + 5)
        editor.undo()
        XCTAssertEqual(editor.sequence?.ticks(in: lane), [0, 46, 90, 210])
    }

    @MainActor func testLockedAndReadOnlyTracksIgnoreEdits() throws {
        let editor = try animatingEditor()
        editor.insertKeys(.location)
        let lane = KeyLane.channel(box, "position", 0)
        editor.selectAllKeys()
        XCTAssertTrue(editor.timeline.selection.contains(KeyRef(lane: lane, tick: 0)))
        editor.toggle(\.locked, lane.trackID)
        XCTAssertFalse(editor.timeline.selection.contains { $0.lane.trackID == lane.trackID }, "locking drops its keys")
        XCTAssertTrue(editor.timeline.selection.contains(KeyRef(lane: .camera, tick: 0)))
        let steps = editor.history.undo.count
        editor.timeline.selection = [KeyRef(lane: lane, tick: 0)]
        editor.deleteKeys()
        XCTAssertEqual(editor.history.undo.count, steps)
        XCTAssertNotNil(editor.sequence?.track(box, "position"))
    }

    @MainActor func testViewportTransformsKeyAtThePlayhead() throws {
        let editor = try animatingEditor()
        editor.timeline.autoKey = true
        editor.setPlayhead(30)
        XCTAssertTrue(editor.beginTransform(.move))
        var next = try XCTUnwrap(editor.transform)
        next.delta = .move(D3(2, 0, 0))
        editor.applyTransform(next)
        editor.confirmTransform()
        let track = try XCTUnwrap(editor.sequence?.track(box, "position"))
        XCTAssertEqual(track.sample(at: 30), [2, 1, 0])
        XCTAssertEqual(editor.game.entities["Box"]?.position, D3(0, 1, 0))
        editor.undo()
        XCTAssertNil(editor.sequence?.track(box, "position"))
    }

    @MainActor func testLegacyActorKeysBecomeCurvesWhenKeyed() throws {
        let editor = try animatingEditor()
        editor.updateSequence { $0.actors = ["Box": [ActorKey(tick: 0, position: D3(0, 1, 0)), ActorKey(tick: 60, position: D3(0, 1, 6))]] }
        editor.setPlayhead(120)
        editor.modify { $0.position = D3(9, 1, 0) }
        XCTAssertNil(editor.sequence?.actors?["Box"])
        let track = try XCTUnwrap(editor.sequence?.track(box, "position"))
        XCTAssertEqual(track.sample(at: 60), [0, 1, 6])
        XCTAssertEqual(track.sample(at: 120), [9, 1, 0])

        editor.updateSequence { $0.actors = ["Lamp": [ActorKey(tick: 0, position: D3(2, 1, 0))]] }
        editor.convertToCurves(.actor("Lamp"))
        XCTAssertNil(editor.sequence?.actors)
        XCTAssertNotNil(editor.sequence?.track(.entity("Lamp"), "position"))
    }

    @MainActor func testLoopsAreCreatedRenamedAndDeleted() throws {
        let editor = try animatingEditor()
        editor.newLoop("Spin", seconds: 2)
        XCTAssertEqual(editor.timelineDocument?.duration, 120)
        XCTAssertNil(editor.game.animations["Spin"], "a loop exists once it has a key")
        editor.timeline.autoKey = true
        editor.setPlayhead(60)
        editor.modify { $0.roughness = 0.9 }
        XCTAssertEqual(editor.game.animations["Spin"]?.tracks.first?.path, "roughness")
        XCTAssertNil(editor.timeline.draft)
        XCTAssertNil(editor.sequence?.track(box, "roughness"), "the sequence is untouched")
        editor.setLoopTiming(offset: 30)
        XCTAssertEqual(editor.game.animations["Spin"]?.offset, 30)
        editor.renameLoop(to: "Turn")
        XCTAssertNil(editor.game.animations["Spin"])
        XCTAssertEqual(editor.game.animations["Turn"]?.offset, 30)
        XCTAssertEqual(editor.timelineName, "Turn")
        editor.newLoop("Turn", seconds: 1)
        XCTAssertNotNil(editor.message)
        editor.deleteLoop()
        XCTAssertTrue(editor.game.animations.isEmpty)
        XCTAssertNil(editor.timeline.loop)
        XCTAssertEqual(editor.timelineName, "Shot")
    }

    @MainActor func testUndoAndRedoKeepTheTimelineOnTheSameLoop() throws {
        let editor = try animatingEditor()
        editor.newLoop("Spin", seconds: 2)
        editor.timeline.autoKey = true
        editor.setPlayhead(60)
        editor.modify { $0.roughness = 0.9 }
        editor.renameLoop(to: "Turn")
        editor.undo()
        XCTAssertNotNil(editor.game.animations["Spin"])
        XCTAssertEqual(editor.timelineName, "Spin", "undoing a rename follows the loop back")
        XCTAssertNotNil(editor.timelineDocument)
        editor.redo()
        XCTAssertEqual(editor.timelineName, "Turn")
        editor.undo()
        editor.undo()
        XCTAssertTrue(editor.game.animations.isEmpty)
        XCTAssertEqual(editor.timelineName, "Spin", "a loop without keys stays open as a draft")
        XCTAssertEqual(editor.timelineDocument?.duration, 120)
        editor.redo()
        XCTAssertEqual(editor.game.animations["Spin"]?.tracks.first?.path, "roughness")
        XCTAssertNil(editor.timeline.draft)
    }

    @MainActor func testStagingNeverChangesTheSavedScene() throws {
        let editor = try animatingEditor()
        editor.insertKeys(.location)
        editor.setPlayhead(90)
        editor.modify { $0.position = D3(0, 1, 8) }
        let saved = try editor.game.save()
        editor.timeline.muted = []
        let staged = try XCTUnwrap(editor.stagedGame())
        XCTAssertFalse(staged === editor.game)
        XCTAssertEqual(staged.presentedEntity("Box")?.position, D3(0, 1, 8))
        XCTAssertNil(editor.game.playback)
        XCTAssertEqual(try editor.game.save(), saved)
        editor.toggle(\.muted, "entity:Box.position")
        let muted = try XCTUnwrap(editor.stagedGame())
        XCTAssertEqual(muted.presentedEntity("Box")?.position, D3(0, 1, 0), "a muted track does not pose the stage")
        XCTAssertEqual(try editor.game.save(), saved)
    }

    @MainActor func testMarkersAndPlayheadStayInsideTheTimeline() throws {
        let editor = try animatingEditor()
        editor.setPlayhead(10_000)
        XCTAssertEqual(editor.playhead, editor.sequence?.duration)
        editor.setPlayhead(-5)
        XCTAssertEqual(editor.playhead, 0)
        for tick in [90, 30] { editor.setPlayhead(tick); editor.toggleMarker() }
        XCTAssertEqual(editor.markers.map(\.tick), [30, 90])
        editor.setPlayhead(0)
        editor.jumpToMarker(forward: true)
        XCTAssertEqual(editor.playhead, 30)
        editor.jumpToMarker(forward: true)
        XCTAssertEqual(editor.playhead, 90)
        editor.toggleMarker()
        XCTAssertEqual(editor.markers.map(\.tick), [30])
    }
}
#endif
