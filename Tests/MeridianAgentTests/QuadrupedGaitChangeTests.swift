import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// The hound changes gait up and back down without a paw sliding, and mood
/// changes how it moves on four legs.
final class QuadrupedGaitChangeTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private lazy var session = try! AgentSession(workspace: workspace)

    override func setUpWithError() throws { try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: workspace) }

    @discardableResult private func send(_ command: String, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(command.utf8))
        XCTAssertTrue(reply.ok, String(decoding: reply.response.prefix(900), as: UTF8.self), file: file, line: line)
        return try XCTUnwrap(JSONDecoder().decode(JSON.self, from: reply.response).at("/result"), file: file, line: line)
    }

    private func hound() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        for line in GenerateTravelCommandTests.hound.split(separator: "\n") { try send(String(line)) }
        try send(#"{"op":"put","name":"Floor","solid":true,"position":[0,-0.5,0],"scale":[80,1,80],"hidden":true}"#)
        try send(#"{"op":"put","name":"Dog","mesh":"hound","position":[0,0,0]}"#)
        try send(#"{"op":"cutscene","name":"Go","timeline":{"duration":60,"cameras":[{"tick":0,"position":[4,1.2,0],"target":"Dog","fovY":0.7}]}}"#)
    }

    private func travel(_ recipe: String) throws -> JSON {
        try send(#"{"op":"generateTravel","entity":"Dog","sequence":"Go","recipe":\#(recipe)}"#)
    }

    private func number(_ json: JSON, _ path: String) throws -> Double { try XCTUnwrap(json.at(path)?.number, path) }

    /// Each change, walk to trot, trot to canter and canter to gallop, taken
    /// up and back down on its own: the paws hold still while planted.
    func testEachGaitChangeKeepsPawsPlanted() throws {
        try hound()
        for (slow, fast, low, high) in [(1.2, 2.2, "walk", "trot"), (2.2, 3.4, "trot", "canter"), (3.4, 5.2, "canter", "gallop")] {
            let made = try travel(#"{"points":[[0,0,0],[0,0,24]],"startFromRest":false,"stopAtEnd":false,"speeds":[[0,\#(slow)],[4,\#(slow)],[9,\#(fast)],[14,\#(fast)],[19,\#(slow)]]}"#)
            guard case .array(let changes)? = try made.at("/gaits"), case .array(let slides)? = try made.at("/footSlide") else {
                return XCTFail("\(low) to \(high)")
            }
            let names = changes.compactMap { try? $0.at("/gait") }
            XCTAssertEqual(Array(names.prefix(3)), [low, high, low].map(JSON.string), "\(low) to \(high) and back")
            for (i, s) in slides.enumerated() { XCTAssertLessThan(s.number ?? 1, 0.003, "\(low)–\(high) leg \(i) slides") }
            XCTAssertLessThan(try number(made, "/penetration"), 0.001, "\(low)–\(high) sinks")
            XCTAssertLessThan(try number(made, "/float"), 0.003, "\(low)–\(high) floats")
            XCTAssertEqual(try number(made, "/kneeBackwards"), 0, "\(low)–\(high)")
        }
    }

    /// Mood on four legs: tired is slower with a longer cycle and a lower
    /// head, happy quicker; every mood keeps the paws planted.
    func testMoodChangesFourLeggedGaits() throws {
        try hound()
        var period: [String: Double] = [:], speed: [String: Double] = [:]
        for mood in ["neutral", "tired", "sad", "proud", "happy"] {
            let made = try send(#"{"op":"generateClip","model":"hound","name":"trot.\#(mood)","recipe":{"kind":"trot","mood":"\#(mood)"}}"#)
            XCTAssertLessThan(try number(made, "/footSlide"), 0.003, mood)
            XCTAssertLessThan(try number(made, "/loopSeam"), 1e-6, mood)
            period[mood] = try number(made, "/duration")
            speed[mood] = try number(made, "/rootSpeed")
        }
        XCTAssertGreaterThan(period["tired"]!, period["neutral"]!, "A tired trot cycles slower")
        XCTAssertLessThan(speed["tired"]!, speed["neutral"]!, "and covers less ground")
        XCTAssertGreaterThan(speed["happy"]!, speed["neutral"]!, "A happy trot covers more ground")
        let tired = try travel(#"{"points":[[0,0,0],[0,0,6]],"gait":"trot","mood":"tired"}"#)
        let fresh = try travel(#"{"points":[[0,0,0],[0,0,6]],"gait":"trot"}"#)
        XCTAssertGreaterThan(try number(tired, "/duration"), try number(fresh, "/duration"), "A tired hound takes longer")
        guard case .array(let slides)? = try tired.at("/footSlide") else { return XCTFail("footSlide") }
        for s in slides { XCTAssertLessThan(s.number ?? 1, 0.003, "tired") }
    }
}
