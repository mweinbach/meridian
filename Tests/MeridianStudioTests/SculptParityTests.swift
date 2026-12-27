#if os(macOS)
import AppKit
import Foundation
import Meridian
import SwiftUI
import XCTest
@testable import MeridianAgent
@testable import MeridianStudio

/// Byte-for-byte parity between Studio sculpt controls and agent sculpt operations,
/// Studio undo/redo coverage for every new control, and dark-theme visual captures.
final class SculptParityTests: XCTestCase {
    @MainActor private func pair(levels: Int = 1) throws -> (editor: Editor, session: AgentSession, name: String, root: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        let created = try session.execute(Data(#"{"op":"sculptCreate","name":"ball","mesh":"sphere","subdivide":\#(levels)}"#.utf8))
        XCTAssertTrue(created.ok, String(decoding: created.response, as: UTF8.self))
        let sculpt = try XCTUnwrap(session.game.sculpt("ball"))

        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        editor.game.camera = Camera(position: D3(0, 0, 3), yaw: 0, pitch: 0)
        editor.create("sphere")
        try editor.game.createSculpt("ball", from: .mesh("sphere"), subdivide: levels, path: "Sculpts/ball.sculpt")
        editor.modify { $0.position = .zero; $0.mesh = "ball" }
        editor.enterSculptMode()
        XCTAssertEqual(editor.sculptMode?.name, "ball")
        // Verify both start from the exact same sculpt bytes.
        XCTAssertEqual(editor.game.sculpt("ball")?.fileData(), sculpt.fileData())
        return (editor, session, "ball", root)
    }

    @discardableResult
    private func send(_ session: AgentSession, _ json: String, ok: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(json.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response, as: UTF8.self), file: file, line: line)
        let parsed = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(parsed.at(ok ? "/result" : "/error"), file: file, line: line)
    }

    @MainActor func testFormRemeshSubdivideAndRetopologyParityAndUndo() throws {
        let (editor, session, name, _) = try pair(levels: 1)
        let startKey = try XCTUnwrap(editor.game.sculpt(name)).key

        // 1. Primitive Form add with blend, size, smooth, symmetry, sharpAngle, group.
        editor.changeSculptMode(store: false) { m in
            m.form.mode = .add
            m.form.primitive = .sphere
            m.form.position = V3(0.6, 0, 0)
            m.form.scale = V3(repeating: 0.6)
            m.form.blend = 0.04
            m.form.size = 0.08
            m.form.smooth = 2
            m.form.symmetry = "x"
            m.form.sharpAngle = 45
            m.form.group = 3
            m.form.placed = true
        }
        let steps0 = editor.history.undo.count
        editor.applySculptForm()
        XCTAssertNil(editor.message)
        XCTAssertEqual(editor.history.undo.count, steps0 + 1, "form add is one undo step")
        try send(session, #"{"op":"sculptForm","name":"ball","mode":"add","form":{"kind":"sphere","radius":0.5,"position":[0.6,0,0],"scale":[0.6,0.6,0.6]},"blend":0.04,"size":0.08,"smooth":2,"symmetry":"x","sharpAngle":45,"group":3}"#)
        XCTAssertEqual(editor.game.sculpt(name)?.fileData(), session.game.sculpt(name)?.fileData(), "Form add matches agent byte for byte")
        let formKey = try XCTUnwrap(editor.game.sculpt(name)).key
        editor.undo()
        XCTAssertEqual(editor.game.sculpt(name)?.key, startKey)
        editor.redo()
        XCTAssertEqual(editor.game.sculpt(name)?.key, formKey)

        // 2. Voxel remesh with resolution, project, smooth, adaptivity, symmetry, sharpAngle, subdivide.
        editor.undo()
        try send(session, #"{"op":"sculptUndo","name":"ball"}"#)
        editor.changeSculptMode(store: false) { m in
            m.remesh.mode = .voxel
            m.remesh.sizing = .resolution
            m.remesh.resolution = 20
            m.remesh.project = 0.8
            m.remesh.smooth = 1
            m.remesh.adaptivity = 0.1
            m.remesh.symmetry = "x"
            m.remesh.sharpAngle = 60
            m.remesh.subdivide = 1
        }
        editor.applySculptRemesh()
        XCTAssertNil(editor.message)
        try send(session, #"{"op":"sculptRemesh","name":"ball","resolution":20,"project":0.8,"smooth":1,"adaptivity":0.1,"symmetry":"x","sharpAngle":60,"subdivide":1}"#)
        XCTAssertEqual(editor.game.sculpt(name)?.fileData(), session.game.sculpt(name)?.fileData(), "Voxel remesh matches agent byte for byte")
        let voxelKey = try XCTUnwrap(editor.game.sculpt(name)).key
        editor.undo()
        XCTAssertEqual(editor.game.sculpt(name)?.key, startKey)
        editor.redo()
        XCTAssertEqual(editor.game.sculpt(name)?.key, voxelKey)

        // 3. Quad remesh in place.
        editor.undo()
        try send(session, #"{"op":"sculptUndo","name":"ball"}"#)
        editor.changeSculptMode(store: false) { m in
            m.remesh.mode = .quads
            m.remesh.quadSizing = .quads
            m.remesh.quads = 120
            m.remesh.adaptive = 0.2
            m.remesh.quadSharpAngle = 45
            m.remesh.symmetry = "x"
            m.remesh.subdivide = 0
        }
        editor.applySculptRemesh()
        XCTAssertNil(editor.message)
        try send(session, #"{"op":"sculptRemesh","name":"ball","quads":120,"adaptive":0.2,"sharpAngle":45,"symmetry":"x"}"#)
        XCTAssertEqual(editor.game.sculpt(name)?.fileData(), session.game.sculpt(name)?.fileData(), "Quad remesh matches agent byte for byte")
        editor.undo()
        try send(session, #"{"op":"sculptUndo","name":"ball"}"#)

        // 4. Subdivide alone.
        editor.changeSculptMode(store: false) { m in
            m.remesh.mode = .subdivide
            m.remesh.subdivideLevels = 1
        }
        editor.applySculptRemesh()
        XCTAssertNil(editor.message)
        try send(session, #"{"op":"sculptRemesh","name":"ball","subdivide":1}"#)
        XCTAssertEqual(editor.game.sculpt(name)?.fileData(), session.game.sculpt(name)?.fileData(), "Subdivide matches agent byte for byte")
        editor.undo()
        try send(session, #"{"op":"sculptUndo","name":"ball"}"#)

        // 5. Retopologise cage matches retopologizeMesh on a sculpt.
        editor.changeSculptMode(store: false) { m in
            m.remesh.quads = 120
            m.remesh.adaptive = 0
            m.remesh.quadSharpAngle = 40
            m.remesh.symmetry = "x"
        }
        editor.retopologizeSculpt()
        XCTAssertNil(editor.message)
        let cageKey = try XCTUnwrap(editor.game.shapes.keys.first { $0.contains("cage") })
        try send(session, #"{"op":"retopologizeMesh","name":"cage","source":"ball","as":"shape","quads":120,"symmetry":"x"}"#)
        XCTAssertEqual(try editor.game.shapePolygons(cageKey).positions, try session.game.shapePolygons("cage").positions)
        editor.undo()

        // 6. Form asset combine matches sculptForm source.
        var recipe = ShapeRecipe(kind: "box")
        recipe.radius = 0.25; recipe.height = 0.5
        try editor.game.modelShape(recipe, as: "peg")
        try session.game.modelShape(recipe, as: "peg")
        editor.changeSculptMode(store: false) { m in
            m.form.asset = "peg"
            m.form.mode = .carve
            m.form.position = V3(0, 0.85, 0)
            m.form.turn = V3(0, 30, 0)
            m.form.scale = V3(1, 1.2, 1)
            m.form.size = 0.08
            m.form.blend = 0
            m.form.smooth = 0
            m.form.symmetry = nil
            m.form.sharpAngle = nil
            m.form.group = nil
        }
        editor.applySculptForm()
        XCTAssertNil(editor.message)
        let rad = Float.pi / 180
        let yaw = Float(30) * rad
        try send(session, #"{"op":"sculptForm","name":"ball","mode":"carve","source":"peg","position":[0,0.85,0],"yaw":\#(yaw),"scale":[1,1.2,1],"size":0.08}"#)
        XCTAssertEqual(editor.game.sculpt(name)?.fileData(), session.game.sculpt(name)?.fileData(), "Asset form carve matches agent byte for byte")
    }

    @MainActor func testSymmetrizeFilterMaskExtractAndGroupsParity() throws {
        let (editor, session, name, _) = try pair(levels: 1)
        // Symmetrize after an asymmetric edit.
        let stroke = SculptStroke(.draw, BrushStroke(samples: [BrushSample(V3(0.7, 0, 0.7)), BrushSample(V3(0.6, 0.2, 0.7))], radius: 0.3, strength: 1))
        try editor.applySculptStroke(stroke, to: name)
        let strokeJSON = String(decoding: try JSONEncoder().encode(stroke), as: UTF8.self)
        try send(session, #"{"op":"sculptStrokes","name":"ball","strokes":[\#(strokeJSON)]}"#)
        XCTAssertEqual(editor.game.sculpt(name)?.fileData(), session.game.sculpt(name)?.fileData())
        XCTAssertEqual(editor.game.sculptNotes(name).strokes, session.game.sculptNotes(name).strokes)

        editor.symmetrizeSculpt(axis: "x", keep: .positive)
        try send(session, #"{"op":"sculptSymmetrize","name":"ball","axis":"x","keep":"positive"}"#)
        XCTAssertEqual(editor.game.sculpt(name)?.fileData(), session.game.sculpt(name)?.fileData(), "Symmetrize matches agent")

        // Noise filter with octaves.
        let draft = SculptFilterDraft(kind: .noise, strength: 0.5, count: 1, distance: 0.01, size: 0.2, octaves: 5, seed: 42)
        let filter = editor.sculptFilter(draft)
        editor.sculptEdit("Noise", .filter(filter))
        let filterJSON = String(decoding: try JSONEncoder().encode(filter), as: UTF8.self)
        try send(session, #"{"op":"sculptFilter","name":"ball","filter":\#(filterJSON)}"#)
        XCTAssertEqual(editor.game.sculpt(name)?.fileData(), session.game.sculpt(name)?.fileData(), "Noise filter with octaves matches agent")

        // Mask facing the view (+Z camera looking toward origin).
        editor.game.camera = Camera(position: D3(0, 0, 3), yaw: 0, pitch: 0)
        editor.maskSculptBy(.normal)
        try send(session, #"{"op":"sculptMask","name":"ball","mask":{"kind":"normal","preview":"front","angle":0.8}}"#)
        XCTAssertEqual(editor.game.sculpt(name)?.fileData(), session.game.sculpt(name)?.fileData(), "Mask facing view matches agent")

        // Extract with custom as, path, negative thickness and subdivide.
        editor.changeSculptMode(store: false) { m in
            m.extract = SculptExtractDraft(name: "cap", path: "custom/cap.sculpt", thickness: -0.04, subdivide: 1)
        }
        let steps = editor.history.undo.count
        editor.extractSculptMask()
        XCTAssertNil(editor.message)
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        XCTAssertEqual(editor.game.meridianAssets["cap"]?.path, "custom/cap.sculpt")
        try send(session, #"{"op":"sculptExtract","name":"ball","as":"cap","path":"custom/cap.sculpt","thickness":-0.04,"subdivide":1}"#)
        XCTAssertEqual(editor.game.sculpt("cap")?.fileData(), session.game.sculpt("cap")?.fileData(), "Extract matches agent byte for byte")
        editor.undo()
        XCTAssertNil(editor.game.sculpt("cap"))
    }

    @MainActor func testLandmarksCheckpointsCompareAndProbeParityAndUndo() throws {
        let (editor, session, name, root) = try pair(levels: 1)
        let view = ViewRays(camera: editor.game.camera, size: V2(800, 600))

        // Landmarks: place via click, drag to move, rename, remove — each one undo step.
        editor.selectSculptTool(.landmark)
        editor.changeSculptMode(store: false) { $0.landmarkName = "tip" }
        let center = try XCTUnwrap(view.project(D3(0, 0, 1)))
        let s0 = editor.history.undo.count
        _ = editor.sculptPointerDown(center, view: view, keys: [])
        _ = editor.sculptPointerUp(center, view: view)
        XCTAssertEqual(editor.history.undo.count, s0 + 1)
        XCTAssertNotNil(editor.game.sculptNotes(name).landmarks["tip"])
        let placedPos = try XCTUnwrap(editor.sculptLandmarks.first { $0.name == "tip" }?.position)
        let ray = editor.sculptRay(center, view: view)
        try send(session, #"{"op":"sculptLandmarks","name":"ball","set":{"tip":{"from":[\#(ray.origin.x),\#(ray.origin.y),\#(ray.origin.z)],"direction":[\#(ray.direction.x),\#(ray.direction.y),\#(ray.direction.z)]}}}"#)
        XCTAssertEqual(editor.game.sculptNotes(name).landmarks, session.game.sculptNotes(name).landmarks)

        // Drag landmark upward along surface.
        let higher = try XCTUnwrap(view.project(D3(0, 0.35, 0.93)))
        _ = editor.sculptPointerDown(center, view: view, keys: [])
        _ = editor.sculptPointerDragged(higher, view: view)
        _ = editor.sculptPointerUp(higher, view: view)
        XCTAssertEqual(editor.history.undo.count, s0 + 2)
        let movedPos = try XCTUnwrap(editor.sculptLandmarks.first { $0.name == "tip" }?.position)
        XCTAssertGreaterThan(movedPos.y, placedPos.y + 0.2)

        // Rename and remove.
        editor.renameSculptLandmark("tip", to: "nose")
        XCTAssertNil(editor.game.sculptNotes(name).landmarks["tip"])
        XCTAssertNotNil(editor.game.sculptNotes(name).landmarks["nose"])
        XCTAssertEqual(editor.history.undo.count, s0 + 3)
        // Reserved view name is refused.
        editor.renameSculptLandmark("nose", to: "front")
        XCTAssertNotNil(editor.game.sculptNotes(name).landmarks["nose"])
        XCTAssertNotNil(editor.message)
        editor.message = nil

        editor.removeSculptLandmark("nose")
        XCTAssertTrue(editor.game.sculptNotes(name).landmarks.isEmpty)
        XCTAssertEqual(editor.history.undo.count, s0 + 4)
        editor.undo(); XCTAssertNotNil(editor.game.sculptNotes(name).landmarks["nose"])
        editor.undo(); XCTAssertNotNil(editor.game.sculptNotes(name).landmarks["tip"])
        editor.undo(); XCTAssertEqual(editor.sculptLandmarks.first?.position, placedPos)
        editor.undo(); XCTAssertTrue(editor.game.sculptNotes(name).landmarks.isEmpty)
        editor.redo(); editor.redo(); editor.redo()

        // Landmarks survive a remesh undo without drifting.
        let exactNotes = editor.game.sculptNotes(name)
        editor.changeSculptMode(store: false) { $0.remesh.mode = .subdivide; $0.remesh.subdivideLevels = 1 }
        editor.applySculptRemesh()
        XCTAssertNotNil(editor.game.sculptNotes(name).landmarks["nose"])
        editor.undo()
        XCTAssertEqual(editor.game.sculptNotes(name), exactNotes)

        // Checkpoints: save, edit, undo(to:), redo(to:), saved across edits and undo branches.
        let startKey = try XCTUnwrap(editor.game.sculpt(name)).key
        editor.setSculptCheckpoint("base")
        XCTAssertEqual(editor.history.checkpointLabels(at: editor.history.undo.count), ["base"])
        editor.sculptEdit("Inflate", .filter(SculptFilter(.inflate, distance: 0.1)))
        let inflatedKey = try XCTUnwrap(editor.game.sculpt(name)).key
        editor.setSculptCheckpoint("puffy")
        editor.sculptEdit("Smooth", .filter(SculptFilter(.smooth, count: 3)))
        let smoothKey = try XCTUnwrap(editor.game.sculpt(name)).key
        editor.undoSculpt(to: "base")
        XCTAssertEqual(editor.game.sculpt(name)?.key, startKey)
        // Wrong direction is refused.
        editor.undoSculpt(to: "puffy")
        XCTAssertNotNil(editor.message)
        editor.message = nil
        editor.redoSculpt(to: "puffy")
        XCTAssertEqual(editor.game.sculpt(name)?.key, inflatedKey)
        editor.jumpToSculptCheckpoint("base")
        XCTAssertEqual(editor.game.sculpt(name)?.key, startKey)
        // A branch drops future undo positions but keeps named states.
        let saved = try editor.game.save()
        XCTAssertNotNil(saved.range(of: Data("puffy".utf8)))
        editor.sculptEdit("Inflate 2", .filter(SculptFilter(.inflate, distance: -0.05)))
        XCTAssertNotEqual(editor.game.sculpt(name)?.key, smoothKey)
        XCTAssertEqual(editor.sculptCheckpoints.map(\.name).sorted(), ["base", "puffy"].sorted())
        // Reset to start for compare/probe.
        editor.undoSculpt(to: "base")

        // Measure / probe parity (read-only: adds no undo steps).
        editor.selectSculptTool(.measure)
        let beforeMeasureSteps = editor.history.undo.count
        let p1 = try XCTUnwrap(view.project(D3(0, 0, 1)))
        let p2 = try XCTUnwrap(view.project(D3(0.4, 0, 0.91)))
        let p3 = try XCTUnwrap(view.project(D3(0, 0.4, 0.91)))
        for p in [p1, p2, p3] {
            _ = editor.sculptPointerMoved(p, view: view)
            _ = editor.sculptPointerDown(p, view: view, keys: [])
            _ = editor.sculptPointerUp(p, view: view)
        }
        XCTAssertEqual(editor.history.undo.count, beforeMeasureSteps)
        let studioProbes = editor.sculptMeasuredProbes
        XCTAssertEqual(studioProbes.count, 3)
        let studioMeasured = Sculpt.measureProbes(studioProbes)
        let pts = studioProbes.map { "[\($0.position.x),\($0.position.y),\($0.position.z)]" }.joined(separator: ",")
        let agentProbe = try send(session, #"{"op":"sculptProbe","name":"ball","points":[\#(pts)]}"#)
        XCTAssertEqual(Float(try XCTUnwrap(agentProbe.at("/pairs/0/distance")?.number)), studioMeasured.pairs[0].distance, accuracy: 1e-5)
        XCTAssertEqual(Float(try XCTUnwrap(agentProbe.at("/corners/0/angle")?.number)), studioMeasured.corners[0].angle, accuracy: 1e-4)
        // Escape clears measure points without leaving sculpt mode.
        XCTAssertTrue(editor.sculptKey(code: 53, keys: [], repeating: false, view: view))
        XCTAssertTrue(editor.sculptBench?.measures.isEmpty == true)
        XCTAssertNotNil(editor.sculptMode)

        // Compare parity against an oval PNG reference.
        let width = 160, height = 160
        var rgb = [UInt8](repeating: 255, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let u = (Float(x) + 0.5 - 80) / 76, v = (Float(y) + 0.5 - 80) / 36
                if u * u + v * v <= 1 { for c in 0..<3 { rgb[(y * width + x) * 3 + c] = 30 } }
            }
        }
        let pngURL = root.appendingPathComponent("oval.png")
        try HDRFrame.png(width: width, height: height, rgb: rgb).write(to: pngURL)
        editor.changeSculptMode(store: false) { m in
            m.references = [SculptReference(side: .front, path: pngURL.path)]
            m.compare = SculptCompareDraft(fit: false, tolerance: 0.12, size: 160, gaps: 6)
        }
        editor.compareSculpt(side: .front)
        XCTAssertNil(editor.message)
        let overlay = try XCTUnwrap(editor.sculptBench?.comparison)
        let agentCompare = try send(session, #"{"op":"sculptCompare","name":"ball","reference":"oval.png","view":"front","fit":false,"size":160,"gaps":6}"#)
        XCTAssertEqual(Float(try XCTUnwrap(agentCompare.at("/overlap")?.number)), overlay.comparison.overlap, accuracy: 1e-6)
        XCTAssertEqual(Float(try XCTUnwrap(agentCompare.at("/missing")?.number)), overlay.missingShare, accuracy: 1e-6)
        XCTAssertEqual(Float(try XCTUnwrap(agentCompare.at("/extra")?.number)), overlay.extraShare, accuracy: 1e-6)
        XCTAssertEqual(Float(try XCTUnwrap(agentCompare.at("/gaps/0/distance")?.number)), overlay.comparison.gaps[0].distance, accuracy: 1e-6)
        editor.clearSculptComparison()
        XCTAssertNil(editor.sculptBench?.comparison)
    }

    @MainActor func testFormGizmoDragAndCancel() throws {
        let (editor, _, _, _) = try pair(levels: 1)
        let view = ViewRays(camera: editor.game.camera, size: V2(800, 600))
        editor.selectSculptTool(.form)
        let start = try XCTUnwrap(editor.sculptMode?.form)
        XCTAssertTrue(start.placed)
        let handles = try XCTUnwrap(editor.sculptFormHandles(view: view))
        let grab = handles.center + handles.axes[0] * 40
        XCTAssertTrue(editor.sculptPointerDown(grab, view: view, keys: []))
        XCTAssertTrue(editor.sculptPointerDragged(grab + handles.axes[0] * 40, view: view))
        XCTAssertGreaterThan(try XCTUnwrap(editor.sculptMode?.form.position.x), start.position.x)
        // Escape restores the drag start.
        XCTAssertTrue(editor.sculptKey(code: 53, keys: [], repeating: false, view: view))
        XCTAssertEqual(editor.sculptMode?.form.position, start.position)
        XCTAssertNil(editor.sculptBench?.gesture)
    }

    /// Capture dark-theme PNGs of every new Studio panel and viewport overlay.
    /// Run with `MERIDIAN_SCULPT_PARITY_PICTURES=/tmp/folder swift test -c release --filter SculptParityTests/testCaptureParityOverlaysAndPanels`.
    @MainActor func testCaptureParityOverlaysAndPanels() throws {
        guard let folder = ProcessInfo.processInfo.environment["MERIDIAN_SCULPT_PARITY_PICTURES"] else {
            throw XCTSkip("Set MERIDIAN_SCULPT_PARITY_PICTURES to a folder")
        }
        let out = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let head = try JSONDecoder().decode(SculptModePictures.Head.self, from: Data(contentsOf: SculptModePictures.Head.url))
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        editor.create("sphere")
        try editor.game.createSculpt("Head", from: .polygons(PolyMesh(positions: head.base.positions, faces: head.base.faces)),
                                     subdivide: head.base.subdivide, path: "Sculpts/Head.sculpt")
        editor.modify { $0.position = .zero; $0.mesh = "Head" }
        for stroke in head.strokes { try editor.applySculptStroke(stroke, to: "Head") }
        editor.game.camera = SculptModePictures.camera(looking: V3(0, 0, 1), at: D3(0, -0.03, 0), distance: 0.42)
        let studio = try SculptModePictures.StudioWindow(editor)
        editor.enterSculptMode()
        editor.setSculptCheckpoint("base head")
        let sculpt = try XCTUnwrap(editor.game.sculpt("Head"))
        studio.settle()

        // 1. Form ghost + gizmo.
        editor.selectSculptTool(.form)
        editor.changeSculptMode(store: false) { m in
            m.form.mode = .add
            m.form.primitive = .sphere
            m.form.position = V3(0, 0.085, 0.04)
            m.form.scale = V3(0.09, 0.055, 0.09)
            m.form.blend = 0.01
            m.form.placed = true
        }
        editor.sculptBench?.cursor = nil
        try studio.capture(out.appendingPathComponent("parity-form-ghost.png"))

        // 2. Landmarks with names.
        editor.selectSculptTool(.landmark)
        for (label, xy) in [("noseTip", (Float(0), Float(-0.04))), ("chin", (0, -0.115)), ("browL", (0.035, 0.025)), ("browR", (-0.035, 0.025))] {
            if let hit = sculpt.raycast(from: V3(xy.0, xy.1, 1), direction: V3(0, 0, -1)) {
                editor.setSculptLandmark(label, at: hit.position)
            }
        }
        editor.setSculptCheckpoint("marked")
        let nosePx = try SculptModePictures.pixel(0, -0.04, on: sculpt, view: studio.view)
        editor.updateSculptLandmarkHover(nosePx, view: studio.view)
        editor.sculptBench?.cursor = nil
        try studio.capture(out.appendingPathComponent("parity-landmarks.png"))

        // 3. Measure readout + 3 clicked points.
        editor.selectSculptTool(.measure)
        let m1 = try SculptModePictures.pixel(-0.04, 0.01, on: sculpt, view: studio.view)
        let m2 = try SculptModePictures.pixel(0, -0.04, on: sculpt, view: studio.view)
        let m3 = try SculptModePictures.pixel(0.04, 0.01, on: sculpt, view: studio.view)
        for p in [m1, m2, m3] {
            _ = editor.sculptPointerDown(p, view: studio.view, keys: [])
            _ = editor.sculptPointerUp(p, view: studio.view)
        }
        let hover = try SculptModePictures.pixel(0.02, -0.08, on: sculpt, view: studio.view)
        _ = editor.sculptPointerMoved(hover, view: studio.view)
        try studio.capture(out.appendingPathComponent("parity-measure.png"))
        editor.clearSculptMeasures()

        // 4. Compare overlay against a synthetic portrait silhouette showing both missing (green) and extra (red) regions.
        let rw = 256, rh = 256
        var rgb = [UInt8](repeating: 245, count: rw * rh * 3)
        for y in 0..<rh {
            for x in 0..<rw {
                let ny = (Float(y) + 0.5 - 128) / 100
                // Narrower crown, wider jaw than the head fixture so both in and out gaps appear cleanly.
                let halfW: Float = ny < 0 ? 48 + (ny + 1) * 20 : 68 - ny * 22
                let nx = (Float(x) + 0.5 - 128) / max(10, halfW)
                if nx * nx + ny * ny <= 1 { for c in 0..<3 { rgb[(y * rw + x) * 3 + c] = 35 } }
            }
        }
        let refURL = out.appendingPathComponent("ref-oval.png")
        try HDRFrame.png(width: rw, height: rh, rgb: rgb).write(to: refURL)
        editor.selectSculptTool(.brush(.draw))
        editor.sculptBench?.cursor = nil
        editor.sculptBench?.hover = nil
        editor.changeSculptMode(store: false) { m in
            m.showLandmarks = false
            m.references = [SculptReference(side: .front, path: refURL.path, opacity: 0.25)]
            m.compare = SculptCompareDraft(fit: true, tolerance: 0.12, size: 256, gaps: 6)
        }
        editor.lookFromSculptSide(.front)
        editor.compareSculpt(side: .front)
        try studio.capture(out.appendingPathComponent("parity-compare.png"))

        // 5. Render each new panel section directly in a dark strip so nothing is scrolled off-screen.
        editor.selectSculptTool(.measure)
        editor.changeSculptMode(store: false) { $0.showLandmarks = true }
        editor.game.camera = SculptModePictures.camera(looking: V3(0, 0, 1), at: D3(0, -0.03, 0), distance: 0.42)
        studio.settle()
        _ = editor.sculptPointerDown(m1, view: studio.view, keys: [])
        _ = editor.sculptPointerUp(m1, view: studio.view)
        _ = editor.sculptPointerDown(m2, view: studio.view, keys: [])
        _ = editor.sculptPointerUp(m2, view: studio.view)
        editor.sculptBench?.probe = editor.sculptMeasuredProbes.last
        let mode = try XCTUnwrap(editor.sculptMode)
        var quadMode = mode
        quadMode.remesh.mode = .quads
        var subMode = mode
        subMode.remesh.mode = .subdivide
        let strip = HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                GroupPanel("Form", "cube.transparent", expanded: true) { SculptFormSection(editor: editor, mode: mode) }
            }.frame(width: 280).background(Ink.surface)
            VStack(alignment: .leading, spacing: 0) {
                GroupPanel("Remesh (Voxel)", "square.grid.3x3.square", expanded: true) { SculptRemeshSection(editor: editor, mode: mode) }
                GroupPanel("Extract", "scissors", expanded: true) { SculptExtractSection(editor: editor, mode: mode) }
            }.frame(width: 280).background(Ink.surface)
            VStack(alignment: .leading, spacing: 0) {
                GroupPanel("Remesh (Quads)", "square.grid.3x3.square", expanded: true) { SculptRemeshSection(editor: editor, mode: quadMode) }
                GroupPanel("Remesh (Subdivide)", "square.grid.3x3.square", expanded: true) { SculptRemeshSection(editor: editor, mode: subMode) }
                HistoryList(editor: editor)
            }.frame(width: 280).background(Ink.surface)
            VStack(alignment: .leading, spacing: 0) {
                GroupPanel("Landmarks", "mappin", expanded: true) { SculptLandmarksSection(editor: editor, mode: mode) }
                GroupPanel("Checkpoints", "bookmark", expanded: true) { SculptCheckpointsSection(editor: editor, mode: mode) }
                GroupPanel("Measure", "ruler", expanded: true) { SculptMeasureSection(editor: editor, mode: mode) }
                GroupPanel("Compare", "square.on.square.dashed", expanded: true) { SculptCompareSection(editor: editor, mode: mode) }
            }.frame(width: 280).background(Ink.surface)
        }.padding(12).background(Ink.inset).foregroundStyle(Ink.text).environment(\.colorScheme, .dark)
        let hosting = NSHostingView(rootView: strip)
        let fit = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: NSSize(width: max(900, fit.width), height: max(600, fit.height)))
        hosting.appearance = NSAppearance(named: .darkAqua)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("parity-panels.png"), options: .atomic)
    }

    /// Measure parity operations on a realistic ~130k-face sculpt in release mode.
    /// Run with `MERIDIAN_SCULPT_PARITY_BENCH=1 swift test -c release --filter SculptParityTests/testMeasureParitySpeed`.
    func testMeasureParitySpeed() throws {
        guard ProcessInfo.processInfo.environment["MERIDIAN_SCULPT_PARITY_BENCH"] == "1" else {
            throw XCTSkip("Set MERIDIAN_SCULPT_PARITY_BENCH=1")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        try send(session, #"{"op":"sculptCreate","name":"ball","form":{"kind":"sphere","radius":0.1},"resolution":64}"#)
        try send(session, #"{"op":"sculptRemesh","name":"ball","faces":130000,"symmetry":"x"}"#)
        let base = try XCTUnwrap(session.game.sculpt("ball"))
        func ms(_ label: String, runs: Int = 3, _ body: () throws -> Void) throws {
            var times: [Double] = []
            for _ in 0..<runs {
                let t0 = CFAbsoluteTimeGetCurrent()
                try body()
                times.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            }
            times.sort()
            print(String(format: "PARITY_BENCH %@ faces=%d median=%.2f ms runs=%@", label, base.faceCount, times[runs / 2],
                         times.map { String(format: "%.2f", $0) }.joined(separator: ",")))
        }
        try send(session, #"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","stroke":{"radius":0.02},"path":{"points":[[0.05,0,0.08],[0.06,0.02,0.07]]}}]}"#)
        let asym = try XCTUnwrap(session.game.sculpt("ball"))
        try ms("sculptSymmetrize") {
            var s = asym
            _ = try s.apply(SculptSymmetrize(axis: "x", keep: .positive))
        }
        let peg = ShapeRecipe(kind: "box", radius: 0.03, height: 0.06)
        let pegMesh = try peg.build()
        try ms("sculptForm.source.add") {
            let moved = try Sculpt.transformFormMeshes([pegMesh], position: V3(0, 0.08, 0), yaw: 0.2, scale: V3(repeating: 1))
            _ = try base.combined(with: moved, .add, VoxelRemeshOptions(project: 1, symmetry: "x", threads: 36), blend: 0.005)
        }
        let view = try base.sideView(.front, size: 384)
        var rgb = [UInt8](repeating: 255, count: 256 * 256 * 3)
        for y in 0..<256 {
            for x in 0..<256 {
                let u = (Float(x) + 0.5 - 128) / 96, v = (Float(y) + 0.5 - 128) / 80
                if u * u + v * v <= 1 { for c in 0..<3 { rgb[(y * 256 + x) * 3 + c] = 30 } }
            }
        }
        let pic = try Texture2D(data: HDRFrame.png(width: 256, height: 256, rgb: rgb), sRGB: false)
        try ms("sculptCompare.384") {
            _ = try Sculpt.compare(sculpt: base, to: pic, in: view, tolerance: 0.12, fit: true, most: 6)
        }
        try ms("sculptProbe.8") {
            var probes: [SculptProbe] = []
            for i in 0..<8 {
                let a = Float(i) * .pi / 4
                if let hit = base.raycast(from: V3(cosf(a), 0, sinf(a)), direction: V3(-cosf(a), 0, -sinf(a))) {
                    probes.append(base.probe(hit))
                }
            }
            _ = Sculpt.measureProbes(probes)
        }
        try ms("sculptSubdivide.1") {
            _ = try base.subdivided(levels: 1)
        }
        try ms("sculptRetopologize.2000") {
            _ = try base.retopologized(QuadRemeshOptions(quads: 2000, symmetry: "x"))
        }
    }
}
#endif
