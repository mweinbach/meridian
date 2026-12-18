#if os(macOS)
import AppKit
import Foundation
import Meridian
import SwiftUI
import XCTest
@testable import MeridianStudio

final class SculptUXPolishStudioTests: XCTestCase {
    private static func scaledEditor(scale: V3 = V3(1, 3, 0.5), levels: Int = 2) throws -> (Editor, ViewRays) {
        try MainActor.assumeIsolated {
            let editor = try Editor(url: nil, audioEnabled: false)
            try editor.newScene(.blank)
            editor.game.camera = Camera(position: D3(0, 0, 7), yaw: 0, pitch: 0)
            editor.create("sphere")
            editor.modify {
                $0.position = .zero
                $0.scale = scale
            }
            editor.sculptThis(subdivide: levels)
            let view = ViewRays(camera: editor.game.camera, size: V2(800, 600))
            return (editor, view)
        }
    }

    @MainActor func testNonUniformScaleRingMatchesTouchedVertices() throws {
        let scale = V3(1, 3, 0.5)
        let (editor, view) = try Self.scaledEditor(scale: scale, levels: 2)
        let name = try XCTUnwrap(editor.sculptMode?.name)
        let entityId = try XCTUnwrap(editor.sculptMode?.entity)
        editor.changeSculptMode {
            $0.radius = 0.25
            $0.tool = .brush(.draw)
            var s = $0.settings(.draw)
            s.strength = 0.8
            $0.brushes[.draw] = s
        }
        let before = try XCTUnwrap(editor.game.sculpt(name))
        let center = V2(400, 300)
        XCTAssertTrue(editor.sculptPointerMoved(center, view: view))
        editor.showSculptMode(in: editor.game)
        let display = try XCTUnwrap(editor.game.modelingDisplay(for: entityId))
        let ring = try XCTUnwrap(display.rings.first)
        XCTAssertTrue(ring.objectSpace)
        XCTAssertEqual(ring.radius, 0.25, accuracy: 1e-6)

        // Compare vertices the drawn object-space ring covers against a single dab stroke at the same pixel.
        let hit = try XCTUnwrap(editor.sculptHit(center, view: view))
        XCTAssertEqual(length(ring.point - hit.position), 0, accuracy: 1e-4)
        var insideRing = Set<Int>()
        for v in 0..<before.vertexCount {
            let pObj = before.position(v)
            let nObj = before.normal(v)
            if length(pObj - ring.point) < ring.radius && dot(nObj, ring.normal) > -0.25 {
                // Verify screen-space mapping through view and back keeps the exact same object-space distance.
                if let px = view.project(editor.sculptWorldPoint(pObj)) {
                    let ray = editor.sculptRay(px, view: view)
                    let t = dot(pObj - ray.origin, ray.direction)
                    let mappedBack = ray.origin + ray.direction * t
                    XCTAssertEqual(length(mappedBack - pObj), 0, accuracy: 1e-3)
                }
                insideRing.insert(v)
            }
        }
        XCTAssertGreaterThan(insideRing.count, 10)

        XCTAssertTrue(editor.sculptPointerDown(center, view: view, keys: []))
        XCTAssertTrue(editor.sculptPointerUp(center, view: view))
        let after = try XCTUnwrap(editor.game.sculpt(name))
        var touched = Set<Int>()
        for v in 0..<before.vertexCount where after.position(v) != before.position(v) {
            touched.insert(v)
        }
        XCTAssertEqual(touched, insideRing)

        // Lasso mask lens includes non-uniform scale and projects to match view.project.
        let lens = editor.sculptLens(for: view)
        XCTAssertEqual(lens.scale, scale)
        let projected = try XCTUnwrap(lens.project(V3(0.3, 0.5, 0.2)))
        let expected = try XCTUnwrap(view.project(editor.sculptWorldPoint(V3(0.3, 0.5, 0.2)))) / view.size
        XCTAssertEqual(projected.x, expected.x, accuracy: 1e-3)
        XCTAssertEqual(projected.y, expected.y, accuracy: 1e-3)

        // Turn gizmo rotates in scaled space without shearing.
        editor.changeSculptMode { $0.tool = .transform }
        let handles = try XCTUnwrap(editor.sculptHandles(view: view))
        let from = handles.center + V2(96, 0)
        let to = handles.center + V2(0, -96)
        let t = editor.gizmoTransform(.turn, from: from, to: to, view: view)
        XCTAssertEqual(t.spaceScale, scale)
    }

    @MainActor func testSculptThisFromModelPreservesMaterialsInStudio() throws {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        let left = try ShapeRecipe(kind: "box", radius: 0.4, height: 0.8).build()
        let right = Mesh(vertices: left.vertices.map { Vertex(position: $0.position + V3(1.4, 0, 0), normal: $0.normal, uv: $0.uv) },
                         indices: left.indices)
        let model = Model(parts: [
            Model.Part(mesh: left, material: Material(color: V3(0.9, 0.1, 0.1)), materialName: "Red"),
            Model.Part(mesh: right, material: Material(color: V3(0.1, 0.2, 0.9)), materialName: "Blue"),
        ])
        _ = editor.game.register(model: model, as: "two")
        try editor.game.upsert(Entity(id: "prop", mesh: "two", position: .zero))
        editor.choose(.entity("prop"))

        editor.sculptThis(subdivide: 1)
        let sculptName = try XCTUnwrap(editor.sculptMode?.name)
        let bench = try XCTUnwrap(editor.sculptBench)
        XCTAssertEqual(bench.partLives.count, 2)
        XCTAssertEqual(editor.game.sculptMaterials(sculptName).count, 2)

        // Switching to Scene shading while sculpting draws both live parts with their own materials.
        editor.modelingView.shading = .scene
        editor.showSculptMode(in: editor.game)
        let drawsWhileSculpting = editor.game.scene(indirect: false).draws
        XCTAssertEqual(drawsWhileSculpting.count, 2)
        XCTAssertEqual(drawsWhileSculpting[0].material.color.x, 0.9, accuracy: 1e-4)
        XCTAssertEqual(drawsWhileSculpting[1].material.color.z, 0.9, accuracy: 1e-4)

        // Leaving sculpt mode keeps materials intact.
        editor.leaveSculptMode()
        let drawsAfter = editor.game.scene(indirect: false).draws
        XCTAssertEqual(drawsAfter.count, 2)
        XCTAssertEqual(drawsAfter[0].material.color.x, 0.9, accuracy: 1e-4)
        XCTAssertEqual(drawsAfter[1].material.color.z, 0.9, accuracy: 1e-4)
    }

    @MainActor func testPenTiltAndRotationReplayByteForByte() throws {
        let (editor, view) = try SculptModeTests.sculptEditor(levels: 2)
        let name = try XCTUnwrap(editor.sculptMode?.name)
        let initial = try XCTUnwrap(editor.game.sculpt(name))
        editor.changeSculptMode {
            $0.radius = 0.3
            $0.tool = .brush(.draw)
        }
        XCTAssertTrue(editor.sculptPointerDown(V2(400, 300), view: view, keys: [], pressure: 0.7, tilt: V2(0.8, -0.3), rotation: 0.5))
        XCTAssertTrue(editor.sculptPointerDragged(V2(430, 300), view: view, pressure: 0.9, tilt: V2(0.4, 0.2), rotation: 0.7))
        XCTAssertTrue(editor.sculptPointerUp(V2(430, 300), view: view))

        var sculpted = try XCTUnwrap(editor.game.sculpt(name))
        guard case .sculpt(let step)? = editor.history.undo.last?.change,
              case .stroke(let recorded) = step.action else {
            return XCTFail("Expected recorded sculpt stroke")
        }
        XCTAssertNotNil(recorded.stroke.samples.first?.tilt)
        XCTAssertNotNil(recorded.stroke.samples.first?.rotation)

        var replayed = initial
        try replayed.apply(recorded)
        XCTAssertEqual(sculpted.contentKey(), replayed.contentKey())
    }

    @MainActor func testSculptUndoBudgetDropsOldestAndNotifiesUser() throws {
        // Default budget is 1 GiB.
        XCTAssertEqual(History.sculptBudget, 1 << 30)

        let (editor, _) = try SculptModeTests.sculptEditor(levels: 2)
        let name = try XCTUnwrap(editor.sculptMode?.name)
        editor.changeSculptMode { $0.radius = 0.35 }

        // Measure one stroke's footprint so we can set a tight budget holding ~3 steps.
        func layStroke(_ x: Float) throws {
            let stroke = SculptStroke(.draw, BrushStroke(samples: [BrushSample(V3(x, 0, sqrtf(max(0.01, 1 - x * x))))], radius: 0.35, strength: 0.8))
            try editor.applySculptStroke(stroke, to: name)
        }
        try layStroke(-0.6)
        let sampleFootprint = editor.history.undo.last?.footprint ?? 0
        XCTAssertGreaterThan(sampleFootprint, 0)
        let budget = sampleFootprint * 3
        editor.updateHistory { $0.sculptBudget = budget }
        XCTAssertNil(editor.historyNotice)

        var keysByLabel: [String: String] = [:]
        var cur = try XCTUnwrap(editor.game.sculpt(name))
        keysByLabel["s0"] = cur.contentKey()
        for i in 1..<8 {
            if i == 1 { editor.updateHistory { $0.setCheckpoint("old", for: name) } }
            try layStroke(-0.6 + Float(i) * 0.16)
            cur = try XCTUnwrap(editor.game.sculpt(name))
            keysByLabel["s\(i)"] = cur.contentKey()
        }

        XCTAssertLessThanOrEqual(editor.history.sculptFootprint, budget)
        XCTAssertGreaterThan(editor.history.droppedSculptSteps, 0)
        XCTAssertNotNil(editor.historyNotice)
        XCTAssertNil(editor.history.checkpoint("old", for: name))

        // Undo every kept step and redo back to the newest state.
        let newestKey = keysByLabel["s7"]!
        let keptCount = editor.history.undo.count
        XCTAssertGreaterThanOrEqual(keptCount, 1)
        var seenUndoKeys: [String] = [newestKey]
        for _ in 0..<keptCount {
            editor.undo()
            var s = try XCTUnwrap(editor.game.sculpt(name))
            seenUndoKeys.append(s.contentKey())
        }
        XCTAssertEqual(Set(seenUndoKeys).count, keptCount + 1)
        for _ in 0..<keptCount { editor.redo() }
        var afterRedo = try XCTUnwrap(editor.game.sculpt(name))
        XCTAssertEqual(afterRedo.contentKey(), newestKey)

        // Direct 1 GiB default-budget check using CoW-shared swap steps (fast, tiny RAM).
        var bigHistory = History()
        let shared = try XCTUnwrap(editor.game.sculpt(name))
        // Construct a single Sculpt with many vertices (subdivide level 4) once and reuse it in swaps.
        let dense = try Sculpt(Mesh.cube()).subdivided(levels: 4) // 24,578 verts -> ~2.36 MB per swap
        let step = SculptStep(name: "d", edit: .swap(before: dense, after: dense), action: .subdivide(0))
        let state = editor.editorState
        let needed = (History.sculptBudget / max(1, step.footprint)) + 5
        for i in 0..<needed {
            bigHistory.push(HistoryRecord(label: "swap \(i)", change: .sculpt(step), before: state, after: state, coalesce: nil, time: Date()))
        }
        XCTAssertLessThanOrEqual(bigHistory.sculptFootprint, History.sculptBudget)
        XCTAssertGreaterThan(bigHistory.droppedSculptSteps, 0)
        _ = shared
    }

    @MainActor func testInspectorPlacesGeometryRightAfterTransform() throws {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        editor.create("sphere")
        editor.modify { $0.position = .zero }
        let hosting = NSHostingView(rootView: Inspector(editor: editor).frame(width: 295, height: 1400))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 295, height: 1400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 295, height: 1400)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        hosting.layoutSubtreeIfNeeded()

        func controlScreenY(matching: (NSView) -> Bool) -> CGFloat? {
            var stack: [NSView] = [hosting]
            while let v = stack.popLast() {
                if matching(v), v.bounds.height > 0 {
                    let inWin = v.convert(NSPoint(x: 0, y: v.bounds.midY), to: nil)
                    return window.convertPoint(toScreen: inWin).y
                }
                stack.append(contentsOf: v.subviews)
            }
            return nil
        }
        // In macOS screen coordinates, larger y is higher on screen.
        let transformY = try XCTUnwrap(controlScreenY { ($0 as? NSTextField)?.accessibilityLabel() == "Scale X" })
        let geometryY = try XCTUnwrap(controlScreenY { ($0 as? NSTextField)?.accessibilityLabel() == "Radius · m" })
        let materialY = try XCTUnwrap(controlScreenY { ($0 as? NSTextField)?.accessibilityLabel() == "Emission · linear RGB R" })
        XCTAssertGreaterThan(transformY, geometryY)
        XCTAssertGreaterThan(geometryY, materialY)
    }

    @MainActor func testNumberFieldSizesToValueWithoutTruncating() {
        let wShort = NumberField.sliderWidth(for: 0.5)
        let wSmall = NumberField.sliderWidth(for: 0.000734)
        let wTiny = NumberField.sliderWidth(for: 0.0000125)
        XCTAssertGreaterThanOrEqual(wSmall, wShort)
        XCTAssertGreaterThanOrEqual(wSmall, NumberField.preferredWidth(for: "0.000734"))
        XCTAssertGreaterThanOrEqual(wTiny, NumberField.preferredWidth(for: "0.0000125"))
        XCTAssertLessThanOrEqual(NumberField.sliderWidth(for: 123456.7890123), 108)
    }

    @MainActor func testCaptureUXPolishPictures() throws {
        guard let folder = ProcessInfo.processInfo.environment["MERIDIAN_UX_POLISH_PICTURES"] else {
            throw XCTSkip("Set MERIDIAN_UX_POLISH_PICTURES to a folder")
        }
        let out = URL(fileURLWithPath: folder)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        // 1. Inspector order (Transform -> Geometry -> Material) on a sphere.
        do {
            let editor = try Editor(url: nil, audioEnabled: false)
            try editor.newScene(.blank)
            editor.create("sphere")
            editor.modify { $0.position = .zero }
            editor.game.camera = Camera(position: D3(0, 0, 3.5), yaw: 0, pitch: 0)
            let win = try SculptModePictures.StudioWindow(editor)
            try win.capture(out.appendingPathComponent("inspector-order.png"))
        }

        // 2. Scaled-object brush ring on (1, 3, 0.5).
        do {
            let editor = try Editor(url: nil, audioEnabled: false)
            try editor.newScene(.blank)
            editor.create("sphere")
            editor.modify {
                $0.position = .zero
                $0.scale = V3(1, 3, 0.5)
            }
            editor.game.camera = Camera(position: D3(0, 0, 7.5), yaw: 0, pitch: 0)
            editor.sculptThis(subdivide: 2)
            editor.changeSculptMode {
                $0.radius = 0.32
                $0.tool = .brush(.draw)
            }
            let win = try SculptModePictures.StudioWindow(editor)
            let center = V2(Float(editor.viewport!.bounds.midX), Float(editor.viewport!.bounds.midY))
            _ = editor.sculptPointerMoved(center, view: win.view)
            editor.viewport?.refreshGuides()
            try win.capture(out.appendingPathComponent("scaled-ring.png"))
        }

        // 3. Measure readout with near-zero coordinates and 4. Number field showing 0.000734.
        do {
            let editor = try Editor(url: nil, audioEnabled: false)
            try editor.newScene(.blank)
            editor.create("sphere")
            editor.modify { $0.position = .zero }
            editor.game.camera = Camera(position: D3(0, 0, 3.2), yaw: 0, pitch: 0)
            editor.sculptThis(subdivide: 2)
            editor.changeSculptMode {
                $0.radius = 0.000734
                $0.tool = .brush(.draw)
            }
            let win = try SculptModePictures.StudioWindow(editor)
            try win.capture(out.appendingPathComponent("number-field.png"))

            editor.selectSculptTool(.measure)
            let view = win.view
            let p1 = V2(Float(editor.viewport!.bounds.midX), Float(editor.viewport!.bounds.midY))
            let p2 = p1 + V2(65, -45)
            let p3 = p1 + V2(-60, -40)
            for pt in [p1, p2, p3] {
                _ = editor.sculptPointerDown(pt, view: view, keys: [])
                _ = editor.sculptPointerUp(pt, view: view)
            }
            _ = editor.sculptPointerMoved(p1 + V2(40, 80), view: view)
            editor.viewport?.refreshGuides()
            try win.capture(out.appendingPathComponent("measure-readout.png"))
        }

        // 5. Multi-part model sculpted in Scene shading keeping its Red and Blue materials.
        do {
            let editor = try Editor(url: nil, audioEnabled: false)
            try editor.newScene(.blank)
            let left = try ShapeRecipe(kind: "box", radius: 0.45, height: 0.9).build()
            let right = Mesh(vertices: left.vertices.map { Vertex(position: $0.position + V3(1.1, 0, 0), normal: $0.normal, uv: $0.uv) },
                             indices: left.indices)
            let model = Model(parts: [
                Model.Part(mesh: left, material: Material(color: V3(0.85, 0.14, 0.14), roughness: 0.35), materialName: "Red"),
                Model.Part(mesh: right, material: Material(color: V3(0.14, 0.32, 0.88), metallic: 0.2, roughness: 0.25), materialName: "Blue"),
            ])
            _ = editor.game.register(model: model, as: "twoColor")
            try editor.game.upsert(Entity(id: "prop", mesh: "twoColor", position: D3(-0.55, 0, 0)))
            editor.choose(.entity("prop"))
            editor.game.camera = Camera(position: D3(0.5, 0.7, 3.6), yaw: 0.14, pitch: -0.18)
            editor.sculptThis(subdivide: 2)
            editor.modelingView.shading = .scene
            let win = try SculptModePictures.StudioWindow(editor)
            try win.capture(out.appendingPathComponent("model-materials.png"))
        }
    }
}
#endif
