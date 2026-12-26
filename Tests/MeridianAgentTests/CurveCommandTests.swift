import XCTest
import Meridian
@testable import MeridianAgent

final class CurveCommandTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private lazy var session = try! AgentSession(workspace: workspace)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: workspace) }

    @discardableResult private func send(_ command: String, ok: Bool = true) throws -> JSON {
        let reply = try session.execute(Data(command.utf8))
        XCTAssertEqual(reply.ok, ok, String(decoding: reply.response.prefix(800), as: UTF8.self))
        return try JSONDecoder().decode(JSON.self, from: reply.response)
    }

    private func number(_ json: JSON, _ path: String) throws -> Double {
        try XCTUnwrap(json.at(path)?.number, path)
    }

    private func scene() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"put","name":"crate","position":[0,1,0]}"#)
        try send(#"{"op":"cutscene","name":"shot","timeline":{"duration":120,"cameras":[{"tick":0,"position":[0,2,6]}]}}"#)
    }

    func testTrackKeyInsertSampleRetimeBakeAndDelete() throws {
        try scene()
        let listed = try send(#"{"op":"animatable","target":"entity:crate"}"#)
        guard case .array(let properties) = try listed.at("/result") else { return XCTFail("No property list") }
        XCTAssertTrue(properties.contains { (try? $0.at("/property/path")) == .string("light.intensity") })
        try send(#"{"op":"animatable","target":"entity:ghost"}"#, ok: false)
        try send(#"{"op":"animatable","target":"planet"}"#, ok: false)

        let base = #""sequence":"shot","target":"entity:crate","path":"position""#
        try send(#"{"op":"trackKey",\#(base),"tick":0,"value":[0,1,0],"interpolation":"linear"}"#)
        try send(#"{"op":"trackKey",\#(base),"tick":60,"value":[6,1,0],"interpolation":"linear"}"#)
        try send(#"{"op":"trackKey",\#(base),"tick":30,"value":[1,1]}"#, ok: false)
        try send(#"{"op":"trackKey",\#(base),"tick":30,"easing":"wobble"}"#, ok: false)
        var sample = try send(#"{"op":"sampleTrack",\#(base),"tick":15}"#)
        XCTAssertEqual(try number(sample, "/result/values/0/0"), 1.5, accuracy: 1e-12)

        // Inserting without a value keeps the curve's shape.
        let inserted = try send(#"{"op":"trackKey",\#(base),"tick":20}"#)
        guard case .array(let keys) = try inserted.at("/result/channels/0/keys") else { return XCTFail("No keys") }
        XCTAssertEqual(keys.count, 3)
        sample = try send(#"{"op":"sampleTrack",\#(base),"from":0,"to":60,"step":30}"#)
        XCTAssertEqual(try number(sample, "/result/values/1/0"), 3, accuracy: 1e-9)
        XCTAssertEqual(try number(sample, "/result/ticks/2"), 60)

        try send(#"{"op":"retimeTrack",\#(base),"from":60,"to":60,"offset":30}"#)
        sample = try send(#"{"op":"sampleTrack",\#(base),"tick":90}"#)
        XCTAssertEqual(try number(sample, "/result/values/0/0"), 6, accuracy: 1e-12)
        try send(#"{"op":"retimeTrack",\#(base),"from":20,"to":20,"offset":200}"#, ok: false)

        let baked = try send(#"{"op":"bakeTrack",\#(base),"step":10}"#)
        guard case .array(let bakedKeys) = try baked.at("/result/channels/0/keys") else { return XCTFail("No baked keys") }
        XCTAssertEqual(bakedKeys.count, 10)
        try send(#"{"op":"bakeTrack",\#(base),"step":0.001}"#, ok: false)

        try send(#"{"op":"trackKey",\#(base),"tick":45,"delete":true}"#, ok: false)
        for tick in stride(from: 0, through: 80, by: 10) { try send(#"{"op":"trackKey",\#(base),"tick":\#(tick),"delete":true}"#) }
        try send(#"{"op":"trackKey",\#(base),"tick":90,"delete":true}"#)
        try send(#"{"op":"sampleTrack",\#(base),"tick":0}"#, ok: false)
        try send(#"{"op":"assert","path":"/cutscenes/shot/tracks","exists":false}"#)
    }

    func testTrackReplaceValidationAndCutsceneTimelineTracks() throws {
        try scene()
        let curve = #"{"keys":[{"tick":0,"value":0},{"tick":60,"value":2,"handleMode":"free","inHandle":[-10,0]}],"after":"pingPong"}"#
        try send(#"{"op":"track","sequence":"shot","target":"environment","path":"fogDensity","channels":[\#(curve)]}"#)
        try send(#"{"op":"assert","path":"/cutscenes/shot/tracks/0/channels/0/after","equals":"pingPong"}"#)
        let wrong = [
            curve.replacingOccurrences(of: "handleMode", with: "handelMode"),
            curve.replacingOccurrences(of: "\"after\"", with: "\"aftre\""),
            #"{"keys":[{"tick":0,"value":0}],"after":"bounce"}"#,
            #"{"keys":[{"tick":10,"value":0},{"tick":5,"value":1}]}"#
        ]
        for channels in wrong {
            try send(#"{"op":"track","sequence":"shot","target":"environment","path":"fogDensity","channels":[\#(channels)]}"#, ok: false)
        }
        try send(#"{"op":"track","sequence":"shot","target":"environment","path":"fog","channels":[\#(curve)]}"#, ok: false)
        try send(#"{"op":"track","sequence":"shot","target":"environment","path":"sunColor","channels":[\#(curve)]}"#, ok: false)
        try send(#"{"op":"track","sequence":"shot","loop":"x","target":"environment","path":"fogDensity","channels":[\#(curve)]}"#, ok: false)
        try send(#"{"op":"track","sequence":"shot","target":"environment","path":"fogDensity","channels":null}"#)
        try send(#"{"op":"assert","path":"/cutscenes/shot/tracks","exists":false}"#)

        let track = #"{"target":"entity:crate","path":"yaw","channels":[{"keys":[{"tick":0,"value":0},{"tick":60,"value":3}]}]}"#
        let command = #"{"op":"cutscene","name":"spin","timeline":{"duration":60,"cameras":[{"tick":0,"position":[0,2,6]}],"tracks":[\#(track)]}}"#
        try send(command)
        try send(command.replacingOccurrences(of: "\"path\"", with: "\"paht\""), ok: false)
        try send(command.replacingOccurrences(of: "\"value\":3", with: "\"value\":3,\"weight\":1"), ok: false)
        try send(command.replacingOccurrences(of: "\"keys\":[{", with: "\"easing\":\"smooth\",\"keys\":[{"), ok: false)
        try send(command.replacingOccurrences(of: "entity:crate", with: "entity:ghost"), ok: false)
        try send(#"{"op":"assert","path":"/cutscenes/spin/tracks/0/target","equals":"entity:crate"}"#)
        try send(#"{"op":"remove","name":"crate"}"#, ok: false)
    }

    func testSceneLoopsAndTrackKeysInLoops() throws {
        try scene()
        let loop = #"{"duration":120,"tracks":[{"target":"entity:crate","path":"scale","channels":[{"keys":[{"tick":0,"value":1},{"tick":60,"value":2},{"tick":120,"value":1}]},{"keys":[{"tick":0,"value":1}]},{"keys":[{"tick":0,"value":1}]}]}]}"#
        try send(#"{"op":"sceneLoop","name":"pulse","loop":\#(loop)}"#)
        try send(#"{"op":"assert","path":"/animations/pulse/duration","equals":120}"#)
        try send(#"{"op":"sceneLoop","name":"bad","loop":\#(loop.replacingOccurrences(of: "duration", with: "length"))}"#, ok: false)
        try send(#"{"op":"sceneLoop","name":"bad","loop":\#(loop.replacingOccurrences(of: "\"value\":2", with: "\"value\":2,\"tilt\":0"))}"#, ok: false)
        try send(#"{"op":"sceneLoop","name":"cam","loop":{"duration":10,"tracks":[{"target":"camera","path":"fovY","channels":[{"keys":[{"tick":0,"value":1}]}]}]}}"#, ok: false)
        try send(#"{"op":"remove","name":"crate"}"#, ok: false)

        let base = #""loop":"glow","target":"environment","path":"fogDensity""#
        try send(#"{"op":"trackKey",\#(base),"tick":0,"value":0.01}"#, ok: false)
        try send(#"{"op":"trackKey",\#(base),"tick":0,"value":0.01,"duration":240}"#)
        try send(#"{"op":"trackKey",\#(base),"tick":120,"value":0.03}"#)
        try send(#"{"op":"trackKey",\#(base),"tick":300,"value":0.03}"#, ok: false)
        let sample = try send(#"{"op":"sampleTrack",\#(base),"tick":60}"#)
        XCTAssertEqual(try number(sample, "/result/values/0/0"), 0.02, accuracy: 1e-9)
        try send(#"{"op":"assert","path":"/animations/glow/duration","equals":240}"#)
        try send(#"{"op":"trackKey",\#(base),"tick":0,"delete":true}"#)
        try send(#"{"op":"trackKey",\#(base),"tick":120,"delete":true}"#)
        try send(#"{"op":"assert","path":"/animations/glow","exists":false}"#)
        try send(#"{"op":"sceneLoop","name":"pulse","loop":null}"#)
        try send(#"{"op":"remove","name":"crate"}"#)
    }

    func testAgentCanKeyAndReleaseACollider() throws {
        try scene()
        try send(#"{"op":"put","name":"ball","body":"dynamic","position":[0,3,0]}"#)
        let target = #""sequence":"shot","target":"entity:ball""#
        try send(#"{"op":"trackKey",\#(target),"path":"position","tick":0,"value":[0,3,0]}"#, ok: false)
        try send(#"{"op":"trackKey",\#(target),"path":"physics.kinematic","tick":0,"value":1}"#)
        try send(#"{"op":"trackKey",\#(target),"path":"physics.kinematic","tick":2,"value":0}"#)
        try send(#"{"op":"trackKey",\#(target),"path":"position","tick":0,"value":[0,3,0],"interpolation":"linear"}"#)
        try send(#"{"op":"trackKey",\#(target),"path":"position","tick":2,"value":[1,3,0]}"#)
        try send(#"{"op":"director","action":"play","name":"shot"}"#)
        try send(#"{"op":"step","ticks":3}"#)
        let ball = try XCTUnwrap(session.game.worldEntity("ball"))
        XCTAssertEqual(ball.position.x, 1.5, accuracy: 1e-6)
        XCTAssertEqual(ball.velocity.x, 30, accuracy: 1e-6)
        XCTAssertEqual(session.game.presentedEntity("ball")?.position, ball.position)
    }

    func testKeyedCollidersExample() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("Examples/KeyedColliders.jsonl"), encoding: .utf8)
        for command in script.split(separator: "\n") { try send(String(command)) }
    }

    func testConvertTrackAndMCPSchema() throws {
        try scene()
        try send(#"{"op":"cutscene","name":"walk","timeline":{"duration":60,"cameras":[{"tick":0,"position":[0,2,6]},{"tick":60,"position":[2,2,6]}],"actors":{"crate":[{"tick":0,"position":[0,1,0]},{"tick":60,"position":[3,1,0],"yaw":1}]}}}"#)
        try send(#"{"op":"convertTrack","sequence":"walk"}"#, ok: false)
        try send(#"{"op":"convertTrack","sequence":"walk","actor":"crate","camera":true}"#, ok: false)
        try send(#"{"op":"convertTrack","sequence":"walk","actor":"crate"}"#)
        try send(#"{"op":"convertTrack","sequence":"walk","camera":true}"#)
        try send(#"{"op":"assert","path":"/cutscenes/walk/actors","exists":false}"#)
        let sample = try send(#"{"op":"sampleTrack","sequence":"walk","target":"camera","path":"position","tick":30}"#)
        XCTAssertEqual(try number(sample, "/result/values/0/0"), 1, accuracy: 1e-9)
        try send(#"{"op":"convertTrack","sequence":"walk","camera":true}"#, ok: false)

        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        guard case .array(let tools) = try JSONDecoder().decode(JSON.self, from: response).at("/result/tools") else {
            return XCTFail("Missing tools")
        }
        func fields(_ name: String) throws -> JSON {
            try XCTUnwrap(XCTUnwrap(tools.first { try $0.at("/name") == .string(name) }).at("/inputSchema/properties"))
        }
        for name in ["animatable", "sceneLoop", "track", "trackKey", "sampleTrack", "retimeTrack", "bakeTrack", "convertTrack"] {
            XCTAssertNoThrow(try fields(name), name)
        }
        let key = try XCTUnwrap(fields("track").at("/channels/items/properties/keys/items/properties"))
        XCTAssertEqual(try key.at("/interpolation/enum"), .array([.string("constant"), .string("linear"), .string("bezier")]))
        XCTAssertNotNil(try? key.at("/inHandle"))
        XCTAssertNotNil(try? fields("cutscene").at("/timeline/properties/tracks/items/properties/channels"))
        XCTAssertNotNil(try? fields("sceneLoop").at("/loop"))
    }
}
