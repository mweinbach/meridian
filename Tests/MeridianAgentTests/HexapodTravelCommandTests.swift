import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Six legs: a beetle built from commands walks in wave, ripple and tripod,
/// changes gait with speed, and keeps at least three feet planted at every
/// tick; the cycles loop; combinations it cannot do are refused by name.
final class HexapodTravelCommandTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private lazy var session = try! AgentSession(workspace: workspace)

    /// A beetle whose legs are named by the convention (hindThigh.L, midShin.R, …), its body from generateForm.
    static let beetle = #"""
{"op":"skeleton","name":"beetle","skeleton":{"joints":[{"name":"thorax","position":[0,0.13,0]},{"name":"abdomen","position":[0,0.01,-0.09],"parent":"thorax","tail":[0,0.0,-0.2]},{"name":"head","position":[0,0.0,0.1],"parent":"thorax","tail":[0,0,0.07]},{"name":"hindThigh.L","position":[0.05,-0.01,-0.05],"parent":"thorax"},{"name":"hindShin.L","position":[0.11,0.08,-0.07],"parent":"hindThigh.L"},{"name":"hindFoot.L","position":[0.08,-0.17,-0.09],"parent":"hindShin.L"},{"name":"hindToe.L","position":[0.022,-0.026,-0.025],"parent":"hindFoot.L","tail":[0.012,-0.004,-0.012]},{"name":"midThigh.L","position":[0.06,-0.01,0.0],"parent":"thorax"},{"name":"midShin.L","position":[0.125,0.08,-0.005],"parent":"midThigh.L"},{"name":"midFoot.L","position":[0.085,-0.17,-0.005],"parent":"midShin.L"},{"name":"midToe.L","position":[0.03,-0.026,-0.002],"parent":"midFoot.L","tail":[0.012,-0.004,0.0]},{"name":"frontThigh.L","position":[0.05,-0.01,0.05],"parent":"thorax"},{"name":"frontShin.L","position":[0.1,0.08,0.05],"parent":"frontThigh.L"},{"name":"frontFoot.L","position":[0.07,-0.17,0.07],"parent":"frontShin.L"},{"name":"frontToe.L","position":[0.02,-0.026,0.03],"parent":"frontFoot.L","tail":[0.012,-0.004,0.012]},{"name":"hindThigh.R","position":[-0.05,-0.01,-0.05],"parent":"thorax"},{"name":"hindShin.R","position":[-0.11,0.08,-0.07],"parent":"hindThigh.R"},{"name":"hindFoot.R","position":[-0.08,-0.17,-0.09],"parent":"hindShin.R"},{"name":"hindToe.R","position":[-0.022,-0.026,-0.025],"parent":"hindFoot.R","tail":[-0.012,-0.004,-0.012]},{"name":"midThigh.R","position":[-0.06,-0.01,0.0],"parent":"thorax"},{"name":"midShin.R","position":[-0.125,0.08,-0.005],"parent":"midThigh.R"},{"name":"midFoot.R","position":[-0.085,-0.17,-0.005],"parent":"midShin.R"},{"name":"midToe.R","position":[-0.03,-0.026,-0.002],"parent":"midFoot.R","tail":[-0.012,-0.004,0.0]},{"name":"frontThigh.R","position":[-0.05,-0.01,0.05],"parent":"thorax"},{"name":"frontShin.R","position":[-0.1,0.08,0.05],"parent":"frontThigh.R"},{"name":"frontFoot.R","position":[-0.07,-0.17,0.07],"parent":"frontShin.R"},{"name":"frontToe.R","position":[-0.02,-0.026,0.03],"parent":"frontFoot.R","tail":[-0.012,-0.004,0.012]}]}}
{"op":"generateForm","name":"beetleForm","triangleBudget":3000,"form":{"kind":"union","blend":0.01,"children":[{"kind":"ellipsoid","radii":[0.062,0.045,0.075],"position":[0,0.13,0.0]},{"kind":"ellipsoid","radii":[0.085,0.06,0.13],"position":[0,0.15,-0.17]},{"kind":"ellipsoid","radii":[0.042,0.034,0.04],"position":[0,0.125,0.105]},{"kind":"tube","points":[[0.05,0.12,-0.05],[0.16,0.2,-0.12],[0.24,0.03,-0.21],[0.262,0.004,-0.235]],"radii":[0.017,0.013,0.008,0.005],"blend":0.006},{"kind":"tube","points":[[0.06,0.12,0.0],[0.185,0.2,-0.005],[0.27,0.03,-0.01],[0.3,0.004,-0.012]],"radii":[0.017,0.013,0.008,0.005],"blend":0.006},{"kind":"tube","points":[[0.05,0.12,0.05],[0.15,0.2,0.1],[0.22,0.03,0.17],[0.24,0.004,0.2]],"radii":[0.017,0.013,0.008,0.005],"blend":0.006},{"kind":"tube","points":[[0.02,0.14,0.13],[0.06,0.2,0.2],[0.1,0.22,0.27]],"radii":[0.008,0.007,0.006]},{"kind":"tube","points":[[-0.05,0.12,-0.05],[-0.16,0.2,-0.12],[-0.24,0.03,-0.21],[-0.262,0.004,-0.235]],"radii":[0.017,0.013,0.008,0.005],"blend":0.006},{"kind":"tube","points":[[-0.06,0.12,0.0],[-0.185,0.2,-0.005],[-0.27,0.03,-0.01],[-0.3,0.004,-0.012]],"radii":[0.017,0.013,0.008,0.005],"blend":0.006},{"kind":"tube","points":[[-0.05,0.12,0.05],[-0.15,0.2,0.1],[-0.22,0.03,0.17],[-0.24,0.004,0.2]],"radii":[0.017,0.013,0.008,0.005],"blend":0.006},{"kind":"tube","points":[[-0.02,0.14,0.13],[-0.06,0.2,0.2],[-0.1,0.22,0.27]],"radii":[0.008,0.007,0.006]}]}}
{"op":"shape","name":"beetleShape","kind":"mesh","source":"beetleForm"}
{"op":"bind","name":"beetle","shape":"beetleShape","skeleton":"beetle","weights":"heat"}
"""#

    override func setUpWithError() throws { try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: workspace) }

    @discardableResult private func send(_ command: String, error: String? = nil, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(command.utf8))
        XCTAssertEqual(reply.ok, error == nil, String(decoding: reply.response.prefix(900), as: UTF8.self), file: file, line: line)
        let response = try JSONDecoder().decode(JSON.self, from: reply.response)
        if let error, case .string(let message) = try response.at("/error/message") {
            XCTAssertTrue(message.contains(error), "\(message) does not mention \(error)", file: file, line: line)
        }
        return try XCTUnwrap(response.at(reply.ok ? "/result" : "/error"), file: file, line: line)
    }

    private func beetleScene() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        for line in Self.beetle.split(separator: "\n") { try send(String(line)) }
        try send(#"{"op":"put","name":"Floor","solid":true,"position":[0,-0.5,0],"scale":[60,1,60],"hidden":true}"#)
        try send(#"{"op":"put","name":"Bug","mesh":"beetle","position":[0,0,0]}"#)
        try send(#"{"op":"cutscene","name":"Go","timeline":{"duration":60,"cameras":[{"tick":0,"position":[2,1,0],"target":"Bug","fovY":0.7}]}}"#)
    }

    private func travel(_ recipe: String, error: String? = nil, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        try send(#"{"op":"generateTravel","entity":"Bug","sequence":"Go","recipe":\#(recipe)}"#, error: error, file: file, line: line)
    }

    private func number(_ json: JSON, _ path: String) throws -> Double { try XCTUnwrap(json.at(path)?.number, path) }

    private func steps(_ made: JSON) throws -> [(leg: Int, lift: Double, land: Double, position: [Double])] {
        guard case .array(let list)? = try made.at("/footsteps") else { XCTFail("no footsteps"); return [] }
        return try list.map { step in
            guard case .array(let p)? = try step.at("/position") else { throw Fault("position") }
            return (Int(try number(step, "/leg")), try number(step, "/lift"), try number(step, "/land"), p.compactMap(\.number))
        }
    }

    /// Counted from the plan itself: at every tick from the first lift to the
    /// last landing, how many legs stand on a footstep they have landed on and not yet left.
    private func fewestPlanted(_ made: JSON, from start: Double? = nil, to end: Double? = nil) throws -> Int {
        let plan = try steps(made)
        let lifts = plan.filter { $0.lift > 0 }
        guard var first = lifts.map(\.lift).min(), var last = plan.map(\.land).max() else { return 6 }
        if let start { first = start }
        if let end { last = end }
        var fewest = 6
        for t in Int(first.rounded(.down))...Int(last.rounded(.up)) {
            let tick = Double(t)
            let down = (0..<6).filter { leg in
                let mine = plan.filter { $0.leg == leg }.sorted { $0.land < $1.land }
                guard let j = mine.lastIndex(where: { $0.land <= tick }) else { return false }
                return j + 1 == mine.count || mine[j + 1].lift > tick
            }.count
            fewest = min(fewest, down)
        }
        return fewest
    }

    private func assertPlanted(_ made: JSON, _ label: String, slide: Double = 0.003, file: StaticString = #filePath, line: UInt = #line) throws {
        guard case .array(let slides)? = try made.at("/footSlide") else { return XCTFail("no footSlide", file: file, line: line) }
        XCTAssertEqual(slides.count, 6, label, file: file, line: line)
        for (i, s) in slides.enumerated() { XCTAssertLessThan(s.number ?? 1, slide, "\(label) leg \(i) slides", file: file, line: line) }
        XCTAssertLessThan(try number(made, "/penetration"), 0.001, "\(label) sinks", file: file, line: line)
        XCTAssertLessThan(try number(made, "/float"), 0.003, "\(label) floats", file: file, line: line)
        XCTAssertEqual(try number(made, "/kneeBackwards"), 0, "\(label) bends a knee backward", file: file, line: line)
        XCTAssertEqual(try number(made, "/limitViolations"), 0, label, file: file, line: line)
        guard case .array(let knees)? = try made.at("/legKneeBackwards"), case .array(let sinks)? = try made.at("/legPenetration") else {
            return XCTFail("\(label) per-leg measures", file: file, line: line)
        }
        XCTAssertEqual(knees.count, 6, label, file: file, line: line)
        XCTAssertEqual(sinks.count, 6, label, file: file, line: line)
        XCTAssertGreaterThanOrEqual(try number(made, "/fewestPlanted"), 3, "\(label) keeps a tripod down", file: file, line: line)
        XCTAssertGreaterThanOrEqual(try fewestPlanted(made), 3, "\(label) plan keeps a tripod down", file: file, line: line)
    }

    /// Each gait on flat ground: three feet down at every tick, and the
    /// footfall pattern each gait promises.
    func testWaveRippleAndTripodKeepATripodDown() throws {
        try beetleScene()
        var minimum: [String: Int] = [:]
        for gait in ["wave", "ripple", "tripod"] {
            let made = try travel(#"{"points":[[0,0,0],[0,0,1.6]],"gait":"\#(gait)"}"#)
            try assertPlanted(made, gait)
            XCTAssertEqual(try made.at("/legs"), .array(["hindLeft", "hindRight", "midLeft", "midRight", "frontLeft", "frontRight"].map(JSON.string)))
            XCTAssertEqual(try made.at("/roles/midLeftThigh"), .string("midThigh.L"))
            XCTAssertEqual(try made.at("/roles/hips"), .string("thorax"))
            XCTAssertEqual(try made.at("/end/2")?.number ?? 0, 1.6, accuracy: 0.01)
            // While cruising, between the start's first steps and the settling at the end.
            minimum[gait] = try fewestPlanted(made, from: 60, to: try number(made, "/duration") - 100)
            let plan = try steps(made).filter { $0.lift > 40 && $0.land < 160 }
            if gait == "tripod" {
                // Hind left, middle right and front left move together, then the other three.
                for step in plan where step.leg == 0 {
                    XCTAssertTrue(plan.contains { $0.leg == 3 && abs($0.land - step.land) < 3 }, "middle right with hind left at \(step.land)")
                    XCTAssertTrue(plan.contains { $0.leg == 4 && abs($0.land - step.land) < 3 }, "front left with hind left at \(step.land)")
                    XCTAssertFalse(plan.contains { $0.leg == 2 && abs($0.land - step.land) < 3 }, "middle left waits")
                }
            }
            if gait == "wave" {
                // One leg at a time, back to front up each side.
                for step in plan where step.leg == 0 {
                    let next = plan.filter { $0.lift > step.lift }.min { $0.lift < $1.lift }
                    if let next { XCTAssertEqual(next.leg, 2, "the middle left follows the hind left") }
                }
            }
        }
        XCTAssertEqual(minimum["wave"], 5, "A wave lifts one leg at a time")
        XCTAssertEqual(minimum["ripple"], 4, "A ripple lifts one leg per side")
        XCTAssertEqual(minimum["tripod"], 3, "A tripod stands on three")
    }

    /// Speed drives the gait both ways, and the blend between gaits never
    /// leaves fewer than three feet down.
    func testAutoChangesGaitWithSpeedAndKeepsThreeDown() throws {
        try beetleScene()
        let made = try travel(#"{"points":[[0,0,0],[0,0,9]],"speeds":[[0,0.12],[1,0.12],[3.5,1],[6,1],[8.5,0.12]]}"#)
        try assertPlanted(made, "auto")
        guard case .array(let changes)? = try made.at("/gaits") else { return XCTFail("no gaits") }
        XCTAssertEqual(changes.map { try? $0.at("/gait") }, ["wave", "ripple", "tripod", "ripple", "wave"].map(JSON.string))
        let early = try travel(#"{"points":[[0,0,0],[0,0,3]],"speed":0.4,"rippleAbove":0.2,"tripodAbove":0.3}"#)
        guard case .array(let quick)? = try early.at("/gaits") else { return XCTFail("no gaits") }
        XCTAssertTrue(quick.contains { (try? $0.at("/gait")) == .string("tripod") }, "Thresholds can be set")
        _ = try travel(#"{"points":[[0,0,0],[0,0,3]],"rippleAbove":0.5,"tripodAbove":0.3}"#, error: "increasing")
    }

    /// A curve, a ramp and a step, a turn on the spot, a limp, variation and an
    /// edited plan all keep feet planted with three down.
    func testCurvesRampsTurnsLimpVariationAndEditedSteps() throws {
        try beetleScene()
        try assertPlanted(try travel(#"{"points":[[0,0,0],[0,0,1],[1,0,2],[2,0,2]],"gait":"ripple"}"#), "curve", slide: 0.01)
        try assertPlanted(try travel(#"{"points":[[0,0,0],[0,0,-1.2]],"gait":"tripod"}"#), "turn", slide: 0.01)
        let limp = try travel(#"{"points":[[0,0,0],[0,0,1.5]],"gait":"ripple","limp":[0,0,0.8,0,0,0]}"#)
        try assertPlanted(limp, "limp")
        let varied = try travel(#"{"points":[[0,0,0],[0,0,1.5]],"gait":"tripod","variation":0.6,"seed":4}"#)
        try assertPlanted(varied, "variation")
        guard case .array(var list)? = try varied.at("/footsteps") else { return XCTFail("no footsteps") }
        let index = 9
        guard case .object(var step) = list[index], case .array(var position)? = step["position"] else { return XCTFail("step") }
        let moved = (position[0].number ?? 0) + 0.02
        position[0] = .real(moved)
        step["position"] = .array(position)
        list[index] = .object(step)
        let edited = String(decoding: try JSONEncoder().encode(JSON.array(list)), as: UTF8.self)
        let again = try travel(#"{"points":[[0,0,0],[0,0,1.5]],"gait":"tripod","variation":0.6,"seed":4,"footsteps":\#(edited)}"#)
        try assertPlanted(again, "edited")
        XCTAssertEqual(try steps(again)[index].position[0], moved, accuracy: 1e-9)

        try send(#"{"op":"put","name":"Bug","mesh":"beetle","position":[0,0,-1]}"#)
        // A ramp 0.12 rad steep up to a ledge 10 cm high, a third of a leg length.
        try send(#"{"op":"put","name":"Ramp","mesh":"cube","solid":true,"position":[0,0,1.417],"scale":[1.2,0.1,0.84],"pitch":0.12}"#)
        try send(#"{"op":"put","name":"Ledge","mesh":"cube","solid":true,"position":[0,0.05,2.67],"scale":[1.2,0.1,1.67]}"#)
        let climb = try travel(#"{"points":[[0,0,-1],[0,0.1,3.1]],"gait":"ripple"}"#)
        try assertPlanted(climb, "ramp", slide: 0.01)
        XCTAssertEqual(try number(climb, "/end/1"), 0.1, accuracy: 0.01, "Stands on the ledge")
        let last = try steps(climb).suffix(6)
        XCTAssertTrue(last.allSatisfy { abs($0.position[1] - 0.1) < 0.01 }, "Every foot ends on the ledge")
        guard case .array(let list)? = try climb.at("/footsteps") else { return XCTFail("no footsteps") }
        XCTAssertTrue(list.contains { (try? $0.at("/support")) == .string("Ramp") && (try? $0.at("/normal")) != nil }, "Feet tilt on the ramp")
    }

    /// generateClip loops the three six-legged gaits exactly.
    func testSixLeggedCyclesLoop() throws {
        try beetleScene()
        var periods: [String: Double] = [:]
        for (kind, legs) in [("tripod", ""), ("ripple", #","legs":"hexapod""#), ("wave", #","legs":"hexapod""#)] {
            let made = try send(#"{"op":"generateClip","model":"beetle","name":"\#(kind)","recipe":{"kind":"\#(kind)"\#(legs)}}"#)
            XCTAssertLessThan(try number(made, "/loopSeam"), 1e-6, kind)
            XCTAssertLessThan(try number(made, "/footSlide"), 0.003, kind)
            XCTAssertGreaterThan(try number(made, "/footSlide"), 0, "\(kind) measures planted feet")
            XCTAssertEqual(try number(made, "/kneeBackwards"), 0, kind)
            XCTAssertEqual(try made.at("/roles/frontRightFoot"), .string("frontFoot.R"), kind)
            periods[kind] = try number(made, "/duration")
        }
        XCTAssertLessThan(periods["tripod"]!, periods["ripple"]!)
        XCTAssertLessThan(periods["ripple"]!, periods["wave"]!)
        let auto = try send(#"{"op":"generateClip","model":"beetle","name":"auto","recipe":{"kind":"wave","legs":"auto"}}"#)
        XCTAssertEqual(try number(auto, "/duration"), periods["wave"]!)
    }

    /// What six legs cannot do is refused with the reason.
    func testRefusalsNameTheReason() throws {
        try beetleScene()
        _ = try travel(#"{"points":[[0,0,0],[0,0,1]],"gait":"trot"}"#, error: "six-legged body walks with wave, ripple or tripod")
        _ = try travel(#"{"points":[[0,0,0],[0,0,1]],"legs":"quadruped"}"#, error: "six legs")
        _ = try travel(#"{"points":[[0,0,0],[0,0,1]],"bend":[0,0,0]}"#, error: "bend")
        try send(#"{"op":"generateClip","model":"beetle","name":"x","recipe":{"kind":"walk","legs":"hexapod"}}"#, error: "wave, ripple or tripod")
        try send(#"{"op":"generateClip","model":"beetle","name":"x","recipe":{"kind":"walk","legs":"auto"}}"#, error: "six legs")
        try send(#"{"op":"generateClip","model":"beetle","name":"x","recipe":{"kind":"trot"}}"#, error: "six legs")
        try send(#"{"op":"generateClip","model":"beetle","name":"x","recipe":{"kind":"tripod","legs":"quadruped"}}"#, error: "six-legged")
        for line in GenerateTravelCommandTests.hound.split(separator: "\n") { try send(String(line)) }
        try send(#"{"op":"put","name":"Dog","mesh":"hound","position":[3,0,0]}"#)
        try send(#"{"op":"generateTravel","entity":"Dog","sequence":"Go","recipe":{"points":[[3,0,0],[3,0,2]],"gait":"tripod"}}"#, error: "needs six legs")
        try send(#"{"op":"generateTravel","entity":"Dog","sequence":"Go","recipe":{"points":[[3,0,0],[3,0,2]],"legs":"hexapod"}}"#, error: "No six legs")
        try send(#"{"op":"generateClip","model":"hound","name":"x","recipe":{"kind":"ripple"}}"#, error: "No six legs")
    }

    /// The MCP schema offers the new legs, gaits, kinds and fields, and worker drafts may call both generators.
    func testSchemaAndWorkersCoverSixLegs() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        guard case .array(let tools) = try JSONDecoder().decode(JSON.self, from: response).at("/result/tools") else { return XCTFail("tools") }
        func schema(_ name: String) throws -> JSON {
            try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) }?.at("/inputSchema/properties"))
        }
        let travel = try schema("generateTravel"), clip = try schema("generateClip")
        func choices(_ json: JSON, _ path: String) throws -> [JSON] {
            guard case .array(let list)? = try json.at(path) else { XCTFail(path); return [] }
            return list
        }
        let gaits = try choices(travel, "/recipe/properties/gait/enum")
        for g in ["wave", "ripple", "tripod"] { XCTAssertTrue(gaits.contains(.string(g)), g) }
        XCTAssertTrue(try choices(travel, "/recipe/properties/legs/enum").contains(.string("hexapod")))
        XCTAssertEqual(try travel.at("/recipe/properties/bend/maxItems"), .integer(3))
        XCTAssertNotNil(try travel.at("/recipe/properties/rippleAbove"))
        XCTAssertNotNil(try travel.at("/recipe/properties/tripodAbove"))
        let kinds = try choices(clip, "/recipe/properties/kind/enum")
        for k in ["tripod", "ripple", "wave"] { XCTAssertTrue(kinds.contains(.string(k)), k) }
        XCTAssertTrue(try choices(clip, "/recipe/properties/legs/enum").contains(.string("hexapod")))
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/MeridianAgent/WorkDraft.swift"), encoding: .utf8)
        for name in ["generateTravel", "generateClip"] { XCTAssertTrue(source.contains("\"\(name)\""), name) }
    }
}
