import XCTest
import Meridian
@testable import MeridianAgent

final class GenerateClipCommandTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private lazy var session = try! AgentSession(workspace: workspace)
    private static let models = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Models")

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        for name in ["Courier.gltf", "Atlas.gltf"] {
            try FileManager.default.copyItem(at: Self.models.appendingPathComponent(name), to: workspace.appendingPathComponent(name))
        }
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: workspace) }

    @discardableResult private func send(_ command: String, error: String? = nil, to target: AgentSession? = nil,
                                         file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let reply = try (target ?? session).execute(Data(command.utf8))
        let text = String(decoding: reply.response.prefix(900), as: UTF8.self)
        XCTAssertEqual(reply.ok, error == nil, text, file: file, line: line)
        let response = try JSONDecoder().decode(JSON.self, from: reply.response)
        if let error, case .string(let message) = try response.at("/error/message") {
            XCTAssertTrue(message.contains(error), "\(message) does not mention \(error)", file: file, line: line)
        }
        return try XCTUnwrap(response.at(reply.ok ? "/result" : "/error"), file: file, line: line)
    }

    private func load(_ target: AgentSession? = nil) throws {
        try send(#"{"op":"reset","terrain":false}"#, to: target)
        try send(#"{"op":"asset","name":"courier","kind":"model","path":"Courier.gltf"}"#, to: target)
    }

    private func number(_ json: JSON, _ path: String) throws -> Double { try XCTUnwrap(json.at(path)?.number, path) }

    /// Cycles plant their feet, close their loops and bend knees forward,
    /// and the same recipe makes the same clip in another session.
    func testLocomotionPlantsFeetAndLoopsCleanly() throws {
        try load()
        for kind in ["walk", "jog", "run", "sneak"] {
            let made = try send(#"{"op":"generateClip","model":"courier","name":"\#(kind)","recipe":{"kind":"\#(kind)"}}"#)
            XCTAssertLessThan(try number(made, "/footSlide"), 0.003, kind)
            XCTAssertLessThan(try number(made, "/loopSeam"), 1e-6, kind)
            XCTAssertEqual(try number(made, "/kneeBackwards"), 0, kind)
            XCTAssertEqual(try number(made, "/limitViolations"), 0, kind)
            XCTAssertEqual(try made.at("/loop"), .bool(true))
        }
        let walk = try XCTUnwrap(session.game.poseClips["walk"]), run = try XCTUnwrap(session.game.poseClips["run"])
        XCTAssertLessThan(run.duration, walk.duration, "A run has the faster cadence")
        let tired = try send(#"{"op":"generateClip","model":"courier","name":"tired","recipe":{"kind":"walk","mood":"tired","speed":1.0}}"#)
        XCTAssertEqual(try number(tired, "/rootSpeed"), 1.0, accuracy: 0.02)
        let carried = try send(#"{"op":"generateClip","model":"courier","name":"travel","recipe":{"kind":"walk","rootMotion":true}}"#)
        XCTAssertLessThan(try number(carried, "/footSlide"), 0.003)
        XCTAssertEqual(session.game.poseClips["travel"]?.rootMotion?.mode, .accumulate)

        let other = try AgentSession(workspace: workspace)
        try load(other)
        try send(#"{"op":"generateClip","model":"courier","name":"walk","recipe":{"kind":"walk"}}"#, to: other)
        XCTAssertEqual(other.game.poseClips["walk"], walk)
    }

    /// Idles loop with breathing, gestures ease in and out, overlap follows a
    /// chain and a transition lands on the destination's matching tick.
    func testIdlesGesturesSecondaryAndTransitions() throws {
        try load()
        let idle = try send(#"{"op":"generateClip","model":"courier","name":"idle","recipe":{"kind":"idle","seed":3}}"#)
        XCTAssertEqual(try number(idle, "/duration"), 480)
        XCTAssertLessThan(try number(idle, "/loopSeam"), 1e-6)
        XCTAssertLessThan(try number(idle, "/footSlide"), 0.003)
        for gesture in ["wave", "point", "nod", "shakeHead", "sit"] {
            let made = try send(#"{"op":"generateClip","model":"courier","name":"\#(gesture)","recipe":{"kind":"\#(gesture)"}}"#)
            XCTAssertEqual(try made.at("/loop"), .bool(false), gesture)
            XCTAssertGreaterThan(try number(made, "/joints"), 0, gesture)
        }
        let wave = try XCTUnwrap(session.game.poseClips["wave"])
        XCTAssertTrue(wave.joints.contains { $0.joint == "mixamorig:RightForeArm" }, "Waves with the right arm by default")
        for gesture in ["wave", "point", "nod", "shakeHead"] {
            XCTAssertLessThan(try number(send(#"{"op":"generateClip","model":"courier","name":"\#(gesture)","recipe":{"kind":"\#(gesture)"}}"#), "/footSlide"), 0.003, gesture)
        }

        try send(#"{"op":"generateClip","model":"courier","name":"walk","recipe":{"kind":"walk"}}"#)
        let floppy = try send(#"{"op":"generateClip","model":"courier","name":"floppy","recipe":{"kind":"secondary","clip":"walk","chain":["mixamorig:LeftArm","mixamorig:LeftForeArm","mixamorig:LeftHand"]}}"#)
        XCTAssertLessThan(try number(floppy, "/loopSeam"), 1e-6)
        XCTAssertNotEqual(session.game.poseClips["floppy"]?.joints.first { $0.joint == "mixamorig:LeftForeArm" },
                          session.game.poseClips["walk"]?.joints.first { $0.joint == "mixamorig:LeftForeArm" })
        try send(#"{"op":"generateClip","model":"courier","name":"run","recipe":{"kind":"run"}}"#)
        let blend = try send(#"{"op":"generateClip","model":"courier","name":"walkToRun","recipe":{"kind":"transition","clip":"walk","to":"run","fromTick":32,"duration":16}}"#)
        XCTAssertEqual(try number(blend, "/duration"), 16)
        let landing = try number(blend, "/continueAt")
        XCTAssertTrue((0...(session.game.poseClips["run"]!.duration)).contains(landing))
    }

    /// Blender-style names on another rig are found without a joints map.
    func testOtherNamingIsRecognised() throws {
        try load()
        try send(#"{"op":"asset","name":"atlas","kind":"model","path":"Atlas.gltf"}"#)
        let made = try send(#"{"op":"generateClip","model":"atlas","name":"walk","recipe":{"kind":"walk"}}"#)
        XCTAssertLessThan(try number(made, "/footSlide"), 0.003)
        XCTAssertEqual(try number(made, "/kneeBackwards"), 0)
        XCTAssertNotNil(try made.at("/roles/leftShin"))
    }

    func testMisspelledAndImpossibleRecipesAreRefused() throws {
        try load()
        try send(#"{"op":"generateClip","model":"courier","name":"x","recipe":{"kind":"moonwalk"}}"#, error: "recipe")
        try send(#"{"op":"generateClip","model":"courier","name":"x","recipe":{"kind":"walk","strideLenght":1}}"#, error: "strideLenght")
        try send(#"{"op":"generateClip","model":"courier","name":"x","recipe":{"kind":"walk","joints":{"hips":"Pelvis"}}}"#, error: "Pelvis")
        try send(#"{"op":"generateClip","model":"courier","name":"x","recipe":{"kind":"secondary","clip":"nothing","chain":["mixamorig:Spine1","mixamorig:Head"]}}"#, error: "nothing")
        try send(#"{"op":"generateClip","model":"courier","name":"x","recipe":{"kind":"walk"},"tolerance":{"rotation":4}}"#, error: "olerance")
        try send(#"{"op":"generateClip","model":"crate","name":"x","recipe":{"kind":"walk"}}"#, error: "crate")
        XCTAssertNil(session.game.poseClips["x"])
    }
}
