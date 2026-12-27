#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

final class SmokeVolumePanelTests: XCTestCase {
    @MainActor private func makeEditor() throws -> Editor {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        return editor
    }

    @MainActor func testHighResolutionEditIsUndoableAndOverBudgetChangesAreRefused() async throws {
        let editor = try makeEditor()
        editor.addSmokeDomain()
        let id = try XCTUnwrap(editor.entity?.id)
        let before = editor.game.entities[id]?.smokeVolume
        var grid = SmokeVolume(resolution: [256, 128, 128])
        XCTAssertNil(editor.setSmokeVolume(grid))
        XCTAssertEqual(editor.game.entities[id]?.smokeVolume, grid)
        let count = editor.history.undo.count
        grid.pressureIterations = 33
        XCTAssertNotNil(editor.setSmokeVolume(grid))
        XCTAssertEqual(editor.history.undo.count, count)
        editor.undo()
        XCTAssertEqual(editor.game.entities[id]?.smokeVolume, before)
        editor.redo()
        XCTAssertEqual(editor.game.entities[id]?.smokeVolume?.resolution, [256, 128, 128])
    }

    @MainActor func testAddEditResetAndUndoSmokeDomainAndEmitter() async throws {
        let editor = try makeEditor()

        editor.addSmokeDomain()
        let domID = try XCTUnwrap(editor.entity?.id)
        XCTAssertNotNil(editor.game.entities[domID]?.smokeVolume)
        XCTAssertEqual(editor.game.entities[domID]?.scale, V3(4, 4, 4))

        let undoBeforeEdit = editor.history.undo.count
        var bad = SmokeVolume(anisotropy: 1.5)
        XCTAssertNotNil(editor.setSmokeVolume(bad))
        XCTAssertEqual(editor.history.undo.count, undoBeforeEdit)

        bad.anisotropy = 0.5
        bad.kind = .fireAndSmoke
        bad.resolution = [16, 20, 16]
        XCTAssertNil(editor.setSmokeVolume(bad))
        XCTAssertEqual(editor.game.entities[domID]?.smokeVolume?.kind, .fireAndSmoke)

        editor.addSmokeEmitter()
        let emID = try XCTUnwrap(editor.entity?.id)
        XCTAssertNotNil(editor.game.entities[emID]?.smokeEmitter)

        let em = SmokeEmitter(shape: .box, density: 2.0, temperature: 2.5, fuel: 1.5, rate: 20)
        XCTAssertNil(editor.setSmokeEmitter(em))
        XCTAssertEqual(editor.game.entities[emID]?.smokeEmitter?.shape, .box)

        // Undo removes emitter edit, emitter creation, domain edit, and domain creation.
        editor.undo() // undo emitter edit
        XCTAssertEqual(editor.game.entities[emID]?.smokeEmitter?.shape, .sphere)
        editor.undo() // undo addSmokeEmitter
        XCTAssertNil(editor.game.entities[emID])
        editor.undo() // undo domain edit
        XCTAssertEqual(editor.game.entities[domID]?.smokeVolume?.kind, .smoke)
        editor.undo() // undo addSmokeDomain
        XCTAssertNil(editor.game.entities[domID])

        // Redo restores domain and emitter, then test simulation reset.
        editor.redo() // addSmokeDomain
        editor.redo() // domain edit
        editor.redo() // addSmokeEmitter
        editor.redo() // emitter edit
        XCTAssertNotNil(editor.game.entities[domID]?.smokeVolume)
        editor.game.step(ticks: 10)
        let beforeReset = try editor.game.smokeReport(domID)
        XCTAssertGreaterThan(beforeReset.totalDensity, 0)
        editor.choose(.entity(domID))
        var dragVol = try XCTUnwrap(editor.game.entities[domID]?.smokeVolume)
        dragVol.dragStrength = 15.0
        XCTAssertNil(editor.setSmokeVolume(dragVol, coalesce: "dragStrength"))
        XCTAssertEqual(editor.game.entities[domID]?.smokeVolume?.dragStrength, 15.0)
        editor.undo()
        XCTAssertNil(editor.game.entities[domID]?.smokeVolume?.dragStrength)
        editor.redo()
        XCTAssertEqual(editor.game.entities[domID]?.smokeVolume?.dragStrength, 15.0)

        let tmpVDB = FileManager.default.temporaryDirectory.appendingPathComponent("studio-\(UUID().uuidString).vdb")
        defer { try? FileManager.default.removeItem(at: tmpVDB) }
        let report = try editor.game.exportSmokeVDB(entity: domID, to: tmpVDB)
        XCTAssertGreaterThan(report.activeVoxels, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tmpVDB.path))

        editor.resetSelectedSmokeVolume()
        let afterReset = try editor.game.smokeReport(domID)
        XCTAssertEqual(afterReset.totalDensity, 0)
    }
}
#endif
