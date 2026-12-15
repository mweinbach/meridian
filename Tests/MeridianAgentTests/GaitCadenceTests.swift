import Foundation
import XCTest
import Meridian
@testable import Meridian
@testable import MeridianAgent

/// Measures what the hound and beetle gaits actually do: stride frequency,
/// stride length, duty factor, and how high a beetle's knees ride.
final class GaitCadenceTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        session = try AgentSession(workspace: workspace)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: workspace) }

    @discardableResult private func send(_ command: String, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(command.utf8))
        let text = String(decoding: reply.response.prefix(700), as: UTF8.self)
        XCTAssertTrue(reply.ok, text, file: file, line: line)
        return try JSONDecoder().decode(JSON.self, from: reply.response)
    }

    private func houndScene() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        for line in GenerateTravelCommandTests.hound.split(separator: "\n") { try send(String(line)) }
        try send(#"{"op":"put","name":"Floor","solid":true,"position":[0,-0.5,0],"scale":[60,1,60],"hidden":true}"#)
        try send(#"{"op":"put","name":"Dog","mesh":"hound","position":[0,0,0]}"#)
        try send(#"{"op":"cutscene","name":"Go","timeline":{"duration":60,"cameras":[{"tick":0,"position":[4,1.2,0],"target":"Dog","fovY":0.7}]}}"#)
    }

    private func beetleScene() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        for line in HexapodTravelCommandTests.beetle.split(separator: "\n") { try send(String(line)) }
        try send(#"{"op":"put","name":"Floor","solid":true,"position":[0,-0.5,0],"scale":[60,1,60],"hidden":true}"#)
        try send(#"{"op":"put","name":"Bug","mesh":"beetle","position":[0,0,0]}"#)
        try send(#"{"op":"cutscene","name":"Go","timeline":{"duration":60,"cameras":[{"tick":0,"position":[2,1,0],"target":"Bug","fovY":0.7}]}}"#)
    }

    private struct Cadence {
        let frequency: Double
        let duty: Double
        let stride: Double
        let samples: Int
    }

    /// Steady-cruise cadence from the planned footfalls: one leg's full cycle
    /// from landing to next landing, and how long of it it spends planted.
    private func measure(_ report: GeneratedTravel, speed: Double, acceleration: Double, deceleration: Double) -> Cadence {
        var cycles: [Double] = [], duties: [Double] = []
        let start = Double(Int((speed / acceleration * 60).rounded(.up)) + 30)
        let end = report.duration - Double(Int((speed / deceleration * 60).rounded(.up)) + 60)
        for leg in report.legs.indices {
            let list = report.footsteps.filter { $0.leg == leg }.sorted { $0.land < $1.land }
            for (a, b) in zip(list, list.dropFirst()) {
                guard a.land > start, b.lift < end else { continue }
                let cycle = b.land - a.land
                let stance = b.lift - a.land
                guard cycle > 1, stance > 0 else { continue }
                cycles.append(cycle)
                duties.append(stance / cycle)
            }
        }
        precondition(!cycles.isEmpty, "no steady footfalls")
        let cycle = cycles.reduce(0, +) / Double(cycles.count)
        let frequency = 60 / cycle
        return Cadence(frequency: frequency, duty: duties.reduce(0, +) / Double(duties.count),
                       stride: speed / frequency, samples: cycles.count)
    }

    /// A straight take at the gait's own speed; cadence is sampled between
    /// acceleration and braking, and knees over the whole take.
    private func travel(entity: String, gait: TravelRecipe.GaitName, natural: Double) throws -> GeneratedTravel {
        var recipe = TravelRecipe()
        recipe.gait = gait
        recipe.speed = natural
        recipe.points = [[0, 0, 0], [0, 0, natural * 8]]
        return try session.game.generateTravel(TravelRequest(entity: entity, sequence: "Go", recipe: recipe))
    }

    private func table(_ gait: TravelRecipe.GaitName, body: TravelBody, legs: TravelRecipe.Legs) throws -> TravelGaitState {
        var recipe = TravelRecipe()
        recipe.gait = gait
        let gaits = try TravelGaits(recipe, body: body)
        return try XCTUnwrap(gaits.presets.first)
    }

    /// Hound: leg length and hip height, and each gait at its natural speed.
    func testHoundGaitCadence() throws {
        try houndScene()
        let scene = try XCTUnwrap(session.game.assets.models["hound"]?.scene)
        let rig = try ClipRig(scene)
        let body = try TravelBody(rig, joints: nil, forward: nil, legs: .quadruped)
        print(String(format: "HOUND legLength=%.4f hipHeight=%.4f", body.legLength, body.hipsHeight))
        for gait in [TravelRecipe.GaitName.walk, .trot, .canter, .gallop] {
            let g = try table(gait, body: body, legs: .quadruped)
            let report = try travel(entity: "Dog", gait: gait, natural: g.natural)
            let c = measure(report, speed: g.natural, acceleration: 2.5, deceleration: 3)
            print(String(format: "HOUND %@ natural=%.4f rate=%.4f duty=%.3f measured f=%.4f Hz stride=%.4f m duty=%.3f samples=%d slide=%.6f pen=%.6f float=%.6f kneeBack=%d",
                         gait.rawValue, g.natural, g.rate, g.duty, c.frequency, c.stride, c.duty, c.samples,
                         report.footSlide.max() ?? 0, report.penetration, report.float, report.kneeBackwards))
            let range: ClosedRange<Double>
            switch gait {
            case .walk: range = 1.4...1.7
            case .trot: range = 2.0...2.5
            case .canter: range = 2.2...3.2
            default: range = 2.6...3.2
            }
            XCTAssertTrue(range.contains(c.frequency), "\(gait.rawValue) at \(c.frequency) Hz is outside \(range)")
            if gait == .trot { XCTAssertTrue((1.2...1.5).contains(c.stride / body.hipsHeight), "Trot stride is \(c.stride / body.hipsHeight) hip heights") }
            XCTAssertLessThan(report.footSlide.max() ?? 1, 0.001, "\(gait.rawValue) slides")
            XCTAssertLessThan(report.penetration, 0.001, "\(gait.rawValue) sinks")
            XCTAssertEqual(report.kneeBackwards, 0, "\(gait.rawValue) bends a knee backward")
        }
    }

    /// The ripple up the ramp and onto the ledge keeps its knees within the
    /// same 0.25 leg length ceiling above the hip.
    func testBeetleRampKneesStayNearBody() throws {
        try beetleScene()
        try send(#"{"op":"put","name":"Bug","mesh":"beetle","position":[0,0,-1]}"#)
        try send(#"{"op":"put","name":"Ramp","mesh":"cube","solid":true,"position":[0,0,1.417],"scale":[1.2,0.1,0.84],"pitch":0.12}"#)
        try send(#"{"op":"put","name":"Ledge","mesh":"cube","solid":true,"position":[0,0.05,2.67],"scale":[1.2,0.1,1.67]}"#)
        var rec = TravelRecipe()
        rec.gait = .ripple
        rec.points = [[0, 0, -1], [0, 0.1, 3.1]]
        let rep = try session.game.generateTravel(TravelRequest(entity: "Bug", sequence: "Go", recipe: rec))
        let scene = try XCTUnwrap(session.game.assets.models["beetle"]?.scene)
        let rig = try ClipRig(scene)
        let body = try TravelBody(rig, joints: nil, forward: nil, legs: .hexapod)
        var maxAbove = 0.0
        var minBody = 0.0
        let abdomen = try XCTUnwrap(rig.byName["abdomen"])
        let topOffset = D3(0, 0.21, -0.17) - rig.rest[abdomen].t
        for k in 0...Int(rep.duration) {
            let clock = try session.game.evaluationClock(sequence: "Go", tick: k)
            let (_, played, local) = try session.game.evaluatedPose("Bug", clock: clock)
            let frames = PoseFrames(played.rig!, local: local)
            let af = frames.frames[abdomen]
            let top = D3(af.t) + TrackRotation(af.decomposed.rotation).rotate(topOffset)
            for leg in body.legs {
                let knee = D3(frames.frames[leg.shin].t), hip = D3(frames.frames[leg.thigh].t)
                maxAbove = max(maxAbove, knee.y - hip.y)
                minBody = min(minBody, knee.y - top.y)
            }
        }
        print(String(format: "RAMP kneeAboveHip max=%.4f (%.3f L) minBody=%.4f slide=%.6f pen=%.6f float=%.6f kneeBack=%d fewest=%d",
                     maxAbove, maxAbove / body.legLength, minBody, rep.footSlide.max() ?? 0, rep.penetration, rep.float,
                     rep.kneeBackwards, rep.fewestPlanted ?? 0))
        XCTAssertLessThanOrEqual(maxAbove, 0.25 * body.legLength, "Ramp knee rides high")
        XCTAssertEqual(rep.kneeBackwards, 0, "Ramp bends a knee backward")
        XCTAssertLessThan(rep.footSlide.max() ?? 1, 0.001, "Ramp slides")
        XCTAssertLessThan(rep.penetration, 0.001, "Ramp sinks")
        XCTAssertGreaterThanOrEqual(rep.fewestPlanted ?? 0, 3, "Ramp keeps a tripod down")
    }

    /// Beetle: leg length, each gait at its natural speed, and the highest
    /// each knee rides above the body's top surface and above its hip.
    func testBeetleGaitCadenceAndKnees() throws {
        try beetleScene()
        let scene = try XCTUnwrap(session.game.assets.models["beetle"]?.scene)
        let rig = try ClipRig(scene)
        let body = try TravelBody(rig, joints: nil, forward: nil, legs: .hexapod)
        print(String(format: "BEETLE legLength=%.4f hipHeight=%.4f", body.legLength, body.hipsHeight))
        let abdomen = try XCTUnwrap(rig.byName["abdomen"])
        let restFrames = rig.rest
        // Top of the abdomen ellipsoid: centre (0, 0.15, -0.17) plus its 0.06 m y radius.
        let restTop = D3(0, 0.21, -0.17), restAbdomen = restFrames[abdomen].t
        let topOffset = restTop - restAbdomen
        for gait in [TravelRecipe.GaitName.wave, .ripple, .tripod] {
            let g = try table(gait, body: body, legs: .hexapod)
            let report = try travel(entity: "Bug", gait: gait, natural: g.natural)
            let c = measure(report, speed: g.natural, acceleration: 1.6, deceleration: 2)
            var aboveBody = Array(repeating: -Double.infinity, count: body.legs.count)
            var aboveHip = Array(repeating: -Double.infinity, count: body.legs.count)
            for k in 0...Int(report.duration) {
                let clock = try session.game.evaluationClock(sequence: "Go", tick: k)
                let (_, played, local) = try session.game.evaluatedPose("Bug", clock: clock)
                let frames = PoseFrames(played.rig!, local: local)
                let abdomenFrame = frames.frames[abdomen]
                let turned = TrackRotation(abdomenFrame.decomposed.rotation).rotate(topOffset)
                let top = D3(abdomenFrame.t) + turned
                for (i, leg) in body.legs.enumerated() {
                    let knee = D3(frames.frames[leg.shin].t), hip = D3(frames.frames[leg.thigh].t)
                    aboveBody[i] = max(aboveBody[i], knee.y - top.y)
                    aboveHip[i] = max(aboveHip[i], knee.y - hip.y)
                }
            }
            func list(_ values: [Double]) -> String { values.map { String(format: "%.4f", $0) }.joined(separator: ",") }
            func fractions(_ values: [Double]) -> String { values.map { String(format: "%.3f", $0 / body.legLength) }.joined(separator: ",") }
            print(String(format: "BEETLE %@ natural=%.4f rate=%.4f duty=%.3f measured f=%.4f Hz stride=%.4f m duty=%.3f samples=%d slide=%.6f pen=%.6f kneeBack=%d fewest=%d",
                         gait.rawValue, g.natural, g.rate, g.duty, c.frequency, c.stride, c.duty, c.samples,
                         report.footSlide.max() ?? 0, report.penetration, report.kneeBackwards, report.fewestPlanted ?? 0))
            print("BEETLE \(gait.rawValue) kneeAboveBodyTop m=[\(list(aboveBody))] frac=[\(fractions(aboveBody))] max=\(String(format: "%.4f", aboveBody.max()!)) frac=\(String(format: "%.3f", aboveBody.max()! / body.legLength))")
            print("BEETLE \(gait.rawValue) kneeAboveHip m=[\(list(aboveHip))] frac=[\(fractions(aboveHip))] max=\(String(format: "%.4f", aboveHip.max()!)) frac=\(String(format: "%.3f", aboveHip.max()! / body.legLength))")
            XCTAssertEqual(report.kneeBackwards, 0, "\(gait.rawValue) bends a knee backward")
            XCTAssertLessThan((report.footSlide.max() ?? 1), 0.001, "\(gait.rawValue) slides")
            XCTAssertLessThan(report.penetration, 0.001, "\(gait.rawValue) sinks")
            XCTAssertGreaterThanOrEqual(report.fewestPlanted ?? 0, 3, "\(gait.rawValue) keeps a tripod down")
            for (i, value) in aboveHip.enumerated() {
                XCTAssertLessThanOrEqual(value, 0.25 * body.legLength, "\(gait.rawValue) leg \(i) knee rides high")
            }
        }
    }
}
