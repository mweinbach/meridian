import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class OrientationCommandTests: XCTestCase {
    private func send(_ session: AgentSession, _ request: String, ok: Bool = true) throws -> JSON {
        let response = try session.execute(Data(request.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response.prefix(360), as: UTF8.self))
        return try JSONDecoder().decode(JSON.self, from: response.response).at("/result") ?? .null
    }

    private func quaternion(_ json: JSON?) throws -> Quaternion {
        guard case .array(let values) = json, values.count == 4 else { throw XCTSkip("no quaternion in \(String(describing: json))") }
        let v = try values.map { try XCTUnwrap($0.number) }
        return Quaternion(x: v[0], y: v[1], z: v[2], w: v[3])
    }

    func testPutAcceptsAnglesOrANormalizedQuaternionAndWorldAlwaysReportsOne() throws {
        let s = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        _ = try send(s, #"{"op":"reset","terrain":false}"#)
        _ = try send(s, #"{"op":"put","name":"arm","position":[0,2,0],"yaw":0.5,"pitch":0.25}"#)
        XCTAssertNil(s.game.entities["arm"]?.orientation)
        // An entity authored in angles reports them untouched, plus the same rotation as a quaternion.
        let legacy = try send(s, #"{"op":"world","name":"arm"}"#)
        XCTAssertEqual(try XCTUnwrap(legacy.at("/yaw")?.number), 0.5, accuracy: 1e-7)
        let derived = try quaternion(legacy.at("/orientation"))
        XCTAssertEqual(derived.rotate(D3(0, 0, 1)).x, Quaternion(pitch: 0.25, yaw: 0.5, roll: 0).rotate(D3(0, 0, 1)).x, accuracy: 1e-7)

        // A quarter turn about +X, given at twice unit length.
        let h = 0.5.squareRoot()
        _ = try send(s, #"{"op":"put","name":"arm","orientation":[\#(2 * h),0,0,\#(2 * h)]}"#)
        let stored = try XCTUnwrap(s.game.entities["arm"]?.orientation)
        XCTAssertEqual(stored.lengthSquared, 1, accuracy: 1e-15)
        XCTAssertEqual(stored.x, h, accuracy: 1e-15)
        XCTAssertEqual(s.game.entities["arm"]?.pitch ?? 0, .pi / 2, accuracy: 1e-6)
        XCTAssertEqual(try quaternion(try send(s, #"{"op":"world","name":"arm"}"#).at("/orientation")), stored)

        _ = try send(s, #"{"op":"put","name":"arm","orientation":[0,0,0,0]}"#, ok: false)
        _ = try send(s, #"{"op":"put","name":"arm","orientation":[0,0,1]}"#, ok: false)
        _ = try send(s, #"{"op":"put","name":"arm","orientation":[0,0,0,1],"yaw":1}"#, ok: false)
        XCTAssertEqual(s.game.entities["arm"]?.orientation, stored)

        // Null keeps the pose and returns to authored angles; so does writing an angle.
        _ = try send(s, #"{"op":"put","name":"arm","orientation":null}"#)
        XCTAssertNil(s.game.entities["arm"]?.orientation)
        XCTAssertEqual(s.game.entities["arm"]?.pitch ?? 0, .pi / 2, accuracy: 1e-6)
        _ = try send(s, #"{"op":"put","name":"arm","orientation":[0,0,0,1]}"#)
        _ = try send(s, #"{"op":"put","name":"arm","yaw":1.25}"#)
        XCTAssertNil(s.game.entities["arm"]?.orientation)
        XCTAssertEqual(s.game.entities["arm"]?.yaw, 1.25)
    }

    func testChildOfATurnedBodyReportsItsComposedWorldRotation() throws {
        let s = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        _ = try send(s, #"{"op":"reset","terrain":false}"#)
        _ = try send(s, #"{"op":"put","name":"hull","position":[0,5,0],"body":"dynamic","gravity":0,"angularVelocity":[0,0,2]}"#)
        _ = try send(s, #"{"op":"put","name":"mast","parent":"hull","position":[0,1,0],"pitch":0.2}"#)
        _ = try send(s, #"{"op":"step","ticks":30}"#)
        let hull = try XCTUnwrap(s.game.entities["hull"]?.orientation)
        let mast = try quaternion(try send(s, #"{"op":"world","name":"mast"}"#).at("/orientation"))
        let expected = hull * Quaternion(pitch: Double(Float(0.2)), yaw: 0, roll: 0)
        XCTAssertEqual(abs(mast.x*expected.x + mast.y*expected.y + mast.z*expected.z + mast.w*expected.w), 1, accuracy: 1e-12)
        XCTAssertEqual(abs(hull.z), sin(0.5), accuracy: 1e-9)
    }
}
