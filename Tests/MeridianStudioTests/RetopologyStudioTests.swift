#if os(macOS)
import AppKit
@testable import Meridian
import XCTest
@testable import MeridianStudio

/// Drawing a cage in edit mode over a ball half a metre in radius, 2.5 m in front of the camera.
@MainActor private struct Easel {
    let editor: Editor
    let input: MeshEditInput
    let view: ViewRays

    init(edits: [PolyEdit] = [], target: Bool = true) throws {
        editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        var ball = ShapeRecipe(kind: "sphere")
        ball.radius = 0.5
        ball.segments = 48
        try editor.game.modelShape(ball, as: "ball")
        var cage = ShapeRecipe(kind: "polygons")
        cage.base = try PolyMesh(positions: [], faces: [])
        cage.edits = edits.isEmpty ? nil : edits
        cage.retopology = target ? RetopologyTarget(target: "ball") : nil
        try editor.game.modelShape(cage, as: "cage")
        try editor.game.upsert(Entity(id: "cage", mesh: "cage", position: D3(0, 1, -2.5)))
        editor.game.camera = Camera(position: D3(0, 1, 0), yaw: 0, pitch: 0)
        editor.choose(.entity("cage"))
        editor.enterMeshEdit()
        input = MeshEditInput(editor: editor)
        view = meshRays(editor)
    }

    private func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                         eventNumber: 0, clickCount: 1, pressure: 1))
    }

    func drag(_ path: [V2]) throws {
        _ = input.mouseDown(try mouse(.leftMouseDown), at: path[0], view: view)
        for p in path.dropFirst() { _ = input.mouseDragged(try mouse(.leftMouseDragged), at: p, view: view) }
        _ = input.mouseUp(try mouse(.leftMouseUp), at: path[path.count - 1], view: view)
    }

    func click(_ p: V2) throws { try drag([p]) }

    func key(_ code: UInt16, _ text: String) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                   context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
        _ = input.keyDown(event, view: view, flying: false)
    }

    /// Where an object-space point of the cage shows on screen.
    func screen(_ p: V3) throws -> V2 { try XCTUnwrap(view.project(D3(0, 1, -2.5) + D3(p))) }
}

final class RetopologyStudioTests: XCTestCase {
    @MainActor func testClicksDrawQuadsThatGoOnFromTheLastEdge() throws {
        let easel = try Easel(), editor = easel.editor
        let mode = try session(editor)
        XCTAssertEqual(mode.mesh.faceCount, 0)
        editor.runMeshTool("drawFace")
        XCTAssertNil(editor.message)
        XCTAssertNotNil(mode.retopology)
        for p in [V2(585, 385), V2(615, 385), V2(615, 415)] { try easel.click(p) }
        XCTAssertEqual(mode.retopology?.points.count, 3)
        XCTAssertTrue(mode.edits.isEmpty, "nothing is added before the fourth click")
        try easel.click(V2(585, 415))
        XCTAssertEqual(mode.edits.map(\.kind), ["drawFace"])
        XCTAssertEqual(editor.history.undo.count, 1)
        XCTAssertEqual(mode.mesh.faceCount, 1)
        XCTAssertEqual(mode.retopology?.points.count, 2, "the next quad starts from the last edge")
        for p in mode.mesh.positions { XCTAssertEqual(length(p), 0.5, accuracy: 4e-3, "corners lie on the ball") }
        XCTAssertGreaterThan(mode.mesh.faceNormal(0).z, 0.9, "the face looks back at the camera")

        // Two more clicks close the next quad of the strip, sharing an edge with the first.
        try easel.click(V2(585, 445))
        try easel.click(V2(615, 445))
        XCTAssertEqual(mode.edits.count, 2)
        XCTAssertEqual(mode.mesh.faceCount, 2)
        XCTAssertEqual(mode.mesh.vertexCount, 6)
        XCTAssertEqual(editor.history.undo.count, 2, "one undo step per quad")
        XCTAssertEqual(mode.mesh, try editor.game.shapePolygons("cage"))

        // A click near an open vertex lands exactly on it.
        try easel.key(53, "\u{1b}")
        XCTAssertEqual(mode.retopology?.points.count, 0)
        let corner = mode.mesh.positions[0], near = try easel.screen(corner) + V2(4, -3)
        try easel.click(near)
        XCTAssertEqual(mode.retopology?.points.first, corner)
        try easel.key(51, "\u{7f}")
        XCTAssertEqual(mode.retopology?.points.count, 0, "Delete takes the point back")

        // Three points and Return make a triangle.
        for p in [V2(640, 385), V2(670, 385), V2(655, 410)] { try easel.click(p) }
        try easel.key(36, "\r")
        XCTAssertEqual(mode.edits.count, 3)
        XCTAssertEqual(try editor.game.retopologyReport("cage").triangles, 1)

        editor.undo()
        XCTAssertEqual(try session(editor).edits.count, 2)
        try easel.key(53, "\u{1b}")
        XCTAssertNil(try session(editor).retopology, "Escape with nothing placed stops the tool")
    }

    @MainActor func testAStripADragAndAClickOnAnOpenEdge() throws {
        let easel = try Easel(), editor = easel.editor
        let mode = try session(editor)
        editor.runMeshTool("drawStrip")
        for p in [V2(560, 400), V2(600, 395), V2(640, 400)] { try easel.click(p) }
        try easel.key(36, "\r")
        XCTAssertEqual(mode.edits.map(\.kind), ["drawStrip"])
        XCTAssertGreaterThan(mode.mesh.faceCount, 3)
        XCTAssertTrue(mode.mesh.retopologyReport().allQuads)
        editor.endRetopologyDraw()

        // Dragging an open edge outward grows a row from it: the longest one, of a quad drawn larger than the strip's.
        editor.runMeshTool("drawFace")
        for p in [V2(570, 440), V2(630, 440), V2(630, 480), V2(570, 480)] { try easel.click(p) }
        try easel.key(53, "\u{1b}")
        XCTAssertEqual(mode.edits.count, 2)
        let mesh = mode.mesh
        func span(_ e: Int) throws -> (V2, V2) {
            let (a, b) = mesh.edgeVertices(e)
            return (try easel.screen(mesh.positions[a]), try easel.screen(mesh.positions[b]))
        }
        var longest = (edge: -1, length: Float(0))
        for e in 0..<mesh.edgeCount where mesh.isBoundary(edge: e) {
            let (a, b) = try span(e), d = b - a, size = (d * d).sum().squareRoot()
            if size > longest.length { longest = (e, size) }
        }
        let (a, b) = try span(longest.edge), start = (a + b) * 0.5
        let centre = (0..<4).reduce(V2.zero) { $0 + (try! easel.screen(mesh.positions[mesh.corners[mesh.face(mesh.faceCount - 1).lowerBound + $1]])) } / 4
        let away = start - centre, outward = away / (away * away).sum().squareRoot()
        let faces = mesh.faceCount
        try easel.drag([start, start + outward * 10, start + outward * 24])
        XCTAssertNil(editor.message, editor.message ?? "")
        XCTAssertEqual(mode.edits.last?.kind, "extendLoop")
        XCTAssertEqual(mode.mesh.faceCount, faces + 1)
        XCTAssertEqual(editor.history.undo.count, 3)

        // A ring of eight quads around a square hole; a click on the hole's edge fills it.
        let grid = (0...3).map { i in (0...3).map { j in V3(Float(i) * 0.08 - 0.12, Float(j) * 0.08 - 0.12, 0.6) } }
        var ring: [PolyEdit] = []
        for i in 0..<3 { for j in 0..<3 where !(i == 1 && j == 1) {
            var edit = PolyEdit(kind: "drawFace")
            edit.modifier.points = [grid[i][j], grid[i + 1][j], grid[i + 1][j + 1], grid[i][j + 1]]
            ring.append(edit)
        } }
        let holed = try Easel(edits: ring), cage = try session(holed.editor)
        XCTAssertEqual(cage.mesh.faceCount, 8)
        holed.editor.runMeshTool("drawFace")
        let inner = try XCTUnwrap((0..<cage.mesh.edgeCount).first { e in
            let (p, q) = cage.mesh.edgeVertices(e), mid = (cage.mesh.positions[p] + cage.mesh.positions[q]) * 0.5
            return cage.mesh.isBoundary(edge: e) && abs(mid.x) < 0.05 && abs(mid.y) < 0.05
        })
        let (p, q) = cage.mesh.edgeVertices(inner)
        try holed.click(try (holed.screen(cage.mesh.positions[p]) + holed.screen(cage.mesh.positions[q])) * 0.5)
        XCTAssertNil(holed.editor.message, holed.editor.message ?? "")
        XCTAssertEqual(cage.edits.last?.kind, "fillPatch")
        XCTAssertEqual(cage.mesh.faceCount, 9)

        // The relax brush is one entry per stroke.
        holed.editor.runMeshTool("relaxBrush")
        try holed.drag([V2(590, 400), V2(600, 400), V2(610, 400)])
        XCTAssertEqual(cage.edits.last?.kind, "relaxOnSurface")
        XCTAssertEqual(cage.edits.count, 10)
    }

    @MainActor func testTheTargetIsChosenInThePanelAndEveryToolNeedsIt() throws {
        let easel = try Easel(target: false), editor = easel.editor
        editor.runMeshTool("drawFace")
        XCTAssertNotNil(editor.message, "drawing needs a target")
        XCTAssertNil(try session(editor).retopology)
        XCTAssertTrue(editor.retopologyTargets().contains("ball"))
        XCTAssertFalse(editor.retopologyTargets().contains("cage"))
        XCTAssertNil(editor.retopologyStage())

        editor.message = nil
        editor.setMeshRetopology { $0 = RetopologyTarget(target: "ball", symmetry: "x") }
        XCTAssertEqual(editor.game.shapes["cage"]?.retopology, RetopologyTarget(target: "ball", symmetry: "x"))
        XCTAssertEqual(editor.history.undo.count, 1)
        editor.setMeshRetopology { $0?.offset = 0.01 }
        XCTAssertEqual(editor.game.shapes["cage"]?.retopology?.offset, 0.01)
        let stage = try XCTUnwrap(editor.retopologyStage())
        XCTAssertEqual(stage.entities["cage"]?.mesh, "ball", "edit mode shows the target in the cage's place")
        XCTAssertEqual(editor.game.entities["cage"]?.mesh, "cage", "the scene itself is untouched")
        _ = editor.presentedScene(aspect: 1.5)

        // A face drawn on the right is mirrored to the left.
        editor.runMeshTool("drawFace")
        for p in [V2(650, 385), V2(690, 385), V2(690, 425), V2(650, 425)] { try easel.click(p) }
        let mode = try session(editor)
        XCTAssertEqual(mode.mesh.faceCount, 2)
        XCTAssertEqual(editor.retopologyReport(mode)?.symmetric, true)

        // Tools that act on the selection: relax, then a row from open edges, then a fill.
        editor.runMeshTool("relaxOnSurface")
        XCTAssertEqual(mode.edits.last?.kind, "relaxOnSurface")
        editor.setMeshElement(.edge)
        XCTAssertTrue(editor.meshSelect(PolySelector(kind: "boundary")))
        editor.runMeshTool("extendLoop")
        XCTAssertNil(editor.message, editor.message ?? "")
        XCTAssertEqual(mode.edits.last?.kind, "extendLoop")
        XCTAssertNoThrow(try mode.edits.last!.validate())
        for kind in PolyEdit.retopologyKinds {
            XCTAssertFalse(PolyEdit(kind: kind).fields.isEmpty, kind)
            XCTAssertNotNil(PolyEdit.titles[kind], kind)
        }

        // Clearing keeps the edits; drawn points then stay where they were placed.
        let count = mode.edits.count
        editor.setMeshRetopology { $0 = nil }
        XCTAssertNil(editor.game.shapes["cage"]?.retopology)
        XCTAssertEqual(try session(editor).edits.count, count)
        XCTAssertNil(editor.retopologyStage())
    }

    @MainActor func testHeadCageStudioClickBenchmark() throws {
        guard ProcessInfo.processInfo.environment["MERIDIAN_STUDIO_BENCHMARK"] != nil else { return }
        struct Head: Decodable {
            struct Base: Decodable { var positions: [V3]; var faces: [[Int]]; var subdivide: Int }
            var base: Base
            var strokes: [SculptStroke]
        }
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixture = try JSONDecoder().decode(Head.self, from: Data(contentsOf: repo.appendingPathComponent("Tests/Fixtures/sculpt-head.json")))
        var sculpt = try Sculpt(PolyMesh(positions: fixture.base.positions, faces: fixture.base.faces), subdivide: fixture.base.subdivide)
        _ = try sculpt.apply(fixture.strokes)
        let head = try sculpt.polyMesh()
        var opts = QuadRemeshOptions(quads: 1200)
        opts.symmetry = "x"
        let baseCage = try head.quadRemeshed(opts)
        let stackJSON = [
            #"{"kind":"delete","select":{"kind":"nearest","element":"face","point":[0.035,-0.005,0.09],"count":16}}"#,
            #"{"kind":"delete","select":{"kind":"box","element":"face","low":[-0.03,-0.09,0.05],"high":[0.03,-0.068,0.2]}}"#,
            #"{"kind":"delete","select":{"kind":"box","element":"face","low":[-1,-1,-1],"high":[1,-0.165,1]}}"#,
            #"{"kind":"extendLoop","select":{"kind":"box","element":"edge","low":[0.005,-0.05,0],"high":[0.08,0.04,0.2]},"amount":0.012,"count":2}"#,
            #"{"kind":"extendLoop","select":{"kind":"box","element":"edge","low":[-0.05,-0.105,0.05],"high":[0.05,-0.058,0.2]},"amount":0.005}"#,
            #"{"kind":"extendLoop","select":{"kind":"box","element":"edge","low":[-1,-1,-1],"high":[1,-0.15,1]},"amount":0.025,"count":3}"#,
            #"{"kind":"fillPatch","point":[0.035,-0.005,0.09]}"#,
            #"{"kind":"fillPatch","point":[0,-0.079,0.11],"count":4}"#,
            #"{"kind":"relaxOnSurface","select":{"kind":"nearest","element":"vertex","point":[0.035,-0.005,0.09],"count":60},"count":20}"#,
            #"{"kind":"relaxOnSurface","select":{"kind":"nearest","element":"vertex","point":[0,-0.079,0.1],"count":60},"count":20}"#,
            #"{"kind":"relaxOnSurface","select":{"kind":"box","element":"vertex","low":[-1,-1,-1],"high":[1,-0.15,1]},"count":20}"#,
        ]
        let edits = try stackJSON.map { try JSONDecoder().decode(PolyEdit.self, from: Data($0.utf8)) }
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        var headRecipe = ShapeRecipe(kind: "polygons")
        headRecipe.base = head
        try editor.game.modelShape(headRecipe, as: "Head")
        var cageRecipe = ShapeRecipe(kind: "polygons")
        cageRecipe.base = baseCage
        cageRecipe.retopology = RetopologyTarget(target: "Head", symmetry: "x")
        cageRecipe.edits = edits
        try editor.game.modelShape(cageRecipe, as: "HeadCage")
        try editor.game.upsert(Entity(id: "HeadCage", mesh: "HeadCage", position: D3(0, 0, -1)))
        editor.choose(.entity("HeadCage"))
        editor.enterMeshEdit()
        func median(_ runs: Int = 5, _ work: () throws -> Void) rethrows -> Double {
            var times: [Double] = []
            for _ in 0..<runs {
                let t0 = Date()
                try work()
                times.append(Date().timeIntervalSince(t0))
            }
            return times.sorted()[runs / 2]
        }
        let extend = try JSONDecoder().decode(PolyEdit.self, from: Data(#"{"kind":"extendLoop","select":{"kind":"boundary"},"amount":0.008}"#.utf8))
        let fill = try JSONDecoder().decode(PolyEdit.self, from: Data(#"{"kind":"fillPatch","point":[0,-0.2,0]}"#.utf8))
        // Prime surface cache with one throwaway run, then measure a Studio click (applyMeshEdit) plus undo.
        XCTAssertTrue(editor.applyMeshEdit(extend))
        editor.undo()
        let tExtend = median {
            XCTAssertTrue(editor.applyMeshEdit(extend))
            editor.undo()
        }
        // Also measure the raw engine step alone (without Editor undo/modelShape digest overhead).
        let currentMesh = try session(editor).mesh
        let currentRecipe = try session(editor).recipe
        let inputs = try editor.game.modifierInputs(of: currentRecipe)
        let rawExtend = try median { _ = try currentMesh.applying(extend, inputs: inputs) }
        let rawNeck = try median { _ = try currentMesh.applying(fill, inputs: inputs) }
        // Verify undo and redo preserve exact saved scene bytes before timing the fresh clicks.
        let bytesBefore = try editor.game.save()
        var probe = extend; probe.amount = 0.00805
        XCTAssertTrue(editor.applyMeshEdit(probe))
        let bytesAfter = try editor.game.save()
        XCTAssertNotEqual(bytesAfter, bytesBefore)
        editor.undo()
        XCTAssertEqual(try editor.game.save(), bytesBefore, "undo restores the exact saved scene")
        editor.redo()
        XCTAssertEqual(try editor.game.save(), bytesAfter, "redo restores the exact saved scene")
        editor.undo()
        // Use distinct amounts so each click misses the final stack-cache entry (like a fresh user click).
        var extendTimes: [Double] = []
        for k in 1...5 {
            var e = extend; e.amount = 0.008 + Float(k) * 0.0001
            let t0 = Date()
            XCTAssertTrue(editor.applyMeshEdit(e))
            extendTimes.append(Date().timeIntervalSince(t0))
            editor.undo()
        }
        var fillTimes: [Double] = []
        for k in 1...5 {
            var e = fill; e.point = V3(0, -0.2 - Float(k) * 0.0001, 0)
            let t0 = Date()
            XCTAssertTrue(editor.applyMeshEdit(e))
            fillTimes.append(Date().timeIntervalSince(t0))
            editor.undo()
        }
        // Also measure inserting the mouth fill into the 11-entry head stack (step 7, on top of steps 0...6).
        editor.leaveMeshEdit()
        let beforeMouth = Array(edits.prefix(7))
        var mouthRecipe = cageRecipe; mouthRecipe.edits = beforeMouth
        try editor.game.modelShape(mouthRecipe, as: "HeadCage")
        editor.choose(.entity("HeadCage"))
        editor.enterMeshEdit()
        let mouthBase = try session(editor).mesh
        let mouthInputs = try editor.game.modifierInputs(of: try session(editor).recipe)
        let rawMouth = try median { _ = try mouthBase.applying(edits[7], inputs: mouthInputs) }
        var mouthTimes: [Double] = []
        for k in 1...5 {
            var e = edits[7]; e.point = V3(0, -0.079 - Float(k) * 0.0001, 0.11)
            let t0 = Date()
            XCTAssertTrue(editor.applyMeshEdit(e))
            mouthTimes.append(Date().timeIntervalSince(t0))
            editor.undo()
        }
        let medExtend = extendTimes.sorted()[2], medNeck = fillTimes.sorted()[2], medMouth = mouthTimes.sorted()[2]
        print(String(format: "studio-bench: raw extendLoop=%.2f ms | raw mouth=%.2f ms | raw neck=%.2f ms | cached extendLoop+undo=%.2f ms | fresh extendLoop click=%.2f ms (+%.2f ms) | fresh mouth fillPatch click=%.2f ms (+%.2f ms) | fresh neck fillPatch click=%.2f ms (+%.2f ms)",
                     rawExtend * 1000, rawMouth * 1000, rawNeck * 1000, tExtend * 1000,
                     medExtend * 1000, (medExtend - rawExtend) * 1000,
                     medMouth * 1000, (medMouth - rawMouth) * 1000,
                     medNeck * 1000, (medNeck - rawNeck) * 1000))
        XCTAssertLessThanOrEqual((medExtend - rawExtend) * 1000, 10.0, "extendLoop click overhead must stay within 10 ms")
        XCTAssertLessThanOrEqual((medMouth - rawMouth) * 1000, 10.0, "mouth fillPatch click overhead must stay within 10 ms")
        XCTAssertLessThanOrEqual((medNeck - rawNeck) * 1000, 10.0, "neck fillPatch click overhead must stay within 10 ms")

        // Restore the full cage and apply a fresh extendLoop click for a Studio window capture when requested.
        if let folder = ProcessInfo.processInfo.environment["MERIDIAN_STUDIO_PICTURES"] {
            editor.leaveMeshEdit()
            try editor.game.modelShape(cageRecipe, as: "HeadCage")
            editor.choose(.entity("HeadCage"))
            editor.enterMeshEdit()
            XCTAssertTrue(editor.applyMeshEdit(extend))
            editor.runMeshTool("drawFace")
            editor.game.camera = Camera(position: D3(0.16, -0.02, -0.58), yaw: -0.36, pitch: -0.02, fovY: 0.72, near: 0.01, far: 100)
            let dir = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let studio = try SculptModePictures.StudioWindow(editor)
            let url = dir.appendingPathComponent("studio-head-cage.png")
            try studio.capture(url)
            print("studio-picture: \(url.path)")
        }
    }

    @MainActor func testChangingOrSculptingTargetInvalidatesCacheAndRebuildsCage() throws {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        // Sculpt target with a cage referencing it.
        var ball = ShapeRecipe(kind: "sphere"); ball.radius = 0.5; ball.segments = 32
        let basePoly = try ball.polygons()
        var sculpt = try editor.game.createSculpt("Target", from: .polygons(basePoly), subdivide: 0, path: "Art/Models/Target.sculpt")
        var cage = ShapeRecipe(kind: "polygons")
        cage.base = try PolyMesh(positions: [], faces: [])
        cage.retopology = RetopologyTarget(target: "Target")
        try editor.game.modelShape(cage, as: "Cage")
        try editor.game.upsert(Entity(id: "Cage", mesh: "Cage", position: D3(0, 0, -2)))
        editor.choose(.entity("Cage"))
        editor.enterMeshEdit()
        var draw = PolyEdit(kind: "drawFace")
        draw.modifier.points = [V3(-0.08, -0.08, 0.8), V3(0.08, -0.08, 0.8), V3(0.08, 0.08, 0.8), V3(-0.08, 0.08, 0.8)]
        let beforeSave = try editor.game.save()
        XCTAssertTrue(editor.applyMeshEdit(draw))
        let afterSave = try editor.game.save()
        let beforeZ = try XCTUnwrap(editor.game.shapePolygons("Cage").positions.map(\.z).max())
        // Undo/redo through the compact .shape history record must match saved bytes exactly.
        editor.undo()
        XCTAssertEqual(try editor.game.save(), beforeSave)
        editor.redo()
        XCTAssertEqual(try editor.game.save(), afterSave)
        // Sculpt a clay stroke outward on +Z and verify the cage rebuilds onto the raised surface.
        let stroke = SculptStroke(.draw, BrushStroke(samples: [
            BrushSample(V3(0, 0, 0.5), normal: V3(0, 0, 1)),
            BrushSample(V3(0.02, 0, 0.5), normal: V3(0, 0, 1)),
        ], radius: 0.25, strength: 0.8))
        _ = try sculpt.apply([stroke])
        try editor.game.setSculpt(sculpt, named: "Target")
        let afterZ = try XCTUnwrap(editor.game.shapePolygons("Cage").positions.map(\.z).max())
        XCTAssertGreaterThan(afterZ, beforeZ + 0.02, "sculpting the target must invalidate the cached digest and rebuild the cage")
        // Verify PolyMesh.moving also invalidates the cached StackDigest on a shape target.
        let shifted = try basePoly.moving(basePoly.positions.map { $0 + V3(0, 0, 0.2) })
        XCTAssertNotEqual(StackDigest(basePoly), StackDigest(shifted))
        XCTAssertNotEqual(basePoly, shifted)
    }
}
#endif
