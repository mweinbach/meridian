#if os(macOS)
import AppKit
import XCTest
import Meridian
@testable import MeridianStudio

final class HUDEditingTests: XCTestCase {
    @MainActor func testKeyboardAcceptOwnsRepeatsAndKeyUpAfterDismissingMenu() throws {
        let game = Game(terrain: false)
        let menu = HUDWidget(id: "mode", kind: .menu, size: V2(300, 110),
                             choices: [.init("Continue", action: .dismiss), .init("Walk", action: .firstPerson)])
        try game.setHUD(HUDLayout(widgets: [menu]))
        let overlay = MissionOverlay(frame: .zero)
        func key(_ code: UInt16, type: NSEvent.EventType = .keyDown, repeated: Bool = false) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                          windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                          isARepeat: repeated, keyCode: code))
        }
        XCTAssertTrue(overlay.handleHUDKey(try key(125), game: game))
        XCTAssertEqual(game.focusedHUDChoice, 1)
        XCTAssertTrue(overlay.handleHUDKey(try key(49), game: game))
        XCTAssertEqual(game.viewMode, .firstPerson)
        XCTAssertFalse(game.hudCapturesInput)
        XCTAssertTrue(overlay.handleHUDKey(try key(49, repeated: true), game: game))
        XCTAssertTrue(overlay.handleHUDKey(try key(49, type: .keyUp), game: game))
        XCTAssertFalse(overlay.handleHUDKey(try key(49), game: game))
        XCTAssertEqual(game.tick, 0)
    }

    @MainActor func testUndoRedoEditingAndPlayIsolation() throws {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        let id = try XCTUnwrap(editor.addHUDWidget(.menu))
        let first = try XCTUnwrap(editor.game.hud)
        let baseline = editor.history.undo.count
        editor.editHUDWidget(id) {
            $0.anchor = .bottomRight
            $0.offset = V2(-60, -50)
            $0.choices[0].title = "Look around"
        }
        let edited = try XCTUnwrap(editor.game.hud)
        XCTAssertEqual(editor.history.undo.count, baseline + 1)
        XCTAssertNotEqual(edited, first)
        editor.undo()
        XCTAssertEqual(editor.game.hud, first)
        editor.undo()
        XCTAssertNil(editor.game.hud)
        editor.redo()
        editor.redo()
        XCTAssertEqual(editor.game.hud, edited)
        let undoCount = editor.history.undo.count
        let camera = editor.game.camera
        _ = editor.game.hudPresentation(preview: true)
        XCTAssertEqual(editor.game.camera, camera)
        editor.togglePlay()
        XCTAssertTrue(editor.playing)
        XCTAssertNil(editor.addHUDWidget(.panel))
        editor.editHUDWidget(id) { $0.offset = .zero }
        XCTAssertEqual(editor.game.hud, edited)
        XCTAssertTrue(editor.game.handleHUD(.cancel))
        XCTAssertNil(editor.game.focusedHUDChoice)
        editor.togglePlay()
        XCTAssertFalse(editor.playing)
        XCTAssertEqual(editor.game.hud, edited)
        XCTAssertEqual(editor.game.focusedHUDChoice, 0)
        XCTAssertEqual(editor.history.undo.count, undoCount)
    }
}
#endif
