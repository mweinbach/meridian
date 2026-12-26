import XCTest
import Meridian

/// Camera-coded frames make order and placement observable without a GPU,
/// a movie codec, a window or a stored binary fixture.
final class EditLaneFrameTests: XCTestCase {
    func testTwoMovingLanesCompositeOverEachOtherAndAnEmptyRange() throws {
        let game = Game(terrain: false)
        for (i, key) in ["red", "green", "blue"].enumerated() {
            try game.setCutscene(Cutscene(duration: 30, cameras: [
                CameraKey(tick: 0, position: D3(Double(i), 1, 4))
            ]), named: key)
        }
        let renderer = FrameRenderer(name: "three cameras", indirect: false) { scene, settings, _ in
            let code = Int(scene.camera.position.x.rounded())
            let rgb = code == 0 ? V3(1, 0, 0) : (code == 1 ? V3(0, 1, 0) : V3(0, 0, 1))
            return HDRFrame(width: settings.renderWidth, height: settings.renderHeight,
                            pixels: [V3](repeating: rgb, count: settings.renderWidth * settings.renderHeight))
        }
        let settings = try RenderSettings(width: 16, height: 10)
        let edit = Edit(clips: [.init(sequence: "red", end: 12)], videoTracks: [
            .init(clip: .init(sequence: "blue", start: 4, end: 10), at: 8, track: 3, opacity: 0.5,
                  position: [0.25, 0.5], scale: 0.5),
            .init(clip: .init(sequence: "green", end: 6), at: 6, track: 1, opacity: 0.25),
            .init(clip: .init(sequence: "red", end: 4), at: 16, track: 2)
        ])
        let player = try EditPlayer(game, edit: edit)
        func pixels(_ tick: Int) throws -> [V3] {
            try player.seek(to: tick)
            return try player.picture(renderer, settings: settings, display: false).pixels
        }
        let layered = try pixels(9)
        XCTAssertEqual(layered[5 * 16 + 4], V3(0.375, 0.125, 0.5))
        XCTAssertEqual(layered[5 * 16 + 12], V3(0.75, 0.25, 0))
        XCTAssertEqual(try pixels(12)[5 * 16 + 4], V3(0, 0, 0.5))
        XCTAssertTrue(try pixels(15).allSatisfy { $0 == .zero })
        XCTAssertEqual(try pixels(17)[0], V3(1, 0, 0))
        XCTAssertEqual(try pixels(9), layered)
    }
}
