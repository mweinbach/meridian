import Foundation
import Meridian
@testable import MeridianAgent
import XCTest

final class AgentSessionTests: XCTestCase {
    private func inWorkspace(_ body: (URL, AgentSession) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root, AgentSession(workspace: root))
    }

    @discardableResult
    private func send(_ json: String, to session: AgentSession, succeeds: Bool = true,
                      file: StaticString = #filePath, line: UInt = #line) throws -> [String: Any] {
        let reply = try session.execute(Data(json.utf8))
        XCTAssertEqual(reply.ok, succeeds, String(decoding: reply.response, as: UTF8.self), file: file, line: line)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: reply.response) as? [String: Any], file: file, line: line)
        XCTAssertEqual(object["ok"] as? Bool, succeeds, file: file, line: line)
        return object
    }

    func testSmallLoadOmitsRecordsAndDoesNotDiscardThem() throws {
        try inWorkspace { _, session in
            try send(#"{"op":"reset","terrain":false}"#, to: session)
            try send(#"{"op":"put","name":"Post","surface":"wood"}"#, to: session)
            try send(#"{"op":"step","ticks":23}"#, to: session)
            try send(#"{"op":"save","path":"small.scene.json"}"#, to: session)
            try send(#"{"op":"step","ticks":1}"#, to: session)
            try send(#"{"op":"load","path":"small.scene.json","details":0}"#, to: session, succeeds: false)
            try send(#"{"op":"assert","path":"/tick","equals":24}"#, to: session)
            let small = try send(#"{"op":"load","path":"small.scene.json","details":false}"#, to: session)["result"] as? [String:Any]
            XCTAssertEqual(small?["tick"] as? Int, 23)
            XCTAssertNil(small?["entities"])
            try send(#"{"op":"assert","path":"/entities/Post/surface","equals":"wood"}"#, to: session)
            let full = try send(#"{"op":"load","path":"small.scene.json"}"#, to: session)["result"] as? [String:Any]
            XCTAssertEqual(full?["entityCount"] as? Int, 1)
            XCTAssertNotNil(full?["entities"])
        }
    }

    func testSurfaceHitReturnsTriangleGeometryWithoutChangingPick() throws {
        try inWorkspace { _, session in
            try send(#"{"op":"reset","terrain":false}"#, to: session)
            try send(#"{"op":"camera","position":[1400000,0,3],"yaw":0,"pitch":0,"near":0.02,"far":60}"#, to: session)
            try send(#"{"op":"put","name":"Pier","mesh":"cube","surface":"wood","position":[1400000,0,0],"scale":[1.2,2.5,1]}"#, to: session)
            let details = try XCTUnwrap(try send(#"{"op":"surfaceHit","uv":[0.5,0.5],"aspect":1}"#, to: session)["result"] as? [String:Any])
            let picked = try XCTUnwrap(try send(#"{"op":"pick","uv":[0.5,0.5],"aspect":1}"#, to: session)["result"] as? [String:Any])
            XCTAssertEqual(picked["id"] as? String, "Pier")
            XCTAssertEqual(details["id"] as? String, "Pier")
            XCTAssertEqual(details["surface"] as? String, "wood")
            XCTAssertEqual(details["shading"] as? String, "standard")
            XCTAssertEqual(details["part"] as? Int, 0)
            XCTAssertTrue((0..<12).contains(try XCTUnwrap(details["triangle"] as? Int)))
            XCTAssertEqual(try XCTUnwrap(details["distance"] as? Double), 2.5, accuracy: 1e-5)
            XCTAssertEqual(details["point"] as? [Double], [1400000, 0, 0.5])
            XCTAssertEqual(details["faceNormal"] as? [Double], [0, 0, 1])
            XCTAssertEqual((details["meshUV"] as? [Double])?.count, 2)
            XCTAssertNil(picked["point"])
            let missed = try send(#"{"op":"surfaceHit","uv":[0,0],"aspect":2}"#, to: session)
            XCTAssertTrue(missed["result"] is NSNull)
        }
    }

    func testBreakerFormationIsEditableAndSurvivesSceneReload() throws {
        try inWorkspace { _, session in
            try send(#"{"op":"reset","terrain":false}"#,to:session)
            let command = #"{"op":"environment","ocean":{"height":0,"breakers":[{"center":[0,0],"direction":[0,1],"height":0.6,"width":1.8,"firstTick":120,"formation":0.75}]}}"#
            try send(command,to:session)
            try send(command.replacingOccurrences(of:"0.75",with:"0.1"),to:session,succeeds:false)
            try send(#"{"op":"save","path":"wave.scene.json"}"#,to:session)
            try send(#"{"op":"reset","terrain":false}"#,to:session)
            try send(#"{"op":"load","path":"wave.scene.json","details":false}"#,to:session)
            try send(#"{"op":"assert","path":"/environment/ocean/breakers/0/formation","equals":0.75}"#,to:session)
        }
    }

    func testOceanSurveySharesOneClockAndReturnsUnsortedProbesInRequestOrder() throws {
        try inWorkspace { root, session in
            try send(#"{"op":"reset","terrain":false}"#,to:session)
            let command = #"{"op":"oceanSurvey","probes":[{"xz":[0,1.53],"ticks":197},{"xz":[0,0.15],"ticks":140},{"xz":[0,1.53],"ticks":197},{"xz":[1,1]}]}"#
            let dry = try XCTUnwrap(try send(command,to:session)["result"] as? [[String:Any]])
            XCTAssertNil(dry[0]["sample"])
            try send(#"{"op":"environment","ocean":{"height":0,"breakers":[{"center":[0,0],"direction":[0,1],"height":1.32,"width":2.35,"firstTick":91,"duration":0.91,"seed":401}]}}"#,to:session)
            try send(#"{"op":"put","name":"Sill","mesh":"cube","surface":"stone","position":[0,0.49,0.3],"scale":[2.66,0.24,1.98]}"#,to:session)
            try send(#"{"op":"step","ticks":15}"#,to:session)
            try send(#"{"op":"save","path":"before.scene.json"}"#,to:session)
            let rows = try XCTUnwrap(try send(command,to:session)["result"] as? [[String:Any]])
            XCTAssertEqual(rows.compactMap { $0["tick"] as? Int },[212,155,212,15])
            XCTAssertEqual(rows[3]["xz"] as? [Double],[1,1])
            let single = try send(#"{"op":"oceanSample","xz":[0,1.53],"ticks":197,"includeContact":true}"#,to:session)
            let value = try XCTUnwrap(single["result"] as? NSDictionary)
            XCTAssertEqual(rows[0]["sample"] as? NSDictionary,value)
            XCTAssertEqual(rows[2]["sample"] as? NSDictionary,value)
            let returnFlow = try XCTUnwrap((value["runoff"] as? [[String:Any]])?.first)
            XCTAssertEqual((returnFlow["foamVelocity"] as? [Double])?.count,2)
            let ledge = try XCTUnwrap(rows[1]["sample"] as? [String:Any])
            let film = try XCTUnwrap((ledge["runoff"] as? [[String:Any]])?.first?["film"] as? [String:Any])
            XCTAssertEqual(film["entity"] as? String,"Sill")
            for bad in ["[]",#"[{}]"#,#"[{"xz":[0,1,2]}]"#,#"[{"xz":[0,0],"ticks":-1}]"#,
                        #"[{"xz":[0,1]},{"xz":[2,4],"steps":5}]"#,
                        "["+Array(repeating:#"{"xz":[0,0]}"#,count:257).joined(separator:",")+"]"] {
                try send(#"{"op":"oceanSurvey","probes":\#(bad)}"#,to:session,succeeds:false)
            }
            try send(#"{"op":"save","path":"after.scene.json"}"#,to:session)
            XCTAssertEqual(try Data(contentsOf:root.appendingPathComponent("before.scene.json")),
                           try Data(contentsOf:root.appendingPathComponent("after.scene.json")))
        }
    }

    func testPausedSurveyAdvancesOnlyItsPreviewAndCanCrossTheEndOfAShot() throws {
        try inWorkspace { _, session in
            try send(#"{"op":"reset","terrain":false}"#,to:session)
            try send(#"{"op":"environment","ocean":{"height":0.54,"windSpeed":8}}"#,to:session)
            try send(#"{"op":"step","ticks":12}"#,to:session)
            try send(#"{"op":"cutscene","name":"Gauge","timeline":{"duration":90,"cameras":[{"tick":0,"position":[0,1,3]}]}}"#,to:session)
            try send(#"{"op":"director","action":"play","name":"Gauge"}"#,to:session)
            try send(#"{"op":"director","action":"pause"}"#,to:session)
            let probe = #"{"op":"oceanSurvey","probes":[{"xz":[0,1],"ticks":125},{"xz":[0,1]},{"xz":[0,1],"ticks":40}]}"#
            let rows = try XCTUnwrap(try send(probe,to:session)["result"] as? [[String:Any]])
            XCTAssertEqual(rows.compactMap { $0["tick"] as? Int },[137,12,52])
            let ahead = try send(#"{"op":"oceanSample","xz":[0,1],"ticks":40,"includeContact":true}"#,to:session)
            XCTAssertEqual(rows[2]["sample"] as? NSDictionary,ahead["result"] as? NSDictionary)
            try send(#"{"op":"step","ticks":5}"#,to:session)
            try send(#"{"op":"assert","path":"/tick","equals":12}"#,to:session)
            try send(#"{"op":"assert","path":"/cutsceneStatus/paused","equals":true}"#,to:session)
            try send(#"{"op":"director","action":"resume"}"#,to:session)
            try send(#"{"op":"step","ticks":40}"#,to:session)
            let played = try send(#"{"op":"oceanSample","xz":[0,1],"includeContact":true}"#,to:session)
            XCTAssertEqual(rows[2]["sample"] as? NSDictionary,played["result"] as? NSDictionary)
        }
    }

    func testAnalyticSurveyCanSkipUnrelatedSimulation() throws {
        try inWorkspace { _, session in
            try send(#"{"op":"reset","terrain":false}"#,to:session)
            try send(#"{"op":"environment","ocean":{"height":0.58}}"#,to:session)
            let rows = try XCTUnwrap(try send(#"{"op":"oceanSurvey","probes":[{"xz":[-4,5],"ticks":216000}]}"#,to:session)["result"] as? [[String:Any]])
            let direct = try send(#"{"op":"oceanSample","xz":[-4,5],"ticks":216000}"#,to:session)
            XCTAssertEqual(rows[0]["tick"] as? Int,216000)
            XCTAssertEqual(rows[0]["sample"] as? NSDictionary,direct["result"] as? NSDictionary)
            try send(#"{"op":"assert","path":"/tick","equals":0}"#,to:session)
        }
    }

    func testOceanProbeSeparatesWetRockFromASeaLevelContact() throws {
        try inWorkspace { _, session in
            try send(#"{"op":"reset","terrain":false}"#, to: session)
            try send(#"{"op":"environment","ocean":{"height":0,"breakers":[{"center":[0,0],"direction":[0,1],"height":1.32,"width":2.35,"firstTick":91,"duration":0.91,"seed":401}]}}"#, to: session)
            try send(#"{"op":"put","name":"Sill","mesh":"cube","surface":"stone","position":[0,0.49,0.3],"scale":[2.66,0.24,1.98]}"#, to: session)
            let ahead = #"{"op":"oceanSample","xz":[0,0.15],"includeContact":true,"ticks":155}"#
            let query = #"{"op":"oceanSample","xz":[0,0.15],"includeContact":true}"#
            func film(_ json: String) throws -> [String:Any] {
                let result = try XCTUnwrap(try send(json, to: session)["result"] as? [String:Any])
                let flow = try XCTUnwrap(result["runoff"] as? [[String:Any]])
                XCTAssertEqual(flow.first?["breaker"] as? Int, 0)
                XCTAssertNil(result["contact"])
                return try XCTUnwrap(flow.first?["film"] as? [String:Any])
            }
            let forecast = try film(ahead)
            XCTAssertEqual(forecast["entity"] as? String, "Sill")
            XCTAssertEqual(forecast["surface"] as? String, "stone")
            XCTAssertGreaterThan(try XCTUnwrap(forecast["depth"] as? Double), 0.002)
            XCTAssertEqual(forecast["lastWetTick"] as? Int, 155)
            XCTAssertEqual((forecast["velocity"] as? [Double])?.count, 2)
            try send(#"{"op":"assert","path":"/tick","equals":0}"#, to: session)
            try send(#"{"op":"step","ticks":155}"#, to: session)
            let current = try film(query)
            XCTAssertEqual(current["depth"] as? Double, forecast["depth"] as? Double)
            let ordinary = try send(#"{"op":"oceanSample","xz":[0,0.15]}"#, to: session)["result"] as? [String:Any]
            XCTAssertNil(ordinary?["runoff"])
            try send(#"{"op":"put","name":"Sill","surface":"metal"}"#, to: session)
            let revised = try film(query)
            XCTAssertEqual(revised["surface"] as? String, "metal")
            XCTAssertNotEqual(current["depth"] as? Double, revised["depth"] as? Double)
        }
    }

    func testOceanHitFollowsTheCinematicCameraOnAnIsolatedClock() throws {
        try inWorkspace { _,session in
            try send(#"{"op":"reset","terrain":false}"#,to:session)
            try send(#"{"op":"environment","ocean":{"height":0.5,"windSpeed":7}}"#,to:session)
            try send(#"{"op":"put","name":"Post","surface":"wood","scale":[0.3,3,0.3]}"#,to:session)
            try send(#"{"op":"cutscene","name":"Shore","timeline":{"duration":90,"cameras":[{"tick":0,"position":[0,2,0],"pitch":-1.57}]}}"#,to:session)
            let a = try send(#"{"op":"oceanHit","sequence":"Shore","ticks":18,"aspect":1}"#,to:session)
            let hit = try XCTUnwrap(a["result"] as? [String:Any])
            XCTAssertEqual(hit["tick"] as? Int,18)
            let target = try XCTUnwrap(hit["target"] as? [String:Any])
            XCTAssertEqual((target["mesh"] as? [String:Any])?["id"] as? String,"Post")
            let b = try send(#"{"op":"oceanHit","sequence":"Shore","ticks":18,"aspect":1,"uv":[0.03,0.92]}"#,to:session)
            let sea = try XCTUnwrap(b["result"] as? [String:Any])
            XCTAssertEqual((sea["target"] as? [String:Any])?["kind"] as? String,"ocean")
            XCTAssertNotNil((sea["sample"] as? [String:Any])?["elevation"])
            try send(#"{"op":"assert","path":"/tick","equals":0}"#,to:session)
            try send(#"{"op":"assert","path":"/cutsceneStatus","exists":false}"#,to:session)
            try send(#"{"op":"oceanHit","uv":[1.1,0]}"#,to:session,succeeds:false)
        }
    }

    func testOceanProbeReportsActualMaterialAndDoesNotAdvanceTheLiveScene() throws {
        try inWorkspace { _, session in
            try send(#"{"op":"reset","terrain":false}"#, to: session)
            try send(#"{"op":"environment","ocean":{"height":0.6,"windSpeed":9}}"#, to: session)
            try send(#"{"op":"put","name":"Spile","mesh":"cube","surface":"wood","position":[0,0,0],"scale":[1,3,1]}"#, to: session)
            let flat = try send(#"{"op":"oceanSample","xz":[0.5,0]}"#, to: session)["result"] as? [String:Any]
            XCTAssertNil(flat?["contact"])
            let json = #"{"op":"oceanSample","xz":[0.5,0],"includeContact":true,"ticks":32}"#
            let result = try XCTUnwrap(try send(json,to:session)["result"] as? [String:Any])
            let contact = try XCTUnwrap(result["contact"] as? [String:Any])
            XCTAssertEqual(contact["entity"] as? String, "Spile")
            XCTAssertEqual(contact["surface"] as? String, "wood")
            XCTAssertEqual(try XCTUnwrap(contact["distance"] as? Double), 0, accuracy: 0.0001)
            try send(#"{"op":"assert","path":"/tick","equals":0}"#,to:session)
            try send(#"{"op":"put","name":"Spile","surface":"metal"}"#,to:session)
            let changed = try XCTUnwrap(try send(json,to:session)["result"] as? [String:Any])
            let metal = try XCTUnwrap(changed["contact"] as? [String:Any])
            XCTAssertEqual(metal["surface"] as? String, "metal")
            XCTAssertLessThan(try XCTUnwrap(metal["retention"] as? Double), try XCTUnwrap(contact["retention"] as? Double))
            try send(#"{"op":"environment","ocean":{"windSpeed":40.01}}"#,to:session,succeeds:false)
        }
    }

    func testMalformedRequestsAndInvalidPatchesLeavePriorStateIntact() throws {
        try inWorkspace { _, session in
            try send("{", to: session, succeeds: false)
            try send(#"{"op":"reset","terrain":false}"#, to: session)
            try send(#"{"op":"put","name":"hero","position":[3,4,5]}"#, to: session)
            let rejected = try send(#"{"id":"edit","op":"put","name":"hero","position":[1,2,3],"texture":"unknown"}"#, to: session, succeeds: false)
            XCTAssertEqual(rejected["id"] as? String, "edit")
            try send(#"{"op":"camera","position":[1,2,3],"near":3,"far":2}"#, to: session, succeeds: false)
            try send(#"{"op":"step","ticks":true}"#, to: session, succeeds: false)
            try send(#"{"op":"step","move":[0,0,1,0]}"#, to: session, succeeds: false)
            try send(#"{"op":"step","tick":20}"#, to: session, succeeds: false)
            let reply = try send(#"{"op":"inspect","id":8}"#, to: session)
            XCTAssertEqual(reply["id"] as? Int, 8)
            let state = try XCTUnwrap(reply["result"] as? [String: Any])
            XCTAssertEqual(state["tick"] as? Int, 0)
            XCTAssertEqual((state["camera"] as? [String: Any])?["position"] as? [Double], [0, 0, 0])
            let entities = try XCTUnwrap(state["entities"] as? [String: [String: Any]])
            XCTAssertEqual(entities["hero"]?["position"] as? [Double], [3, 4, 5])
        }
    }

    func testInputAndAssertionsWithEscapedEntityID() throws {
        try inWorkspace { _, session in
            try send(#"{"op":"reset","terrain":false,"seed":18446744073709551615}"#, to: session)
            try send(#"{"op":"assert","path":"/seed","equals":18446744073709551615}"#, to: session)
            try send(#"{"op":"put","name":"a/b~c","velocity":[2,0,0]}"#, to: session)
            try send(#"{"op":"put","name":"a/b~c","spin":1}"#, to: session)
            try send(#"{"op":"step","ticks":30,"move":[0,0,4]}"#, to: session)
            try send(#"{"op":"assert","path":"/entities/a~1b~0c/position/0","min":0.999,"max":1.001}"#, to: session)
            try send(#"{"op":"assert","path":"/camera/position/2","min":-2.001,"max":-1.999}"#, to: session)
            let failed = try send(#"{"op":"assert","path":"/tick","max":29}"#, to: session, succeeds: false)
            XCTAssertEqual((failed["error"] as? [String: Any])?["code"] as? String, "assertionFailed")
            try send(#"{"op":"assert","path":"/tick","equals":30,"min":0}"#, to: session, succeeds: false)
            try send(#"{"op":"remove","name":"a/b~c"}"#, to: session)
            try send(#"{"op":"assert","path":"/entities/a~1b~0c","exists":false}"#, to: session)
        }
    }

    func testAssetSceneReplayAndFrameInvalidation() throws {
        try inWorkspace { root, session in
            let texture = root.appendingPathComponent("paint.ppm")
            try Data("P3\n1 1\n255\n255 40 10\n".utf8).write(to: texture)
            try send(#"{"op":"reset","terrain":false}"#, to: session)
            try send(#"{"op":"asset","name":"paint","path":"paint.ppm","kind":"texture"}"#, to: session)
            try send(#"{"op":"put","name":"light","texture":"paint","position":[0,0,-2],"emission":[8,1,1]}"#, to: session)
            try send(#"{"op":"save","path":"level.scene.json"}"#, to: session)
            let capture = try send(#"{"op":"render","width":48,"height":32,"scale":0.5,"ppm":"out.ppm","pfm":"out.pfm","exr":"out.exr"}"#, to: session)
            let metrics = try XCTUnwrap(capture["result"] as? [String: Any])
            let fingerprint = try XCTUnwrap(metrics["fingerprint"] as? String)
            let center = try XCTUnwrap(metrics["center"] as? [Double])
            XCTAssertGreaterThan(try XCTUnwrap(center.first), 1)
            XCTAssertTrue(try Data(contentsOf: root.appendingPathComponent("out.pfm")).starts(with: "PF\n24 16\n".utf8))
            XCTAssertTrue(try Data(contentsOf: root.appendingPathComponent("out.ppm")).starts(with: "P6\n48 32\n".utf8))
            XCTAssertTrue(try Data(contentsOf: root.appendingPathComponent("out.exr")).starts(with: [0x76, 0x2f, 0x31, 0x01]))
            let fresh = try AgentSession(workspace: root)
            try send(#"{"op":"load","path":"level.scene.json"}"#, to: fresh)
            let replay = try send(#"{"op":"render","width":48,"height":32,"scale":0.5}"#, to: fresh)
            XCTAssertEqual((replay["result"] as? [String: Any])?["fingerprint"] as? String, fingerprint)
            try send(#"{"op":"put","name":"light","texture":null}"#, to: fresh)
            try send(#"{"op":"assert","path":"/frame","exists":false}"#, to: fresh)
            try FileManager.default.removeItem(at: texture)
            try send(#"{"op":"load","path":"level.scene.json"}"#, to: fresh, succeeds: false)
            try send(#"{"op":"assert","path":"/entities/light/texture","exists":false}"#, to: fresh)
        }
    }
    func testViewGroundingAndSolidObstruction() throws {
        try inWorkspace { _, session in
            let terrain = try send(#"{"op":"ground","xz":[0,0]}"#, to: session)
            let elevation = try XCTUnwrap((terrain["result"] as? [String: Double])?["height"])
            try send(#"{"op":"view","mode":"firstPerson"}"#, to: session)
            let feet = try send(#"{"op":"inspect","path":"/player/feet"}"#, to: session)
            XCTAssertEqual(try XCTUnwrap(feet["result"] as? [Double])[1], elevation, accuracy: 0.01)
            try send(#"{"op":"reset","terrain":false}"#, to: session)
            let empty = try send(#"{"op":"ground","xz":[0,0]}"#, to: session)
            XCTAssertTrue((empty["result"] as? [String: Any])?["height"] is NSNull)
            try send(#"{"op":"put","name":"floor","position":[0,-0.5,0],"scale":[10,1,10],"solid":true}"#, to: session)
            try send(#"{"op":"put","name":"barrier","position":[0,1,-2],"scale":[5,2,0.5],"solid":true}"#, to: session)
            try send(#"{"op":"view","mode":"firstPerson","feet":[0,0,0]}"#, to: session)
            try send(#"{"op":"step","move":[0,0,4],"ticks":60}"#, to: session)
            try send(#"{"op":"assert","path":"/player/grounded","equals":true}"#, to: session)
            try send(#"{"op":"assert","path":"/player/feet/2","min":-1.75,"max":-0.5}"#, to: session)
            try send(#"{"op":"view","mode":"thirdPerson"}"#, to: session)
            try send(#"{"op":"assert","path":"/player/feet/2","min":-1.75,"max":-0.5}"#, to: session)
            try send(#"{"op":"step","move":[0,1,0]}"#, to: session)
            try send(#"{"op":"assert","path":"/player/feet/1","min":0.001}"#, to: session)
            try send(#"{"op":"camera","position":[5,0,0]}"#, to: session, succeeds: false)
            try send(#"{"op":"view","mode":"fly","feet":[0,0,0]}"#, to: session, succeeds: false)
            try send(#"{"op":"assert","path":"/viewMode","equals":"thirdPerson"}"#, to: session)
            try send(#"{"op":"view","mode":"fly"}"#, to: session)
            try send(#"{"op":"assert","path":"/player","exists":false}"#, to: session)
        }
    }

    func testMissionCheckpointAndVisibilitySurviveReplayAndRestart() throws {
        try inWorkspace { root, session in
            try send(#"{"op":"reset","terrain":false}"#, to: session)
            try send(#"{"op":"put","name":"pier","position":[4,0,0]}"#, to: session)
            try send(#"{"op":"put","name":"key","parent":"pier","position":[1,1,0]}"#, to: session)
            try send(#"{"op":"put","name":"lamp","position":[9,1,0],"hidden":true}"#, to: session)
            try send(#"{"op":"view","mode":"firstPerson","feet":[0,0,0]}"#, to: session)
            try send(#"{"op":"mission","title":"Light","steps":[{"target":"key","title":"Take","hide":true,"reveal":"lamp","checkpoint":true},{"target":"lamp","title":"Visit","automatic":true,"radius":1.25}]}"#, to: session)
            try send(#"{"op":"assert","path":"/missionStatus/position","equals":[5,1,0]}"#, to: session)
            let far = try send(#"{"op":"interact"}"#, to: session, succeeds: false)
            XCTAssertEqual((far["error"] as? [String: String])?["code"], "outOfRange")
            try send(#"{"op":"view","mode":"firstPerson","feet":[5,0,0]}"#, to: session)
            let take = try send(#"{"op":"interact"}"#, to: session)
            XCTAssertEqual((take["result"] as? [String: Any])?["target"] as? String, "lamp")
            try send(#"{"op":"view","mode":"thirdPerson","feet":[0,0,0]}"#, to: session)
            try send(#"{"op":"step","ticks":2}"#, to: session)
            try send(#"{"op":"save","path":"play.scene.json"}"#, to: session)

            let fresh = try AgentSession(workspace: root)
            try send(#"{"op":"load","path":"play.scene.json"}"#, to: fresh)
            try send(#"{"op":"assert","path":"/mission/steps/1/radius","equals":1.25}"#, to: fresh)
            try send(#"{"op":"assert","path":"/missionStatus/elapsedTicks","equals":2}"#, to: fresh)
            try send(#"{"op":"assert","path":"/entities/key/hidden","equals":true}"#, to: fresh)
            try send(#"{"op":"assert","path":"/entities/lamp/hidden","equals":false}"#, to: fresh)
            let spawn = try send(#"{"op":"respawn"}"#, to: fresh)
            XCTAssertEqual((spawn["result"] as? [String: Any])?["completedCount"] as? Int, 1)
            try send(#"{"op":"assert","path":"/player/feet","equals":[5,0,0]}"#, to: fresh)
            try send(#"{"op":"view","mode":"thirdPerson","feet":[9,0,0]}"#, to: fresh)
            try send(#"{"op":"interact"}"#, to: fresh, succeeds: false)
            let result = try send(#"{"op":"step"}"#, to: fresh)["result"] as? [String: Any]
            XCTAssertEqual((result?["missionStatus"] as? [String: Any])?["finished"] as? Bool, true)
            let restart = try send(#"{"op":"restartMission"}"#, to: fresh)
            XCTAssertEqual((restart["result"] as? [String: Any])?["target"] as? String, "key")
            try send(#"{"op":"assert","path":"/entities/lamp/hidden","equals":true}"#, to: fresh)
            try send(#"{"op":"assert","path":"/player/feet","equals":[0,0,0]}"#, to: fresh)
            try send(#"{"op":"mission","steps":[]}"#, to: fresh)
            try send(#"{"op":"assert","path":"/mission","exists":false}"#, to: fresh)
            try send(#"{"op":"assert","path":"/missionStatus","exists":false}"#, to: fresh)
            try send(#"{"op":"remove","name":"pier"}"#, to: fresh)
        }
    }

    func testRejectedMissionEditsPreserveProgressAndReferencedSubtrees() throws {
        try inWorkspace { _, session in
            try send(#"{"op":"reset","terrain":false}"#, to: session)
            try send(#"{"op":"put","name":"root"}"#, to: session)
            try send(#"{"op":"put","name":"flag","parent":"root"}"#, to: session)
            try send(#"{"op":"put","name":"exit","hidden":true}"#, to: session)
            try send(#"{"op":"mission","title":"Course","steps":[{"target":"flag","title":"Go","hide":true,"reveal":"exit"}]}"#, to: session)
            try send(#"{"op":"respawn"}"#, to: session, succeeds: false)
            try send(#"{"op":"view","mode":"thirdPerson","feet":[0,0,0]}"#, to: session)
            try send(#"{"op":"interact"}"#, to: session)
            try send(#"{"op":"render","width":8,"height":8}"#, to: session)
            for (step, field) in [
                (#"{"target":"flag"}"#, "title"),
                (#"{"target":"flag","title":"Go","id":1}"#, "id"),
                (#"{"target":"flag","title":"Go","radius":0.049}"#, "radius"),
                (#"{"target":"flag","title":"Go","automatic":1}"#, "automatic"),
                (#"{"target":"flag","title":"Go","reveal":false}"#, "reveal")
            ] {
                let reply = try send(#"{"op":"mission","title":"Edit","steps":[{"target":"flag","title":"A"},\#(step)]}"#, to: session, succeeds: false)
                let error = try XCTUnwrap((reply["error"] as? [String: String])?["message"])
                XCTAssertTrue(error.contains("steps[1]") && error.contains(field), error)
            }
            try send(#"{"op":"mission","steps":[{"target":"flag","title":"Go"}]}"#, to: session, succeeds: false)
            try send(#"{"op":"mission","title":"Edit","steps":[{"target":"flag","title":"Go","hide":true,"reveal":"flag"}]}"#, to: session, succeeds: false)
            try send(#"{"op":"mission","title":"Edit","steps":[{"target":"flag","title":"Go","reveal":"absent"}]}"#, to: session, succeeds: false)
            for id in ["root", "exit"] {
                let reply = try send(#"{"op":"remove","name":"\#(id)"}"#, to: session, succeeds: false)
                XCTAssertEqual((reply["error"] as? [String: String])?["code"], "inUse")
            }
            try send(#"{"op":"assert","path":"/mission/completedCount","equals":1}"#, to: session)
            try send(#"{"op":"assert","path":"/entities/flag/hidden","equals":true}"#, to: session)
            try send(#"{"op":"assert","path":"/entities/exit/hidden","equals":false}"#, to: session)
            try send(#"{"op":"assert","path":"/frame","exists":true}"#, to: session)
        }
    }

    func testSoundRespectsWorkspaceAndDurationWithoutAdvancing() throws {
        try inWorkspace { root, session in
            try send(#"{"op":"reset","terrain":false}"#, to: session)
            try send(#"{"op":"put","name":"bell","position":[3,1,0]}"#, to: session)
            try send(#"{"op":"view","mode":"firstPerson","feet":[0,0,0]}"#, to: session)
            try send(#"{"op":"mission","title":"Signal","steps":[{"target":"bell","title":"Listen"}]}"#, to: session)
            try send(#"{"op":"step","ticks":3}"#, to: session)
            try send(#"{"op":"render","width":8,"height":8}"#, to: session)
            try send(#"{"op":"sound","path":"preview.wav","seconds":0.05}"#, to: session)
            let url = root.appendingPathComponent("preview.wav")
            let wave = try Data(contentsOf: url)
            XCTAssertTrue(wave.starts(with: "RIFF".utf8))
            XCTAssertEqual(wave.dropFirst(8).prefix(4), Data("WAVE".utf8))
            XCTAssertEqual(wave.count, 44 + 2400 * 2 * 2)
            XCTAssertTrue(wave.dropFirst(44).contains { $0 != 0 }, "Expected the current objective's signal")
            for value in ["true", "0.0499999999", "30.00000001"] {
                try send(#"{"op":"sound","path":"preview.wav","seconds":\#(value)}"#, to: session, succeeds: false)
            }
            try send(#"{"op":"sound","path":"../outside.wav"}"#, to: session, succeeds: false)
            try send(#"{"op":"sound","path":"preview.mp3"}"#, to: session, succeeds: false)
            XCTAssertEqual(try Data(contentsOf: url), wave)
            try send(#"{"op":"assert","path":"/tick","equals":3}"#, to: session)
            try send(#"{"op":"assert","path":"/missionStatus/elapsedTicks","equals":3}"#, to: session)
            try send(#"{"op":"assert","path":"/frame","exists":true}"#, to: session)
        }
    }

    func testBodyPatchesAndTriggerContacts() throws {
        try inWorkspace { _, session in
            try send(#"{"op":"reset","terrain":false}"#, to: session)
            try send(#"{"op":"put","name":"gate","body":"trigger","scale":[3,3,3]}"#, to: session)
            try send(#"{"op":"put","name":"parcel","body":"dynamic","mass":2,"gravity":0,"friction":0.3,"restitution":0.5}"#, to: session)
            try send(#"{"op":"step"}"#, to: session)
            try send(#"{"op":"assert","path":"/contacts/0/trigger","equals":true}"#, to: session)
            try send(#"{"op":"put","name":"parcel","mass":-10}"#, to: session, succeeds: false)
            try send(#"{"op":"put","name":"parcel","parent":"gate"}"#, to: session, succeeds: false)
            try send(#"{"op":"put","name":"parcel","body":"kinematic","parent":"gate"}"#, to: session)
            try send(#"{"op":"assert","path":"/entities/parcel/body/mass","equals":2}"#, to: session)
            try send(#"{"op":"put","name":"parcel","body":null,"mass":4}"#, to: session, succeeds: false)
            try send(#"{"op":"put","name":"parcel","body":null}"#, to: session)
            try send(#"{"op":"assert","path":"/entities/parcel/body","exists":false}"#, to: session)
        }
    }

    func testPickingTracksHierarchyVisibilityAndDetach() throws {
        try inWorkspace { _, session in
            try send(#"{"op":"reset","terrain":false}"#, to: session)
            try send(#"{"op":"put","name":"pivot","position":[2,0,-4]}"#, to: session)
            try send(#"{"op":"put","name":"target","parent":"pivot","position":[-2,0,0],"pitch":0.1,"roll":0.4}"#, to: session)
            let hit = try send(#"{"op":"pick","uv":[0.5,0.5],"aspect":1}"#, to: session)
            XCTAssertEqual((hit["result"] as? [String: Any])?["id"] as? String, "target")
            try send(#"{"op":"pick","uv":[1.1,0.5]}"#, to: session, succeeds: false)
            try send(#"{"op":"reparent","name":"pivot","parent":"target"}"#, to: session, succeeds: false)
            try send(#"{"op":"put","name":"pivot","hidden":true}"#, to: session)
            XCTAssertTrue(try send(#"{"op":"pick"}"#, to: session)["result"] is NSNull)
            try send(#"{"op":"put","name":"pivot","hidden":false}"#, to: session)
            try send(#"{"op":"clone","source":"target","name":"copy","offset":[1,0,0]}"#, to: session)
            try send(#"{"op":"reparent","name":"target","parent":null}"#, to: session)
            try send(#"{"op":"remove","name":"pivot"}"#, to: session)
            try send(#"{"op":"assert","path":"/entities/copy","exists":false}"#, to: session)
            let target = try send(#"{"op":"world","name":"target"}"#, to: session)
            XCTAssertEqual((target["result"] as? [String: Any])?["position"] as? [Double], [0, 0, -4])
        }
    }

    func testShapeExportLightingAndPackedMaterialReplay() throws {
        try inWorkspace { root, session in
            try Data("P3\n1 1\n255\n255 100 50\n".utf8).write(to: root.appendingPathComponent("orm.ppm"))
            try send(#"{"op":"reset","terrain":false}"#, to: session)
            try send(#"{"op":"shape","name":"plate","kind":"extrude","height":0.75,"profile":[[-1,-1],[1,-1],[0,1]]}"#, to: session)
            try send(#"{"op":"shape","name":"plate","kind":"lathe","profile":[[1,2,3]]}"#, to: session, succeeds: false)
            try send(#"{"op":"exportOBJ","name":"plate","path":"../plate.obj"}"#, to: session, succeeds: false)
            try send(#"{"op":"exportOBJ","name":"plate","path":"plate.obj"}"#, to: session)
            try send(#"{"op":"asset","name":"imported","kind":"mesh","path":"plate.obj"}"#, to: session)
            try send(#"{"op":"asset","name":"packed","kind":"orm","path":"orm.ppm"}"#, to: session)
            try send(#"{"op":"put","name":"sample","mesh":"imported","orm":"packed","position":[0,0,-3]}"#, to: session)
            let hit = try send(#"{"op":"pick"}"#, to: session)
            XCTAssertEqual((hit["result"] as? [String: Any])?["id"] as? String, "sample")
            try send(#"{"op":"environment","sunDirection":[0,1,0],"sunColor":[1,1,1],"fogDensity":0.02,"lights":[{"position":[0,1,-1],"color":[1,0,0],"radius":8,"intensity":25}]}"#, to: session)
            try send(#"{"op":"render","width":16,"height":16}"#, to: session)
            try send(#"{"op":"environment","fogDensity":1,"lights":[{"position":[1,1,1],"power":3}]}"#, to: session, succeeds: false)
            try send(#"{"op":"environment","lights":[{"position":[1,1,1]},{"position":[2,2,2],"radius":-1}]}"#, to: session, succeeds: false)
            try send(#"{"op":"assert","path":"/frame","exists":true}"#, to: session)
            try send(#"{"op":"save","path":"plate.scene.json"}"#, to: session)
            let fresh = try AgentSession(workspace: root)
            try send(#"{"op":"load","path":"plate.scene.json"}"#, to: fresh)
            try send(#"{"op":"assert","path":"/shapes/plate/kind","equals":"extrude"}"#, to: fresh)
            try send(#"{"op":"assert","path":"/environment/fogDensity","min":0.019,"max":0.021}"#, to: fresh)
            try send(#"{"op":"assert","path":"/environment/lights/0/intensity","equals":25}"#, to: fresh)
            try send(#"{"op":"assert","path":"/entities/sample/orm","equals":"packed"}"#, to: fresh)
            try send(#"{"op":"put","name":"sample","orm":null,"mesh":"plate"}"#, to: fresh)
            try send(#"{"op":"assert","path":"/entities/sample/orm","exists":false}"#, to: fresh)
        }
    }

    func testAnimatedModelExportsSampledPose() throws {
        try inWorkspace { root, session in
            let model = #"""
            {"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0}],
             "buffers":[{"uri":"model.bin","byteLength":68}],
             "bufferViews":[{"buffer":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":8},{"buffer":0,"byteOffset":44,"byteLength":24}],
             "accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[-1,-1,0],"max":[1,1,0]},
                          {"bufferView":1,"componentType":5126,"count":2,"type":"SCALAR","min":[0],"max":[1]},
                          {"bufferView":2,"componentType":5126,"count":2,"type":"VEC3"}],
             "meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],
             "animations":[{"name":"slide","samplers":[{"input":1,"output":2}],"channels":[{"sampler":0,"target":{"node":0,"path":"translation"}}]}]}
            """#
            let values: [Float] = [-1,-1,0, 1,-1,0, 0,1,0, 0,1, 0,0,0, 4,0,0]
            try values.map { $0.bitPattern.littleEndian }.withUnsafeBytes { bytes in
                try Data(bytes).write(to: root.appendingPathComponent("model.bin"))
            }
            try Data(model.utf8).write(to: root.appendingPathComponent("model.gltf"))
            try send(#"{"op":"reset","terrain":false}"#, to: session)
            try send(#"{"op":"asset","name":"sign","kind":"model","path":"model.gltf"}"#, to: session)
            try send(#"{"op":"assert","path":"/models/sign/animations/0","equals":"slide"}"#, to: session)
            try send(#"{"op":"put","name":"animated","mesh":"sign","animation":"slide","position":[0,0,-4]}"#, to: session)
            try send(#"{"op":"shape","name":"Moving","kind":"mesh","source":"sign","sourcePart":0,"edits":[{"kind":"transform","offset":[0,0,1]}]}"#, to: session)
            let animated = try XCTUnwrap(session.game.model("Moving"))
            XCTAssertEqual(animated.animations, ["slide"])
            XCTAssertEqual(animated.parts(animation: "slide", time: 0.5)[0].mesh.vertices[0].position, V3(1,-1,1))
            try send(#"{"op":"put","name":"copy","mesh":"Moving","animation":"slide","position":[8,0,-4]}"#, to: session)
            try send(#"{"op":"editMeshes","objects":["copy","animated"],"edits":[{"kind":"transform","offset":[0,1,0]}]}"#, to: session)
            let key = try XCTUnwrap(session.game.entities["animated"]?.mesh)
            XCTAssertNotEqual(key, "sign")
            XCTAssertEqual(session.game.model(key)?.animations, ["slide"])
            try send(#"{"op":"unwrapMesh","source":"sign","name":"MovingUV"}"#, to: session)
            XCTAssertEqual(session.game.model("MovingUV")?.animations, ["slide"])
            XCTAssertTrue(try XCTUnwrap(session.game.model("MovingUV")).parts[0].mesh.vertices.contains { $0.uv != .zero })
            try send(#"{"op":"repairMesh","name":"Baked","source":"sign"}"#, to: session, succeeds: false)
            XCTAssertNil(session.game.model("Baked"))
            try send(#"{"op":"shape","name":"Stripped","kind":"mesh","source":"sign","preserveModel":false}"#, to: session, succeeds: false)
            XCTAssertNil(session.game.mesh("Stripped"))
            try send(#"{"op":"step","ticks":30}"#, to: session)
            try send(#"{"op":"exportOBJ","name":"sign","animation":"absent","path":"pose.obj"}"#, to: session, succeeds: false)
            try send(#"{"op":"exportOBJ","name":"sign","animation":"slide","path":"pose.obj"}"#, to: session)
            try send(#"{"op":"put","name":"animated","hidden":true,"animation":null}"#, to: session)
            try send(#"{"op":"asset","name":"pose","kind":"mesh","path":"pose.obj"}"#, to: session)
            try send(#"{"op":"put","name":"sample","mesh":"pose","position":[-2,0,-4]}"#, to: session)
            let pick = try send(#"{"op":"pick"}"#, to: session)
            XCTAssertEqual((pick["result"] as? [String: Any])?["id"] as? String, "sample")
        }
    }

    func testBeyond8KOutputWithReducedRenderScale() throws {
        try inWorkspace { _, session in
            try send(#"{"op":"reset","terrain":false}"#, to: session)
            try send(#"{"op":"render","width":16384,"height":9217,"scale":0.1}"#, to: session, succeeds: false)
            try send(#"{"op":"render","width":9216,"height":4096,"scale":0.1}"#, to: session)
            try send(#"{"op":"assert","path":"/frame/width","equals":9216}"#, to: session)
            try send(#"{"op":"assert","path":"/frame/renderWidth","equals":922}"#, to: session)
        }
    }

    func testWorkspaceAndProcessPolicy() throws {
        try inWorkspace { root, session in
            try send(#"{"op":"save","path":"../outside.scene.json"}"#, to: session, succeeds: false)
            try send(#"{"op":"save","path":"Package.swift"}"#, to: session, succeeds: false)
            try send(#"{"op":"render","width":8,"height":8,"pfm":"/absolute.pfm"}"#, to: session, succeeds: false)
            let blocked = try send(#"{"op":"test"}"#, to: session, succeeds: false)
            XCTAssertEqual((blocked["error"] as? [String: Any])?["code"] as? String, "disabled")
            let trusted = try AgentSession(workspace: root, allowSwiftPM: true)
            let rejected = try send(#"{"op":"build","product":"--package-path"}"#, to: trusted, succeeds: false)
            XCTAssertEqual((rejected["error"] as? [String: Any])?["code"] as? String, "invalidRequest")
            try send(#"{"op":"test","arguments":["--help"]}"#, to: trusted, succeeds: false)
        }
    }
}
