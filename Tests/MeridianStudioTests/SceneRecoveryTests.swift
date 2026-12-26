#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

final class SceneRecoveryTests: XCTestCase {
    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Studio's interactive startup path, with no panels, renderer or user storage.
    @MainActor private func launch(_ directory: URL, url: URL? = nil,
                                    decide: @MainActor (RecoverySlot.Record, Bool) -> SceneRecovery.Decision = { _, _ in
                                        XCTFail("Unexpected recovery offer")
                                        return .later
                                    }) throws -> Editor {
        let editor = try SceneRecovery(directory: directory, interval: .milliseconds(5))
            .launch(url: url, audioEnabled: false, decide: decide, report: { XCTFail(String(describing: $0)) })
        let staging = editor.staging
        addTeardownBlock { try? FileManager.default.removeItem(at: staging) }
        return editor
    }

    @MainActor private func waitForCopy(_ editor: Editor) async throws {
        let write = try XCTUnwrap(editor.recovery?.work)
        await write.value
        XCTAssertNil(editor.recovery?.work)
        XCTAssertTrue(editor.dirty)
    }

    @MainActor func testUntitledRestartAfterLosingStagingWithImportAndMultires() async throws {
        let base = try temporaryFolder(), store = base.appendingPathComponent("Recovery", isDirectory: true)
        let editor = try launch(store)
        try editor.newScene(.blank)
        XCTAssertNil(editor.recovery?.work)
        let source = base.appendingPathComponent("sand.ppm")
        try Data("P3\n1 1\n255\n220 206 190\n".utf8).write(to: source)
        editor.importAsset(source, kind: "texture", assign: false)
        editor.create("box")
        editor.sculptThis(subdivide: 1, multires: true)
        let name = try XCTUnwrap(editor.sculptMode?.name)
        let key = try XCTUnwrap(editor.game.multires(name)?.key)
        try await waitForCopy(editor)
        XCTAssertNil(editor.document)
        XCTAssertTrue(try RecoverySlot.available(in: store).isEmpty, "A live session owns the copy")
        editor.recovery = nil
        try FileManager.default.removeItem(at: editor.staging)
        try FileManager.default.removeItem(at: source)

        let next = try launch(store) { record, conflict in
            XCTAssertNil(record.document)
            XCTAssertNil(record.project)
            XCTAssertFalse(conflict)
            return .recover
        }
        XCTAssertTrue(next.dirty)
        XCTAssertNil(next.document)
        XCTAssertTrue(next.history.isEmpty)
        XCTAssertEqual(next.game.multires(name)?.key, key)
        XCTAssertNotNil(next.game.texture("sand"))
        let scene = base.appendingPathComponent("portable.json")
        try next.writeScene(to: scene)
        XCTAssertFalse(next.dirty)
        XCTAssertTrue(try RecoverySlot.available(in: store).isEmpty)
        let reopened = try Editor(url: scene, audioEnabled: false)
        XCTAssertNotNil(reopened.game.texture("sand"))
        XCTAssertEqual(reopened.game.multires(name)?.key, key)
    }

    @MainActor func testMissingImportDuringWriteKeepsLastCompleteRevision() async throws {
        let base = try temporaryFolder(), store = base.appendingPathComponent("Recovery", isDirectory: true)
        let editor = try launch(store)
        try editor.newScene(.blank)
        editor.create("box")
        let id = try XCTUnwrap(editor.entity?.id)
        try await waitForCopy(editor)
        let source = base.appendingPathComponent("missing.ppm")
        try Data("P3\n1 1\n255\n1 2 3\n".utf8).write(to: source)
        editor.importAsset(source, kind: "texture", assign: false)
        XCTAssertNotNil(editor.game.texture("missing"))
        try FileManager.default.removeItem(at: editor.staging)
        let write = try XCTUnwrap(editor.recovery?.work)
        await write.value
        XCTAssertTrue(editor.dirty)
        editor.recovery = nil

        let reopened = try launch(store) { _, _ in .recover }
        XCTAssertNotNil(reopened.game.entities[id])
        XCTAssertNil(reopened.game.texture("missing"))
        XCTAssertTrue(reopened.dirty)
    }

    @MainActor func testChangedOriginalBlocksSaveAcrossTwoRestartsUntilSaveAs() async throws {
        let base = try temporaryFolder(), store = base.appendingPathComponent("Recovery", isDirectory: true)
        let scene = base.appendingPathComponent("level.json")
        let initial = try Game(terrain: false).save()
        try initial.write(to: scene)
        let editor = try launch(store, url: scene)
        editor.create("box")
        let id = try XCTUnwrap(editor.entity?.id)
        try await waitForCopy(editor)
        XCTAssertEqual(try Data(contentsOf: scene), initial)
        editor.recovery = nil

        let external = Data("changed after the crash".utf8)
        try external.write(to: scene, options: .atomic)
        let recovered = try launch(store, url: scene) { record, conflict in
            XCTAssertEqual(record.document?.path, scene.path)
            XCTAssertTrue(conflict)
            return .recover
        }
        XCTAssertNotNil(recovered.game.entities[id])
        XCTAssertTrue(recovered.dirty)
        XCTAssertEqual(recovered.documentBytes, initial)
        XCTAssertThrowsError(try recovered.writeScene(to: scene))
        XCTAssertEqual(try Data(contentsOf: scene), external)
        recovered.recovery = nil
        let again = try launch(store) { _, conflict in
            XCTAssertTrue(conflict)
            return .recover
        }
        XCTAssertThrowsError(try again.writeScene(to: scene))
        let other = base.appendingPathComponent("kept.json")
        try again.writeScene(to: other)
        XCTAssertEqual(try Data(contentsOf: scene), external)
        XCTAssertFalse(again.dirty)
        XCTAssertNotNil(try Editor(url: other, audioEnabled: false).game.entities[id])
        XCTAssertTrue(try RecoverySlot.available(in: store).isEmpty)
    }

    @MainActor func testNamedSculptOverlayAndInterruptedWritePreserveTheProject() async throws {
        let base = try temporaryFolder(), store = base.appendingPathComponent("Recovery", isDirectory: true)
        let scene = base.appendingPathComponent("model.json")
        let editor = try launch(store)
        try editor.newScene(.blank)
        editor.create("box")
        editor.sculptThis(subdivide: 1, multires: true)
        let name = try XCTUnwrap(editor.sculptMode?.name)
        try editor.writeScene(to: scene)
        let path = try XCTUnwrap(editor.game.meridianAssets[name]?.path)
        let file = try SceneAsset.resolve(path, root: base)
        let original = try Data(contentsOf: file), saved = try Data(contentsOf: scene)
        editor.subdivideMultires()
        let surface = try XCTUnwrap(editor.game.multires(name)).fileData()
        XCTAssertNotEqual(surface, original)
        try await waitForCopy(editor)
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(try Data(contentsOf: scene), saved)
        editor.recovery = nil

        // Simulate a kill while writing the next generation, before its atomic publication.
        let interrupted = UUID()
        do {
            let slot = try XCTUnwrap(RecoverySlot.available(in: store).first)
            let folder = slot.generation(interrupted)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("{".utf8).write(to: folder.appendingPathComponent("scene.json"))
            let previous = try slot.read()
            XCTAssertNotEqual(previous.id, interrupted)
            let assets = slot.generation(previous.id).appendingPathComponent("Assets", isDirectory: true)
            XCTAssertEqual(try Data(contentsOf: SceneAsset.resolve(path, root: assets)), surface)
        }
        let next = try launch(store) { _, conflict in
            XCTAssertFalse(conflict)
            return .recover
        }
        XCTAssertEqual(next.document?.path, scene.path)
        XCTAssertEqual(next.game.multires(name)?.fileData(), surface)
        XCTAssertEqual(try Data(contentsOf: file), original)
        next.create("sphere")
        try await waitForCopy(next)
        let slot = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: store, includingPropertiesForKeys: nil).first)
        let items = try FileManager.default.contentsOfDirectory(atPath: slot.path)
        XCTAssertEqual(items.compactMap(UUID.init(uuidString:)).count, 1)
        XCTAssertFalse(items.contains(interrupted.uuidString))
        try next.writeScene(to: scene)
        XCTAssertFalse(next.dirty)
        XCTAssertEqual(try Data(contentsOf: file), surface)
        XCTAssertTrue(try RecoverySlot.available(in: store).isEmpty)
    }

    @MainActor func testPreviewUsesAuthoredPhysicsAndSwitchDropsTheOldCopy() async throws {
        let store = try temporaryFolder()
        let editor = try launch(store)
        try editor.newScene(.blank)
        editor.create("box")
        let gravity = editor.game.physics.gravity
        editor.testPhysics()
        XCTAssertTrue(editor.testingPhysics)
        editor.game.physics.gravity = 3
        try await waitForCopy(editor)
        editor.recovery = nil
        let next = try launch(store) { _, _ in .recover }
        XCTAssertEqual(next.game.physics.gravity, gravity)
        XCTAssertFalse(next.playing)
        XCTAssertTrue(next.dirty)
        try next.newScene(.blank)
        XCTAssertFalse(next.dirty)
        XCTAssertNil(next.recovery?.work)
        XCTAssertTrue(try RecoverySlot.available(in: store).isEmpty)
    }

    @MainActor func testCoalescingUndoRedoAndCleanSaveCancelScheduledWork() async throws {
        let base = try temporaryFolder(), store = base.appendingPathComponent("Recovery", isDirectory: true)
        let editor = try launch(store)
        try editor.newScene(.blank)
        editor.create("box")
        let first = try XCTUnwrap(editor.recovery?.work)
        let id = try XCTUnwrap(editor.entity?.id)
        for x in 1...8 { editor.modify { $0.position.x = Double(x) } }
        XCTAssertEqual(first, editor.recovery?.work, "No new writer per inspector change")
        try await waitForCopy(editor)
        editor.recovery = nil
        let next = try launch(store) { _, _ in .recover }
        XCTAssertEqual(next.game.entities[id]?.position.x, 8)
        XCTAssertTrue(next.dirty)
        let scene = base.appendingPathComponent("saved.json")
        try next.writeScene(to: scene)
        XCTAssertFalse(next.dirty)
        XCTAssertTrue(try RecoverySlot.available(in: store).isEmpty)

        next.create("sphere")
        try await waitForCopy(next)
        next.undo()
        XCTAssertFalse(next.dirty)
        XCTAssertTrue(try RecoverySlot.available(in: store).isEmpty)
        next.redo()
        try await waitForCopy(next)
        next.recovery?.discard(for: next)
        XCTAssertTrue(try RecoverySlot.available(in: store).isEmpty)
        next.create("box")
        let scheduled = try XCTUnwrap(next.recovery?.work)
        try next.writeScene(to: scene)
        await scheduled.value
        XCTAssertTrue(try RecoverySlot.available(in: store).isEmpty)
    }

    @MainActor func testLaterAndExplicitDiscardOnLaunchLeaveTheOriginalAlone() async throws {
        let base = try temporaryFolder(), store = base.appendingPathComponent("Recovery", isDirectory: true)
        let scene = base.appendingPathComponent("scene.json")
        let saved = try Game(terrain: false).save()
        try saved.write(to: scene)
        let editor = try launch(store, url: scene)
        editor.create("sphere")
        try await waitForCopy(editor)
        editor.recovery = nil
        var offers = 0
        let clean = try launch(store, url: scene) { _, _ in offers += 1; return .later }
        XCTAssertFalse(clean.dirty)
        XCTAssertTrue(clean.game.entities.isEmpty)
        _ = try launch(store, url: scene) { _, _ in offers += 1; return .discard }
        XCTAssertEqual(offers, 2)
        XCTAssertEqual(try Data(contentsOf: scene), saved)
        XCTAssertTrue(try RecoverySlot.available(in: store).isEmpty)
    }
}
#endif
