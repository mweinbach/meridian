import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class DeformableCommandTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private lazy var session = try! AgentSession(workspace: workspace)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"put","name":"floor","solid":true,"position":[0,-0.5,0],"scale":[20,1,20]}"#)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: workspace) }

    @discardableResult private func send(_ command: String, error: String? = nil, file: StaticString = #filePath,
                                         line: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(command.utf8))
        let text = String(decoding: reply.response.prefix(900), as: UTF8.self)
        XCTAssertEqual(reply.ok, error == nil, text, file: file, line: line)
        let response = try JSONDecoder().decode(JSON.self, from: reply.response)
        if let error, case .string(let message) = try response.at("/error/message") {
            XCTAssertTrue(message.contains(error), "\(message) does not mention \(error)", file: file, line: line)
        }
        return try XCTUnwrap(response.at(reply.ok ? "/result" : "/error"), file: file, line: line)
    }

    private func number(_ value: JSON, _ path: String, file: StaticString = #filePath, line: UInt = #line) throws -> Double {
        try XCTUnwrap(value.at(path)?.number, path, file: file, line: line)
    }

    func testParticleBudgetIsAuthoredValidatedAndCanBeCleared() throws {
        try send(#"{"op":"put","name":"cover","position":[0,1,0]}"#)
        try send(#"{"op":"clothBody","name":"cover","particleBudget":100001}"#, error: "particleBudget")
        try send(#"{"op":"clothBody","name":"cover","particleBudget":7}"#, error: "particleBudget")
        let made = try send(#"{"op":"clothBody","name":"cover","particleBudget":30000}"#)
        XCTAssertEqual(try number(made, "/settings/particleBudget"), 30_000)
        let replay = try send(#"{"op":"deformableReport","name":"cover"}"#)
        XCTAssertEqual(try number(replay, "/state/particles"), 8)
        let reset = try send(#"{"op":"clothBody","name":"cover","particleBudget":null}"#)
        XCTAssertNil(try reset.at("/settings/particleBudget"))
    }

    func testClothBodyMakesAMeshAClothPinsItAndReportsItsState() throws {
        try send(#"{"op":"shape","name":"sheet","kind":"plane","radius":1,"height":2,"segments":12}"#)
        try send(#"{"op":"put","name":"flag","mesh":"sheet","position":[0,3,0]}"#)
        let made = try send(#"{"op":"clothBody","name":"flag","pins":[{"box":[[-1.1,2.9,-1.1],[1.1,3.1,-0.9]]}]}"#)
        XCTAssertEqual(try made.at("/settings/kind"), .string("cloth"))
        XCTAssertEqual(try number(made, "/state/particles"), 169)
        XCTAssertEqual(try number(made, "/state/pinned"), 13, "the box picked the edge at z = -1")
        XCTAssertEqual(try number(made, "/state/restArea"), 4, accuracy: 1e-6)
        try send(#"{"op":"step","ticks":180}"#)
        let hung = try send(#"{"op":"deformableReport","name":"flag","points":true}"#)
        XCTAssertEqual(try number(hung, "/state/area"), 4, accuracy: 0.12)
        XCTAssertLessThan(try number(hung, "/state/maxStrain"), 0.05)
        XCTAssertLessThan(try number(hung, "/state/low/1"), 1.4, "it hangs from its pinned edge")
        XCTAssertEqual(try number(hung, "/state/high/1"), 3, accuracy: 0.01)
        XCTAssertGreaterThan(try number(hung, "/state/kineticEnergy"), 0)
        XCTAssertEqual(try hung.at("/state/atRest"), .bool(false))
        guard case .array(let points) = try hung.at("/points") else { return XCTFail("no points") }
        XCTAssertEqual(points.count, 169)

        // A field given changes that setting; the rest, and the particles, stay.
        let changed = try send(#"{"op":"clothBody","name":"flag","friction":0.9,"substeps":12}"#)
        XCTAssertEqual(try number(changed, "/settings/friction"), 0.9)
        XCTAssertEqual(try number(changed, "/state/substeps"), 12)
        XCTAssertEqual(try number(changed, "/state/pinned"), 13)
        XCTAssertEqual(try number(changed, "/state/low/1"), try number(hung, "/state/low/1"), accuracy: 1e-12)
        let cleared = try send(#"{"op":"clothBody","name":"flag","friction":null}"#)
        XCTAssertNil(try cleared.at("/settings/friction"))
        try send(#"{"op":"assert","path":"/entities/flag/deformable/substeps","equals":12}"#)

        try send(#"{"op":"clothBody","name":"nobody"}"#, error: "No entity named nobody")
        try send(#"{"op":"clothBody","name":"flag","substeps":0}"#, error: "substeps must be 1...64")
        try send(#"{"op":"clothBody","name":"flag","friction":9}"#, error: "friction must be a number in 0.0...4.0")
        try send(#"{"op":"clothBody","name":"flag","stiffness":0.5}"#, error: "stiffness")
        try send(#"{"op":"clothBody","name":"flag","pins":[{"box":[[5,5,5],[6,6,6]]}]}"#, error: "box holds no particle")
        try send(#"{"op":"clothBody","name":"flag","pins":[{"vertices":[400]}]}"#, error: "Pin vertex 400")
        try send(#"{"op":"assert","path":"/entities/flag/deformable/pins/0/vertices/12","exists":true}"#)
        try send(#"{"op":"softBody","name":"flag"}"#, error: "closed mesh")
        try send(#"{"op":"put","name":"crate","body":"dynamic","position":[4,1,0]}"#)
        try send(#"{"op":"clothBody","name":"crate"}"#, error: "cannot also have a body")
        try send(#"{"op":"clothBody","name":"flag","remove":true,"friction":1}"#, error: "remove takes only name")
        XCTAssertEqual(try send(#"{"op":"clothBody","name":"flag","remove":true}"#).at("/removed"), .string("flag"))
        try send(#"{"op":"assert","path":"/entities/flag/deformable","exists":false}"#)
        try send(#"{"op":"deformableReport","name":"flag"}"#, error: "not a cloth, a rope or a soft body")
    }

    func testRopeIsMadeFromPointsAndHoldsADynamicBody() throws {
        try send(#"{"op":"put","name":"box","body":"dynamic","mass":5,"position":[2,3,0],"scale":[0.4,0.4,0.4]}"#)
        let made = try send(#"{"op":"rope","name":"line","points":[[0,3,0],[2,3,0]],"segments":20,"pinStart":true,"endTo":"box","endAttach":true}"#)
        XCTAssertEqual(try made.at("/settings/kind"), .string("rope"))
        XCTAssertEqual(try number(made, "/state/particles"), 21)
        XCTAssertEqual(try number(made, "/state/pinned"), 1)
        XCTAssertEqual(try number(made, "/state/attached"), 1)
        XCTAssertEqual(try number(made, "/state/restLength"), 2, accuracy: 1e-9)
        try send(#"{"op":"assert","path":"/entities/line/position/1","equals":3}"#)
        var lowest = Double.infinity
        for _ in 0..<20 {
            try send(#"{"op":"step","ticks":15}"#)
            let box = try send(#"{"op":"inspect","path":"/entities/box/position"}"#)
            let x = try number(box, "/0"), y = try number(box, "/1") - 3
            XCTAssertLessThan((x * x + y * y).squareRoot(), 2.02)
            lowest = min(lowest, y + 3)
        }
        XCTAssertLessThan(lowest, 1.2, "the box swung down on the rope")
        XCTAssertLessThan(try number(try send(#"{"op":"deformableReport","name":"line"}"#), "/state/length"), 2.06)

        // Fields given change the rope that is there.
        let thick = try send(#"{"op":"rope","name":"line","radius":0.05,"sides":12}"#)
        XCTAssertEqual(try number(thick, "/settings/thickness"), 0.05)
        XCTAssertEqual(try number(thick, "/settings/rope/sides"), 12)
        XCTAssertEqual(try number(thick, "/state/attached"), 1)
        try send(#"{"op":"rope","name":"line","pinStart":true}"#)
        try send(#"{"op":"assert","path":"/entities/line/deformable/pins/1","exists":false}"#)

        try send(#"{"op":"rope","name":"other","segments":4}"#, error: "points is needed")
        try send(#"{"op":"rope","name":"other","points":[[0,1,0],[1,1,0]],"endAttach":true}"#, error: "endAttach needs endTo")
        try send(#"{"op":"rope","name":"other","points":[[0,1,0],[1,1,0]],"endTo":"floor","endAttach":true}"#, error: "not a dynamic body")
        try send(#"{"op":"rope","name":"other","points":[[0,1,0],[1,1,0]],"length":0.5}"#, error: "A rope needs")
        try send(#"{"op":"rope","name":"other","points":[[0,1,0]]}"#, error: "2...64 points")
        try send(#"{"op":"assert","path":"/entities/other","exists":false}"#)
        // A rope longer than its path starts out hanging.
        let slack = try send(#"{"op":"rope","name":"other","points":[[-1,2,3],[1,2,3]],"length":3,"pinStart":true,"pinEnd":true}"#)
        XCTAssertEqual(try number(slack, "/state/length"), 3, accuracy: 0.01)
        XCTAssertLessThan(try number(slack, "/state/low/1"), 1.2)
    }

    func testSoftBodyKeepsItsVolumeAndComesToRest() throws {
        try send(#"{"op":"put","name":"jelly","mesh":"sphere","position":[0,2.5,0]}"#)
        let made = try send(#"{"op":"softBody","name":"jelly","stiffness":0.4}"#)
        XCTAssertEqual(try made.at("/settings/kind"), .string("soft"))
        let rest = try number(made, "/state/restVolume")
        try send(#"{"op":"step","ticks":300}"#)
        let landed = try send(#"{"op":"deformableReport","name":"jelly"}"#)
        XCTAssertEqual(try number(landed, "/state/volume"), rest, accuracy: rest * 0.01)
        XCTAssertEqual(try number(landed, "/state/low/1"), 0.01, accuracy: 0.01)
        XCTAssertEqual(try landed.at("/state/atRest"), .bool(true))
        XCTAssertEqual(try number(landed, "/state/kineticEnergy"), 0)
        // Pressure above one inflates it, which also wakes it.
        try send(#"{"op":"softBody","name":"jelly","pressure":1.2}"#)
        try send(#"{"op":"step","ticks":120}"#)
        XCTAssertEqual(try number(try send(#"{"op":"deformableReport","name":"jelly"}"#), "/state/volume"), rest * 1.2, accuracy: rest * 0.03)
    }

    func testPinsAreReplacedAndTheStateSurvivesSaveAndLoad() throws {
        try send(#"{"op":"shape","name":"sheet","kind":"plane","radius":0.5,"height":1,"segments":6}"#)
        try send(#"{"op":"put","name":"arm","position":[0,2,-0.6],"scale":[1.2,0.1,0.1]}"#)
        try send(#"{"op":"put","name":"veil","mesh":"sheet","position":[0,2,0]}"#)
        try send(#"{"op":"clothBody","name":"veil"}"#)
        let pinned = try send(#"{"op":"deformablePins","name":"veil","pins":[{"box":[[-0.6,1.9,-0.6],[0.6,2.1,-0.4]],"to":"arm"}]}"#)
        XCTAssertEqual(try number(pinned, "/state/pinned"), 7)
        try send(#"{"op":"assert","path":"/entities/veil/deformable/pins/0/offsets/6","exists":true}"#)
        try send(#"{"op":"put","name":"arm","position":[1,2.5,-0.6]}"#)
        try send(#"{"op":"step","ticks":150}"#)
        let followed = try send(#"{"op":"deformableReport","name":"veil"}"#)
        XCTAssertEqual(try number(followed, "/state/high/1"), 2.5, accuracy: 0.02, "the pinned edge went with the arm")
        XCTAssertEqual(try number(followed, "/state/center/0"), 1, accuracy: 0.3)

        try send(#"{"op":"save","path":"veil.scene.json"}"#)
        let saved = try String(contentsOf: workspace.appendingPathComponent("veil.scene.json"), encoding: .utf8)
        XCTAssertTrue(saved.contains("deformableStates"))
        try send(#"{"op":"step","ticks":10}"#)
        let later = try send(#"{"op":"deformableReport","name":"veil","points":true}"#)
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"load","path":"veil.scene.json"}"#)
        XCTAssertEqual(try send(#"{"op":"deformableReport","name":"veil"}"#), followed)
        try send(#"{"op":"save","path":"again.scene.json"}"#)
        XCTAssertEqual(try String(contentsOf: workspace.appendingPathComponent("again.scene.json"), encoding: .utf8), saved)
        try send(#"{"op":"step","ticks":10}"#)
        XCTAssertEqual(try send(#"{"op":"deformableReport","name":"veil","points":true}"#), later, "a loaded scene continues bit for bit")

        // Letting go: the veil falls to the floor. What it was pinned to can then be removed.
        try send(#"{"op":"remove","name":"arm"}"#, error: "references arm")
        let loose = try send(#"{"op":"deformablePins","name":"veil","pins":[]}"#)
        XCTAssertEqual(try number(loose, "/state/pinned"), 0)
        try send(#"{"op":"assert","path":"/entities/veil/deformable/pins","exists":false}"#)
        try send(#"{"op":"remove","name":"arm"}"#)
        try send(#"{"op":"step","ticks":120}"#)
        let fallen = try send(#"{"op":"deformableReport","name":"veil"}"#)
        XCTAssertLessThan(try number(fallen, "/state/high/1"), 0.5)
        XCTAssertEqual(try number(fallen, "/state/low/1"), 0.01, accuracy: 0.005)
        try send(#"{"op":"deformablePins","name":"veil","pins":[{"vertices":[0],"joint":"hand"}]}"#, error: "joint and attach need to")
        try send(#"{"op":"deformablePins","name":"floor","pins":[]}"#, error: "not a cloth, a rope or a soft body")
    }

    func testToolSchemasDescribeDeformableInputs() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        guard case .array(let tools) = try JSONDecoder().decode(JSON.self, from: response).at("/result/tools") else {
            return XCTFail("Missing tools")
        }
        func tool(_ name: String) throws -> JSON { try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) }, name) }
        let cloth = try XCTUnwrap(tool("clothBody").at("/inputSchema/properties"))
        XCTAssertEqual(try cloth.at("/substeps/maximum"), .integer(64))
        XCTAssertEqual(try cloth.at("/friction/type"), .array([.string("number"), .string("null")]))
        XCTAssertEqual(try cloth.at("/selfCollision/type"), .array([.string("boolean"), .string("null")]))
        XCTAssertEqual(try cloth.at("/pins/items/properties/box/minItems"), .integer(2))
        XCTAssertEqual(try cloth.at("/pins/items/properties/vertices/items/type"), .string("integer"))
        XCTAssertEqual(try cloth.at("/pins/items/properties/attach/type"), .string("boolean"))
        XCTAssertNil(try cloth.at("/stiffness"))
        let rope = try XCTUnwrap(tool("rope").at("/inputSchema/properties"))
        XCTAssertEqual(try rope.at("/points/items/minItems"), .integer(3))
        XCTAssertEqual(try rope.at("/segments/maximum"), .integer(2048))
        XCTAssertEqual(try rope.at("/endAttach/type"), .string("boolean"))
        XCTAssertEqual(try tool("softBody").at("/inputSchema/properties/stiffness/maximum")?.number, 1)
        XCTAssertEqual(try tool("deformableReport").at("/inputSchema/properties/points/type"), .string("boolean"))
        for name in ["clothBody", "rope", "softBody", "deformablePins", "deformableReport"] {
            guard case .array(let required) = try tool(name).at("/inputSchema/required") else { return XCTFail("\(name) names no required field") }
            XCTAssertTrue(required.contains(.string("name")), name)
        }
    }

    /// A worker stages a cloth and a rope in a draft; the merge brings them into the project scene.
    func testWorkerDraftsStageDeformables() throws {
        try send(#"{"op":"createProject","path":"Yard"}"#)
        try send(#"{"op":"planWork","tasks":[{"task":"rig","title":"Rig","scopes":["/entities/*","/shapes/*","/assets/*"]}]}"#)
        try send(#"{"op":"claimWork","worker":"rigger","task":"rig"}"#)
        let commands = [
            #"{"op":"shape","name":"sheet","kind":"plane","radius":1,"height":2,"segments":8}"#,
            #"{"op":"put","name":"awning","mesh":"sheet","position":[0,3,0]}"#,
            #"{"op":"clothBody","name":"awning","density":0.5,"pins":[{"vertices":[0,8]}]}"#,
            #"{"op":"put","name":"bucket","body":"dynamic","position":[4,2,0],"scale":[0.4,0.4,0.4]}"#,
            #"{"op":"rope","name":"well","points":[[4,4,0],[4,2,0]],"pinStart":true,"endTo":"bucket","endAttach":true}"#,
            #"{"op":"put","name":"cushion","position":[-4,1,0]}"#,
            #"{"op":"softBody","name":"cushion","stiffness":0.1}"#,
            #"{"op":"deformablePins","name":"awning","pins":[{"vertices":[0,8,72,80]}]}"#
        ].joined(separator: ",")
        try send(#"{"op":"stageWork","task":"rig","worker":"rigger","revision":1,"commands":[\#(commands)],"submit":true}"#)
        XCTAssertNil(session.game.entities["awning"])
        try send(#"{"op":"mergeWork","task":"rig","revision":2}"#)
        let game = session.game
        XCTAssertEqual(game.entities["awning"]?.deformable?.pins, [DeformablePin(vertices: [0, 8, 72, 80])])
        XCTAssertEqual(game.entities["awning"]?.deformable?.density, 0.5)
        XCTAssertEqual(game.entities["well"]?.deformable?.rope?.segments, 24)
        XCTAssertEqual(game.entities["well"]?.deformable?.pins?.last?.to, "bucket")
        XCTAssertEqual(game.entities["cushion"]?.deformable?.stiffness, 0.1)
        XCTAssertEqual(game.deformableReport("well")?.attached, 1)
        // Reading simulation state stays out of a draft.
        try send(#"{"op":"planWork","tasks":[{"task":"run","title":"Run","scopes":["/entities/*"]}]}"#)
        try send(#"{"op":"claimWork","worker":"rigger","task":"run"}"#)
        try send(#"{"op":"stageWork","task":"run","worker":"rigger","revision":1,"commands":[{"op":"deformableReport","name":"awning"}]}"#,
                 error: "deformableReport is unavailable in an authoring draft")
    }
}
