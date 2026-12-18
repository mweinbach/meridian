#if os(macOS)
import AppKit
import Meridian
@testable import MeridianAgent
import XCTest
@testable import MeridianStudio

@MainActor final class GroomModeTests: XCTestCase {
    private var editor: Editor!
    private var agent: AgentSession!
    private let viewSize = V2(800, 600)

    override func setUp() async throws {
        editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        try FileManager.default.createDirectory(at: editor.root, withIntermediateDirectories: true)
        agent = try AgentSession(workspace: editor.root)
    }

    override func tearDown() async throws {
        editor.leaveGroomMode()
        try? FileManager.default.removeItem(at: editor.root)
    }

    @discardableResult
    private func call(_ line: String, file: StaticString = #filePath, line number: UInt = #line) throws -> JSON {
        let reply = try agent.execute(Data(line.utf8))
        XCTAssertTrue(reply.ok, String(decoding: reply.response.prefix(900), as: UTF8.self), file: file, line: number)
        return try XCTUnwrap(JSONDecoder().decode(JSON.self, from: reply.response).at("/result"), file: file, line: number)
    }

    private func look(from eye: D3, at target: D3) -> Camera {
        let d = normalized(V3(target - eye))
        return Camera(position: eye, yaw: atan2f(d.x, -d.z), pitch: asinf(d.y))
    }

    private var rays: ViewRays { ViewRays(camera: editor.game.camera, size: viewSize) }

    private func setupHeadAndGroom() throws -> String {
        let head = ShapeRecipe(kind: "sphere", radius: 0.2, segments: 24)
        try editor.game.modelShape(head, as: "Head")
        try editor.game.upsert(Entity(id: "Head", mesh: "Head", position: D3(0, 0.5, 0)))

        _ = try call(#"{"op":"shape","name":"Head","kind":"sphere","radius":0.2,"segments":24}"#)
        let grown = try call(#"{"op":"growGroom","name":"Hair","surface":"Head","count":48,"length":0.12,"points":8,"facing":[0,1,0],"facingMin":0.2,"seed":5}"#)
        guard case .string(let path) = try grown.at("/path") else {
            XCTFail("Missing path")
            return ""
        }
        try editor.game.register(SceneAsset(kind: "groom", path: path), as: "Hair", assetRoot: editor.root)
        var hairEntity = Entity(id: "HairEntity", mesh: "Hair", position: .zero)
        hairEntity.parent = "Head"
        try editor.game.upsert(hairEntity)
        editor.game.camera = look(from: D3(0, 0.95, 0.65), at: D3(0, 0.62, 0))
        return path
    }

    func testEnterFromParentCharacterAndDirectGroom() throws {
        _ = try setupHeadAndGroom()
        editor.choose(.entity("Head"))
        XCTAssertTrue(editor.canGroom)
        editor.enterGroomMode()
        XCTAssertEqual(editor.grooming?.entity, "HairEntity")
        XCTAssertEqual(editor.grooming?.surfaceEntity, "Head")
        XCTAssertEqual(editor.grooming?.surfaceKey, "Head")
        editor.leaveGroomMode()
        XCTAssertNil(editor.grooming)

        editor.choose(.entity("HairEntity"))
        XCTAssertTrue(editor.canGroom)
        editor.enterGroomMode()
        XCTAssertEqual(editor.grooming?.entity, "HairEntity")
        XCTAssertEqual(editor.grooming?.surfaceKey, "Head")
    }

    func testStudioStrokeMatchesAgentBytesUndoRedoAndLiveSync() throws {
        let path = try setupHeadAndGroom()
        let initialBytes = try XCTUnwrap(editor.game.groom("Hair")).encoded()

        editor.choose(.entity("Head"))
        editor.enterGroomMode()
        editor.changeGroom {
            $0.brush.tool = .comb
            $0.brush.radius = 0.14
            $0.brush.strength = 0.85
            $0.brush.mirror = ["x"]
        }

        // Drag across the top of the sphere.
        let worldPoints: [D3] = [
            D3(0.05, 0.69, 0.08), D3(0.06, 0.70, 0.03), D3(0.06, 0.69, -0.04), D3(0.05, 0.66, -0.10),
        ]
        let screen = worldPoints.compactMap(rays.project)
        XCTAssertEqual(screen.count, worldPoints.count)
        XCTAssertTrue(editor.groomPointerDown(screen[0], view: rays, pressure: 0.7, option: false))
        for (i, p) in screen.enumerated().dropFirst() {
            XCTAssertTrue(editor.groomPointerDragged(p, view: rays, pressure: 0.7 + 0.08 * Float(i)))
        }
        // Live preview mesh exists while dragging.
        XCTAssertNotNil(editor.groomBench?.previewMesh)
        XCTAssertTrue(editor.groomPointerUp())
        XCTAssertNil(editor.groomBench?.previewMesh)

        let studioBytes = try XCTUnwrap(editor.game.groom("Hair")).encoded()
        XCTAssertNotEqual(studioBytes, initialBytes)
        let recorded = try XCTUnwrap(editor.groomBench?.lastStroke)
        XCTAssertFalse(recorded.brush.samples.isEmpty)

        // Replay the exact same stroke via the agent on a fresh copy of the initial groom.
        let agentRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: agentRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: agentRoot) }
        let agentSession = try AgentSession(workspace: agentRoot)
        _ = try agentSession.execute(Data(#"{"op":"shape","name":"Head","kind":"sphere","radius":0.2,"segments":24}"#.utf8))
        let grownReply = try agentSession.execute(Data(#"{"op":"growGroom","name":"Hair","surface":"Head","count":48,"length":0.12,"points":8,"facing":[0,1,0],"facingMin":0.2,"seed":5}"#.utf8))
        XCTAssertTrue(grownReply.ok)
        let strokeJSON = String(decoding: try JSONEncoder().encode(recorded), as: UTF8.self)
        let strokeReply = try agentSession.execute(Data(#"{"op":"groomStrokes","name":"Hair","strokes":[\#(strokeJSON)]}"#.utf8))
        XCTAssertTrue(strokeReply.ok, String(decoding: strokeReply.response, as: UTF8.self))
        let agentBytes = try XCTUnwrap(agentSession.game.groom("Hair")).encoded()
        XCTAssertEqual(studioBytes, agentBytes, "Studio stroke and agent groomStrokes must yield identical bytes")

        // Undo and redo.
        editor.undo()
        XCTAssertEqual(try XCTUnwrap(editor.game.groom("Hair")).encoded(), initialBytes)
        editor.redo()
        XCTAssertEqual(try XCTUnwrap(editor.game.groom("Hair")).encoded(), studioBytes)

        // Hotkeys switch tools and toggle mirror.
        XCTAssertTrue(editor.groomKey(code: 20, shift: false, repeating: false, cursor: screen[0], view: rays))
        XCTAssertEqual(editor.grooming?.brush.tool, .cut)
        XCTAssertTrue(editor.groomKey(code: 7, shift: false, repeating: false, cursor: screen[0], view: rays))
        XCTAssertEqual(editor.grooming?.brush.mirror, [])

        // Agent edits written to disk sync live into Studio.
        let beforeSync = studioBytes
        _ = try call(#"{"op":"groomStrokes","name":"Hair","strokes":[{"tool":"puff","brush":{"radius":0.2,"strength":1},"path":{"points":[[0,0.2,0]]}}]}"#)
        let diskURL = try SceneAsset.resolve(path, root: editor.root)
        let diskBytes = try Data(contentsOf: diskURL)
        XCTAssertNotEqual(diskBytes, beforeSync)
        editor.syncGroom()
        XCTAssertEqual(try XCTUnwrap(editor.game.groom("Hair")).encoded(), diskBytes)
    }
}
#endif
