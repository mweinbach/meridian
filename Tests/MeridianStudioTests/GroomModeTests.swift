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

    func testCollisionToggleMatchesAgentBytes() throws {
        _ = try setupHeadAndGroom()
        let initialBytes = try XCTUnwrap(editor.game.groom("Hair")).encoded()
        editor.choose(.entity("Head"))
        editor.enterGroomMode()
        XCTAssertEqual(editor.grooming?.brush.collision, true, "Collision should default to on in Studio")

        for enabled in [false, true] {
            editor.changeGroom {
                $0.brush.tool = .comb
                $0.brush.radius = 0.16
                $0.brush.strength = 1
                $0.brush.collision = enabled
            }
            let worldPoints: [D3] = [D3(0, 0.70, 0.05), D3(0, 0.66, -0.02), D3(0, 0.62, -0.08)]
            let screen = worldPoints.compactMap(rays.project)
            XCTAssertEqual(screen.count, worldPoints.count)
            XCTAssertTrue(editor.groomPointerDown(screen[0], view: rays, pressure: 1, option: false))
            for p in screen.dropFirst() { XCTAssertTrue(editor.groomPointerDragged(p, view: rays, pressure: 1)) }
            XCTAssertTrue(editor.groomPointerUp())
            let recorded = try XCTUnwrap(editor.groomBench?.lastStroke)
            XCTAssertEqual(recorded.collision, enabled ? nil : false)
            let studioBytes = try XCTUnwrap(editor.game.groom("Hair")).encoded()

            let agentRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: agentRoot, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: agentRoot) }
            let agentSession = try AgentSession(workspace: agentRoot)
            _ = try agentSession.execute(Data(#"{"op":"shape","name":"Head","kind":"sphere","radius":0.2,"segments":24}"#.utf8))
            _ = try agentSession.execute(Data(#"{"op":"growGroom","name":"Hair","surface":"Head","count":48,"length":0.12,"points":8,"facing":[0,1,0],"facingMin":0.2,"seed":5}"#.utf8))
            let strokeJSON = String(decoding: try JSONEncoder().encode(recorded), as: UTF8.self)
            let reply = try agentSession.execute(Data(#"{"op":"groomStrokes","name":"Hair","strokes":[\#(strokeJSON)]}"#.utf8))
            XCTAssertTrue(reply.ok, String(decoding: reply.response, as: UTF8.self))
            XCTAssertEqual(studioBytes, try XCTUnwrap(agentSession.game.groom("Hair")).encoded(),
                           "Studio and agent bytes must match for collision=\(enabled)")
            editor.undo()
            XCTAssertEqual(try XCTUnwrap(editor.game.groom("Hair")).encoded(), initialBytes)
        }
    }

    func testShowGroomTransformsRingAndPlanesForMovedTurnedScaledGroom() throws {
        let head = ShapeRecipe(kind: "sphere", radius: 0.2, segments: 24)
        try editor.game.modelShape(head, as: "Head")
        var headEntity = Entity(id: "Head", mesh: "Head", position: D3(1.2, 0.5, -0.4))
        headEntity.pitch = 0.2
        headEntity.yaw = -0.5
        headEntity.roll = 0.15
        headEntity.scale = V3(1, 1, 1)
        try editor.game.upsert(headEntity)

        _ = try call(#"{"op":"shape","name":"Head","kind":"sphere","radius":0.2,"segments":24}"#)
        let grown = try call(#"{"op":"growGroom","name":"Hair","surface":"Head","count":24,"length":0.08,"points":6,"facing":[0,1,0],"facingMin":0.3,"seed":2}"#)
        guard case .string(let path) = try grown.at("/path") else { return XCTFail("Missing path") }
        try editor.game.register(SceneAsset(kind: "groom", path: path), as: "Hair", assetRoot: editor.root)

        var hairEntity = Entity(id: "HairEntity", mesh: "Hair", position: D3(0.35, -0.15, 0.25))
        hairEntity.parent = "Head"
        hairEntity.pitch = -0.3
        hairEntity.yaw = 1.15
        hairEntity.roll = 0.4
        hairEntity.scale = V3(repeating: 1.5)
        try editor.game.upsert(hairEntity)

        editor.choose(.entity("HairEntity"))
        editor.enterGroomMode()
        XCTAssertEqual(editor.grooming?.entity, "HairEntity")
        XCTAssertEqual(editor.grooming?.surfaceEntity, "Head")

        let hitLocal = GroomHit(point: V3(0.06, 0.17, 0.08), normal: normalized(V3(0.06, 0.17, 0.08)), onSurface: true)
        editor.changeGroom {
            $0.brush.radius = 0.08
            $0.brush.hardness = 0.4
            $0.brush.mirror = ["x"]
            $0.hover = hitLocal
        }
        editor.showGroom(in: editor.game)

        let display = try XCTUnwrap(editor.game.modelingDisplay(for: "Head"))
        XCTAssertEqual(display.rings.count, 2, "Primary and mirrored ring expected")
        XCTAssertEqual(display.planes.count, 1, "X mirror plane expected")

        let groomPose = try XCTUnwrap(Pose.world("HairEntity", in: editor.game.entities))
        let surfacePose = try XCTUnwrap(Pose.world("Head", in: editor.game.entities))
        func toWorld(_ p: V3, _ pose: Pose) -> D3 { pose.position + pose.rotation(D3(p) * pose.scale) }
        func toWorldNormal(_ n: V3, _ pose: Pose) -> D3 {
            let inv = D3(1 / pose.scale.x, 1 / pose.scale.y, 1 / pose.scale.z)
            let v = pose.rotation(D3(n) * inv)
            return v / (v * v).sum().squareRoot()
        }

        let expectedLocal: [(V3, V3)] = [
            (hitLocal.point, hitLocal.normal),
            (V3(-hitLocal.point.x, hitLocal.point.y, hitLocal.point.z),
             V3(-hitLocal.normal.x, hitLocal.normal.y, hitLocal.normal.z)),
        ]
        for (i, (ep, en)) in expectedLocal.enumerated() {
            let ring = display.rings[i]
            XCTAssertFalse(ring.objectSpace)
            let actualWorld = toWorld(ring.point, surfacePose)
            let expectWorld = toWorld(ep, groomPose)
            let diff = actualWorld - expectWorld
            XCTAssertLessThan((diff * diff).sum().squareRoot(), 1e-4, "Ring \(i) world position mismatch")
            let actualN = toWorldNormal(ring.normal, surfacePose)
            let expectN = toWorldNormal(en, groomPose)
            let nDiff = actualN - expectN
            XCTAssertLessThan((nDiff * nDiff).sum().squareRoot(), 1e-4, "Ring \(i) world normal mismatch")
            XCTAssertEqual(ring.radius, 0.08 * 1.5, accuracy: 1e-5)
            XCTAssertEqual(ring.innerRadius, 0.08 * 0.4 * 1.5, accuracy: 1e-5)
        }

        let plane = display.planes[0]
        let pDiff = toWorld(plane.point, surfacePose) - toWorld(.zero, groomPose)
        XCTAssertLessThan((pDiff * pDiff).sum().squareRoot(), 1e-4, "Plane point world mismatch")
        let pnDiff = toWorldNormal(plane.normal, surfacePose) - toWorldNormal(V3(1, 0, 0), groomPose)
        XCTAssertLessThan((pnDiff * pnDiff).sum().squareRoot(), 1e-4, "Plane normal world mismatch")
        // Verify the old unmapped local point was indeed far from the mapped point.
        XCTAssertGreaterThan(length(display.rings[0].point - hitLocal.point), 0.1)

        // Also check non-uniform surface scale with an aligned translated child groom (uses objectSpace: true).
        headEntity.scale = V3(2, 1, 0.5)
        try editor.game.upsert(headEntity)
        hairEntity.pitch = nil; hairEntity.yaw = 0; hairEntity.roll = nil
        hairEntity.scale = V3(repeating: 1)
        hairEntity.position = D3(0.1, 0.05, -0.02)
        try editor.game.upsert(hairEntity)
        editor.showGroom(in: editor.game)
        let nuDisplay = try XCTUnwrap(editor.game.modelingDisplay(for: "Head"))
        XCTAssertTrue(nuDisplay.rings[0].objectSpace)
        XCTAssertEqual(nuDisplay.rings[0].radius, 0.08, accuracy: 1e-5)
        let nuGroom = try XCTUnwrap(Pose.world("HairEntity", in: editor.game.entities))
        let nuSurf = try XCTUnwrap(Pose.world("Head", in: editor.game.entities))
        let nuDiff = toWorld(nuDisplay.rings[0].point, nuSurf) - toWorld(hitLocal.point, nuGroom)
        XCTAssertLessThan((nuDiff * nuDiff).sum().squareRoot(), 1e-4)
    }
}
#endif
