import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class CompositeGraphAgentTests: XCTestCase {
    private func run(_ session: AgentSession, _ command: String, success: Bool = true,
                     file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let result = try session.execute(Data(command.utf8))
        XCTAssertEqual(result.ok, success, String(decoding: result.response, as: UTF8.self), file: file, line: line)
        return try JSONDecoder().decode(JSON.self, from: result.response)
    }

    func testManagedEXRInputIsDecodedOnceAndExportedLinear() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        var layers = ImageLayers(width: 2, height: 1)
        layers.set(rgb: nil, [V3(repeating: 0.5), V3(repeating: 1.5)])
        layers.set("Z", [3, 11])
        try layers.writeEXR(to: root.appendingPathComponent("plate.exr"))
        _ = try run(session, #"{"op":"setGrade","grade":{"workingSpace":"acescg","transform":"agx","exposure":1}}"#)
        let report = try run(session, #"{"op":"gradeReport"}"#)
        XCTAssertEqual(try report.at("/result/grade/workingSpace"), .string("acescg"))
        _ = try run(session, #"{"op":"compositeFrame","input":"plate.exr","inputColor":"sRGB","exr":"linear.exr","exposure":3}"#)
        let data = try Data(contentsOf: root.appendingPathComponent("linear.exr"))
        let result = try ImageLayers(exr: data)
        let red = try XCTUnwrap(result.channels["R"])
        XCTAssertEqual(red[0], 0.4280823, accuracy: 0.001) // sRGB decode + 1 stack stop, no view or display gain.
        XCTAssertGreaterThan(red[1], 4)
        XCTAssertEqual(result.channels["Z"], [3, 11])
        XCTAssertEqual(result.attributes["meridian:sceneSpace"], "linearRec709")
        XCTAssertEqual(result.attributes["meridian:workingSpace"], "acescg")
        XCTAssertEqual(result.attributes["meridian:sourceEncoding"], "sRGB")
        XCTAssertNotNil(data.range(of: Data("chromaticities\0chromaticities\0".utf8)))
        _ = try run(session, #"{"op":"compositeFrame","inputColor":"sRGB","exr":"no.exr"}"#, success: false)
        _ = try run(session, #"{"op":"compositeFrame","input":"plate.exr","inputColor":"auto","exr":"bad.exr"}"#, success: false)
    }

    func testGraphReportPreviewAndEXRExportPreserveInputs() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        var layers = ImageLayers(width: 8, height: 4)
        let count = 32
        layers.set(rgb: nil, Array(repeating: V3(0.125, 0.25, 0.5), count: count))
        layers.set(rgb: "albedo", Array(repeating: V3(1, 0.5, 0.25), count: count))
        layers.set("Z", (0..<count).map { $0 % 2 == 0 ? Float(1) : Float(5) })
        try layers.writeEXR(to: root.appendingPathComponent("in.exr"))
        let set = try run(session, #"""
        {"op":"setGrade","grade":{"graph":{"nodes":[
          {"id":"out","kind":"blend","input":"stack","foreground":"paint","factor":"mask","opacity":0.5},
          {"id":"stack","kind":"stack"},{"id":"paint","kind":"pass","pass":"albedo"},
          {"id":"mask","kind":"mask","mask":{"depth":{"near":1,"far":3}}}
        ],"output":"out"}}}
        """#)
        XCTAssertEqual(try set.at("/result/graph/output"), .string("out"))
        let report = try run(session, #"{"op":"gradeReport"}"#)
        XCTAssertEqual(try report.at("/result/grade/graph/output"), .string("out"))
        XCTAssertEqual(try report.at("/result/requiredPasses"), .array([.string("depth"), .string("albedo")]))
        let edited = session.game.environment.grade
        _ = try run(session, #"{"op":"setGrade","grade":{"graph":{"nodes":[{"id":"bad","kind":"blur","input":"bad"}],"output":"bad"}}}"#, success: false)
        XCTAssertEqual(session.game.environment.grade, edited)
        _ = try run(session, #"{"op":"compositeFrame","input":"in.exr","png":"preview.png","beforePng":"before.png","exr":"out.exr","transform":"filmic"}"#)
        let output = try ImageLayers(exr: Data(contentsOf: root.appendingPathComponent("out.exr")))
        let red = try XCTUnwrap(output.channels["R"])
        XCTAssertEqual(red[0], 0.125, accuracy: 0.001)
        XCTAssertEqual(red[1], 0.5625, accuracy: 0.001)
        XCTAssertEqual(output.channels["albedo.R"], layers.channels["albedo.R"])
        XCTAssertEqual(output.channels["Z"], layers.channels["Z"])
        XCTAssertNotEqual(try Data(contentsOf: root.appendingPathComponent("preview.png")),
                          try Data(contentsOf: root.appendingPathComponent("before.png")))

        // A real job should auto-trace albedo, render identical RGB, and
        // omit the implicitly requested auxiliary channels from its EXR.
        _ = try run(session, #"{"op":"createProject","path":"Graph"}"#)
        let project = root.appendingPathComponent("Graph")
        _ = try run(session, #"{"op":"camera","position":[0,0,4],"yaw":0,"pitch":0}"#)
        _ = try run(session, #"{"op":"put","name":"hero","mesh":"sphere","position":[0,0,0],"color":[0.25,0.5,0.75]}"#)
        _ = try run(session, #"{"op":"setGrade","grade":{"graph":{"nodes":[{"id":"paint","kind":"pass","pass":"albedo"}],"output":"paint"}}}"#)
        _ = try run(session, #"{"op":"compositeFrame","width":32,"height":18,"exr":"reference.exr"}"#)
        _ = try run(session, #"{"op":"renderJob","job":{"items":[{"renderer":"software","width":32,"height":18,"ticks":2,"output":"Renders/frame.####.exr"}]}}"#)
        let job = try ImageLayers(exr: Data(contentsOf: project.appendingPathComponent("Renders/frame.0001.exr")))
        let preview = try ImageLayers(exr: Data(contentsOf: project.appendingPathComponent("reference.exr")))
        XCTAssertNil(job.channels["albedo.R"])
        for channel in ["R", "G", "B"] {
            let live = try XCTUnwrap(preview.channels[channel]), saved = try XCTUnwrap(job.channels[channel])
            XCTAssertGreaterThan(live.max() ?? 0, 0)
            for i in saved.indices { XCTAssertEqual(saved[i], live[i], accuracy: 0.001) }
        }
    }
    func testEditSelectorsRejectMixedOrInvalidTargetsAtomically() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        _ = try run(session, #"{"op":"cutscene","name":"s","timeline":{"duration":80,"cameras":[{"tick":0,"position":[0,1,3]}],"shots":[{"name":"a","start":0,"end":40},{"name":"b","start":40,"end":80}]}}"#)
        _ = try run(session, #"{"op":"edit","name":"cut","edit":{"grade":{"exposure":-1},"clips":[{"sequence":"s","shot":"a"},{"sequence":"s","shot":"b"}]}}"#)
        _ = try run(session, #"{"op":"setGrade","grade":{"exposure":1}}"#)
        _ = try run(session, #"{"op":"setGrade","sequence":"s","shot":"b","grade":{"exposure":2}}"#)
        _ = try run(session, #"{"op":"setGrade","edit":"cut","clip":1,"grade":{"graph":{"nodes":[{"id":"stack","kind":"stack"}],"output":"stack"}}}"#)
        let selected = try run(session, #"{"op":"gradeReport","edit":"cut","clip":1}"#)
        XCTAssertEqual(try selected.at("/result/effectiveSource"), .string("clip"))
        let saved = try XCTUnwrap(session.game.edits["cut"])
        XCTAssertEqual(saved.clips[1].grade?.graph, CompositeGraph())
        XCTAssertNil(saved.clips[0].grade)
        XCTAssertEqual(saved.grade?.exposure, -1)
        XCTAssertEqual(session.game.environment.grade?.exposure, 1)
        XCTAssertEqual(session.game.cutscenes["s"]?.shot(named: "b")?.grade?.exposure, 2)
        for bad in [#"{"op":"clearGrade","clip":1}"#, #"{"op":"clearGrade","edit":"cut","clip":-1}"#,
                    #"{"op":"clearGrade","edit":"cut","clip":2}"#,
                    #"{"op":"clearGrade","sequence":"s","shot":"b","edit":"cut"}"#] {
            _ = try run(session, bad, success: false)
        }
        XCTAssertEqual(session.game.edits["cut"], saved)
        XCTAssertEqual(session.game.environment.grade?.exposure, 1)
        _ = try run(session, #"{"op":"setGrade","edit":"cut","grade":{"exposure":3}}"#)
        XCTAssertEqual(session.game.edits["cut"]?.grade?.exposure, 3)
        XCTAssertEqual(session.game.edits["cut"]?.clips, saved.clips)
        _ = try run(session, #"{"op":"clearGrade","edit":"cut","clip":1}"#)
        let inherited = try run(session, #"{"op":"gradeReport","edit":"cut","clip":1}"#)
        XCTAssertEqual(try inherited.at("/result/effectiveSource"), .string("shot"))
    }
}
