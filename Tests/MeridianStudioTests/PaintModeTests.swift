#if os(macOS)
import AppKit
import Meridian
import MeridianAgent
import SwiftUI
import XCTest
@testable import MeridianStudio

/// Paint mode in Studio and an agent working on the same documents: a pen
/// stream gives the bytes paintStrokes gives for the same strokes, strokes
/// and layer edits undo as tile swaps, an agent's strokes show up live, and
/// a reopened document continues as if it had never closed.
@MainActor final class PaintModeTests: XCTestCase {
    private var editor: Editor!
    private var agent: AgentSession!
    private let view = ViewRays(camera: Camera(), size: V2(800, 600))

    override func setUp() async throws {
        editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        try FileManager.default.createDirectory(at: editor.root, withIntermediateDirectories: true)
        agent = try AgentSession(workspace: editor.root)
    }

    override func tearDown() async throws {
        editor.leavePaintMode()
        try? FileManager.default.removeItem(at: editor.root)
    }

    @discardableResult private func call(_ line: String, file: StaticString = #filePath, line number: UInt = #line) throws -> [String: Any] {
        let reply = try agent.execute(Data(line.utf8))
        XCTAssertTrue(reply.ok, String(decoding: reply.response.prefix(900), as: UTF8.self), file: file, line: number)
        let object = try JSONSerialization.jsonObject(with: reply.response) as? [String: Any]
        return object?["result"] as? [String: Any] ?? [:]
    }

    private static func look(from eye: D3, at target: D3) -> Camera {
        let d = normalized(V3(target - eye))
        return Camera(position: eye, yaw: atan2f(d.x, -d.z), pitch: asinf(d.y))
    }

    private var rays: ViewRays { ViewRays(camera: editor.game.camera, size: view.size) }

    /// An object the agent built, placed in Studio's scene and selected.
    private func place(_ key: String, form: String, at position: D3 = D3(0, 0.5, 0)) throws {
        let result = try call(#"{"op":"generateForm","name":"\#(key)","form":\#(form),"resolution":32,"unwrap":true}"#)
        let path = try XCTUnwrap(result["path"] as? String)
        try editor.game.register(SceneAsset(kind: "model", path: path), as: key, assetRoot: editor.root)
        try editor.game.upsert(Entity(id: key, mesh: key, position: position))
        editor.game.camera = Self.look(from: position + D3(1.25, 0.95, 1.9), at: position)
        editor.choose(.entity(key))
    }

    private func crate() throws { try place("Crate", form: #"{"kind":"box","size":[1,1,1],"round":0.02}"#) }

    /// Open paint mode and make a document for the selected object.
    private func makeDocument(_ name: String, size: Int = 1024) throws -> OpenPaint {
        editor.enterPaintMode()
        XCTAssertNotNil(editor.painting)
        editor.changePaint {
            $0.draft.name = name
            $0.draft.size = size
            $0.draft.color = V3(0.32, 0.2, 0.11)
            $0.draft.roughness = 0.7
        }
        editor.createPaintDocument()
        XCTAssertNil(editor.message)
        return try XCTUnwrap(editor.openPaint)
    }

    /// View points along a path of world points, sampled as a pointer reports them.
    private func pointer(_ points: [D3], every pixels: Float = 3) -> [V2] {
        var result: [V2] = []
        for (a, b) in zip(points, points.dropFirst()) {
            guard let p = rays.project(a), let q = rays.project(b) else { continue }
            let n = max(1, Int(((q - p) * (q - p)).sum().squareRoot() / pixels))
            for i in 0..<n { result.append(p + (q - p) * (Float(i) / Float(n))) }
        }
        if let last = points.last.flatMap(rays.project) { result.append(last) }
        return result
    }

    /// Press, drag through every point and lift, with pressure rising then falling.
    private func pen(_ stream: [V2]) {
        guard let first = stream.first else { return }
        func pressure(_ i: Int) -> Float { 0.35 + 0.65 * sinf(Float.pi * Float(i) / Float(max(1, stream.count - 1))) }
        XCTAssertTrue(editor.paintPointerDown(first, view: rays, pressure: pressure(0), command: false, option: false))
        for (i, p) in stream.enumerated().dropFirst() { _ = editor.paintPointerDragged(p, view: rays, pressure: pressure(i)) }
        XCTAssertTrue(editor.paintPointerUp())
    }

    /// A zigzag over the front face that runs on over the top edge, across a UV seam.
    private var zigzag: [D3] {
        [D3(-0.38, 0.25, 0.5), D3(-0.2, 0.75, 0.5), D3(-0.02, 0.3, 0.5), D3(0.16, 0.8, 0.5), D3(0.3, 0.98, 0.5),
         D3(0.3, 1.0, 0.3), D3(0.1, 1.0, 0.05)]
    }

    func testPenStreamGivesTheBytesPaintStrokesGives() throws {
        try crate()
        let open = try makeDocument("Crate paint")
        let blank = open.canvas.maps()
        editor.changePaint {
            $0.brush.radius = 0.035
            $0.brush.strength = 0.6
            $0.brush.pressureRadius = 0.5
            $0.brush.color = V3(0.7, 0.05, 0.03)
            $0.brush.channels = [.color, .roughness]
            $0.brush.roughness = 0.25
        }
        pen(pointer(zigzag))
        let document = open.canvas.document
        let strokes = try XCTUnwrap(document.layer("Paint")?.strokes)
        XCTAssertEqual(strokes.count, 1)
        XCTAssertGreaterThan(strokes[0].brush.samples.count, 100, "every pointer report is a sample")
        let painted = open.canvas.maps()
        XCTAssertNotEqual(painted["color"], blank["color"])
        // What Studio wrote is what an agent reads.
        let saved = try XCTUnwrap(editor.readPaintFile(open.folder + "/paint.json", root: editor.root))
        XCTAssertEqual(saved, try document.encoded())

        // The same strokes, sent by an agent to a fresh document with the same settings.
        try call(#"{"op":"paintSurface","name":"Agent copy","source":"Crate","width":1024,"height":1024,"base":{"color":[0.32,0.2,0.11],"roughness":0.7,"metallic":0},"layers":[{"name":"Paint","kind":"paint"}]}"#)
        let sent = String(decoding: try JSONEncoder().encode(strokes), as: UTF8.self)
        try call(#"{"op":"paintStrokes","name":"Agent copy","layer":"Paint","strokes":\#(sent)}"#)
        let flattened = try call(#"{"op":"flattenPaint","name":"Agent copy"}"#)
        XCTAssertNotNil(flattened["maps"])
        for map in ["color", "normal", "orm"] {
            let written = try XCTUnwrap(editor.readPaintFile(try editor.paintFolder("Agent copy") + "/" + map + ".png", root: editor.root))
            XCTAssertEqual(written, painted[map], "\(map) from the pen and from paintStrokes")
        }
        let copy = try SurfacePaint.decode(try XCTUnwrap(editor.readPaintFile(try editor.paintFolder("Agent copy") + "/paint.json", root: editor.root)))
        XCTAssertEqual(copy.layers, document.layers)

        // The stroke is one undo step, put back by swapping tiles.
        XCTAssertEqual(editor.history.undo.last?.label, "Paint stroke")
        editor.undo()
        XCTAssertEqual(open.canvas.maps(), blank)
        XCTAssertEqual(open.canvas.document.layer("Paint")?.strokes ?? [], [])
        XCTAssertEqual(editor.readPaintFile(open.folder + "/paint.json", root: editor.root), try open.canvas.document.encoded())
        editor.redo()
        XCTAssertEqual(open.canvas.maps(), painted)
        try picture("seam-stroke", camera: Self.look(from: D3(0.9, 1.9, 1.3), at: D3(0, 0.85, 0.25)))
    }

    func testAgentAndPersonTakeTurnsOnOneDocument() throws {
        try crate()
        let open = try makeDocument("Turns")
        editor.changePaint { $0.brush.radius = 0.05; $0.brush.color = V3(0.05, 0.3, 0.7) }
        pen(pointer([D3(-0.3, 0.3, 0.5), D3(0.3, 0.3, 0.5)]))
        let first = open.canvas.maps()
        // The agent paints on the document Studio has open.
        try call(##"{"op":"paintStrokes","name":"Turns","layer":"Paint","strokes":[{"path":{"points":[[-0.3,-0.3,0.5],[0.3,-0.3,0.5]]},"brush":{"radius":0.05,"strength":1},"values":{"color":"#ffd000"}}]}"##)
        editor.syncPaint()
        XCTAssertEqual(editor.history.undo.last?.label, "Agent paint")
        XCTAssertEqual(open.canvas.document.layer("Paint")?.strokes?.count, 2)
        let yellow = try XCTUnwrap(open.canvas.shownValues(at: V3(0, -0.3, 0.5))?.color)
        XCTAssertGreaterThan(yellow.x, 0.6, "the agent's stroke is on the canvas")
        let afterAgent = open.canvas.maps()
        // Studio paints again, then undoes back through the agent's stroke.
        editor.changePaint { $0.brush.color = V3(0.8, 0.8, 0.8) }
        pen(pointer([D3(-0.3, 0.75, 0.5), D3(0.3, 0.75, 0.5)]))
        XCTAssertEqual(open.canvas.document.layer("Paint")?.strokes?.count, 3)
        editor.undo()
        XCTAssertEqual(open.canvas.maps(), afterAgent)
        editor.undo()
        XCTAssertEqual(open.canvas.maps(), first)
        XCTAssertEqual(open.canvas.document.layer("Paint")?.strokes?.count, 1)
        // The agent reads what Studio left on disk and carries on from there.
        let info = try call(#"{"op":"paintInfo","name":"Turns"}"#)
        let layers = try XCTUnwrap(info["layers"] as? [[String: Any]])
        XCTAssertEqual(layers.first?["strokes"] as? Int, 1)
        editor.syncPaint()
        XCTAssertEqual(editor.history.undo.last?.label, "Paint stroke", "nothing new on disk, no new step")
    }

    func testLayerEditsAreUndoableDocumentEdits() throws {
        try crate()
        let open = try makeDocument("Layers")
        let start = open.canvas.document
        editor.addPaintLayer(.fill)
        XCTAssertEqual(editor.painting?.layer, "Fill")
        editor.changePaintLayer("Fill", "Set opacity", coalesce: "opacity") { $0.opacity = 0.5 }
        editor.changePaintLayer("Fill", "Set opacity", coalesce: "opacity") { $0.opacity = 0.4 }
        XCTAssertEqual(editor.history.undo.filter { $0.label == "Set opacity" }.count, 1, "a slider drag is one step")
        editor.changePaintLayer("Fill", "Add mask") { $0.mask = PaintMask(base: 1, generators: [PaintMaskGenerator(kind: .curvature, radius: 0.03)]) }
        editor.addPaintLayer(.group)
        editor.dropPaintLayer("Fill", onto: "Group")
        XCTAssertEqual(open.canvas.document.layer("Group")?.layers?.map(\.name), ["Fill"])
        editor.renamePaintLayer("Fill", to: "Rust")
        editor.duplicatePaintLayer("Paint")
        XCTAssertNotNil(open.canvas.document.layer("Paint copy"))
        editor.deletePaintLayer("Paint copy")
        let edited = open.canvas.document
        let maps = open.canvas.maps()
        while editor.history.undo.last.map({ $0.label != "Add Fill" }) ?? false { editor.undo() }
        editor.undo()
        XCTAssertEqual(open.canvas.document, start)
        while editor.canRedo { editor.redo() }
        XCTAssertEqual(open.canvas.document, edited)
        XCTAssertEqual(open.canvas.maps(), maps)
    }

    func testReopenedDocumentContinuesAsIfNeverClosed() throws {
        try crate()
        let open = try makeDocument("Reopen", size: 512)
        editor.changePaint { $0.brush.radius = 0.06; $0.brush.color = V3(0.6, 0.6, 0.1) }
        pen(pointer([D3(-0.3, 0.3, 0.5), D3(0.2, 0.7, 0.5)]))
        let kept = open.canvas
        editor.savePaintCaches()
        editor.leavePaintMode()
        editor.paintBook.clear()
        XCTAssertNotNil(editor.readPaintFile(open.folder + "/" + SurfacePaintCanvas.cacheFile, root: editor.root))
        editor.enterPaintMode()
        let reopened = try XCTUnwrap(editor.openPaint)
        XCTAssertFalse(reopened.canvas === kept)
        XCTAssertEqual(reopened.canvas.maps(), kept.maps())
        pen(pointer([D3(0.3, 0.3, 0.5), D3(-0.2, 0.6, 0.5)]))
        // The canvas that never closed takes the same stroke.
        let stroke = try XCTUnwrap(reopened.canvas.document.layer("Paint")?.strokes?.last)
        try kept.paint([stroke], layer: "Paint")
        XCTAssertEqual(reopened.canvas.maps(), kept.maps())
        XCTAssertEqual(try reopened.canvas.document.encoded(), try kept.document.encoded())
    }

    func testMirroredStrokesRingsAndOneChannelViews() throws {
        try place("Head", form: #"{"kind":"sphere","radius":0.5}"#, at: D3(0, 1, 0))
        editor.game.camera = Self.look(from: D3(0, 1.15, 2.2), at: D3(0, 1, 0))
        let open = try makeDocument("Face")
        editor.changePaint {
            $0.brush.mirror = ["x"]
            $0.brush.radius = 0.06
            $0.brush.hardness = 0.8
            $0.brush.color = V3(0.02, 0.02, 0.03)
            $0.brush.channels = [.color, .roughness]
            $0.brush.roughness = 0.1
        }
        // One eye; the mirror paints the other.
        pen(pointer([D3(0.17, 1.13, 0.47), D3(0.19, 1.14, 0.46)]))
        let left = try XCTUnwrap(open.canvas.shownValues(at: V3(-0.18, 0.135, 0.465))?.color)
        let right = try XCTUnwrap(open.canvas.shownValues(at: V3(0.18, 0.135, 0.465))?.color)
        XCTAssertLessThan(left.x, 0.2, "the mirrored dab darkens the base of 0.32")
        XCTAssertEqual(left.x, right.x, accuracy: 0.01, "both eyes alike")
        // A mouth.
        editor.changePaint { $0.brush.radius = 0.025; $0.brush.color = V3(0.5, 0.05, 0.06) }
        pen(pointer([D3(-0.16, 0.85, 0.44), D3(0, 0.8, 0.47)]))
        // The ring and its mirror image lie on the surface under the pointer.
        let middle = try XCTUnwrap(rays.project(D3(0.2, 1.0, 0.46)))
        XCTAssertTrue(editor.paintPointerMoved(middle, view: rays))
        _ = editor.presentedScene(aspect: 4 / 3)
        let display = try XCTUnwrap(editor.game.modelingDisplay(for: "Head"))
        XCTAssertEqual(display.rings.count, 2)
        XCTAssertEqual(display.planes.count, 1)
        XCTAssertEqual(display.rings[0].point.x, -display.rings[1].point.x, accuracy: 1e-5)
        try picture("face-mirrored")
        editor.changePaint { $0.shown = .roughness }
        open.display.show(.roughness)
        XCTAssertNotNil(open.display.look.flat)
        try picture("face-roughness")
        editor.changePaint { $0.shown = nil }
        open.display.show(nil)
    }

    func testWornCratePanelAndPictures() throws {
        try crate()
        let open = try makeDocument("Worn crate")
        // Painted planks, then a fill of bare metal showing on the edges through a generated mask.
        editor.changePaint { $0.brush.radius = 0.03; $0.brush.color = V3(0.18, 0.1, 0.05); $0.brush.strength = 0.8 }
        for y in stride(from: Float(0.2), through: 0.8, by: 0.2) { pen(pointer([D3(-0.48, Double(y), 0.5), D3(0.48, Double(y), 0.5)])) }
        editor.addPaintLayer(.fill)
        editor.changePaintLayer("Fill", "Metal") {
            $0.fill = PaintFill(values: PaintValues(color: V3(0.55, 0.55, 0.57), roughness: 0.3, metallic: 1))
            $0.mask = PaintMask(base: 0, generators: [
                PaintMaskGenerator(kind: .curvature, radius: 0.04, levels: V2(0.05, 0.3), combine: .add),
                PaintMaskGenerator(kind: .noise, scale: 9, levels: V2(0.3, 0.7)),
            ])
        }
        editor.renamePaintLayer("Fill", to: "Worn edges")
        // Scratches painted on the mask.
        editor.changePaint { $0.layer = "Worn edges"; $0.onMask = true; $0.brush.radius = 0.012; $0.brush.maskValue = 1 }
        pen(pointer([D3(-0.3, 0.45, 0.5), D3(0.1, 0.55, 0.5), D3(0.35, 0.4, 0.5)]))
        XCTAssertEqual(open.canvas.document.layer("Worn edges")?.mask?.strokes?.count, 1)
        try picture("crate-worn")
        let hover = try XCTUnwrap(rays.project(D3(0.1, 0.6, 0.5)))
        _ = editor.paintPointerMoved(hover, view: rays)
        try layout("panel-layout")
        editor.changePaint { $0.shown = .mask("Worn edges") }
        open.display.show(.mask("Worn edges"))
        try picture("crate-mask")
        // Metallic here equals the mask, since the worn layer alone is metal; roughness shows both layers.
        editor.changePaint { $0.shown = .roughness }
        open.display.show(.roughness)
        try picture("crate-roughness")
    }

    func testBoxBlendParityAndProjectionReset() throws {
        try crate()
        let open = try makeDocument("Blend crate", size: 256)
        editor.addPaintLayer(.fill)
        editor.changePaint { $0.layer = "Fill" }
        editor.changePaintLayer("Fill", "Box blend") {
            $0.fill = PaintFill(values: PaintValues(color: V3(0.5, 0.35, 0.2)), projection: .box, blend: 0.25)
        }
        XCTAssertEqual(open.canvas.document.layer("Fill")?.fill?.blend, 0.25)
        // Host the paint panel with the box blend slider visible.
        let panel = NSHostingView(rootView: PaintModePanel(editor: editor).frame(width: 295, height: 900))
        panel.frame.size = CGSize(width: 295, height: 900)
        panel.layoutSubtreeIfNeeded()
        let jsonURL = editor.root.appendingPathComponent("@textures/Blend crate/paint.json")
        let saved = try String(contentsOf: jsonURL, encoding: .utf8)
        XCTAssertTrue(saved.contains("\"blend\""), saved)
        // Switching projection away from box clears blend so paint.json stays valid and omits it.
        editor.changePaintLayer("Fill", "Fill projection") {
            $0.fill?.projection = .uv
            if $0.fill?.projection != .box { $0.fill?.blend = nil }
        }
        XCTAssertNil(editor.message)
        XCTAssertNil(open.canvas.document.layer("Fill")?.fill?.blend)
        XCTAssertFalse(try String(contentsOf: jsonURL, encoding: .utf8).contains("\"blend\""))
        // Undo brings box projection and blend back.
        editor.undo()
        XCTAssertEqual(open.canvas.document.layer("Fill")?.fill?.projection, .box)
        XCTAssertEqual(open.canvas.document.layer("Fill")?.fill?.blend, 0.25)
    }

    // MARK: Pictures

    private var folder: URL? {
        ProcessInfo.processInfo.environment["MERIDIAN_PAINT_PICTURES"].map { URL(fileURLWithPath: $0) }
    }

    func testPaintThroughAndDotsBrushOptions() throws {
        try crate()
        let open = try makeDocument("Options paint", size: 256)
        // Default brush omits optional fields so saved strokes stay byte-identical.
        let defaultStroke = try XCTUnwrap(editor.painting?.brush.stroke(clone: nil, mask: false))
        XCTAssertNil(defaultStroke.paintThrough)
        XCTAssertNil(defaultStroke.depth)
        XCTAssertNil(defaultStroke.dots)

        // Enabling paintThrough and depth sets both; depth 0 stays nil (auto 2 * radius).
        editor.changePaint {
            $0.brush.paintThrough = true
            $0.brush.depth = 0
        }
        let autoDepth = try XCTUnwrap(editor.painting?.brush.stroke(clone: nil, mask: false))
        XCTAssertEqual(autoDepth.paintThrough, true)
        XCTAssertNil(autoDepth.depth)

        editor.changePaint {
            $0.brush.depth = 0.04
            $0.brush.dots = true
            $0.brush.radius = 0.0625
            $0.brush.spacing = 4 // exact 0.25 m between dots
            $0.brush.color = V3(1, 0, 0)
            $0.brush.strength = 1
            $0.brush.falloff = .constant
        }
        let configured = try XCTUnwrap(editor.painting?.brush.stroke(clone: nil, mask: false))
        XCTAssertEqual(configured.paintThrough, true)
        XCTAssertEqual(configured.depth, 0.04)
        XCTAssertEqual(configured.dots, true)

        // Dragging along a 0.5625 m line with radius 0.0625, spacing 4 (step 0.25 m) records only 3 spaced dots.
        let n = V3(0, 0, 1)
        editor.beginPaintStroke(at: PaintHit(point: V3(-0.25, 0, 0.5), normal: n), pressure: 1)
        for i in 1...18 {
            editor.continuePaintStroke(at: PaintHit(point: V3(-0.25 + Float(i) * 0.03125, 0, 0.5), normal: n), pressure: 1)
        }
        editor.endPaintStroke()
        let recorded = try XCTUnwrap(open.canvas.document.layer("Paint")?.strokes?.last)
        XCTAssertEqual(recorded.dots, true)
        XCTAssertEqual(recorded.paintThrough, true)
        XCTAssertEqual(recorded.depth, 0.04)
        XCTAssertEqual(recorded.brush.samples.count, 3)
        XCTAssertEqual(recorded.brush.samples[0].position.x, -0.25, accuracy: 1e-4)
        XCTAssertEqual(recorded.brush.samples[1].position.x, 0.0, accuracy: 1e-4)
        XCTAssertEqual(recorded.brush.samples[2].position.x, 0.25, accuracy: 1e-4)

        // Studio's paintThrough produces the exact same bytes as paintStrokes for the same stroke.
        let studioMaps = open.canvas.maps()
        try call(#"{"op":"paintSurface","name":"Options agent","source":"Crate","width":256,"height":256,"base":{"color":[0.32,0.2,0.11],"roughness":0.7,"metallic":0},"layers":[{"name":"Paint","kind":"paint"}]}"#)
        let sent = String(decoding: try JSONEncoder().encode([recorded]), as: UTF8.self)
        try call(#"{"op":"paintStrokes","name":"Options agent","layer":"Paint","strokes":\#(sent)}"#)
        _ = try call(#"{"op":"flattenPaint","name":"Options agent"}"#)
        for map in ["color", "normal", "orm"] {
            let written = try XCTUnwrap(editor.readPaintFile(try editor.paintFolder("Options agent") + "/" + map + ".png", root: editor.root))
            XCTAssertEqual(written, studioMaps[map], "paintThrough \(map) differs between Studio and agent")
        }

        // Also check paintThrough across both faces of a thin fin between Studio and agent.
        editor.leavePaintMode()
        try place("Fin", form: #"{"kind":"box","size":[0.02,0.2,0.2]}"#, at: D3(0, 0.5, 0))
        let finOpen = try makeDocument("Fin studio", size: 256)
        editor.changePaint {
            $0.brush.paintThrough = true
            $0.brush.depth = 0.04
            $0.brush.dots = false
            $0.brush.radius = 0.03
            $0.brush.color = V3(0.9, 0.1, 0.1)
            $0.brush.strength = 1
            $0.brush.falloff = .constant
        }
        editor.beginPaintStroke(at: PaintHit(point: V3(0.01, 0, 0), normal: V3(1, 0, 0)), pressure: 1)
        editor.endPaintStroke()
        let finStroke = try XCTUnwrap(finOpen.canvas.document.layer("Paint")?.strokes?.last)
        let finStudioMaps = finOpen.canvas.maps()
        try call(#"{"op":"paintSurface","name":"Fin agent","source":"Fin","width":256,"height":256,"base":{"color":[0.32,0.2,0.11],"roughness":0.7,"metallic":0},"layers":[{"name":"Paint","kind":"paint"}]}"#)
        let finSent = String(decoding: try JSONEncoder().encode([finStroke]), as: UTF8.self)
        try call(#"{"op":"paintStrokes","name":"Fin agent","layer":"Paint","strokes":\#(finSent)}"#)
        _ = try call(#"{"op":"flattenPaint","name":"Fin agent"}"#)
        for map in ["color", "normal", "orm"] {
            let written = try XCTUnwrap(editor.readPaintFile(try editor.paintFolder("Fin agent") + "/" + map + ".png", root: editor.root))
            XCTAssertEqual(written, finStudioMaps[map], "thin-fin paintThrough \(map) differs between Studio and agent")
        }
        let back = try XCTUnwrap(finOpen.canvas.shownValues(at: V3(-0.01, 0, 0))?.color)
        XCTAssertGreaterThan(back.x, 0.8, "thin fin back face painted from Studio")
    }

    private func render(width: Int, height: Int, camera: Camera? = nil) throws -> NSBitmapImageRep {
        let saved = editor.game.camera
        if let camera { editor.game.camera = camera }
        defer { editor.game.camera = saved }
        let settings = try RenderSettings(width: width, height: height)
        let frame = SoftwareRenderer().render(editor.presentedScene(aspect: Float(width) / Float(height)), settings: settings)
        let bytes = frame.rgba8(settings: settings)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                    bytesPerRow: width * 4, bitsPerPixel: 32))
        bytes.withUnsafeBufferPointer { bitmap.bitmapData?.update(from: $0.baseAddress!, count: bytes.count) }
        return bitmap
    }

    private func picture(_ name: String, camera: Camera? = nil) throws {
        guard let folder else { return }
        let bitmap = try render(width: 800, height: 600, camera: camera)
        try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
    }

    /// The viewport and the paint panel side by side at 1440 × 900.
    private func layout(_ name: String) throws {
        guard let folder else { return }
        let viewport = try render(width: 1145, height: 900)
        let panel = NSHostingView(rootView: PaintModePanel(editor: editor).font(.system(size: 12)).frame(width: 295, height: 900)
            .background(Ink.surface).foregroundStyle(Ink.text))
        // Studio's window is dark.
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.frame.size = CGSize(width: 295, height: 900)
        panel.layoutSubtreeIfNeeded()
        let side = try XCTUnwrap(panel.bitmapImageRepForCachingDisplay(in: panel.bounds))
        panel.cacheDisplay(in: panel.bounds, to: side)
        let image = NSImage(size: NSSize(width: 1440, height: 900), flipped: false) { _ in
            viewport.draw(in: NSRect(x: 0, y: 0, width: 1145, height: 900))
            side.draw(in: NSRect(x: 1145, y: 0, width: 295, height: 900))
            return true
        }
        let png = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]))
        try png.write(to: folder.appendingPathComponent(name + ".png"))
    }
}
#endif
