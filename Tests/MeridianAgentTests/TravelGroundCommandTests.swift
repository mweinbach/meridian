import XCTest
import Meridian
@testable import MeridianAgent

/// generateTravel over uneven and obstructed ground: a ramp, a route found
/// around obstacles, and a hound galloping fast enough to stretch its legs.
final class TravelGroundCommandTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private lazy var session = try! AgentSession(workspace: workspace)
    private static let models = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Models")

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.models.appendingPathComponent("Courier.gltf"), to: workspace.appendingPathComponent("Courier.gltf"))
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: workspace) }

    @discardableResult private func send(_ command: String, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(command.utf8))
        XCTAssertTrue(reply.ok, String(decoding: reply.response.prefix(900), as: UTF8.self), file: file, line: line)
        return try XCTUnwrap(JSONDecoder().decode(JSON.self, from: reply.response).at("/result"), file: file, line: line)
    }

    private func number(_ json: JSON, _ path: String) throws -> Double { try XCTUnwrap(json.at(path)?.number, path) }

    private func scene(model: String, entity: String) throws {
        try send(#"{"op":"reset","terrain":false}"#)
        if model == "courier" {
            try send(#"{"op":"asset","name":"courier","kind":"model","path":"Courier.gltf"}"#)
        } else {
            for line in GenerateTravelCommandTests.hound.split(separator: "\n") { try send(String(line)) }
        }
        try send(#"{"op":"put","name":"Floor","solid":true,"position":[0,-0.5,0],"scale":[60,1,60],"hidden":true}"#)
        try send(#"{"op":"put","name":"\#(entity)","mesh":"\#(model)","position":[0,0,0]}"#)
        try send(#"{"op":"cutscene","name":"Go","timeline":{"duration":60,"cameras":[{"tick":0,"position":[4,1.2,0],"target":"\#(entity)","fovY":0.7}]}}"#)
    }

    private func travel(_ entity: String, _ recipe: String) throws -> JSON {
        try send(#"{"op":"generateTravel","entity":"\#(entity)","sequence":"Go","recipe":\#(recipe)}"#)
    }

    private func assertPlanted(_ made: JSON, _ label: String, file: StaticString = #filePath, line: UInt = #line) throws {
        guard case .array(let slides)? = try made.at("/footSlide") else { return XCTFail("no footSlide", file: file, line: line) }
        for (i, s) in slides.enumerated() { XCTAssertLessThan(s.number ?? 1, 0.003, "\(label) leg \(i) slides", file: file, line: line) }
        XCTAssertLessThan(try number(made, "/penetration"), 0.001, "\(label) sinks", file: file, line: line)
        XCTAssertLessThan(try number(made, "/float"), 0.002, "\(label) floats", file: file, line: line)
        XCTAssertEqual(try number(made, "/kneeBackwards"), 0, label, file: file, line: line)
    }

    /// Down a 10° ramp onto the floor: each tilted sole lies on the slope
    /// rather than standing on its higher end, and the toe stays out of the
    /// floor where the ramp ends.
    func testRampFeetLieOnTheSlope() throws {
        try scene(model: "courier", entity: "Walker")
        let run = 4.8, rise = 0.85, angle = atan2(rise, run), length = hypot(run, rise), thick = 0.3
        try send(#"{"op":"put","name":"Top","solid":true,"position":[0,0.425,-0.5],"scale":[1.4,0.85,3]}"#)
        try send(#"{"op":"put","name":"Ramp","solid":true,"position":[0,\#(rise / 2 - thick / 2 * cos(angle)),\#(1 + run / 2 - thick / 2 * sin(angle))],"scale":[1.4,\#(thick),\#(length)],"pitch":\#(angle)}"#)
        try send(#"{"op":"put","name":"Walker","position":[0,0.85,-1]}"#)
        let made = try travel("Walker", #"{"points":[[0,0.85,-1],[0,0,8]],"spline":"linear","speed":1.2}"#)
        try assertPlanted(made, "ramp")
        guard case .array(let list)? = try made.at("/footsteps") else { return XCTFail("no footsteps") }
        let tilted = list.filter { step in if case .array? = try? step.at("/normal") { return true } else { return false } }
        XCTAssertGreaterThan(tilted.count, 4, "Steps on the ramp tilt with it")
    }

    /// A goal behind crates and a wall: the route goes around them, every
    /// foot lands on the floor, and the walk stops on the goal.
    func testFindsAWayAroundObstacles() throws {
        try scene(model: "courier", entity: "Walker")
        try send(#"{"op":"put","name":"CrateA","solid":true,"position":[0,0.5,3],"scale":[2.4,1,1]}"#)
        try send(#"{"op":"put","name":"CrateB","solid":true,"position":[1.5,0.6,7],"scale":[3,1.2,1]}"#)
        try send(#"{"op":"put","name":"Wall","solid":true,"position":[-2.2,1,5],"scale":[0.3,2,3]}"#)
        let made = try travel("Walker", #"{"to":[0.5,0,11.5],"speed":1.4}"#)
        try assertPlanted(made, "around")
        XCTAssertGreaterThan(try number(made, "/distance"), hypot(0.5, 11.5) + 0.4, "Goes around, not through")
        XCTAssertEqual(try number(made, "/end/0"), 0.5, accuracy: 0.02)
        XCTAssertEqual(try number(made, "/end/2"), 11.5, accuracy: 0.02)
        guard case .array(let list)? = try made.at("/footsteps") else { return XCTFail("no footsteps") }
        for step in list { XCTAssertEqual(try step.at("/support"), .string("Floor"), "Every foot is on the floor") }
    }

    /// A hound runs up to 8 m/s and back. Paws that land late during the
    /// change from canter to gallop lift after one stance instead of
    /// standing until the next cycle and over-stretching the leg.
    func testFastGallopKeepsPawsPlanted() throws {
        try scene(model: "hound", entity: "Dog")
        let made = try travel("Dog", #"{"points":[[0,0,0],[0,0,60]],"speeds":[[0,1.2],[4,1.2],[16,8],[42,8],[56,1.2]]}"#)
        try assertPlanted(made, "gallop")
        guard case .array(let changes)? = try made.at("/gaits") else { return XCTFail("no gaits") }
        XCTAssertTrue(changes.contains { (try? $0.at("/gait")) == .string("gallop") })
    }

    /// A worker's draft may generate a travel take; the merge brings its
    /// tracks and clip into the project scene.
    func testWorkerDraftGeneratesTravel() throws {
        try send(#"{"op":"createProject","path":"Walks","remember":false}"#)
        try send(#"{"op":"planWork","tasks":[{"task":"walk","title":"Walk","scopes":["/entities*","/shapes*","/assets*","/cutscenes*","/poseClips*","/skeletons*","/bindings*","/models*"]}]}"#)
        try send(#"{"op":"claimWork","worker":"animator","task":"walk"}"#)
        let commands = GenerateTravelCommandTests.hound.split(separator: "\n").map(String.init) + [
            #"{"op":"put","name":"Dog","mesh":"hound","position":[0,0,0]}"#,
            #"{"op":"cutscene","name":"Go","timeline":{"duration":60,"cameras":[{"tick":0,"position":[4,1.2,0],"target":"Dog","fovY":0.7}]}}"#,
            #"{"op":"generateTravel","entity":"Dog","sequence":"Go","recipe":{"points":[[0,0,0],[0,0,3]]}}"#
        ]
        try send(#"{"op":"stageWork","task":"walk","worker":"animator","revision":1,"submit":true,"commands":[\#(commands.joined(separator: ","))]}"#)
        XCTAssertNil(session.game.poseClips["Dog.travel"])
        try send(#"{"op":"mergeWork","task":"walk","revision":2}"#)
        XCTAssertEqual(session.game.cutscenes["Go"]?.clips?["Dog"]?.first?.clip, "Dog.travel")
        XCTAssertNotNil(session.game.poseClips["Dog.travel"])
    }

    /// Up three stairs taken two at a time: the swinging toe clears the
    /// nosing of the tread it passes over instead of clipping it.
    func testSwingClearsStairNosings() throws {
        try scene(model: "courier", entity: "Walker")
        for n in 1...3 {
            let h = 0.17 * Double(n)
            try send(#"{"op":"put","name":"Step\#(n)","solid":true,"position":[0,\#(h / 2),\#(1.95 + 0.3 * Double(n))],"scale":[1.2,\#(h),1.8]}"#)
        }
        let made = try travel("Walker", #"{"points":[[0,0,0],[0,0.51,3.3]]}"#)
        try assertPlanted(made, "stairs")
    }

    /// A run around a crate's corner: the root brakes for the bend instead
    /// of cutting inside it, so no swinging foot passes through the crate.
    func testRunSlowsForCornersAndMissesObstacles() throws {
        try scene(model: "courier", entity: "Walker")
        try send(#"{"op":"put","name":"Crate","solid":true,"position":[0,0.5,3],"scale":[2.4,1,1]}"#)
        let made = try travel("Walker", #"{"to":[0,0,14],"speeds":[[0,1.3],[3,4],[11,4],[14,1.3]]}"#)
        try assertPlanted(made, "corner")
        guard case .array(let changes)? = try made.at("/gaits") else { return XCTFail("no gaits") }
        XCTAssertTrue(changes.contains { (try? $0.at("/gait")) == .string("run") }, "Still runs on the straight")
    }
}
