#if os(macOS)
import Foundation
import Meridian
import XCTest
@testable import MeridianStudio

final class UndoHistoryTests: XCTestCase {
    /// Everything except the free camera, which undo deliberately leaves alone.
    @MainActor private func document(_ editor: Editor) throws -> Data {
        let camera = editor.game.camera
        editor.game.camera = Camera()
        defer { editor.game.camera = camera }
        return try editor.game.save()
    }

    func testResidualIgnoresOnlyEntitiesAndCamera() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "crate", position: .zero))
        let original = try game.save()
        XCTAssertEqual(SceneBytes.ranges(of: ["camera", "entities"], in: original).count, 2)
        game.camera.position = D3(4, 5, 6)
        try game.upsert(Entity(id: "crate", position: D3(1, 2, 3), color: V3(1, 0, 0)))
        try game.upsert(Entity(id: "barrel", position: .zero))
        let moved = try game.save()
        XCTAssertTrue(SceneBytes.residualEqual(original, moved))
        XCTAssertEqual(SceneBytes.residualHash(original), SceneBytes.residualHash(moved))
        game.environment.fogDensity += 0.001
        let lit = try game.save()
        XCTAssertFalse(SceneBytes.residualEqual(moved, lit))
        XCTAssertNotEqual(SceneBytes.residualHash(moved), SceneBytes.residualHash(lit))
        // A camera or entity key nested deeper is not a top-level member.
        let nested = Data(#"{"a":{"camera":1,"entities":[2]},"camera":{"x":"}"},"entities":[{"id":"q,]"}],"z":3}"#.utf8)
        let ranges = SceneBytes.ranges(of: ["camera", "entities"], in: nested)
        XCTAssertEqual(ranges.map { String(decoding: nested[$0], as: UTF8.self) }, [#"{"x":"}"}"#, #"[{"id":"q,]"}]"#])
    }

    @MainActor func testEntityEditsAreCompactAndGlobalEditsFallBackToSceneImages() throws {
        let editor = try stagedEditor()
        let original = try document(editor)
        let fog = editor.game.environment.fogDensity
        editor.choose(.entity("b"))
        editor.modify { $0.position.x = 7 }
        editor.environment { $0.fogDensity *= 2 }
        editor.setSelection([.entity("a"), .entity("c")])
        editor.modifyAll { $0.roughness = 0.2 }
        XCTAssertEqual(editor.history.undo.map(\.isCompact), [true, false, true])
        XCTAssertEqual(editor.history.undo.map(\.label), ["Edit b", "Edit scene settings", "Edit 2 objects"])
        let final = try document(editor)
        let camera = Camera(position: D3(9, 9, 9), yaw: 1)
        editor.navigate(camera)
        editor.undo(); editor.undo(); editor.undo()
        XCTAssertEqual(try document(editor), original)
        XCTAssertEqual(editor.game.camera, camera, "Undo never moves the view")
        XCTAssertFalse(editor.dirty)
        editor.redo(); editor.redo(); editor.redo()
        XCTAssertEqual(try document(editor), final)
        XCTAssertEqual(editor.picked, [.entity("a"), .entity("c")])
        editor.jump(toUndoCount: 1)
        XCTAssertEqual(editor.game.entities["b"]?.position.x, 7)
        XCTAssertEqual(editor.game.environment.fogDensity, fog)
        editor.jump(toUndoCount: 3)
        XCTAssertEqual(try document(editor), final)
    }

    @MainActor func testNoOpEditsLeaveNoStepAndCoalescedNudgesMerge() throws {
        let editor = try stagedEditor()
        editor.choose(.entity("a"))
        editor.modify { $0.position.x = -2 }
        editor.edit { _ in }
        XCTAssertFalse(editor.canUndo)
        XCTAssertFalse(editor.dirty)
        for _ in 0..<5 {
            editor.edit("Nudge", coalesce: "nudge:a") { game in
                var item = game.entities["a"]!
                item.position.x += 1
                try game.upsert(item)
            }
        }
        XCTAssertEqual(editor.history.undo.count, 1)
        editor.edit("Nudge", coalesce: "nudge:b") { game in
            var item = game.entities["b"]!
            item.position.x += 1
            try game.upsert(item)
        }
        XCTAssertEqual(editor.history.undo.count, 2)
        editor.undo()
        editor.undo()
        XCTAssertEqual(editor.game.entities["a"]?.position.x, -2)
        XCTAssertEqual(editor.game.entities["b"]?.position.x, 0)
    }

    @MainActor func testCancelledGestureRevertsInPlaceAndKeepsRedo() throws {
        let editor = try stagedEditor()
        editor.choose(.entity("a"))
        editor.modify { $0.yaw = 1 }
        editor.undo()
        editor.beginGesture()
        editor.modify { $0.scale = V3(repeating: 3) }
        editor.modify { $0.scale = V3(repeating: 4) }
        editor.finishGesture(cancel: true)
        XCTAssertEqual(editor.game.entities["a"]?.scale, V3(repeating: 1))
        XCTAssertTrue(editor.canRedo)
        editor.redo()
        XCTAssertEqual(editor.game.entities["a"]?.yaw, 1)
    }

    @MainActor func testUndoRefusesWhenTheSceneChangedBehindItsBack() throws {
        let editor = try stagedEditor()
        let fog = editor.game.environment.fogDensity
        editor.choose(.entity("a"))
        editor.modify { $0.position.y = 9 }
        editor.game.environment.fogDensity = 0.01
        editor.undo()
        XCTAssertNotNil(editor.message)
        XCTAssertEqual(editor.game.entities["a"]?.position.y, 9, "A failed step changes nothing")
        XCTAssertEqual(editor.history.undo.count, 1)
        editor.message = nil
        editor.game.environment.fogDensity = fog
        editor.undo()
        XCTAssertNil(editor.message)
        XCTAssertEqual(editor.game.entities["a"]?.position.y, 1)
    }

    @MainActor func testHistorySurvivesPlayPhysicsPreviewAndSequenceScrubbing() throws {
        let editor = try stagedEditor()
        try editor.game.setCutscene(Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: D3(0, 2, 4))]), named: "Pan")
        editor.sequenceName = "Pan"
        editor.choose(.entity("b"))
        editor.modify { $0.position.z = -8 }
        editor.mode = .fly
        editor.togglePlay()
        XCTAssertFalse(editor.canUndo)
        editor.undo()
        editor.game.step(ticks: 30)
        editor.togglePlay()
        XCTAssertEqual(editor.game.entities["b"]?.position.z, -8)
        editor.testPhysics()
        XCTAssertTrue(editor.testingPhysics)
        editor.game.physics.gravity = 3
        editor.stopPhysicsPreview(apply: true)
        XCTAssertEqual(editor.game.physics.gravity, 3)
        XCTAssertEqual(editor.history.undo.map(\.isCompact), [true, false])
        editor.toggleDirector()
        editor.previewSequence(at: 0, paused: true)
        XCTAssertTrue(editor.playing)
        editor.togglePlay()
        XCTAssertFalse(editor.playing)
        editor.undo()
        XCTAssertNotEqual(editor.game.physics.gravity, 3)
        editor.undo()
        XCTAssertEqual(editor.game.entities["b"]?.position.z, -5)
        editor.redo()
        editor.redo()
        XCTAssertEqual(editor.game.entities["b"]?.position.z, -8)
        XCTAssertEqual(editor.game.physics.gravity, 3)
    }

    @MainActor func testSaveOpenAndDirtyTrackingFollowTheHistory() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".scene.json")
        defer { try? FileManager.default.removeItem(at: url) }
        let editor = try stagedEditor()
        editor.choose(.entity("c"))
        editor.modify { $0.metallic = 1 }
        try editor.writeScene(to: url)
        XCTAssertFalse(editor.dirty)
        editor.undo()
        XCTAssertTrue(editor.dirty)
        editor.redo()
        XCTAssertFalse(editor.dirty)
        let reopened = try Editor(url: url)
        XCTAssertTrue(reopened.history.isEmpty)
        XCTAssertEqual(reopened.game.entities["c"]?.metallic, 1)
    }

    func testDepthAndSceneBudgetBoundTheStack() {
        var history = History()
        let state = EditorState(selection: .world, picked: [], step: 0, token: UUID(), opening: nil)
        let delta = EntityDelta(id: "a", before: Entity(id: "a", position: .zero), after: Entity(id: "a", position: D3(1, 0, 0)))
        for i in 0..<(History.depth + 25) {
            history.push(HistoryRecord(label: "\(i)", change: .entities([delta], residual: 1), before: state, after: state,
                                       coalesce: nil, time: Date()))
        }
        XCTAssertEqual(history.undo.count, History.depth)
        XCTAssertEqual(history.undo.first?.label, "25")
        let image = Checkpoint(data: Data(count: History.sceneBudget / 3 + 1), files: [:], root: URL(fileURLWithPath: "/"), state: state)
        for i in 0..<4 {
            history.push(HistoryRecord(label: "scene \(i)", change: .scene(image), before: state, after: state, coalesce: nil, time: Date()))
        }
        XCTAssertEqual(history.undo.filter { !$0.isCompact }.count, 2)
        XCTAssertEqual(history.undo.count, 2, "Older steps go with the dropped images")
    }

    /// Bytes retained per step for a move of one object in the default Headland scene.
    @MainActor func testMovingOneObjectRetainsAFractionOfTheScene() throws {
        let editor = try Editor(url: nil)
        let scene = try editor.game.save().count
        let id = try XCTUnwrap(editor.game.entities.keys.sorted().first)
        editor.choose(.entity(id))
        XCTAssertTrue(editor.beginTransform(.move))
        var next = try XCTUnwrap(editor.transform)
        next.delta = .move(D3(1, 0, 0))
        editor.applyTransform(next)
        editor.confirmTransform()
        let step = try XCTUnwrap(editor.history.undo.last)
        XCTAssertTrue(step.isCompact)
        XCTAssertLessThan(step.footprint * 20, scene, "\(step.footprint) bytes per step vs \(scene) for a scene image")
    }

    /// `MERIDIAN_MEASURE_UNDO=1 swift test --filter testBreakwaterUndoFootprint` prints the before/after figures.
    @MainActor func testBreakwaterUndoFootprint() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_MEASURE_UNDO"] == "1",
                          "Set MERIDIAN_MEASURE_UNDO=1 to load the complete Breakwater project")
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Breakwater")
        let editor = try Editor(url: folder)
        let image = try editor.game.save().count
        let ids = editor.game.entities.keys.filter { editor.game.entities[$0]?.parent == nil }.sorted()
        var compact = [Int]()
        for (i, id) in ids.prefix(24).enumerated() {
            editor.setSelection([.entity(id)])
            guard editor.beginTransform(i.isMultiple(of: 2) ? .move : .rotate), var next = editor.transform else { continue }
            next.delta = i.isMultiple(of: 2) ? .move(D3(0.5, 0, 0)) : .rotate(axis: D3(0, 1, 0), angle: 0.1)
            editor.applyTransform(next)
            editor.confirmTransform()
            if let step = editor.history.undo.last, step.isCompact { compact.append(step.footprint) }
        }
        editor.setSelection(Set(ids.prefix(10).map(Selection.entity)))
        editor.modifyAll { $0.roughness = 0.5 }
        let group = editor.history.undo.last?.footprint ?? 0
        let mean = compact.reduce(0, +) / max(1, compact.count)
        print("Breakwater undo · scene image \(image) B per step before · entity delta mean \(mean) B, max \(compact.max() ?? 0) B over \(compact.count) single-object steps · 10-object edit \(group) B · \(editor.history.undo.count) steps \(editor.history.footprint) B total")
        XCTAssertEqual(compact.count, min(24, ids.count))
        XCTAssertLessThan(mean * 100, image)
        for _ in editor.history.undo { editor.undo() }
        XCTAssertFalse(editor.dirty)
    }
}
#endif
