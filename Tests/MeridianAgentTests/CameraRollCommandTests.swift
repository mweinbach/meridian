import XCTest
import Meridian
@testable import MeridianAgent

/// The camera's roll is a track like its field of view: keyed, generated
/// (a dutch angle, a banking move, a hand-held wobble), saved and played.
final class CameraRollCommandTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private lazy var session = try! AgentSession(workspace: workspace)

    override func setUpWithError() throws { try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: workspace) }

    @discardableResult private func send(_ command: String, error: String? = nil, file: StaticString = #filePath,
                                         line: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(command.utf8))
        XCTAssertEqual(reply.ok, error == nil, String(decoding: reply.response.prefix(900), as: UTF8.self), file: file, line: line)
        return try XCTUnwrap(JSONDecoder().decode(JSON.self, from: reply.response).at(reply.ok ? "/result" : "/error"), file: file, line: line)
    }

    private func roll(at tick: Int) throws -> Double {
        let reply = try send(#"{"op":"sampleTrack","sequence":"shot","target":"camera","path":"roll","tick":\#(tick)}"#)
        return try XCTUnwrap(reply.at("/values/0/0")?.number)
    }

    private func played(at tick: Int) throws -> Float {
        let fork = try session.game.fork()
        try fork.playCutscene("shot")
        fork.pauseCutscene(false)
        fork.step(ticks: tick)
        return fork.viewCamera.roll ?? 0
    }

    func testRollIsKeyedGeneratedSavedAndPlayed() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"cutscene","name":"shot","timeline":{"duration":120,"cameras":[{"tick":0,"position":[0,1.5,6]}]}}"#)
        XCTAssertEqual(try played(at: 30), 0, "No roll track, no roll")
        try send(#"{"op":"generateTrack","sequence":"shot","target":"camera","path":"roll","recipe":{"kind":"tween","from":0,"to":0.3,"duration":60}}"#)
        XCTAssertEqual(try roll(at: 60), 0.3, accuracy: 1e-3)
        XCTAssertEqual(Double(try played(at: 60)), try roll(at: 60), accuracy: 1e-6)
        // Hand-held roll is small by default and adds to the dutch angle.
        try send(#"{"op":"generateTrack","sequence":"shot","target":"camera","path":"roll","recipe":{"kind":"handheld","seed":2}}"#)
        let wobble = try (60...119).map { try roll(at: $0) - 0.3 }
        XCTAssertGreaterThan(wobble.map(abs).max()!, 0.001)
        XCTAssertLessThan(wobble.map(abs).max()!, 0.03)
        try send(#"{"op":"save","path":"roll.scene.json"}"#)
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"load","path":"roll.scene.json"}"#)
        XCTAssertEqual(try roll(at: 90), wobble[30] + 0.3, accuracy: 1e-9)

        // A camera on a path banks into its turns on the roll track.
        try send(#"{"op":"cutscene","name":"shot","timeline":{"duration":120,"cameras":[{"tick":0,"position":[0,1.5,6]}]}}"#)
        try send(#"{"op":"generateTrack","sequence":"shot","target":"camera","path":"roll","recipe":{"kind":"path","points":[[0,2,0],[4,2,4],[8,2,0]],"bank":0.3,"duration":120}}"#)
        XCTAssertGreaterThan(abs(try roll(at: 60)), 0.05, "Banks through the turn")
    }
}
