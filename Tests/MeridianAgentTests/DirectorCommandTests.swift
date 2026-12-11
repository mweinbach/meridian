import XCTest
import Meridian
@testable import MeridianAgent

final class DirectorCommandTests: XCTestCase {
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

    func testCutsceneReachCommandsAndNestedSchemaValidation() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Models/Courier.gltf")
        try FileManager.default.copyItem(at: file, to: workspace.appendingPathComponent("Courier.gltf"))
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"asset","kind":"model","name":"actor","path":"Courier.gltf"}"#)
        try send(#"{"op":"put","name":"hero","mesh":"actor"}"#)
        try send(#"{"op":"put","name":"handle","position":[-0.47,1.21,0.24]}"#)
        let timeline = #"""
        {"duration":80,"cameras":[{"tick":0,"position":[0,1,3]}],
         "reaches":{"hero":[{"root":"mixamorig:RightArm","joint":"mixamorig:RightForeArm",
           "end":"mixamorig:RightHand","anchor":"handle","target":[0,0,0.02],"pole":[-0.2,-0.1,-0.4],
           "keys":[{"tick":0,"weight":0},{"tick":40,"weight":1}]}]}}
        """#
        let command = #"{"op":"cutscene","name":"reach","timeline":\#(timeline)}"#
        try send(command)
        try send(command.replacingOccurrences(of: "weight", with: "weigth"), ok: false)
        try send(command.replacingOccurrences(of: "pole", with: "poel"), ok: false)
        try send(command.replacingOccurrences(of: "handle", with: "absent"), ok: false)
        try send(#"{"op":"remove","name":"handle"}"#, ok: false)
        try send(#"{"op":"director","action":"play","name":"reach"}"#)
        try send(#"{"op":"director","action":"seek","tick":40}"#)
        let wrist = try send(#"{"op":"jointPosition","name":"hero","joint":"mixamorig:RightHand"}"#)
        let point = try JSONDecoder().decode(D3.self, from: JSONEncoder().encode(wrist.at("/result")))
        XCTAssertEqual(point.x, -0.47, accuracy: 0.00001)
        XCTAssertEqual(point.y, 1.21, accuracy: 0.00001)
        XCTAssertEqual(point.z, 0.26, accuracy: 0.00001)
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let rpc = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"cutscene","arguments":{"name":"copy","timeline":\#(timeline)}}}"#
        let reply = try JSONDecoder().decode(JSON.self, from: XCTUnwrap(server.execute(Data(rpc.utf8))))
        XCTAssertEqual(try reply.at("/result/isError"), .bool(false))
        try send(#"{"op":"assert","path":"/cutscenes/copy/reaches/hero/0/anchor","equals":"handle"}"#)
    }

    func testClothAuthoringAndInvalidInputs() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"shape","kind":"plane","name":"linen","segments":8}"#)
        try send(#"{"op":"put","name":"flag","mesh":"linen","cloth":{"pins":"left","windResponse":2}}"#)
        try send(#"{"op":"put","name":"flag","cloth":{"pin":"top"}}"#, ok: false)
        try send(#"{"op":"put","name":"flag","cloth":{"bend":-1}}"#, ok: false)
        try send(#"{"op":"step","ticks":10}"#)
        try send(#"{"op":"assert","path":"/entities/flag/cloth/pins","equals":"left"}"#)
        try send(#"{"op":"put","name":"flag","cloth":null,"solid":true}"#)
        try send(#"{"op":"assert","path":"/entities/flag/cloth","exists":false}"#)
    }

    func testSpotlightOverridesAndInvalidCones() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"put","name":"lamp","light":{"position":[0,1,0],"cone":{"direction":[0,0,-1],"outer":0.8}}}"#)
        try send(#"{"op":"put","name":"lamp","light":{"position":[0,1,0],"cone":{"direction":[0,0,0]}}}"#, ok: false)
        try send(#"{"op":"environment","lights":[{"position":[1,3,1],"cone":{"direction":[0,-1,0],"inner":0.6,"outer":0.4}}]}"#, ok: false)
        try send(#"{"op":"environment","lights":[{"position":[0,2,0],"cone":{"direction":[0,-1,0],"iner":0.1}}]}"#, ok: false)
        try send(#"{"op":"assert","path":"/entities/lamp/light/cone/outer","min":0.799,"max":0.801}"#)
        try send(#"{"op":"put","name":"lamp","light":null}"#)
        try send(#"{"op":"assert","path":"/entities/lamp/light","exists":false}"#)
    }

    func testTriggerSlidesAndNestedFieldValidation() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"put","name":"gate","body":"kinematic","position":[0,1,-2]}"#)
        try send(#"{"op":"put","name":"zone","body":"trigger","position":[0,1,0],"scale":[3,3,3]}"#)
        try send(#"{"op":"trigger","name":"zone","binding":{"enter":{"slide":{"target":"gate","to":[0,4,-2],"duration":30}},"once":true}}"#)
        try send(#"{"op":"trigger","name":"zone","binding":{"enter":{"slide":{"target":"gate","to":[0,4,-2],"duration":30,"oops":1}}}}"#, ok: false)
        try send(#"{"op":"view","mode":"firstPerson","feet":[0,0,0]}"#)
        try send(#"{"op":"step","ticks":16}"#)
        try send(#"{"op":"assert","path":"/slides/gate/tick","equals":15}"#)
        try send(#"{"op":"assert","path":"/entities/gate/position/1","equals":2.5}"#)
        try send(#"{"op":"slide","name":"gate","to":null}"#)
        try send(#"{"op":"assert","path":"/slides/gate","exists":false}"#)
        try send(#"{"op":"trigger","name":"zone","binding":null}"#)
        try send(#"{"op":"remove","name":"gate"}"#)
    }

    func testTimelineCommandsAudioPreviewAndRecovery() throws {
        let signal = GameSound.wave((0..<9600).map { Float(sin(Double($0 / 2) * 0.075)) * 0.5 })
        try signal.write(to: workspace.appendingPathComponent("signal.wav"))
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"asset","name":"line","kind":"audio","path":"signal.wav"}"#)
        try send(#"{"op":"put","name":"actor","position":[0,0,-3],"shading":"skin"}"#)
        try send(#"{"op":"cutscene","name":"scene","timeline":{"duration":120,"cameras":[{"tick":0,"position":[1,2,3],"target":"actor"},{"tick":60,"position":[3,2,1],"target":"actor"}],"actors":{"actor":[{"tick":0,"position":[3,0,-2]}]},"cues":[{"tick":2,"duration":40,"caption":"Hello","sound":"line"}]}}"#)
        try send(#"{"op":"director","action":"play","name":"scene"}"#)
        let normal = try send(#"{"op":"world","name":"actor"}"#)
        let staged = try send(#"{"op":"presented","name":"actor"}"#)
        XCTAssertEqual(try normal.at("/result/position/0"), .integer(0))
        XCTAssertEqual(try staged.at("/result/position/0"), .integer(3))
        try send(#"{"op":"sound","path":"clip.wav","simulate":true,"seconds":0.2}"#)
        let clip = try AudioClip(wave: Data(contentsOf: workspace.appendingPathComponent("clip.wav")))
        XCTAssertEqual(clip.frames.count, 9600)
        XCTAssertTrue(clip.frames.prefix(1600).allSatisfy { $0 == .zero })
        XCTAssertTrue(clip.frames.dropFirst(1600).contains { abs($0.x) > 0.1 })
        try send(#"{"op":"assert","path":"/cutsceneStatus/tick","equals":0}"#)
        try send(#"{"op":"director","action":"seek","tick":30}"#)
        try send(#"{"op":"director","action":"pause"}"#)
        try send(#"{"op":"step","ticks":5}"#)
        try send(#"{"op":"assert","path":"/cutsceneStatus/tick","equals":30}"#)
        try send(#"{"op":"assert","path":"/camera/position/0","equals":2}"#)
        try send(#"{"op":"assert","path":"/gameplayCamera/position/0","equals":0}"#)
        try send(#"{"op":"cutscene","name":"scene","timeline":{"duration":120,"cameras":[{"tick":0,"position":[1,2,3],"targt":"actor"}]}}"#, ok: false)
        try send(#"{"op":"director","action":"seek","tick":120}"#, ok: false)
        try send(#"{"op":"assert","path":"/cutsceneStatus/caption","equals":"Hello"}"#)
        try send(#"{"op":"render","width":224,"height":128,"png":"shot.png","hud":true}"#)
        try send(#"{"op":"render","width":224,"height":128,"png":"clean.png"}"#)
        XCTAssertNotEqual(try Data(contentsOf: workspace.appendingPathComponent("shot.png")),
                          try Data(contentsOf: workspace.appendingPathComponent("clean.png")))
        try send(#"{"op":"director","action":"skip"}"#)
        try send(#"{"op":"cutscene","name":"scene","timeline":null}"#)
        try send(#"{"op":"remove","name":"actor"}"#)
    }

    func testNestedWeatherEmitterAndFootstepCommands() throws {
        try GameSound.wave([0.4, 0.4, -0.4, -0.4]).write(to: workspace.appendingPathComponent("step.wav"))
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"asset","kind":"audio","name":"sample","path":"step.wav"}"#)
        try send(#"{"op":"environment","weather":{"rain":0.6},"cycle":{"duration":120,"keys":[{"tick":0,"sunDirection":[0,1,0],"sunColor":[2,1,1],"fogDensity":0.02}]}}"#)
        try send(#"{"op":"environment","weather":{"rain":-2}}"#, ok: false)
        try send(#"{"op":"put","name":"deck","solid":true,"position":[0,-0.5,0],"scale":[20,1,20],"surface":"wood","audio":{"clip":"sample","gain":0.12}}"#)
        try send(#"{"op":"put","name":"deck","audio":{"clip":"sample","referenceDistance":10,"maxDistance":5}}"#, ok: false)
        try send(#"{"op":"put","name":"deck","audio":{"clip":"sample","bogus":true}}"#, ok: false)
        let hit = try send(#"{"op":"cast","from":[0,2,0],"to":[0,-1,0]}"#)
        XCTAssertEqual(try hit.at("/result/surface"), .string("wood"))
        try send(#"{"op":"footsteps","bank":{"wood":["sample"]}}"#)
        try send(#"{"op":"view","mode":"firstPerson","feet":[0,0,0]}"#)
        try send(#"{"op":"step","move":[0,0,4]}"#)
        try send(#"{"op":"assert","path":"/lastFootfall/sound","equals":"sample"}"#)
        try send(#"{"op":"playSound","clip":"sample","position":[0,1,0]}"#)
        try send(#"{"op":"save","path":"level.scene.json"}"#)
        try send(#"{"op":"reset"}"#)
        try send(#"{"op":"load","path":"level.scene.json"}"#)
        try send(#"{"op":"assert","path":"/entities/deck/audio/gain","min":0.119,"max":0.121}"#)
        try send(#"{"op":"assert","path":"/currentEnvironment/weather/rain","min":0.59,"max":0.61}"#)
    }
}
