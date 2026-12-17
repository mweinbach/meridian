import XCTest
import Meridian
@testable import MeridianAgent

final class GenerateTrackCommandTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private lazy var session = try! AgentSession(workspace: workspace)

    override func setUpWithError() throws { try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true) }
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

    private func value(_ path: String, _ tick: Double, target: String = "entity:ball", sequence: String = "shot") throws -> [Double] {
        let reply = try send(#"{"op":"sampleTrack","sequence":"\#(sequence)","target":"\#(target)","path":"\#(path)","tick":\#(tick)}"#)
        guard case .array(let rows) = try reply.at("/values"), case .array(let row) = rows.first else { return [] }
        return row.compactMap(\.number)
    }

    private func stage(_ target: AgentSession? = nil) throws {
        try send(#"{"op":"reset","terrain":false}"#, to: target)
        try send(#"{"op":"put","name":"ball","mesh":"sphere","position":[0,1,0],"scale":[0.3,0.3,0.3]}"#, to: target)
        try send(#"{"op":"cutscene","name":"shot","timeline":{"duration":180,"cameras":[{"tick":0,"position":[0,1,6]}]}}"#, to: target)
    }

    /// A bounce lands on the floor, the fit stays within its tolerance and
    /// the same call in a fresh session writes the same keys.
    func testBounceFitsWithinToleranceAndIsDeterministic() throws {
        try stage()
        let call = #"{"op":"generateTrack","sequence":"shot","target":"entity:ball","path":"position","recipe":{"kind":"bounce","from":[0,2,0],"floor":0.15,"restitution":0.6},"fit":{"tolerance":0.001}}"#
        let made = try send(call)
        for c in 0..<3 { XCTAssertLessThanOrEqual(try XCTUnwrap(made.at("/0/maxError/\(c)")?.number), 0.001 + 1e-9) }
        let yKeys = try XCTUnwrap(made.at("/0/keys/1")?.number)
        XCTAssertGreaterThan(yKeys, 4)
        XCTAssertLessThan(yKeys, 181, "A curve fit should need far fewer keys than ticks")
        // Falling 1.85 m takes about 37 ticks; the ball is on the floor then, and never under it.
        let drop = (2 * 1.85 / 9.80665).squareRoot() * 60
        XCTAssertEqual(try value("position", drop.rounded())[1], 0.15, accuracy: 0.02)
        for t in stride(from: 0.0, through: 180, by: 3) { XCTAssertGreaterThan(try value("position", t)[1], 0.149) }

        let other = try AgentSession(workspace: workspace)
        try stage(other)
        try send(call, to: other)
        XCTAssertEqual(session.game.cutscenes["shot"]?.tracks, other.game.cutscenes["shot"]?.tracks)
    }

    /// Recipes layer in order: shake adds to a wave, a weight scales a layer,
    /// and keys outside the generated range are kept.
    func testLayersBlendAndKeysOutsideTheRangeStay() throws {
        try stage()
        try send(#"{"op":"trackKey","sequence":"shot","target":"entity:ball","path":"position","tick":170,"value":[4,4,4]}"#)
        try send(#"{"op":"generateTrack","sequence":"shot","target":"entity:ball","path":"position","from":0,"to":120,"recipe":{"kind":"wave","amplitude":[0,0.5,0],"offset":[0,1,0],"period":1}}"#)
        XCTAssertEqual(try value("position", 15)[1], 1.5, accuracy: 0.002)
        XCTAssertEqual(try value("position", 45)[1], 0.5, accuracy: 0.002)
        XCTAssertEqual(try value("position", 170), [4, 4, 4])

        try send(#"{"op":"generateTrack","sequence":"shot","target":"entity:ball","path":"position","from":0,"to":120,"fresh":true,"recipes":[{"kind":"wave","amplitude":[0,0.5,0],"offset":[0,1,0],"period":1},{"kind":"shake","amplitude":0.05,"seed":7},{"kind":"wave","amplitude":[1,0,0],"period":1,"weight":0.5,"blend":"add"}]}"#)
        let x = try value("position", 15)[0], y = try value("position", 15)[1]
        XCTAssertEqual(x, 0.5, accuracy: 0.06, "Half-weight wave on x, plus a little shake")
        XCTAssertNotEqual(y, 1.5, accuracy: 1e-4, "Shake moved the wave")
        XCTAssertEqual(y, 1.5, accuracy: 0.06)
        XCTAssertEqual(try value("position", 170), [4, 4, 4])
    }

    /// Staggering one wave across a row shifts each target by the delay.
    func testStaggerShiftsEachTargetAndTickFitKeysEveryTick() throws {
        try stage()
        for i in 0..<3 { try send(#"{"op":"put","name":"flag\#(i)","mesh":"cube","position":[\#(i),1,0]}"#) }
        let made = try send(#"{"op":"generateTrack","sequence":"shot","targets":["entity:flag0","entity:flag1","entity:flag2"],"path":"rotation","recipe":{"kind":"wave","amplitude":[0.3,0,0],"period":1.5},"stagger":{"delay":10},"fit":{"mode":"tick"}}"#)
        XCTAssertEqual(try made.at("/2/keys/0")?.number, 181)
        for t in [30.0, 75, 120] {
            XCTAssertEqual(try value("rotation", t, target: "entity:flag1")[0], try value("rotation", t - 10, target: "entity:flag0")[0], accuracy: 1e-6)
            XCTAssertEqual(try value("rotation", t, target: "entity:flag2")[0], try value("rotation", t - 20, target: "entity:flag0")[0], accuracy: 1e-6)
        }
    }

    /// A hand-held layer sways the framed camera by about its amplitude.
    func testHandheldAddsBoundedSway() throws {
        try stage()
        let frame = #"{"kind":"frame","entity":"ball","distance":3,"elevation":0.5}"#
        try send(#"{"op":"generateTrack","sequence":"shot","target":"camera","path":"position","recipe":\#(frame)}"#)
        let steady = try (0...12).map { try value("position", Double($0 * 15), target: "camera") }
        try send(#"{"op":"generateTrack","sequence":"shot","target":"camera","path":"position","fresh":true,"recipes":[\#(frame),{"kind":"handheld","amplitude":0.04,"seed":5}]}"#)
        let held = try (0...12).map { try value("position", Double($0 * 15), target: "camera") }
        let offsets = zip(steady, held).flatMap { zip($0, $1).map { abs($1 - $0) } }
        XCTAssertGreaterThan(offsets.max()!, 0.005)
        XCTAssertLessThan(offsets.max()!, 0.12)
    }

    func testMisspelledAndImpossibleRequestsAreRefused() throws {
        try stage()
        let head = #""op":"generateTrack","sequence":"shot","target":"entity:ball""#
        try send(#"{\#(head),"path":"position","recipe":{"kind":"wave","amplitde":1}}"#, error: "amplitde")
        try send(#"{\#(head),"path":"position","recipe":{"kind":"wobble"}}"#, error: "recipe")
        try send(#"{\#(head),"path":"colour","recipe":{"kind":"wave"}}"#, error: "Unknown property 'colour'")
        try send(#"{\#(head),"path":"position","recipe":{"kind":"wave"},"from":100,"to":400}"#, error: "must lie within")
        try send(#"{\#(head),"path":"position","recipe":{"kind":"follow"}}"#, error: "source")
        try send(#"{\#(head),"path":"position","recipe":{"kind":"wave"},"recipes":[]}"#, error: "not both")
        try send(#"{"op":"put","name":"crate","mesh":"cube","body":"dynamic","position":[0,2,0]}"#)
        try send(#"{"op":"generateTrack","sequence":"shot","target":"entity:crate","path":"position","recipe":{"kind":"wave"}}"#, error: "crate")
        XCTAssertNil(session.game.cutscenes["shot"]?.tracks?.first { $0.target == .entity("crate") })
    }

    /// The MCP schema spells out nested recipes, and drafts may generate.
    func testSchemasDescribeRecipesAndDraftsMayGenerate() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        guard case .array(let tools) = try JSONDecoder().decode(JSON.self, from: response).at("/result/tools") else {
            return XCTFail("Missing tools")
        }
        func fields(_ name: String) throws -> JSON {
            try XCTUnwrap(XCTUnwrap(tools.first { try $0.at("/name") == .string(name) }).at("/inputSchema/properties"))
        }
        let track = try fields("generateTrack")
        XCTAssertEqual(try track.at("/recipe/properties/kind/enum"), .array(RecipeKind.allCases.map { .string($0.rawValue) }))
        XCTAssertEqual(try track.at("/recipe/additionalProperties"), .bool(false))
        XCTAssertEqual(try track.at("/fit/properties/mode/enum/2"), .string("tick"))
        XCTAssertEqual(try track.at("/loop/type"), .string("string"))
        let clip = try fields("generateClip")
        XCTAssertEqual(try clip.at("/recipe/properties/kind/enum/0"), .string("walk"))
        XCTAssertEqual(try clip.at("/recipe/properties/joints/additionalProperties/type"), .string("string"))
        XCTAssertEqual(try clip.at("/tolerance/properties/rotation/maximum")?.number, 1)
        let bake = try fields("bakeMotion")
        XCTAssertEqual(try bake.at("/ticks/maximum")?.number, 36000)
        XCTAssertEqual(try bake.at("/release/type"), .string("boolean"))

        try send(#"{"op":"createProject","path":"Yard"}"#)
        try send(#"{"op":"planWork","tasks":[{"task":"bob","title":"Bob","scopes":["/cutscenes/*","/entities/*"]}]}"#)
        try send(#"{"op":"claimWork","worker":"animator","task":"bob"}"#)
        try send(#"{"op":"stageWork","task":"bob","worker":"animator","revision":1,"commands":[{"op":"put","name":"ball","mesh":"sphere","position":[0,1,0]},{"op":"cutscene","name":"shot","timeline":{"duration":60,"cameras":[{"tick":0,"position":[0,1,6]}]}},{"op":"generateTrack","sequence":"shot","target":"entity:ball","path":"position","recipe":{"kind":"wave","amplitude":[0,0.2,0],"offset":[0,1,0]}}],"submit":true}"#)
        try send(#"{"op":"mergeWork","task":"bob","revision":2}"#)
        XCTAssertNotNil(session.game.cutscenes["shot"]?.tracks?.first { $0.target == .entity("ball") })
        try send(#"{"op":"planWork","tasks":[{"task":"sim","title":"Sim","scopes":["/cutscenes/*"]}]}"#)
        try send(#"{"op":"claimWork","worker":"animator","task":"sim"}"#)
        try send(#"{"op":"stageWork","task":"sim","worker":"animator","revision":1,"commands":[{"op":"bakeMotion","sequence":"shot","ticks":10}]}"#,
                 error: "bakeMotion is unavailable in an authoring draft")
    }
}
