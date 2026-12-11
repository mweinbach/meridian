import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class FluidAcousticsCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func call(_ line: String) throws -> JSON {
        let output = try session.execute(Data(line.utf8))
        XCTAssertTrue(output.ok, String(decoding: output.response.prefix(300), as: UTF8.self))
        return try XCTUnwrap(JSONDecoder().decode(JSON.self, from: output.response).at("/result"))
    }

    private func fallingLitre() throws {
        try call(#"{"op":"reset","terrain":false,"seed":941}"#)
        try call(#"{"op":"physics","usesRecordedAudio":false,"gravity":9.80665}"#)
        try call(#"{"op":"camera","position":[0,0.72,1.4],"yaw":0,"pitch":-0.45}"#)
        try call(#"{"op":"put","name":"Drop","liquid":{"size":[1,1,1],"spacing":0.1,"fillMin":[0.45,0.65,0.45],"fillMax":[0.55,0.75,0.55],"viscosity":0}}"#)
        try call(#"{"op":"put","name":"Plate","position":[0,-0.3,0],"scale":[0.75,0.1,0.75],"solid":true,"physicalMaterial":"metal"}"#)
        try call(#"{"op":"put","name":"Idle","position":[4,0,0]}"#)
    }

    func testLiquidReceiverSharesTheLoadAndFollowsPropertiesAcrossMaterialNames() throws {
        try fallingLitre()
        func probe(_ name: String) throws -> JSON {
            let report = try call(#"{"op":"acoustics","name":"\#(name)","ticks":17}"#)
            XCTAssertEqual(try report.at("/impacts"), .array([]))
            return try XCTUnwrap(report.at("/liquidReceivers"))
        }
        func vibration() throws -> Data {
            let sound = try call(#"{"op":"sound","simulate":true,"receiverOnly":true,"solo":"Plate","seconds":0.55,"path":"plate.wav"}"#)
            XCTAssertEqual(try sound.at("/levels/silent"), .bool(false))
            return try Data(contentsOf: root.appendingPathComponent("plate.wav"))
        }
        let original = try probe("Drop"), waveform = try vibration()
        XCTAssertEqual(try original.at("/0/input/collider"), .string("Plate"))
        XCTAssertEqual(try probe("Plate"), original)
        XCTAssertEqual(try probe("Idle"), .array([]))
        let energy = try XCTUnwrap(original.at("/0/input/energy")?.number)
        let splash = try XCTUnwrap(original.at("/0/splashWork")?.number)
        let structure = try XCTUnwrap(original.at("/0/structuralWork")?.number)
        XCTAssertGreaterThan(min(splash, structure), 0)
        XCTAssertLessThanOrEqual(splash + structure, energy)

        try call(#"{"op":"physicalMaterial","name":"Copy","base":"metal"}"#)
        try call(#"{"op":"put","name":"Plate","physicalMaterial":"Copy"}"#)
        XCTAssertEqual(try probe("Plate"), original)
        XCTAssertEqual(try vibration(), waveform)
        try call(#"{"op":"physicalMaterial","name":"Copy","youngModulus":50000000000}"#)
        let softer = try probe("Plate")
        XCTAssertEqual(try softer.at("/0/input/energy")?.number, energy)
        let frequency = try XCTUnwrap(original.at("/0/modes/0/frequencyHz")?.number)
        XCTAssertEqual(try XCTUnwrap(softer.at("/0/modes/0/frequencyHz")?.number), frequency / 2, accuracy: 1e-5)
        XCTAssertNotEqual(try vibration(), waveform)
    }

    func testMCPSeparatesSplashAndReceiverAndRejectsConflictingMonitors() throws {
        try fallingLitre()
        let state = try session.game.save(), server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        func sound(_ args: String) throws -> JSON {
            let request = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"sound","arguments":\#(args)}}"#
            return try JSONDecoder().decode(JSON.self, from: XCTUnwrap(server.execute(Data(request.utf8))))
        }
        let conflict = try sound(#"{"path":"both.wav","waterOnly":true,"receiverOnly":true}"#)
        XCTAssertEqual(try conflict.at("/result/isError"), .bool(true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("both.wav").path))
        let response = try sound(#"{"path":"solid.wav","solo":"Drop","simulate":true,"seconds":0.55,"receiverOnly":true}"#)
        guard case .string(let bytes) = try response.at("/result/content/1/data") else { return XCTFail("Missing receiver audio") }
        let solid = try XCTUnwrap(Data(base64Encoded: bytes))
        let plate = try call(#"{"op":"sound","path":"plate.wav","solo":"Plate","simulate":true,"seconds":0.55,"receiverOnly":true}"#)
        XCTAssertEqual(try plate.at("/levels/silent"), .bool(false))
        XCTAssertEqual(solid, try Data(contentsOf: root.appendingPathComponent("plate.wav")))
        let water = try call(#"{"op":"sound","path":"water.wav","solo":"Plate","simulate":true,"seconds":0.55,"waterOnly":true}"#)
        XCTAssertEqual(try water.at("/levels/silent"), .bool(false))
        let splash = try Data(contentsOf: root.appendingPathComponent("water.wav"))
        XCTAssertNotEqual(solid, splash)
        try call(#"{"op":"sound","path":"mix.wav","solo":"Plate","simulate":true,"seconds":0.55}"#)
        let mix = try Data(contentsOf: root.appendingPathComponent("mix.wav"))
        XCTAssertNotEqual(mix, solid)
        XCTAssertNotEqual(mix, splash)
        let idle = try call(#"{"op":"sound","path":"idle.wav","solo":"Idle","simulate":true,"seconds":0.55,"receiverOnly":true}"#)
        XCTAssertEqual(try idle.at("/levels/silent"), .bool(true))
        XCTAssertEqual(try session.game.save(), state)
    }

    func testBreakerLookaheadSharesPhysicalSourceAndHonorsFilter() throws {
        _ = try call(#"{"op":"reset","terrain":false}"#)
        _ = try call(#"{"op":"physics","usesRecordedAudio":false}"#)
        _ = try call(#"{"op":"environment","ocean":{"height":0,"breakers":[{"center":[0,0],"direction":[0,1],"width":3.1,"height":1.45,"firstTick":60,"duration":1.06,"seed":91}]}}"#)
        _ = try call(#"{"op":"put","name":"Shelf","position":[0,0.13,0.36],"scale":[2.8,0.68,1.88],"surface":"stone"}"#)
        _ = try call(#"{"op":"camera","position":[0,1.5,4]}"#)
        let state = try session.game.save()
        let report = try call(#"{"op":"acoustics","ticks":130}"#)
        XCTAssertEqual(try report.at("/tick"), .integer(130))
        XCTAssertEqual(try report.at("/usesRecordedAudio"), .bool(false))
        XCTAssertGreaterThan(try XCTUnwrap(report.at("/breakers/0/power")?.number), 0)
        XCTAssertGreaterThan(try XCTUnwrap(report.at("/breakers/0/pressure")?.number), 101325)
        let filtered = try call(#"{"op":"acoustics","ticks":130,"name":"Shelf"}"#)
        XCTAssertNil(try filtered.at("/breakers"))
        XCTAssertEqual(try session.game.save(), state)
    }
}
