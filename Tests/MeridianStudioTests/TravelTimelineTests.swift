#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

/// A generated travel take in the Studio timeline: its root tracks show as
/// lanes, and scrubbing the playhead stages the walker along the route with
/// its feet stepping, exactly as the sequence plays.
final class TravelTimelineTests: XCTestCase {
    private func gap(_ a: D3, _ b: D3) -> Double { let d = a - b; return (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot() }

    @MainActor func testTimelineShowsAndScrubsATravelTake() throws {
        let editor = try PoseModeTests.posingEditor(enter: false)
        editor.newSequence("Walk")
        let stored = try XCTUnwrap(editor.game.entities["Courier"]?.position)
        var recipe = TravelRecipe()
        recipe.points = [[0, 0, 0], [0, 0, 3], [2, 0, 5]]
        let made = try editor.game.generateTravel(TravelRequest(entity: "Courier", sequence: "Walk", recipe: recipe))
        editor.toggleTimeline()
        XCTAssertEqual(editor.sequenceName, "Walk")
        let doc = try XCTUnwrap(editor.timelineDocument)
        XCTAssertNotNil(doc.track(.entity("Courier"), "position"), "The root track shows as a lane")
        XCTAssertNotNil(doc.track(.entity("Courier"), "rotation"))
        XCTAssertEqual(doc.duration, Int(made.duration))
        XCTAssertEqual(doc.clips?["Courier"]?.first?.clip, "Courier.travel")

        var feet: [D3] = []
        for tick in [0, 120, 240, 360] {
            editor.setPlayhead(tick)
            let staged = try XCTUnwrap(editor.stagedGame(), "The viewport poses the take at \(tick)")
            let reference = try editor.game.posed(sequence: "Walk", at: tick)
            let shown = try XCTUnwrap(staged.presentedEntity("Courier")), played = try XCTUnwrap(reference.presentedEntity("Courier"))
            XCTAssertLessThan(gap(shown.position, played.position), 1e-9, "Root at \(tick)")
            let foot = try XCTUnwrap(staged.jointPosition("mixamorig:LeftFoot", on: "Courier"))
            let expected = try XCTUnwrap(editor.game.joints(of: "Courier", sequence: "Walk", tick: tick).first { $0.name == "mixamorig:LeftFoot" })
            XCTAssertLessThan(gap(foot, D3(expected.world.translation[0], expected.world.translation[1], expected.world.translation[2])), 1e-4, "Left foot at \(tick)")
            feet.append(foot)
        }
        XCTAssertGreaterThan(gap(feet[3], feet[0]), 2, "The foot travels along the route as the playhead moves")
        XCTAssertEqual(editor.game.entities["Courier"]?.position, stored, "Scrubbing leaves the authored scene alone")
    }
}
#endif
