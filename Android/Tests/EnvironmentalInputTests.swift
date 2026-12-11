import XCTest
import Meridian
@testable import MeridianAndroid

final class EnvironmentalInputTests: XCTestCase {
    func testWidePhoneMissionLeavesViewClearWithoutShrinkingImpactTarget() throws {
        let game = Game()
        var wall = Entity(id: "wall", position: D3(0, 0, -5), solid: true)
        wall.fracture = Fracture()
        try game.upsert(wall)
        try game.setMission(title: "Stormwatch", steps: [
            MissionStep(target: "wall", title: "Break through the kiln wall", automatic: true)
        ])
        var hud = PortableHUD()
        hud.layout(game, width: 640, height: 288, touch: true)
        let panels = hud.strokes.filter { $0.shape.x > 80 }
        XCTAssertFalse(panels.isEmpty)
        for panel in panels {
            XCTAssertLessThan(panel.endpoints.x + panel.shape.x + panel.shape.z, 640 * 0.41)
        }
        XCTAssertEqual(hud.touchAction(at: V2(0.93, 0.34)), .impact)
        XCTAssertEqual(hud.touchAction(at: V2(0.93, 0.5)), .lower)
        try game.setCutscene(Cutscene(duration: 10, cameras: [CameraKey(tick: 0, position: .zero)]), named: "shot")
        try game.playCutscene("shot")
        hud.layout(game, width: 640, height: 288, touch: true)
        XCTAssertNil(hud.touchAction(at: V2(0.93, 0.34)))
    }

    func testScaledImpactTapTargetsCenterWithoutStealingSticks() throws {
        let layout = try XCTUnwrap(SurfaceLayout(width: 2400, height: 1080))
        let size = layout.windowSize, settings = layout.settings
        let game = Game(terrain: false)
        game.camera = Camera()
        var wall = Entity(id: "wall", position: D3(game.camera.forward) * 6,
                          scale: V3(6, 4, 0.3), solid: true)
        wall.fracture = Fracture()
        try game.upsert(wall)
        var hud = PortableHUD()
        hud.layout(game, width: settings.width, height: settings.height, touch: true)
        let tap = V2(2232, 540)
        let action = try XCTUnwrap(hud.touchAction(at: tap / size))
        XCTAssertEqual(action, .impact)
        XCTAssertNil(hud.touchAction(at: V2(repeating: 0.5)))

        var controls = TouchNavigation()
        controls.press(id: 4, at: V2(360, 620), in: size)
        controls.move(id: 4, to: V2(360, 400))
        controls.press(id: 8, at: V2(1600, 600), in: size)
        controls.move(id: 8, to: V2(1700, 600))
        let input = controls.input
        controls.press(id: 7, at: tap, in: size, action: action)
        controls.move(id: 7, to: tap + V2(3, -3))
        let released = try XCTUnwrap(controls.release(id: 7))
        XCTAssertEqual(controls.input.look, input.look)
        XCTAssertEqual(controls.input.move, input.move)
        XCTAssertNil(controls.release(id: 7))
        _ = try released.perform(on: game, aspect: Float(settings.width) / Float(settings.height))
        XCTAssertTrue(try XCTUnwrap(game.entities[wall.id]?.fracture).isDamaged)

        // A non-touch layout must not retain regions from the previous frame.
        hud.layout(game, width: settings.width, height: settings.height)
        XCTAssertNil(hud.touchAction(at: tap / size))
    }

    func testDraggingFromButtonAndReturningDoesNotEdit() {
        let size = V2(1920, 1080), start = V2(1780, 540)
        var controls = TouchNavigation()
        controls.press(id: 3, at: start, in: size, action: .impact)
        controls.move(id: 3, to: start - V2(120, 80))
        XCTAssertLessThan(controls.input.look.x, 0)
        controls.move(id: 3, to: start)
        XCTAssertNil(controls.release(id: 3))
        XCTAssertEqual(controls.input.look, .zero)
    }

    func testTerrainControlsSculptTheVisibleGroundInOppositeDirections() throws {
        let game = Game(terrain: true)
        let ground = try XCTUnwrap(game.groundHeight(x: 0, z: 0))
        game.camera = Camera(position: D3(0, ground + 10, 0), pitch: -1.48)
        let aspect: Float = 640 / 360
        let hit = try XCTUnwrap(game.terrainPoint(uv: V2(repeating: 0.5), aspect: aspect))
        var hud = PortableHUD()
        hud.layout(game, width: 640, height: 360, touch: true)
        let lower = try XCTUnwrap(hud.touchAction(at: V2(0.93, 0.44)))
        let raise = try XCTUnwrap(hud.touchAction(at: V2(0.93, 0.56)))
        func height() throws -> Double { try XCTUnwrap(game.groundHeight(x: hit.x, z: hit.z)) }
        let original = try height()
        _ = try raise.perform(on: game, aspect: aspect)
        let raised = try height()
        XCTAssertGreaterThan(raised, original)
        _ = try lower.perform(on: game, aspect: aspect)
        XCTAssertLessThan(try height(), raised)
    }
}
