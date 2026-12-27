import Foundation
import XCTest
@testable import Meridian

final class HUDLayoutTests: XCTestCase {
    private func menu(visibility: HUDVisibility = .always) -> HUDWidget {
        HUDWidget(id: "views", kind: .menu, anchor: .center, size: V2(280, 144), visibility: visibility,
                  text: "View", choices: [.init("Continue", action: .dismiss), .init("First person", action: .firstPerson)])
    }

    func testAnchorsScaleInsetAndClampInLandscapePortraitAndSquare() throws {
        let edge = HUDWidget(id: "map", kind: .panel, anchor: .bottomRight, offset: V2(-10, -6), size: V2(250, 90))
        let layout = HUDLayout(widgets: [edge], margin: 16)
        let standard = HUDViewport(size: V2(1152, 648))
        let normal = try XCTUnwrap(standard.rect(for: edge, in: layout))
        XCTAssertEqual(normal.origin, V2(876, 536))
        let retina = HUDViewport(size: 2 * standard.size)
        let large = try XCTUnwrap(retina.rect(for: edge, in: layout))
        XCTAssertEqual(large.origin, normal.origin * 2)
        XCTAssertEqual(large.size, normal.size * 2)
        for dimensions in [V2(390, 844), V2(800, 800), V2(2048, 640), V2(800, 600)] {
            let viewport = HUDViewport(size: dimensions, topLeft: V2(12, 48), bottomRight: V2(6, 26))
            let safe = try XCTUnwrap(viewport.safeArea(for: layout))
            for anchor in HUDAnchor.allCases {
                var widget = edge
                widget.anchor = anchor
                widget.offset = .zero
                let frame = try XCTUnwrap(viewport.rect(for: widget, in: layout))
                XCTAssertEqual(frame.origin, safe.rect.origin + anchor.pivot * (safe.rect.size - frame.size))
                widget.offset = V2(-3000, 3000)
                widget.size = V2(900, 300)
                let pinned = try XCTUnwrap(viewport.rect(for: widget, in: layout))
                XCTAssertEqual(pinned.origin.x, safe.rect.origin.x, accuracy: 0.001)
                XCTAssertEqual(pinned.origin.y + pinned.size.y, safe.rect.origin.y + safe.rect.size.y, accuracy: 0.001)
                XCTAssertEqual(pinned.size.x / pinned.size.y, 3, accuracy: 0.001)
            }
        }
        XCTAssertNil(HUDViewport(size: .zero).rect(for: edge, in: layout))
    }

    func testModalHitTestingUsesPaintedRowsAndCannotFallThrough() throws {
        let game = Game(terrain: false)
        let panel = HUDWidget(id: "back", kind: .panel, size: V2(300, 60))
        try game.setHUD(HUDLayout(widgets: [menu(), panel]))
        XCTAssertEqual(game.focusedHUDChoice, 0)
        XCTAssertTrue(game.handleHUD(.previous))
        XCTAssertEqual(game.focusedHUDChoice, 1)
        XCTAssertTrue(game.handleHUD(.next))
        XCTAssertEqual(game.focusedHUDChoice, 0)
        for size in [V2(1280, 720), V2(360, 800), V2(720, 540)] {
            let v = HUDViewport(size: size, topLeft: V2(16, 32))
            let front = try XCTUnwrap(game.hudPresentation()?.frames(in: v).last)
            XCTAssertEqual(front.item.widget.id, "views")
            XCTAssertTrue(game.handleHUDPointer(at: .zero, in: v))
            XCTAssertTrue(game.handleHUDPointer(at: front.row(-1).center, in: v))
            XCTAssertTrue(game.handleHUDPointer(at: front.rect.origin + V2(front.rect.size.x, 1), in: v))
            XCTAssertTrue(game.hudCapturesInput)
            XCTAssertEqual(game.viewMode, .fly)
            XCTAssertTrue(game.handleHUDPointer(at: front.row(1).center, in: v, press: false))
            XCTAssertEqual(game.focusedHUDChoice, 1)
            XCTAssertEqual(game.viewMode, .fly)
            XCTAssertTrue(game.handleHUDPointer(at: front.row(1).center, in: v))
            XCTAssertEqual(game.viewMode, .firstPerson)
            XCTAssertFalse(game.hudCapturesInput)
            XCTAssertFalse(game.handleHUDPointer(at: front.row(1).center, in: v))
            game.setView(.fly)
            XCTAssertTrue(game.handleHUD(.toggle))
        }
        try game.setHUD(HUDLayout(widgets: [menu(visibility: .hidden)]))
        XCTAssertFalse(game.handleHUD(.accept))
        XCTAssertFalse(game.handleHUD(.toggle))
        XCTAssertFalse(game.handleHUDPointer(at: V2(576, 324), in: .init(size: V2(1152, 648))))
        XCTAssertTrue(try XCTUnwrap(game.hudPresentation()).items.isEmpty)
        XCTAssertEqual(game.hudPresentation(preview: true)?.items.count, 1)
    }

    func testPointerDismissAndReopenNeverUseAnInvisiblePrompt() throws {
        let game = Game(terrain: false)
        let open = HUDWidget(id: "options", kind: .prompt, anchor: .topRight, size: V2(200, 50), binding: .openMenu)
        let layout = HUDLayout(widgets: [open, menu()])
        let viewport = HUDViewport(size: V2(1024, 768))
        let point = try XCTUnwrap(viewport.rect(for: open, in: layout)).center
        try game.setHUD(layout)
        XCTAssertTrue(game.handleHUD(.cancel))
        XCTAssertFalse(game.hudCapturesInput)
        XCTAssertTrue(game.handleHUDPointer(at: point, in: viewport))
        XCTAssertTrue(game.hudCapturesInput)
        XCTAssertTrue(game.handleHUD(.accept))
        var hidden = open
        hidden.visibility = .hidden
        try game.setHUD(HUDLayout(widgets: [hidden, menu()]))
        game.handleHUD(.cancel)
        XCTAssertFalse(game.handleHUDPointer(at: point, in: viewport))
        XCTAssertNil(game.focusedHUDChoice)
    }

    func testReusingComposerClearsLegacyTargetsAndRestoresThemAfterClearingLayout() throws {
        let game = Game(terrain: true)
        var hud = PortableHUD()
        hud.layout(game, width: 1152, height: 648, touch: true)
        let builtin = hud.strokes.map(\.endpoints)
        XCTAssertFalse(builtin.isEmpty)
        let panel = HUDWidget(id: "hide", kind: .panel, size: V2(200, 80), visibility: .hidden)
        try game.setHUD(HUDLayout(widgets: [panel]))
        hud.layout(game, width: 1152, height: 648, touch: true)
        XCTAssertTrue(hud.strokes.isEmpty)
        XCTAssertTrue(hud.buttons.isEmpty)
        try game.setHUD(nil)
        hud.layout(game, width: 1152, height: 648, touch: true)
        XCTAssertEqual(hud.strokes.map(\.endpoints), builtin)
    }

    func testControllerConsumesEdgesMovementAndHeldJumpWithoutAdvancingTheWorld() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "mark", position: .zero))
        game.setView(.thirdPerson, at: .zero)
        try game.setMission(title: "Visit", steps: [.init(target: "mark", title: "Talk")])
        XCTAssertEqual(game.missionStatus?.canInteract, true)
        try game.setHUD(HUDLayout(widgets: [menu()]))
        var pad = GamepadController()
        let motion = Input(move: V3(0, 0, 1), look: V2(1, 0))
        pad.update(.init(movement: V2(0, -1)))
        XCTAssertEqual(pad.input(for: game, merging: motion), Input())
        XCTAssertEqual(game.focusedHUDChoice, 1)
        XCTAssertEqual(pad.input(for: game), Input())
        XCTAssertEqual(game.focusedHUDChoice, 1)
        pad.update(.init(buttons: [.jump, .interact, .view, .impact]))
        XCTAssertEqual(pad.input(for: game, merging: motion), Input())
        XCTAssertEqual(game.viewMode, .firstPerson)
        XCTAssertEqual(game.mission?.completedCount, 0)
        XCTAssertEqual(pad.input(for: game), Input())
        pad.update(.init())
        XCTAssertEqual(pad.input(for: game, merging: motion), motion)
        XCTAssertEqual(game.tick, 0)
        pad.update(.init(buttons: .interact))
        _ = pad.input(for: game)
        XCTAssertEqual(game.mission?.completedCount, 1)
    }

    func testBindingsAndPromptFollowLiveMissionWithoutOwningTime() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "post", position: .zero))
        try game.setMission(title: "Visit", steps: [.init(target: "post", title: "Greet")])
        let line = HUDWidget(id: "step", kind: .label, size: V2(300, 40), visibility: .inProgress, binding: .objective)
        let progress = HUDWidget(id: "bar", kind: .progress, size: V2(300, 12))
        let prompt = HUDWidget(id: "tap", kind: .prompt, anchor: .bottom, size: V2(220, 56), visibility: .canInteract)
        try game.setHUD(HUDLayout(widgets: [line, progress, prompt]))
        let viewport = HUDViewport(size: V2(1152, 648))
        let point = try XCTUnwrap(viewport.rect(for: prompt, in: game.hud!)).center
        XCTAssertFalse(game.handleHUDPointer(at: point, in: viewport))
        game.setView(.firstPerson, at: .zero)
        let before = try XCTUnwrap(game.hudPresentation(gamepad: true))
        XCTAssertEqual(before.items.first?.text, "Greet")
        XCTAssertTrue(before.items.last?.text.contains("Interact") == true)
        XCTAssertTrue(game.handleHUDPointer(at: point, in: viewport))
        XCTAssertEqual(before.items.first?.text, "Greet")
        XCTAssertEqual(game.hudPresentation()?.items.map(\.widget.id), ["bar"])
        XCTAssertEqual(game.hudPresentation()?.items.first?.fraction, 1)
        XCTAssertFalse(game.handleHUDPointer(at: point, in: viewport))
        XCTAssertEqual(game.tick, 0)
    }

    func testSceneRoundTripAndRejectionAreAtomicAndLegacyScenesKeepTheHUD() throws {
        let game = Game(terrain: false)
        let old = try game.save()
        XCTAssertNil(try XCTUnwrap(JSONSerialization.jsonObject(with: old) as? [String: Any])["hud"])
        let layout = HUDLayout(widgets: [menu()], margin: 7, scale: 1.3)
        try game.setHUD(layout)
        game.handleHUD(.next)
        let saved = try game.save()
        XCTAssertThrowsError(try game.setHUD(HUDLayout(widgets: [menu(), menu()])))
        XCTAssertThrowsError(try game.setHUD(HUDLayout(widgets: [menu()], scale: .nan)))
        var broken = menu()
        broken.choices = []
        XCTAssertThrowsError(try game.setHUD(HUDLayout(widgets: [broken])))
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        root["hud"] = ["widgets": [["id": "bad", "kind": "image", "size": [12, 12], "texture": "missing"]]]
        XCTAssertThrowsError(try game.load(JSONSerialization.data(withJSONObject: root)))
        XCTAssertEqual(try game.save(), saved)
        XCTAssertEqual(game.focusedHUDChoice, 1)
        let copy = Game()
        try copy.load(saved)
        XCTAssertEqual(copy.hud, layout)
        XCTAssertEqual(copy.focusedHUDChoice, 0)
        XCTAssertEqual(try copy.fork().hud, layout)
        try copy.load(old)
        XCTAssertNil(copy.hud)
        XCTAssertEqual(try copy.save(), old)
    }

    func testPortableCompositingUsesRegisteredPixelsAndExcludesCutscenes() throws {
        let game = Game(terrain: false)
        let texture = try Texture2D(width: 2, height: 1, pixels: [V4(1, 0, 0, 1), V4(0, 1, 0, 1)])
        game.register(texture: texture, as: "signal")
        let image = HUDWidget(id: "icon", kind: .image, anchor: .center, size: V2(120, 60), texture: "signal")
        try game.setHUD(HUDLayout(widgets: [image]))
        var pixels = [UInt8](repeating: 0, count: 640 * 360 * 4)
        PortableHUD.draw(game, width: 640, height: 360, pixels: &pixels)
        let center = 4 * (180 * 640 + 320)
        XCTAssertEqual(pixels[center - 40], 255)
        XCTAssertEqual(pixels[center + 41], 255)
        XCTAssertEqual(pixels[0], 0)
        try game.setCutscene(Cutscene(duration: 32, cameras: [.init(tick: 0, position: .zero)]), named: "Opening")
        try game.playCutscene("Opening")
        XCTAssertNil(game.hudPresentation())
        var hud = PortableHUD()
        hud.layout(game, width: 640, height: 360, skip: false)
        XCTAssertTrue(hud.strokes.isEmpty)
        XCTAssertFalse(game.handleHUD(.accept))
    }
}
