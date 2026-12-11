import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class OceanAcousticsCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
        try call(#"{"op":"reset","terrain":false}"#)
        try call(#"{"op":"physics","usesRecordedAudio":false}"#)
        try call(#"{"op":"environment","ocean":{"height":0.86,"direction":[1,0],"windSpeed":6}}"#)
        try call(#"{"op":"camera","position":[0,1,2],"yaw":0,"pitch":-0.4}"#)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func call(_ line: String, ok: Bool = true) throws -> JSON {
        let output = try session.execute(Data(line.utf8))
        XCTAssertEqual(output.ok,ok,String(decoding:output.response.prefix(360),as:UTF8.self))
        return try JSONDecoder().decode(JSON.self,from:output.response).at("/result") ?? .null
    }

    func testGroupedPhysicalMonitoringAndSilentNegativeControls() throws {
        try call(#"{"op":"put","name":"left","scale":[0.25,2,0.25],"position":[-0.5,0,0],"physicalMaterial":"wood","vibration":{"order":4,"modes":16}}"#)
        try call(#"{"op":"put","name":"right","scale":[0.25,2,0.25],"position":[0.5,0,0],"physicalMaterial":"metal","wallThickness":0.006}"#)
        try call(#"{"op":"put","name":"dry","position":[0,4,0],"physicalMaterial":"stone"}"#)
        let res = try call(#"{"op":"acoustics","name":"left","ticks":15}"#)
        XCTAssertEqual(try res.at("/usesRecordedAudio"),.bool(false))
        XCTAssertEqual(try res.at("/oceanReceivers/0/response/input/collider"),.string("left"))
        XCTAssertGreaterThan(try XCTUnwrap(res.at("/oceanReceivers/0/water/power")?.number),0)
        let modes = try call(#"{"op":"vibrationReport","name":"left"}"#)
        XCTAssertNotNil(try modes.at("/frequenciesHz/15"))
        func capture(_ args:String,silent:Bool=false) throws -> Data {
            let r = try call(#"{"op":"sound","path":"listen.wav","seconds":0.4,"simulate":true,\#(args)}"#)
            XCTAssertEqual(try r.at("/levels/silent"),.bool(silent))
            return try Data(contentsOf:root.appendingPathComponent("listen.wav"))
        }
        let both = try capture(#""oceanContacts":["left","right"]"#)
        XCTAssertEqual(both,try capture(#""oceanContacts":["right","left"]"#))
        XCTAssertNotEqual(both,try capture(#""oceanContacts":["right","left"],"receiverOnly":true"#))
        XCTAssertNotEqual(both,try capture(#""oceanContacts":["right","left"],"waterOnly":true"#))
        XCTAssertNotEqual(both,try capture(#""oceanContacts":["left"]"#))
        _ = try capture(#""oceanContacts":["dry"]"#,silent:true)
        for args in [#""oceanContacts":[]"#,#""oceanContacts":["ghost"]"#,
                     #""oceanContacts":["left"],"solo":"left""#,#""oceanContacts":[3]"#] {
            try call(#"{"op":"sound","path":"bad.wav",\#(args)}"#,ok:false)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath:root.appendingPathComponent("bad.wav").path))
        XCTAssertEqual(session.game.tick,0)
    }

    func testVolumeProbesAndOutOfBoundsImpulsesDoNotAdvanceTheLiveProject() throws {
        try call(#"{"op":"environment","ocean":{"height":0,"volume":{"center":[0,0],"cells":[16,12,16],"cellSize":0.2,"waterLayers":6,"boundaryCells":0}}}"#)
        let tap = try call(#"{"op":"oceanVolumeSample","point":[0,-0.01,0],"ticks":5}"#)
        XCTAssertEqual(try XCTUnwrap(tap.at("/pressure")?.number), 98.0665, accuracy: 0.01)
        try call(#"{"op":"fluidImpulse","point":[0,-0.4,0],"impulse":[8,14,-5],"radius":0.4}"#)
        let before = try call(#"{"op":"oceanVolumeReport"}"#)
        try call(#"{"op":"fluidImpulse","point":[32,-0.4,0],"impulse":[1,0,0],"radius":0.4}"#, ok: false)
        let preview = try call(#"{"op":"oceanVolumeReport","ticks":9}"#)
        XCTAssertEqual(try call(#"{"op":"oceanVolumeReport"}"#), before)
        XCTAssertEqual(session.game.tick, 0)
        try call(#"{"op":"step","ticks":9}"#)
        XCTAssertEqual(try call(#"{"op":"oceanVolumeReport"}"#), preview)
    }

    func testAuthoredInertiaAndRodDampingAreAtomic() throws {
        try call(#"{"op":"put","name":"a","body":"dynamic","mass":10,"displacement":0.5,"radiusOfGyration":[2,2,1],"waveDamping":0.8}"#)
        try call(#"{"op":"put","name":"b","body":"dynamic","position":[0,2,0]}"#)
        try call(#"{"op":"constraint","name":"hinge","link":{"a":"b","b":"a","mode":"rod","length":2,"swingDamping":0.45}}"#)
        let res = try call(#"{"op":"bodyReport","name":"a"}"#)
        XCTAssertEqual(try res.at("/principalInertia/0")?.number,40)
        XCTAssertEqual(try res.at("/principalInertia/2")?.number,10)
        let before = try session.game.save()
        for fields in [#""radiusOfGyration":[2,1,1]"#,#""waveDamping":-1"#,
                       #""waveDamping":4.1"#,#""vibration":{"modes":25}"#] {
            try call(#"{"op":"put","name":"a",\#(fields)}"#,ok:false)
        }
        try call(#"{"op":"constraint","name":"hinge","link":{"a":"b","b":"a","length":2,"mode":"spring","swingDamping":1}}"#,ok:false)
        XCTAssertEqual(before,try session.game.save())
        try call(#"{"op":"put","name":"a","waveDamping":null,"radiusOfGyration":null}"#)
        XCTAssertNil(session.game.entities["a"]?.body?.waveDamping)
        XCTAssertNil(session.game.entities["a"]?.body?.radiusOfGyration)
    }
}
