import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class CompositorAgentTests: XCTestCase {
    private func makeWorkspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    private func call(_ session: AgentSession, _ json: String) throws -> (ok: Bool, body: JSON) {
        let response = try session.execute(Data(json.utf8))
        return (response.ok, try JSONDecoder().decode(JSON.self, from: response.response))
    }

    func testSetReportClearGradeAndSceneImmutabilityOnError() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        _ = try call(session, #"{"op":"reset","terrain":false}"#)

        let initial = try call(session, #"{"op":"gradeReport"}"#)
        XCTAssertTrue(initial.ok)
        XCTAssertEqual(try initial.body.at("/result/effectiveSource"), .string("none"))
        XCTAssertEqual(try initial.body.at("/result/effectiveTransform"), .string("filmic"))

        let set = try call(session, #"{"op":"setGrade","grade":{"transform":"agx","exposure":0.5,"layers":[{"name":"Lift","kind":"exposure","stops":0.25},{"name":"Mist","kind":"mist","depth":40}]}}"#)
        XCTAssertTrue(set.ok, "\(set.body)")
        XCTAssertEqual(try set.body.at("/result/layerCount"), .integer(2))
        XCTAssertEqual(try set.body.at("/result/requiredPasses"), .array([.string("depth")]))
        let savedGrade = session.game.environment.grade

        // Invalid range leaves scene completely untouched.
        let bad = try call(session, #"{"op":"setGrade","grade":{"layers":[{"kind":"exposure","stops":99}]}}"#)
        XCTAssertFalse(bad.ok)
        XCTAssertTrue(String(describing: bad.body).contains("stops"))
        XCTAssertEqual(session.game.environment.grade, savedGrade)

        // Missing LUT leaves scene untouched.
        let missingLUT = try call(session, #"{"op":"setGrade","grade":{"layers":[{"kind":"lut3d","path":"nope.cube"}]}}"#)
        XCTAssertFalse(missingLUT.ok)
        XCTAssertEqual(session.game.environment.grade, savedGrade)

        // Shot override precedence.
        _ = try call(session, #"{"op":"cutscene","name":"intro","timeline":{"duration":60,"cameras":[{"tick":0,"position":[0,0,5]}]}}"#)
        _ = try call(session, #"{"op":"shot","sequence":"intro","name":"close","shot":{"name":"close","start":0,"end":60}}"#)
        let shotSet = try call(session, #"{"op":"setGrade","sequence":"intro","shot":"close","grade":{"transform":"agxPunchy","layers":[]}}"#)
        XCTAssertTrue(shotSet.ok, "\(shotSet.body)")
        let shotRep = try call(session, #"{"op":"gradeReport","sequence":"intro","shot":"close"}"#)
        XCTAssertEqual(try shotRep.body.at("/result/effectiveSource"), .string("shot"))
        XCTAssertEqual(try shotRep.body.at("/result/effectiveTransform"), .string("agxPunchy"))

        let clearedShot = try call(session, #"{"op":"clearGrade","sequence":"intro","shot":"close"}"#)
        XCTAssertTrue(clearedShot.ok)
        let afterClearShot = try call(session, #"{"op":"gradeReport","sequence":"intro","shot":"close"}"#)
        XCTAssertEqual(try afterClearShot.body.at("/result/effectiveSource"), .string("scene"))

        let clearedScene = try call(session, #"{"op":"clearGrade"}"#)
        XCTAssertTrue(clearedScene.ok)
        XCTAssertNil(session.game.environment.grade)
    }

    func testInspectLUTAndCompositeFrameEXRPreservesPasses() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let lutText = """
        TITLE "SwapRB"
        LUT_3D_SIZE 2
        0 0 0
        0 0 1
        0 1 0
        0 1 1
        1 0 0
        1 0 1
        1 1 0
        1 1 1
        """
        try Data(lutText.utf8).write(to: root.appendingPathComponent("swap.cube"))
        try Data("LUT_3D_SIZE 2\n0 0 0\n".utf8).write(to: root.appendingPathComponent("broken.cube"))

        let session = try AgentSession(workspace: root)
        let info = try call(session, #"{"op":"inspectLUT","path":"swap.cube"}"#)
        XCTAssertTrue(info.ok, "\(info.body)")
        XCTAssertEqual(try info.body.at("/result/title"), .string("SwapRB"))
        XCTAssertEqual(try info.body.at("/result/size"), .integer(2))
        XCTAssertEqual(try info.body.at("/result/entryCount"), .integer(8))
        let sha = try XCTUnwrap(info.body.at("/result/sha256"))
        if case .string(let s) = sha { XCTAssertEqual(s.count, 64) } else { XCTFail("expected sha256 string") }

        let broken = try call(session, #"{"op":"inspectLUT","path":"broken.cube"}"#)
        XCTAssertFalse(broken.ok)
        XCTAssertTrue(String(describing: broken.body).contains("truncated"))

        // Write a multi-layer EXR with beauty + depth + normal and verify auxiliary layers stay untouched.
        var layers = ImageLayers(width: 8, height: 4)
        let count = 32
        layers.set("R", [Float](repeating: 0.8, count: count))
        layers.set("G", [Float](repeating: 0.2, count: count))
        layers.set("B", [Float](repeating: 0.1, count: count))
        let depthVals = (0..<count).map { Float($0) + 1.0 }
        let normVals = [Float](repeating: 0.5, count: count)
        layers.set("Z", depthVals)
        layers.set("N.X", normVals)
        layers.set("N.Y", normVals)
        layers.set("N.Z", normVals)
        try layers.writeEXR(to: root.appendingPathComponent("in.exr"), compression: .none)

        let comp = try call(session, #"{"op":"compositeFrame","input":"in.exr","transform":"agx","png":"out.png","beforePng":"before.png","exr":"out.exr","grade":{"layers":[{"kind":"lut3d","path":"swap.cube","intensity":1}]}}"#)
        XCTAssertTrue(comp.ok, "\(comp.body)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("out.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("before.png").path))
        XCTAssertNotEqual(try Data(contentsOf: root.appendingPathComponent("out.png")),
                          try Data(contentsOf: root.appendingPathComponent("before.png")))

        let outLayers = try ImageLayers(exr: Data(contentsOf: root.appendingPathComponent("out.exr")))
        XCTAssertEqual(outLayers.channels["R"]?[0] ?? -1, 0.1, accuracy: 1e-4)
        XCTAssertEqual(outLayers.channels["B"]?[0] ?? -1, 0.8, accuracy: 1e-4)
        XCTAssertEqual(outLayers.channels["Z"], depthVals)
        XCTAssertEqual(outLayers.channels["N.X"], normVals)

        // Path traversal rejected.
        let escape = try call(session, #"{"op":"inspectLUT","path":"../escape.cube"}"#)
        XCTAssertFalse(escape.ok)
    }

    func testRenderOpAppliesSceneGradeOnlyWhenActiveAndMCPSchemaRegisters() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        _ = try call(session, #"{"op":"reset","terrain":false}"#)
        _ = try call(session, #"{"op":"camera","position":[0,0,4],"yaw":0,"pitch":0}"#)
        _ = try call(session, #"{"op":"put","name":"ball","mesh":"sphere","position":[0,0,0],"color":[0.8,0.8,0.8]}"#)

        XCTAssertTrue(try call(session, #"{"op":"render","width":64,"height":36,"png":"raw.png"}"#).ok)
        XCTAssertTrue(try call(session, #"{"op":"setGrade","grade":{"enabled":false,"layers":[{"kind":"exposure","stops":3}]}}"#).ok)
        XCTAssertTrue(try call(session, #"{"op":"render","width":64,"height":36,"png":"disabled.png"}"#).ok)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("raw.png")),
                       try Data(contentsOf: root.appendingPathComponent("disabled.png")))

        XCTAssertTrue(try call(session, #"{"op":"setGrade","grade":{"transform":"agx","layers":[{"kind":"exposure","stops":2}]}}"#).ok)
        XCTAssertTrue(try call(session, #"{"op":"render","width":64,"height":36,"png":"graded.png"}"#).ok)
        XCTAssertNotEqual(try Data(contentsOf: root.appendingPathComponent("raw.png")),
                          try Data(contentsOf: root.appendingPathComponent("graded.png")))

        // MCP registration & ToolIndex discovery.
        for op in ["setGrade", "clearGrade", "gradeReport", "compositeFrame", "inspectLUT"] {
            XCTAssertNotNil(session.catalog.operations[op], op)
        }
        let index = ToolIndex(operations: session.catalog.operations)
        XCTAssertTrue(index.search("agx color grading").contains("setGrade"))
        XCTAssertTrue(ToolIndex.readOnly.contains("gradeReport"))
        XCTAssertTrue(ToolIndex.readOnly.contains("inspectLUT"))
    }

    func testRenderJobAutoTracesMaskPassWithoutLeakingAndStagesInWorkDraft() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        XCTAssertTrue(try call(session, #"{"op":"createProject","path":"GradeProj"}"#).ok)
        let project = root.appendingPathComponent("GradeProj")
        XCTAssertTrue(try call(session, #"{"op":"camera","position":[0,0,4],"yaw":0,"pitch":0}"#).ok)
        XCTAssertTrue(try call(session, #"{"op":"put","name":"hero","mesh":"sphere","position":[0,0,0],"color":[0.5,0.5,0.5]}"#).ok)
        XCTAssertTrue(try call(session, #"{"op":"save"}"#).ok)

        // Render EXR with object-masked grade but passes omitted: object pass must be auto-traced and not leaked into EXR.
        let job = #"{"op":"renderJob","job":{"items":[{"output":"Renders/graded.####.exr","renderer":"software","width":32,"height":18,"ticks":2,"grade":{"layers":[{"kind":"exposure","stops":2,"mask":{"objects":["hero"]}}]}}]}}"#
        let res = try call(session, job)
        XCTAssertTrue(res.ok, "\(res.body)")
        let exr = try ImageLayers(exr: Data(contentsOf: project.appendingPathComponent("Renders/graded.0001.exr")))
        XCTAssertNil(exr.channels["CryptoObject00.R"], "Auto-traced pass must not leak into EXR")
        XCTAssertNotNil(exr.channels["R"])

        // RenderJob with agx transform on PNG sequence.
        let pngJob = #"{"op":"renderJob","job":{"items":[{"output":"Renders/agx.####.png","renderer":"software","width":32,"height":18,"ticks":2,"transform":"agx"}]}}"#
        XCTAssertTrue(try call(session, pngJob).ok)
        XCTAssertTrue(FileManager.default.fileExists(atPath: project.appendingPathComponent("Renders/agx.0001.png").path))

        // WorkDraft allows setGrade.
        XCTAssertTrue(try call(session, #"{"op":"planWork","tasks":[{"task":"look","title":"Look dev","scopes":["/environment/grade"]}]}"#).ok)
        XCTAssertTrue(try call(session, #"{"op":"claimWork","worker":"colorist","task":"look"}"#).ok)
        let staged = try call(session, #"{"op":"stageWork","worker":"colorist","task":"look","revision":1,"commands":[{"op":"setGrade","grade":{"transform":"agx","layers":[{"kind":"exposure","stops":0.3}]}}]}"#)
        XCTAssertTrue(staged.ok, "\(staged.body)")
    }
}
