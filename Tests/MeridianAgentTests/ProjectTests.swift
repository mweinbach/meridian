import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class ProjectTests: XCTestCase {
    private let manager = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var session: AgentSession!
    private var project: URL { root.appendingPathComponent("Harbor") }
    private var level: URL { project.appendingPathComponent("Levels/Pier.scene.json") }

    override func setUpWithError() throws {
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        session = try AgentSession(workspace: root)
    }

    override func tearDownWithError() throws { try manager.removeItem(at: root) }

    @discardableResult
    private func send(_ line: String, ok: Bool = true, file: StaticString = #filePath, number: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(line.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response, as: UTF8.self), file: file, line: number)
        let body = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(body.at(ok ? "/result" : "/error"), file: file, line: number)
    }

    private func create() throws {
        let result = try send(#"{"op":"createProject","path":"Harbor","remember":true,"folders":{"scenes":"Levels","models":"Art/Models"},"entryScene":"@scenes/Pier.scene.json"}"#)
        XCTAssertEqual(try result.at("/activeScene"), .string("Levels/Pier.scene.json"))
        XCTAssertEqual(try result.at("/unsavedChanges"), .bool(false))
    }

    func testSceneGraphSearchAndPaginationReachPastOverview() throws {
        try create()
        for i in (0..<140).reversed() {
            try session.game.upsert(Entity(id: String(format: "Assembly%03d", i), position: .zero))
        }
        try send(#"{"op":"put","name":"Mara"}"#)
        try send(#"{"op":"save"}"#)
        session = try AgentSession(workspace: root, project: "Harbor", deferScene: true)
        let first = try send(#"{"op":"sceneGraph"}"#)
        XCTAssertEqual(try first.at("/entityCount"), .integer(141))
        XCTAssertEqual(try first.at("/rootCount"), .integer(141))
        XCTAssertEqual(try first.at("/nextOffset"), .integer(40))
        XCTAssertNil(try first.at("/nodes/40"))
        let overview = try session.projectOverview()
        XCTAssertEqual(overview.hierarchy.count, 128)
        XCTAssertFalse(overview.hierarchy.contains { $0.id == "Mara" })
        let found = try send(#"{"op":"sceneGraph","query":"mArA"}"#)
        XCTAssertEqual(try found.at("/nodes/0/id"), .string("Mara"))
        XCTAssertEqual(try found.at("/matchedCount"), .integer(1))
        let page = try send(#"{"op":"sceneGraph","query":"assembly","offset":128,"limit":10}"#)
        XCTAssertEqual(try page.at("/matchedCount"), .integer(140))
        XCTAssertEqual(try page.at("/nodes/0/id"), .string("Assembly128"))
        XCTAssertEqual(try page.at("/nodes/9/id"), .string("Assembly137"))
        guard case .integer(let offset) = try page.at("/nextOffset") else { return XCTFail("Missing continuation") }
        let last = try send(#"{"op":"sceneGraph","query":"assembly","offset":\#(offset),"limit":10}"#)
        XCTAssertEqual(try last.at("/offset"), .integer(138))
        XCTAssertEqual(try last.at("/nodes/0/id"), .string("Assembly138"))
        XCTAssertEqual(try last.at("/nodes/1/id"), .string("Assembly139"))
        XCTAssertNil(try last.at("/nodes/2"))
        XCTAssertNil(try last.at("/nextOffset"))
    }

    func testMaterialSurfaceSurvivesReloadAndCanBeOverriddenPerObject() throws {
        try create()
        try send(#"{"op":"environment","ocean":{"height":0.7,"windSpeed":8}}"#)
        try send(#"{"op":"generateMaterial","name":"Planks","pattern":"weatheredTimber","size":64}"#)
        try send(#"{"op":"generateMaterial","name":"Pad","pattern":"concrete","surface":"rubber","size":64}"#)
        try send(#"{"op":"put","name":"Pile","mesh":"cube","solid":true,"material":"Planks","scale":[1,3,1]}"#)
        let ray = #"{"op":"cast","from":[2,0,0],"to":[0,0,0]}"#
        let water = #"{"op":"oceanSample","xz":[0.5,0],"includeContact":true}"#
        func check(_ name: String) throws {
            XCTAssertEqual(try send(ray).at("/surface"),.string(name))
            XCTAssertEqual(try send(water).at("/contact/surface"),.string(name))
        }
        try check("wood")
        try send(#"{"op":"save","path":"@scenes/Pier.scene.json"}"#)
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"load","path":"@scenes/Pier.scene.json"}"#)
        try check("wood")
        try send(#"{"op":"put","name":"Pile","material":"Pad"}"#)
        try check("rubber")
        try send(#"{"op":"put","name":"Pile","surface":"metal"}"#)
        try check("metal")
        try send(#"{"op":"put","name":"Pile","surface":null}"#)
        try check("rubber")
    }

    func testSceneGraphSubtreeUsesPosedAncestorsAndFiltersAfterTraversal() throws {
        try create()
        try send(#"{"op":"generateMaterial","name":"Brass","pattern":"brushedMetal","size":64}"#)
        try send(#"{"op":"put","name":"Outside","mesh":"sphere","light":{"position":[0,1,0]}}"#)
        try send(#"{"op":"put","name":"Rack","position":[10,2,8],"scale":[2,1,1],"hidden":true}"#)
        try send(#"{"op":"put","name":"Arm","parent":"Rack","position":[1,0,0]}"#)
        try send(#"{"op":"put","name":"Lamp","parent":"Arm","mesh":"sphere","position":[0,3,0],"material":"Brass","light":{"position":[0,0,0]}}"#)
        try send(#"{"op":"put","name":"Bolt","parent":"Arm"}"#)
        let tree = try send(#"{"op":"sceneGraph","root":"Arm"}"#)
        XCTAssertEqual(try tree.at("/entityCount"), .integer(5))
        XCTAssertEqual(try tree.at("/rootCount"), .integer(2))
        XCTAssertEqual(try tree.at("/matchedCount"), .integer(3))
        XCTAssertEqual(try tree.at("/nodes/0/id"), .string("Arm"))
        XCTAssertEqual(try tree.at("/nodes/0/parent"), .string("Rack"))
        XCTAssertEqual(try tree.at("/nodes/0/childCount"), .integer(2))
        XCTAssertEqual(try tree.at("/nodes/1/id"), .string("Bolt"))
        XCTAssertEqual(try tree.at("/nodes/2/id"), .string("Lamp"))
        XCTAssertEqual(try tree.at("/nodes/2/hidden"), .bool(true))
        XCTAssertEqual(try tree.at("/nodes/2/worldPosition"), .array([.integer(12), .integer(5), .integer(8)]))
        try send(#"{"op":"cutscene","name":"Move","timeline":{"duration":60,"cameras":[{"tick":0,"position":[0,0,0]}],"actors":{"Rack":[{"tick":0,"position":[20,2,8],"hidden":false}]}}}"#)
        try send(#"{"op":"director","action":"play","name":"Move"}"#)
        let filtered = try send(#"{"op":"sceneGraph","root":"Arm","query":"SpheRE","component":"light"}"#)
        XCTAssertEqual(try filtered.at("/matchedCount"), .integer(1))
        XCTAssertEqual(try filtered.at("/nodes/0/id"), .string("Lamp"))
        XCTAssertEqual(try filtered.at("/nodes/0/components"), .array([.string("light")]))
        XCTAssertEqual(try filtered.at("/nodes/0/worldPosition"), .array([.integer(22), .integer(5), .integer(8)]))
        XCTAssertEqual(try filtered.at("/nodes/0/hidden"), .bool(false))
        XCTAssertEqual(try filtered.at("/nodes/0/texture"), .string("Brass/color"))
        XCTAssertEqual(try filtered.at("/nodes/0/normalMap"), .string("Brass/normal"))
        XCTAssertEqual(try filtered.at("/nodes/0/orm"), .string("Brass/orm"))
        XCTAssertEqual(session.game.tick, 0)
    }

    func testSceneGraphComponentFiltersAndValidation() throws {
        try create()
        try send(#"{"op":"put","name":"Base","solid":true}"#)
        try send(#"{"op":"exportModel","name":"Base","registerAs":"Buoy"}"#)
        try send(#"{"op":"put","name":"Marker","mesh":"Buoy"}"#)
        try send(#"{"op":"shape","name":"Sheet","kind":"plane","segments":4}"#)
        try send(#"{"op":"put","name":"Flag","mesh":"Sheet","cloth":{"pins":"top"}}"#)
        try send(#"{"op":"put","name":"Tank","liquid":{}}"#)
        for (component, id) in [("model", "Marker"), ("cloth", "Flag"), ("liquid", "Tank"), ("collider", "Base")] {
            let page = try send(#"{"op":"sceneGraph","component":"\#(component)"}"#)
            XCTAssertEqual(try page.at("/matchedCount"), .integer(1))
            XCTAssertEqual(try page.at("/nodes/0/id"), .string(id))
        }
        XCTAssertEqual(try send(#"{"op":"sceneGraph","component":"audio"}"#).at("/nodes"), .array([]))
        let missing = try send(#"{"op":"sceneGraph","root":"Missing"}"#, ok: false)
        XCTAssertEqual(try missing.at("/code"), .string("notFound"))
        for field in [#""offset":-1"#, #""limit":0"#, #""limit":501"#, #""component":"unknown""#] {
            try send(#"{"op":"sceneGraph",\#(field)}"#, ok: false)
        }
    }

    func testReconnectConfigureAndDetectSimultaneousStudioEdits() throws {
        try create()
        let linked = try XCTUnwrap(AgentSession.linkedProject(in: root))
        XCTAssertEqual(linked, "Harbor")
        XCTAssertEqual(try GameProject.linked(in: root)?.sceneURL.standardizedFileURL, level.standardizedFileURL)
        let other = try AgentSession(workspace: root, project: linked)
        try send(#"{"op":"configureProject","name":"North Shore","folders":{"models":"Geometry/Props"}}"#)
        XCTAssertTrue(manager.fileExists(atPath: project.appendingPathComponent("Geometry/Props").path))
        XCTAssertTrue(try other.projectOverview().settingsChangedOnDisk)
        XCTAssertFalse(try other.execute(Data(#"{"op":"configureProject","name":"Stale"}"#.utf8)).ok)
        try send(#"{"op":"put","name":"Anchor","position":[2,0,0]}"#)
        XCTAssertEqual(try send(#"{"op":"linkProject","path":"Harbor"}"#, ok: false).at("/code"), .string("unsavedChanges"))
        try send(#"{"op":"save"}"#)
        XCTAssertTrue(try other.projectOverview().sceneChangedOnDisk)
        XCTAssertFalse(try other.execute(Data(#"{"op":"save"}"#.utf8)).ok)
        session = try AgentSession(workspace: root, project: "Harbor/Meridian.project.json")
        XCTAssertNotNil(session.game.entities["Anchor"])
        try send(#"{"op":"save","path":"@scenes/Dawn.scene.json"}"#)
        try send(#"{"op":"configureProject","entryScene":"@scenes/Dawn.scene.json"}"#)
        XCTAssertEqual(try GameProject(opening: project).manifest.entryScene, "Levels/Dawn.scene.json")
        XCTAssertEqual(try GameProject.locate(level).project?.manifest.name, "North Shore")
        XCTAssertNotNil(try GameProject.locate(project).project)
        XCTAssertEqual(try send(#"{"op":"projectFiles","folder":"scenes","limit":1}"#).at("/nextOffset"), .integer(1))
    }

    func testStandaloneSceneLookupStopsAtTheVolumeRoot() throws {
        try manager.createDirectory(at: level.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Game(terrain: false).save().write(to: level)
        let location = try GameProject.locate(level)
        XCTAssertNil(location.project)
        XCTAssertEqual(location.scene, level.standardizedFileURL)
    }

    func testAdoptAndMoveAProjectWithoutRewritingTheOriginalScene() throws {
        let levelData = try Game(terrain: false).save()
        try manager.createDirectory(at: level.deletingLastPathComponent(), withIntermediateDirectories: true)
        try levelData.write(to: level)
        try send(#"{"op":"linkProject","path":"Harbor","scene":"Levels/Pier.scene.json"}"#)
        XCTAssertEqual(try Data(contentsOf: level), levelData)
        try Data("P3\n1 1\n255\n50 80 90\n".utf8).write(to: root.appendingPathComponent("green.ppm"))
        try send(#"{"op":"importAsset","source":"green.ppm","kind":"texture","name":"Paint"}"#)
        try send(#"{"op":"put","name":"Rail","texture":"Paint"}"#)
        try send(#"{"op":"save"}"#)
        try send(#"{"op":"configureProject","folders":{"textures":"New/Surfaces"}}"#)
        try manager.moveItem(at: project, to: root.appendingPathComponent("Moved"))
        session = try AgentSession(workspace: root, project: "Moved")
        XCTAssertEqual(try send(#"{"op":"assetInfo","name":"Paint"}"#).at("/entities"), .array([.string("Rail")]))
        XCTAssertEqual(try send(#"{"op":"projectOverview"}"#).at("/missingFiles"), .array([]))
        try manager.removeItem(at: root.appendingPathComponent("Moved/Textures/green.ppm"))
        XCTAssertEqual(try send(#"{"op":"projectOverview"}"#).at("/missingFiles"), .array([.string("Textures/green.ppm")]))
    }

    func testFolderAndSymlinkErrorsDoNotChangeSettings() throws {
        try send(#"{"op":"createProject","path":"Harbor","folders":{"audio":"../Outside"}}"#, ok: false)
        XCTAssertFalse(manager.fileExists(atPath: project.path))
        try create()
        let manifest = project.appendingPathComponent(GameProject.filename)
        let before = try Data(contentsOf: manifest)
        try manager.createSymbolicLink(at: project.appendingPathComponent("Beyond"), withDestinationURL: root)
        for path in ["../other", "Beyond/escape", "/absolute", "@audio/name", "Levels/Pier.scene.json"] {
            try send(#"{"op":"configureProject","folders":{"textures":"\#(path)"}}"#, ok: false)
        }
        try send(#"{"op":"writeScript","path":"Beyond/test.jsonl","commands":[{"op":"reset"}]}"#, ok: false)
        XCTAssertFalse(manager.fileExists(atPath: root.appendingPathComponent("test.jsonl").path))
        XCTAssertEqual(try Data(contentsOf: manifest), before)
    }

    func testAtomicEditsAndScriptFailureHaveDifferentCommitBoundaries() throws {
        try create()
        let batch = #"[{"op":"put","name":"Float"},{"op":"put","name":"Invalid","mesh":"missing"}]"#
        try send(#"{"op":"editScene","commands":\#(batch)}"#, ok: false)
        XCTAssertNil(session.game.entities["Float"])
        try send(#"{"op":"editScene","commands":[{"op":"save","path":"@scenes/Bad.scene.json"}]}"#, ok: false)
        XCTAssertFalse(manager.fileExists(atPath: project.appendingPathComponent("Levels/Bad.scene.json").path))
        try send(#"{"op":"writeScript","path":"@scripts/layout.jsonl","commands":\#(batch)}"#)
        try send(#"{"op":"writeScript","path":"@scripts/layout.jsonl","commands":[{"op":"reset"}]}"#, ok: false)
        try send(#"{"op":"writeScript","path":"@scripts/invalid.jsonl","commands":[{"op":"build"}]}"#, ok: false)
        let error = try send(#"{"op":"runScript","path":"@scripts/layout.jsonl"}"#, ok: false)
        guard case .string(let message) = try error.at("/message") else { return XCTFail("Missing diagnostic") }
        XCTAssertTrue(message.contains("line 2"))
        XCTAssertNotNil(session.game.entities["Float"])
        XCTAssertTrue(try session.projectOverview().unsavedChanges)
    }

    /// A script saved on Windows ends its lines with two characters that Swift reads as one.
    func testScriptsMayUseWindowsLineEndings() throws {
        try create()
        try send(#"{"op":"writeScript","path":"@scripts/layout.jsonl","commands":[{"op":"put","name":"Post"}]}"#)
        let file = try session.scriptURL("@scripts/layout.jsonl")
        let lines = [#"{"op":"put","name":"Post"}"#, "", #"{"op":"put","name":"Line","parent":"Post"}"#, #"{"op":"put","name":"Bad","mesh":"missing"}"#]
        try Data(lines.joined(separator: "\r\n").utf8).write(to: file)
        let error = try send(#"{"op":"runScript","path":"@scripts/layout.jsonl"}"#, ok: false)
        guard case .string(let message) = try error.at("/message") else { return XCTFail("Missing diagnostic") }
        XCTAssertTrue(message.contains("line 4"), message)
        XCTAssertEqual(session.game.entities["Line"]?.parent, "Post")
    }

    func testProjectScriptsComposeWithoutEscapingEditGroups() throws {
        try create()
        try send(#"{"op":"writeScript","path":"@scripts/rig.jsonl","commands":[{"op":"put","name":"Winch"}]}"#)
        try send(#"{"op":"writeScript","path":"@scripts/pier.jsonl","commands":[{"op":"runScript","path":"@scripts/rig.jsonl"},{"op":"put","name":"Line","parent":"Winch"}]}"#)
        try send(#"{"op":"editScene","commands":[{"op":"runScript","path":"@scripts/pier.jsonl"}]}"#, ok: false)
        XCTAssertNil(session.game.entities["Winch"])
        try send(#"{"op":"runScript","path":"@scripts/pier.jsonl"}"#)
        XCTAssertEqual(session.game.entities["Line"]?.parent, "Winch")
        try send(#"{"op":"writeScript","path":"@scripts/rig.jsonl","overwrite":true,"commands":[{"op":"runScript","path":"Scripts/pier.jsonl"}]}"#)
        let error = try send(#"{"op":"runScript","path":"@scripts/pier.jsonl"}"#, ok: false)
        guard case .string(let message) = try error.at("/message") else { return XCTFail("Missing include trace") }
        XCTAssertTrue(message.contains("pier.jsonl line 1"))
        XCTAssertTrue(message.contains("rig.jsonl line 1"))
        XCTAssertTrue(message.contains("Recursive script"))
    }

    func testScriptedMeshMapsModelAndBundleRoundTrip() throws {
        try create()
        let recipe = #"{"op":"generateMaterial","name":"Cloth","pattern":"wool","size":64,"seed":77}"#
        try send(recipe)
        try send(recipe)
        try send(#"{"op":"generateMaterial","name":"Cloth","pattern":"wool","size":64,"seed":78}"#, ok: false)
        XCTAssertEqual(try send(#"{"op":"projectOverview"}"#).at("/materials"), .array([.string("Cloth")]))
        try send(#"{"op":"writeMesh","name":"Panel","positions":[[0,0,0],[1,0,0],[1,1,0]],"indices":[0,1,3]}"#, ok: false)
        try send(#"{"op":"writeMesh","name":"Panel","positions":[[0,0,0],[1,0,0],[1,1,0]],"indices":[0,1,2],"uvs":[[0,1],[1,1],[1,0]]}"#)
        try send(#"{"op":"put","name":"Flag","mesh":"Panel","position":[3,1,-6],"material":"Cloth","shading":"fabric"}"#)
        try send(#"{"op":"shape","name":"Line","kind":"sweep","spine":[[0,0,0],[1,0,0],[1,1,0]],"radii":[0.1,0.06,0.03],"segments":6}"#)
        try send(#"{"op":"put","name":"Tack","parent":"Flag","position":[0,1,0],"mesh":"Line","emission":[4,1,0]}"#)
        try send(#"{"op":"exportModel","name":"Flag","registerAs":"Banner"}"#)
        let model = try XCTUnwrap(session.game.model("Banner"))
        XCTAssertEqual(model.parts.count, 2)
        XCTAssertEqual(model.parts[0].material.kind, .fabric)
        XCTAssertEqual(model.parts[0].material.albedo?.levels.first?.width, 64)
        XCTAssertNotNil(model.parts[0].material.normalMap)
        XCTAssertNotNil(model.parts[0].material.orm)
        XCTAssertEqual(model.parts[0].mesh.vertices.first?.position, .zero)
        XCTAssertEqual(model.parts[1].material.emission, V3(4, 1, 0))
        XCTAssertEqual(try send(#"{"op":"assetInfo","name":"Banner"}"#).at("/parts/0/triangles"), .integer(1))
        try send(#"{"op":"put","name":"Reimport","mesh":"Banner","position":[0,0,-4]}"#)
        try send(#"{"op":"save"}"#)
        session = try AgentSession(workspace: root, project: "Harbor")
        XCTAssertEqual(session.game.entities["Flag"]?.normalMap, "Cloth/normal")
        XCTAssertEqual(session.game.shapes["Line"]?.spine?.count, 3)
        try send(#"{"op":"put","name":"Unsaved"}"#)
        try send(#"{"op":"packageScene","path":"@builds/Review"}"#)
        let copy = Game(terrain: false)
        let packaged = project.appendingPathComponent("Builds/Review/main.scene.json")
        XCTAssertNil(try GameProject.locate(packaged).project)
        _ = try copy.openScene(at: packaged)
        XCTAssertNotNil(copy.entities["Unsaved"])
        XCTAssertEqual(copy.model("Banner")?.parts.count, 2)
        XCTAssertTrue(try session.projectOverview().unsavedChanges)
    }

    func testMCPProjectResourcesAndIsolatedRender() throws {
        try create()
        try send(#"{"op":"put","name":"Anchor","position":[0,0,-4],"spin":1}"#)
        let frame = try send(#"{"op":"render","width":48,"height":32,"ticks":22,"png":"@renders/probe.png"}"#)
        XCTAssertEqual(try frame.at("/tick"), .integer(22))
        XCTAssertEqual(session.game.tick, 0)
        XCTAssertNotNil(try Texture2D(data: Data(contentsOf: project.appendingPathComponent("Renders/probe.png"))))
        let server = MCPServer(session: session)
        func rpc(_ line: String) throws -> JSON {
            let reply = try XCTUnwrap(server.execute(Data(line.utf8)))
            return try JSONDecoder().decode(JSON.self, from: reply)
        }
        _ = try rpc(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#)
        let list = try rpc(#"{"jsonrpc":"2.0","id":2,"method":"resources/list"}"#)
        guard case .array(let resources) = try list.at("/result/resources") else { return XCTFail("Missing resources") }
        XCTAssertEqual(resources.count, 5)
        for resource in resources {
            guard case .string(let uri) = try resource.at("/uri") else { return XCTFail("Missing URI") }
            let response = try rpc(#"{"jsonrpc":"2.0","id":3,"method":"resources/read","params":{"uri":"\#(uri)"}}"#)
            XCTAssertEqual(try response.at("/result/contents/0/uri"), .string(uri))
            guard case .string(let content) = try response.at("/result/contents/0/text") else { return XCTFail("Missing resource body") }
            _ = try JSONDecoder().decode(JSON.self, from: Data(content.utf8))
        }
    }
}
