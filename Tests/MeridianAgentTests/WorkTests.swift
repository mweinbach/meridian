import Foundation
import Dispatch
import XCTest
import Meridian
@testable import MeridianAgent

final class WorkTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var project: URL { root.appendingPathComponent("Port", isDirectory: true) }
    private var scene: URL { project.appendingPathComponent("Scenes/main.scene.json") }
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        session = try AgentSession(workspace: root)
        try send(#"{"op":"createProject","path":"Port"}"#)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func send(_ command: String, error: String? = nil, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(command.utf8))
        let response = try JSONDecoder().decode(JSON.self, from: reply.response)
        XCTAssertEqual(reply.ok, error == nil, String(decoding: reply.response, as: UTF8.self), file: file, line: line)
        if let error { XCTAssertEqual(try response.at("/error/code"), .string(error), file: file, line: line) }
        return try XCTUnwrap(response.at(reply.ok ? "/result" : "/error"), file: file, line: line)
    }

    /// Each job has its own connection and writes its result to a private file.
    /// No Swift objects or mutable scene state are shared between workers.
    private func concurrent(_ jobs: [String]) throws -> [JSON] {
        let folder = root, tag = UUID().uuidString
        DispatchQueue.concurrentPerform(iterations: jobs.count) { i in
            do {
                let client = try AgentSession(workspace: folder, project: "Port", deferScene: true)
                let reply = try client.execute(Data(jobs[i].utf8))
                try reply.response.write(to: folder.appendingPathComponent("\(tag)-\(i)"))
            } catch { XCTFail(error.localizedDescription) }
        }
        return try jobs.indices.map { i in
            try JSONDecoder().decode(JSON.self, from: Data(contentsOf: folder.appendingPathComponent("\(tag)-\(i)")))
        }
    }

    func testConcurrentClaimsLeaseRenewalAndRecovery() throws {
        try send(#"{"op":"planWork","tasks":[{"task":"masts","title":"Masts","scopes":["/entities/Mast*"]},{"task":"paint","title":"Detail","scopes":["/entities/Mast 4"]}]}"#)
        let rows = try concurrent((0..<12).map { #"{"op":"claimWork","worker":"artist-\#($0)","task":"masts"}"# })
        let winners = try rows.filter { try $0.at("/ok") == .bool(true) }
        XCTAssertEqual(winners.count, 1)
        XCTAssertEqual(try rows.filter { try $0.at("/error/code") == .string("workBusy") }.count, 11)
        try send(#"{"op":"claimWork","task":"paint","worker":"surface"}"#, error: "workBusy")
        try send(#"{"op":"claimWork","worker":"artist","revision":1}"#, error: "invalidRequest")
        let owner = try XCTUnwrap(winners.first?.at("/result/worker"))
        guard case .string(let label) = owner else { return XCTFail("Missing assignee") }
        let renewal = try send(#"{"op":"claimWork","task":"masts","worker":"\#(label)","revision":1,"leaseSeconds":600}"#)
        XCTAssertEqual(try renewal.at("/revision"), .integer(2))
        let board = WorkStore(project: try GameProject(opening: project), scene: "Scenes/main.scene.json")
        try board.update { $0.tasks[0].expiresAt = WorkStore.now - 1 }
        XCTAssertEqual(try send(#"{"op":"workBoard"}"#).at("/expired"), .array([.string("masts")]))
        try send(#"{"op":"stageWork","worker":"\#(label)","task":"masts","revision":2,"commands":[{"op":"put","name":"Mast"}]}"#, error: "claimLost")
        let claim = try send(#"{"op":"claimWork","task":"masts","worker":"new"}"#)
        XCTAssertEqual(try claim.at("/revision"), .integer(3))
        try send(#"{"op":"releaseWork","task":"masts","worker":"\#(label)","revision":2}"#, error: "staleRevision")
        try send(#"{"op":"releaseWork","task":"masts","worker":"intruder","revision":3}"#, error: "claimLost")
    }

    func testParallelStagingAndMergingAcrossSessionsPreservesAllRecords() throws {
        let ids = (1...10).map { "Part\($0)" }.sorted()
        let tasks = ids.map { id in #"{"task":"\#(id)","title":"Build \#(id)","scopes":["/entities/\#(id)","/shapes/\#(id)"],"parent":"frame"}"# }
        try send(#"{"op":"planWork","tasks":[{"task":"frame","title":"Camera","scopes":["/camera"]},\#(tasks.joined(separator: ","))]}"#)
        try send(#"{"op":"claimWork","worker":"lead","task":"frame"}"#, error: "workBusy")
        let claims = try concurrent(ids.map { #"{"op":"claimWork","task":"\#($0)","worker":"\#($0)"}"# })
        XCTAssertTrue(try claims.allSatisfy { try $0.at("/ok") == .bool(true) })
        let stage = try concurrent(ids.map { id in
            #"{"op":"stageWork","task":"\#(id)","worker":"\#(id)","revision":1,"submit":true,"commands":[{"op":"shape","kind":"torus","name":"\#(id)"},{"op":"put","name":"\#(id)","mesh":"\#(id)","position":[0,0,-2]}]}"#
        })
        XCTAssertTrue(try stage.allSatisfy { try $0.at("/ok") == .bool(true) })
        XCTAssertEqual(try JSONDecoder().decode(JSON.self, from: Data(contentsOf: scene)).at("/entities"), .array([]))
        let merge = try concurrent(ids.map { #"{"op":"mergeWork","task":"\#($0)","revision":2}"# })
        XCTAssertTrue(try merge.allSatisfy { try $0.at("/ok") == .bool(true) }, "\(merge)")
        let result = Game(terrain: false)
        _ = try result.openScene(at: project)
        XCTAssertEqual(result.entities.keys.sorted(), ids)
        XCTAssertEqual(result.shapes.keys.sorted(), ids)
        let ready = try send(#"{"op":"workBoard"}"#)
        XCTAssertEqual(try ready.at("/ready"), .array([.string("frame")]))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: project.appendingPathComponent(".meridian/drafts").path).isEmpty)
        try send(#"{"op":"save"}"#, error: "sceneConflict")
    }

    func testNestedDelegationRejectsBlockedCyclesAndWaitsForEveryChild() throws {
        try send(#"{"op":"planWork","tasks":[{"task":"parent","title":"Frame","scopes":["/camera"]}]}"#)
        try send(#"{"op":"claimWork","task":"parent","worker":"lead"}"#)
        try send(#"{"op":"planWork","tasks":[{"task":"child","title":"Pier","scopes":["/entities/Pier*"],"parent":"parent"},{"task":"grandchild","title":"Shot","scopes":["/camera"],"parent":"child"}]}"#, error: "invalidRequest")
        let plan = try send(#"{"op":"planWork","tasks":[{"task":"child","title":"Pier","scopes":["/entities/Pier*"],"parent":"parent"},{"task":"grandchild","title":"Foot","scopes":["/entities/PierFoot"],"parent":"child"}]}"#)
        XCTAssertEqual(try plan.at("/ready"), .array([.string("grandchild")]))
        XCTAssertEqual(try plan.at("/blockedBy/parent"), .array([.string("child")]))
        try send(#"{"op":"stageWork","task":"parent","worker":"lead","revision":1,"commands":[{"op":"camera","pitch":0.2}],"submit":true}"#)
        try send(#"{"op":"mergeWork","task":"parent","revision":2}"#, error: "workBusy")
        try send(#"{"op":"releaseWork","task":"grandchild","revision":0,"cancel":true}"#)
        try send(#"{"op":"planWork","tasks":[{"task":"needsFoot","title":"Infeasible","scopes":["/mission"],"dependsOn":["grandchild"]}]}"#, error: "invalidRequest")
        try send(#"{"op":"claimWork","task":"child","worker":"builder"}"#)
        try send(#"{"op":"stageWork","task":"child","worker":"builder","revision":1,"commands":[{"op":"put","name":"Pier"}],"submit":true}"#)
        try send(#"{"op":"mergeWork","task":"child","revision":2}"#)
        try send(#"{"op":"mergeWork","task":"parent","revision":2}"#)
        XCTAssertNotNil(session.game.entities["Pier"])
        XCTAssertEqual(session.game.camera.pitch, 0.2)
    }

    func testCancellingAParentDoesNotStrandItsChildrenOrFuturePlans() throws {
        try send(#"{"op":"planWork","tasks":[{"task":"lead","title":"Lead","scopes":["/camera"],"dependsOn":["child"]},{"task":"child","title":"Pier","scopes":["/entities/Pier"],"parent":"lead"}]}"#)
        try send(#"{"op":"releaseWork","task":"child","revision":0,"cancel":true}"#, error: "invalidRequest")
        try send(#"{"op":"releaseWork","task":"lead","revision":0,"cancel":true}"#)
        try send(#"{"op":"planWork","tasks":[{"task":"late","title":"Late","scopes":["/entities/A"],"parent":"lead"}]}"#, error: "invalidRequest")
        let view = try send(#"{"op":"planWork","tasks":[{"task":"next","title":"Next","scopes":["/camera"]}]}"#)
        XCTAssertEqual(try view.at("/ready"), .array([.string("child"), .string("next")]))
        try send(#"{"op":"releaseWork","task":"child","revision":0,"cancel":true}"#)
    }

    func testOverlappingMergeRequestsCommitExactlyOnce() throws {
        try send(#"{"op":"planWork","tasks":[{"task":"pier","title":"Pier","scopes":["/entities/Pier"]}]}"#)
        try send(#"{"op":"claimWork","worker":"builder"}"#)
        try send(#"{"op":"stageWork","task":"pier","worker":"builder","revision":1,"commands":[{"op":"put","name":"Pier"}],"submit":true}"#)
        let rows = try concurrent(Array(repeating: #"{"op":"mergeWork","task":"pier","revision":2}"#, count: 5))
        XCTAssertEqual(try rows.filter { try $0.at("/ok") == .bool(true) }.count, 1)
        XCTAssertEqual(try rows.filter { try $0.at("/error/code") == .string("staleRevision") }.count, 4)
        XCTAssertEqual(try send(#"{"op":"workBoard"}"#).at("/tasks/0/status"), .string("merged"))
    }

    func testConcurrentReplacementAndReclaimKeepOnlyWinningRecipe() throws {
        try send(#"{"op":"planWork","tasks":[{"task":"pier","title":"Pier","scopes":["/entities/Pier*"]}]}"#)
        try send(#"{"op":"claimWork","worker":"builder"}"#)
        let rows = try concurrent((0..<8).map { i in
            #"{"op":"stageWork","task":"pier","worker":"builder","revision":1,"commands":[{"op":"put","name":"Pier\#(i)"}]}"#
        })
        XCTAssertEqual(try rows.filter { try $0.at("/ok") == .bool(true) }.count, 1)
        XCTAssertEqual(try rows.filter { try $0.at("/error/code") == .string("staleRevision") }.count, 7)
        let recipe = try send(#"{"op":"readScript","task":"pier"}"#)
        let store = WorkStore(project: try GameProject(opening: project), scene: "Scenes/main.scene.json")
        try store.update { $0.tasks[0].expiresAt = WorkStore.now - 1 }
        try send(#"{"op":"claimWork","task":"pier","worker":"next"}"#)
        XCTAssertEqual(try send(#"{"op":"readScript","task":"pier"}"#), recipe)
        try send(#"{"op":"stageWork","task":"pier","worker":"next","revision":3,"submit":true}"#)
        try send(#"{"op":"mergeWork","task":"pier","revision":4}"#)
        XCTAssertEqual(session.game.entities.count, 1)
        XCTAssertEqual(try recipe.at("/lines/0/command/name"), session.game.entities.keys.first.map(JSON.string))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: project.appendingPathComponent(".meridian/drafts").path).isEmpty)
    }

    func testConcurrentParentRemovalCannotPublishDanglingChild() throws {
        try send(#"{"op":"put","name":"Pier"}"#)
        try send(#"{"op":"save"}"#)
        try send(#"{"op":"planWork","tasks":[{"task":"lamp","title":"Light","scopes":["/entities/Lamp"]}]}"#)
        try send(#"{"op":"claimWork","worker":"builder"}"#)
        try send(#"{"op":"stageWork","task":"lamp","worker":"builder","revision":1,"commands":[{"op":"put","name":"Lamp","parent":"Pier"}],"submit":true}"#)
        try send(#"{"op":"remove","name":"Pier"}"#)
        try send(#"{"op":"save"}"#)
        let before = try Data(contentsOf: scene)
        let review = try send(#"{"op":"reviewWork","task":"lamp"}"#)
        XCTAssertEqual(try review.at("/conflicts"), .array([.string("/entities/Pier")]))
        try send(#"{"op":"reviewWork","task":"lamp","preview":true}"#, error: "mergeConflict")
        try send(#"{"op":"mergeWork","task":"lamp","revision":2}"#, error: "mergeConflict")
        XCTAssertEqual(try Data(contentsOf: scene), before)
        XCTAssertEqual(try send(#"{"op":"workBoard"}"#).at("/tasks/0/status"), .string("submitted"))
    }

    func testRemovalConflictsWithAnUpdateAndAcceptsAnIdenticalDeletion() throws {
        try send(#"{"op":"put","name":"OldPier"}"#)
        try send(#"{"op":"save"}"#)
        try send(#"{"op":"planWork","tasks":[{"task":"clear","title":"Clear","scopes":["/entities/OldPier"]}]}"#)
        try send(#"{"op":"claimWork","worker":"layout"}"#)
        try send(#"{"op":"stageWork","task":"clear","worker":"layout","revision":1,"commands":[{"op":"remove","name":"OldPier"}],"submit":true}"#)
        try send(#"{"op":"put","name":"OldPier","position":[5,0,0]}"#)
        try send(#"{"op":"save"}"#)
        let review = try send(#"{"op":"reviewWork","task":"clear","details":true}"#)
        XCTAssertEqual(try review.at("/changes/0/action"), .string("remove"))
        XCTAssertEqual(try review.at("/conflicts"), .array([.string("/entities/OldPier")]))
        try send(#"{"op":"mergeWork","task":"clear","revision":2}"#, error: "mergeConflict")
        try send(#"{"op":"remove","name":"OldPier"}"#)
        try send(#"{"op":"save"}"#)
        try send(#"{"op":"mergeWork","task":"clear","revision":2}"#)
        XCTAssertTrue(session.game.entities.isEmpty)
    }

    func testParallelAssetAndShapeKeysShareOneRuntimeNamespace() throws {
        try send(#"{"op":"planWork","tasks":[{"task":"shape","title":"Shape","scopes":["/shapes/Deck"]},{"task":"mesh","title":"Mesh","scopes":["/assets/Deck"]}]}"#)
        try send(#"{"op":"claimWork","task":"shape","worker":"one"}"#)
        try send(#"{"op":"claimWork","task":"mesh","worker":"two"}"#)
        try send(#"{"op":"stageWork","task":"shape","worker":"one","revision":1,"commands":[{"op":"shape","name":"Deck","kind":"torus"}],"submit":true}"#)
        try send(#"{"op":"stageWork","task":"mesh","worker":"two","revision":1,"commands":[{"op":"writeMesh","name":"Deck","positions":[[0,0,0],[1,0,0],[0,1,0]],"indices":[0,1,2]}],"submit":true}"#)
        try send(#"{"op":"mergeWork","task":"shape","revision":2}"#)
        XCTAssertEqual(try send(#"{"op":"reviewWork","task":"mesh"}"#).at("/conflicts"), .array([.string("/assets/Deck"), .string("/shapes/Deck")]))
        try send(#"{"op":"mergeWork","task":"mesh","revision":2}"#, error: "mergeConflict")
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.appendingPathComponent("Models/Deck.obj").path))
    }

    func testDeferredWorkerReadsScriptLinesAndPreservesUnownedLiveFields() throws {
        session = try AgentSession(workspace: root, project: "Port", deferScene: true)
        try send(#"{"op":"planWork","tasks":[{"task":"pier","title":"Pier","scopes":["/entities/Pier~1A~0B"]}]}"#)
        try send(#"{"op":"claimWork","worker":"builder"}"#)
        let script = project.appendingPathComponent("Scripts/pier.jsonl")
        let first = #"{"op":"put","name":"Pier/A~B"}"#
        try Data((first + "\n\n" + #"{"op":"save"}"#).utf8).write(to: script)
        let error = try send(#"{"op":"stageWork","task":"pier","worker":"builder","revision":1,"script":"@scripts/pier.jsonl"}"#, error: "commandFailed")
        guard case .string(let message) = try error.at("/message") else { return XCTFail("No script failure message") }
        XCTAssertTrue(message.contains("line 3"))
        try Data(first.utf8).write(to: script)
        try send(#"{"op":"stageWork","task":"pier","worker":"builder","revision":1,"script":"@scripts/pier.jsonl","submit":true}"#)
        var live = try JSONDecoder().decode([String: JSON].self, from: Data(contentsOf: scene))
        live["editorNote"] = .string("Keep this level annotation")
        try JSONEncoder().encode(live).write(to: scene, options: .atomic)
        let review = try send(#"{"op":"reviewWork","task":"pier","details":true}"#)
        XCTAssertEqual(try review.at("/changes/0/path"), .string("/entities/Pier~1A~0B"))
        XCTAssertEqual(try send(#"{"op":"readScript","task":"pier"}"#).at("/total"), .integer(1))
        XCTAssertNil(session.link)
        try send(#"{"op":"mergeWork","task":"pier","revision":2}"#)
        let saved = try JSONDecoder().decode(JSON.self, from: Data(contentsOf: scene))
        XCTAssertEqual(try saved.at("/editorNote"), live["editorNote"])
        XCTAssertEqual(try saved.at("/entities/0/id"), .string("Pier/A~B"))
    }

    func testOnlyFinalAssetFilesSurviveStagingAndHandbackDropsThem() throws {
        try send(#"{"op":"planWork","tasks":[{"task":"mesh","title":"Mesh","scopes":["/assets/Pier"]}]}"#)
        try send(#"{"op":"claimWork","worker":"builder"}"#)
        let stage = try send(#"{"op":"stageWork","task":"mesh","worker":"builder","revision":1,"commands":[{"op":"writeMesh","name":"Pier","path":"@models/intermediate.obj","positions":[[0,0,0],[1,0,0],[0,1,0]],"indices":[0,1,2]},{"op":"writeMesh","name":"Pier","path":"@models/final.obj","positions":[[0,0,0],[2,0,0],[0,1,0]],"indices":[0,1,2]}]}"#)
        XCTAssertEqual(try stage.at("/files"), .array([.string("Models/final.obj")]))
        let store = WorkStore(project: try GameProject(opening: project), scene: "Scenes/main.scene.json")
        let draft = try XCTUnwrap(store.read().tasks.first?.draft)
        let models = try store.path(draft, "files/Models")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: models.path), ["final.obj"])
        try send(#"{"op":"releaseWork","task":"mesh","worker":"builder","revision":2}"#)
        XCTAssertFalse(FileManager.default.fileExists(atPath: models.path))
        XCTAssertEqual(try send(#"{"op":"readScript","task":"mesh"}"#).at("/total"), .integer(2))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: project.appendingPathComponent("Models").path).isEmpty)
    }

    func testAdoptedSceneDefaultsDoNotConflictWithIndependentLightingEdits() throws {
        try send(#"{"op":"put","name":"Dock"}"#)
        try send(#"{"op":"save"}"#)
        var level = try JSONDecoder().decode([String: JSON].self, from: Data(contentsOf: scene))
        guard case .array(let rows) = level["entities"], case .object(var dock) = rows.first else {
            return XCTFail("Missing saved dock")
        }
        dock["parent"] = .null
        level["entities"] = .array([.object(dock)])
        level["environment"] = nil
        try JSONEncoder().encode(level).write(to: scene, options: .atomic)
        session = try AgentSession(workspace: root, project: "Port", deferScene: true)
        try send(#"{"op":"planWork","tasks":[{"task":"fog","title":"Fog and pier","scopes":["/entities/Dock","/environment/fogDensity"]},{"task":"sun","title":"Sun","scopes":["/environment/sunColor"]}]}"#)
        try send(#"{"op":"claimWork","task":"fog","worker":"layout"}"#)
        try send(#"{"op":"claimWork","task":"sun","worker":"light"}"#)
        try send(#"{"op":"stageWork","task":"fog","worker":"layout","revision":1,"commands":[{"op":"put","name":"Dock","position":[2,0,-3]},{"op":"environment","fogDensity":0.005}],"submit":true}"#)
        try send(#"{"op":"stageWork","task":"sun","worker":"light","revision":1,"commands":[{"op":"environment","sunColor":[1,2,3]}],"submit":true}"#)
        try send(#"{"op":"mergeWork","task":"sun","revision":2}"#)
        let review = try send(#"{"op":"reviewWork","task":"fog","details":true,"limit":1}"#)
        XCTAssertEqual(try review.at("/conflicts"), .array([]))
        XCTAssertEqual(try review.at("/nextOffset"), .integer(1))
        try send(#"{"op":"mergeWork","task":"fog","revision":2}"#)
        XCTAssertEqual(session.game.environment.sunColor, V3(1, 2, 3))
        XCTAssertEqual(session.game.environment.fogDensity, 0.005)
        XCTAssertEqual(session.game.entities["Dock"]?.position, D3(2, 0, -3))
    }

    func testSubmissionFreezesImportAndEntityOnlyDraftCannotReplaceItsFile() throws {
        let source = root.appendingPathComponent("boat.obj")
        let original = Data("v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n".utf8)
        try original.write(to: source)
        try send(#"{"op":"planWork","tasks":[{"task":"art","title":"Import","scopes":["/assets/Boat"]},{"task":"place","title":"Place","scopes":["/entities/Boat"],"dependsOn":["art"]}]}"#)
        try send(#"{"op":"claimWork","task":"art","worker":"artist"}"#)
        let command = #"{"op":"importAsset","source":"boat.obj","kind":"mesh","name":"Boat"}"#
        try send(#"{"op":"stageWork","task":"art","worker":"artist","revision":1,"commands":[\#(command)]}"#)
        try Data("v 0 0 0\nv 2 0 0\nv 0 2 0\nf 1 2 3\n".utf8).write(to: source)
        try send(#"{"op":"stageWork","task":"art","worker":"artist","revision":2,"submit":true}"#)
        try send(#"{"op":"mergeWork","task":"art","revision":3}"#)
        let published = project.appendingPathComponent("Models/boat.obj")
        XCTAssertEqual(try Data(contentsOf: published), original)
        try send(#"{"op":"claimWork","task":"place","worker":"layout"}"#)
        try send(#"{"op":"stageWork","task":"place","worker":"layout","revision":1,"commands":[\#(command),{"op":"put","name":"Boat","mesh":"Boat"}]}"#, error: "mergeConflict")
        XCTAssertEqual(try Data(contentsOf: published), original)
        XCTAssertEqual(try send(#"{"op":"workBoard","task":"place"}"#).at("/tasks/0/revision"), .integer(1))
    }

    func testReviewCanSeePrivateAssetsAndAMergeRefusesDifferingFiles() throws {
        try send(#"{"op":"planWork","tasks":[{"task":"paint","title":"Surface","scopes":["/assets/Blue*","/entities/Buoy"]}]}"#)
        try send(#"{"op":"claimWork","worker":"brush"}"#)
        let stage = try send(#"{"op":"stageWork","task":"paint","worker":"brush","revision":1,"commands":[{"op":"generateMaterial","name":"Blue","pattern":"paintedSteel","size":64},{"op":"put","name":"Buoy","material":"Blue","position":[0,0,-3]}]}"#)
        let url = project.appendingPathComponent("Textures/Blue/color.png")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        try send(#"{"op":"reviewWork","task":"paint","preview":true,"png":"@textures/Blue/color.png"}"#, error: "mergeConflict")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let review = try send(#"{"op":"reviewWork","task":"paint","preview":true,"width":30,"height":20,"details":true}"#)
        XCTAssertEqual(try review.at("/conflicts"), .array([]))
        XCTAssertEqual(try review.at("/preview/visibleDraws"), .integer(1))
        XCTAssertTrue(session.game.entities.isEmpty)
        let submit = try send(#"{"op":"stageWork","task":"paint","worker":"brush","revision":2,"submit":true}"#)
        XCTAssertEqual(try stage.at("/draft"), try submit.at("/draft"))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("original".utf8).write(to: url)
        try send(#"{"op":"mergeWork","task":"paint","revision":3}"#, error: "mergeConflict")
        XCTAssertEqual(try Data(contentsOf: url), Data("original".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().appendingPathComponent("orm.png").path))
        try FileManager.default.removeItem(at: url)
        try send(#"{"op":"mergeWork","task":"paint","revision":3}"#)
        XCTAssertNotNil(session.game.texture("Blue/orm"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testRevisionHandbackAndThreeWayConflictIncludeCurrentValue() throws {
        try send(#"{"op":"put","name":"House","position":[0,0,1]}"#)
        try send(#"{"op":"save"}"#)
        try send(#"{"op":"planWork","tasks":[{"task":"move","title":"Place","scopes":["/entities/House"]}]}"#)
        try send(#"{"op":"claimWork","worker":"layout"}"#)
        try send(#"{"op":"stageWork","task":"move","worker":"layout","revision":1,"commands":[{"op":"put","name":"House","position":[1,0,1]}],"submit":true}"#)
        try send(#"{"op":"put","name":"House","position":[2,0,1]}"#)
        try send(#"{"op":"mergeWork","task":"move","revision":2}"#, error: "unsavedChanges")
        try send(#"{"op":"save"}"#)
        try send(#"{"op":"mergeWork","task":"move","revision":2}"#, error: "mergeConflict")
        let review = try send(#"{"op":"reviewWork","task":"move","details":true}"#)
        XCTAssertEqual(try review.at("/changes/0/before/position/0"), .integer(0))
        XCTAssertEqual(try review.at("/changes/0/after/position/0"), .integer(1))
        XCTAssertEqual(try review.at("/changes/0/current/position/0"), .integer(2))
        try send(#"{"op":"releaseWork","task":"move","revision":2,"note":"Keep the latest X and shift east."}"#)
        try send(#"{"op":"claimWork","worker":"revision","task":"move"}"#)
        XCTAssertEqual(try send(#"{"op":"readScript","task":"move"}"#).at("/total"), .integer(1))
        try send(#"{"op":"stageWork","task":"move","worker":"revision","revision":4,"append":true,"commands":[{"op":"put","name":"House","position":[3,0,1]}],"submit":true}"#)
        try send(#"{"op":"mergeWork","task":"move","revision":5}"#)
        XCTAssertEqual(session.game.entities["House"]?.position.x, 3)
    }

    func testScopeAndGraphErrorsKeepWorkAndSceneIntact() throws {
        let before = try Data(contentsOf: scene)
        try send(#"{"op":"planWork","tasks":[{"task":"x","title":"X","scopes":["/camera"],"parent":"y"},{"task":"y","title":"Y","scopes":["/camera"],"dependsOn":["x"],"parent":"x"}]}"#, error: "invalidRequest")
        XCTAssertEqual(try send(#"{"op":"workBoard"}"#).at("/tasks"), .array([]))
        try send(#"{"op":"planWork","tasks":[{"task":"dock","title":"Dock","scopes":["/entities/Deck*"]}]}"#)
        try send(#"{"op":"claimWork","worker":"Builder"}"#)
        for op in [#"{"op":"camera","pitch":0.1}"#, #"{"op":"generateMaterial","name":"Steel","pattern":"brushedMetal","size":64}"#] {
            try send(#"{"op":"stageWork","task":"dock","worker":"Builder","revision":1,"commands":[\#(op)]}"#, error: "outsideScope")
        }
        try send(#"{"op":"stageWork","task":"dock","worker":"Builder","revision":1,"commands":[{"op":"save"}]}"#, error: "commandFailed")
        try send(#"{"op":"editScene","commands":[{"op":"claimWork","worker":"new"}]}"#, error: "commandFailed")
        try send(#"{"op":"stageWork","task":"dock","worker":"Builder","revision":1,"commands":[{"op":"put","name":"Deck main"}]}"#)
        try send(#"{"op":"stageWork","task":"dock","worker":"Builder","revision":1,"commands":[{"op":"put","name":"Deck stale"}]}"#, error: "staleRevision")
        XCTAssertEqual(try send(#"{"op":"workBoard","task":"dock"}"#).at("/tasks/0/revision"), .integer(2))
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.appendingPathComponent("Textures/Steel").path))
        XCTAssertEqual(try Data(contentsOf: scene), before)
    }
}
