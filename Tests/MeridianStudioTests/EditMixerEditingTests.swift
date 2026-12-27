#if os(macOS)
import Foundation
import XCTest
import Meridian
@testable import MeridianStudio

final class EditMixerEditingTests: XCTestCase {
    @MainActor private func fixture() throws -> Editor {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Audio/ChannelCheck.scene.json")
        let editor = try Editor(url: url, audioEnabled: false)
        editor.openEditNamed("Channel Check")
        return editor
    }

    @MainActor func testBusChangesIncludeRoutesInUndoAndReopen() throws {
        let editor = try fixture()
        let original = try XCTUnwrap(editor.openEdit)
        editor.replaceBus("Dialogue", with: "Principal")
        XCTAssertEqual(editor.openEdit?.audioTracks?[1].bus, "Principal")
        XCTAssertEqual(editor.openEdit?.audioTracks?[2].bus, "Principal")
        editor.undo()
        XCTAssertEqual(editor.openEdit, original)
        editor.redo()
        editor.replaceBus("Room", with: "Parallel")
        XCTAssertEqual(editor.openEdit?.audioTracks?[1].send?.bus, "Parallel")
        editor.replaceBus("Parallel", with: nil)
        XCTAssertNil(editor.openEdit?.audioTracks?[1].send)
        editor.undo()
        XCTAssertEqual(editor.openEdit?.audioTracks?[1].send?.bus, "Parallel")

        editor.changeStrip("Principal") { $0.pan = -0.25; $0.solo = true }
        editor.changeStrip(EditAudioMix.masterName) { $0.ceiling = 0.75 }
        let changed = try XCTUnwrap(editor.openEdit)
        editor.undo()
        XCTAssertEqual(editor.openEdit?.audioMix?.master.ceiling, original.audioMix?.master.ceiling)
        editor.redo()
        XCTAssertEqual(editor.openEdit, changed)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("mix.scene.json")
        try editor.writeScene(to: url)
        let reopened = try Editor(url: url, audioEnabled: false)
        reopened.openEditNamed("Channel Check")
        XCTAssertEqual(reopened.openEdit, changed)
        let preview = try XCTUnwrap(reopened.editPreview())
        let offline = try EditPlayer(reopened.game, edit: changed)
        try preview.seek(to: 103)
        try offline.seek(to: 103)
        XCTAssertEqual(try preview.advance(looping: false), try offline.sound())
        XCTAssertEqual(preview.player.masterMeter, offline.masterMeter)
        XCTAssertEqual(preview.player.busMeter("Bed")?.level, 0)
    }

    @MainActor func testClearMixerUndoAndGroupedPanGesture() throws {
        let editor = try fixture()
        let original = try XCTUnwrap(editor.openEdit)
        editor.removeMixer()
        XCTAssertNil(editor.openEdit?.audioMix)
        XCTAssertTrue(try XCTUnwrap(editor.openEdit?.audioTracks).allSatisfy { $0.bus == nil && $0.send == nil })
        editor.undo()
        XCTAssertEqual(editor.openEdit, original)
        editor.redo()
        editor.changeMixer("Enable mixer") { _ in }
        XCTAssertEqual(editor.openEdit?.audioMix, EditAudioMix())
        let start = try XCTUnwrap(editor.openEdit)
        for value in [0.125, 0.3, 0.9] {
            editor.dragEdit(from: start) { edit in
                var cut = edit
                MixAutomation.Lane.pan("Dialogue").set(Curve(constant: value), in: &cut)
                MixAutomation.Lane.clipPan(0).set(Curve(constant: -value), in: &cut)
                return cut
            }
        }
        editor.endEditDrag("Pan")
        XCTAssertEqual(editor.openEdit?.audioMix?.buses.first?.panCurve, Curve(constant: 0.9))
        XCTAssertEqual(editor.openEdit?.audioTracks?.first?.panCurve, Curve(constant: -0.9))
        editor.undo()
        XCTAssertEqual(editor.openEdit, start)
    }
}
#endif
