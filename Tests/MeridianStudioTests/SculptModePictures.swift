#if os(macOS)
import AppKit
import Meridian
import SwiftUI
import XCTest
@testable import MeridianStudio

/// Pictures of sculpt mode through Studio's own capture path, in a 1440×900
/// window in the dark appearance, on the head fixture. The head is then
/// worked further through the viewport's pointer functions, as a person's pen
/// would, and checked byte for byte against the strokes it stored. Run with
/// `MERIDIAN_SCULPT_MODE_PICTURES=/some/folder swift test -c release --filter SculptModePictures`.
final class SculptModePictures: XCTestCase {
    struct Head: Decodable {
        struct Base: Decodable {
            var positions: [V3]
            var faces: [[Int]]
            var subdivide: Int
        }
        var base: Base
        var strokes: [SculptStroke]

        static let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/sculpt-head.json")
    }

    /// Studio's window around an editor, laid out as the app lays it out.
    @MainActor final class StudioWindow {
        let editor: Editor
        let window: NSWindow
        let renderer: AppleRenderer

        init(_ editor: Editor) throws {
            _ = NSApplication.shared
            self.editor = editor
            renderer = try AppleRenderer()
            let frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
            window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            editor.window = window
            let hosting = NSHostingView(rootView: Workspace(editor: editor, renderer: renderer))
            hosting.sizingOptions = []
            hosting.frame = frame
            window.contentView = hosting
            settle()
        }

        func settle() {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            window.contentView?.layoutSubtreeIfNeeded()
        }

        /// The rays of the viewport as laid out in the window.
        var view: ViewRays {
            let size = editor.viewport?.bounds.size ?? .zero
            return ViewRays(camera: editor.game.camera, size: V2(Float(size.width), Float(size.height)))
        }

        /// The same steps as `meridian-studio --smoke`: the viewport's frame, the window's views, and the two composited.
        func capture(_ url: URL) throws {
            settle()
            let content = try XCTUnwrap(window.contentView)
            let stage = try XCTUnwrap(editor.viewport)
            XCTAssertFalse(stage.bounds.isEmpty)
            let frame = try stage.renderCapture()
            content.layoutSubtreeIfNeeded()
            content.displayIfNeeded()
            let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: bitmap)
            try stage.composite(in: content, bitmap: bitmap, prepared: frame)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url, options: .atomic)
        }
    }

    /// A pixel on the head: the front surface at (x, y), seen through `view`.
    @MainActor static func pixel(_ x: Float, _ y: Float, on sculpt: Sculpt, view: ViewRays) throws -> V2 {
        let hit = try XCTUnwrap(sculpt.raycast(from: V3(x, y, 1), direction: V3(0, 0, -1)))
        return try XCTUnwrap(view.project(D3(hit.position)))
    }

    /// Pointer events through points on the front of the head, `count` between each pair.
    @MainActor static func path(_ points: [(Float, Float)], on sculpt: Sculpt, view: ViewRays, count: Int = 8,
                                pressure: Float = 0.8) throws -> [SculptModeTests.PenSample] {
        let pixels = try points.map { try pixel($0.0, $0.1, on: sculpt, view: view) }
        var samples = [SculptModeTests.PenSample(x: pixels[0].x, y: pixels[0].y, pressure: pressure * 0.6)]
        for (a, b) in zip(pixels, pixels.dropFirst()) {
            for i in 1...count {
                let p = a + (b - a) * (Float(i) / Float(count))
                samples.append(SculptModeTests.PenSample(x: p.x, y: p.y, pressure: pressure))
            }
        }
        samples[samples.count - 1].pressure = pressure * 0.6
        return samples
    }

    /// A camera `distance` away from a point of the head, looking at it along -`toward`.
    static func camera(looking toward: V3, at target: D3, distance: Double) -> Camera {
        let t = normalized(toward)
        return Camera(position: target + D3(t) * distance, yaw: atan2f(-t.x, t.z), pitch: asinf(-t.y))
    }

    @MainActor func testPicturesOfSculptModeOnTheHead() throws {
        guard let folder = ProcessInfo.processInfo.environment["MERIDIAN_SCULPT_MODE_PICTURES"] else {
            throw XCTSkip("Set MERIDIAN_SCULPT_MODE_PICTURES to a folder")
        }
        let out = URL(fileURLWithPath: folder)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let head = try JSONDecoder().decode(Head.self, from: Data(contentsOf: Head.url))
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        editor.create("sphere")
        let start = try editor.game.createSculpt("Head", from: .polygons(PolyMesh(positions: head.base.positions, faces: head.base.faces)),
                                                 subdivide: head.base.subdivide, path: "Sculpts/Head.sculpt")
        editor.modify { $0.position = .zero; $0.mesh = "Head" }
        // The fixture's strokes, handed in as an agent hands them.
        for stroke in head.strokes { try editor.applySculptStroke(stroke, to: "Head") }
        var built = start
        try built.apply(head.strokes)
        XCTAssertEqual(editor.game.sculpt("Head")?.key, built.key, "an agent's strokes give the fixture")
        let front = Self.camera(looking: V3(0, 0, 1), at: D3(0, -0.03, 0), distance: 0.42)
        editor.game.camera = front
        let studio = try StudioWindow(editor)
        editor.enterSculptMode()
        XCTAssertNotNil(editor.sculptMode)
        editor.changeSculptMode { $0.symmetry = BrushSymmetry(mirror: ["x"]); $0.radius = 0.012; $0.tool = .brush(.clay) }
        studio.settle()
        var sculpt = try XCTUnwrap(editor.game.sculpt("Head"))
        let cheek = try Self.pixel(0.05, -0.04, on: sculpt, view: studio.view)
        _ = editor.sculptPointerMoved(cheek, view: studio.view)
        try studio.capture(out.appendingPathComponent("sculpt-mode.png"))

        // A mirrored stroke across the cheek, with both rings over the surface.
        editor.changeSculptMode { $0.tool = .brush(.inflate); $0.radius = 0.01 }
        SculptModeTests.draw(.init(tool: .brush(.inflate), samples: try Self.path([(0.04, -0.03), (0.058, -0.045)], on: sculpt, view: studio.view)),
                             in: editor, view: studio.view)
        _ = editor.sculptPointerMoved(try Self.pixel(0.058, -0.045, on: sculpt, view: studio.view), view: studio.view)
        try studio.capture(out.appendingPathComponent("sculpt-mirrored-stroke.png"))

        // Masks and face groups: the fixture's ear and lip groups, and a lasso over the brow.
        editor.changeSculptMode { $0.showGroups = true; $0.showMask = true; $0.symmetry = .none }
        sculpt = try XCTUnwrap(editor.game.sculpt("Head"))
        let outline: [(Float, Float)] = [(-0.05, 0.05), (0.05, 0.05), (0.05, 0.085), (-0.05, 0.085)]
        let brow = try outline.map { try Self.pixel($0.0, $0.1, on: sculpt, view: studio.view) }
        SculptModeTests.draw(.init(tool: .lassoMask, samples: brow.map { .init(x: $0.x, y: $0.y) }), in: editor, view: studio.view)
        XCTAssertGreaterThan(editor.game.sculpt("Head")!.masks.filter { $0 > 0.5 }.count, 0)
        XCTAssertGreaterThan(editor.sculptGroupNumbers.count, 2, "the fixture has ear and lip groups")
        editor.changeSculptMode { $0.tool = .boxMask }
        try studio.capture(out.appendingPathComponent("sculpt-masks-and-groups.png"))
        editor.sculptMask(.clear, label: "Clear mask")
        editor.changeSculptMode { $0.showGroups = false; $0.tool = .brush(.draw) }
        editor.sculptBench?.cursor = nil
        editor.sculptBench?.hover = nil

        // Each shading the mode offers, on the head.
        let shadings: [(String, ModelingView)] = [
            ("clay", ModelingView(shading: .clay)),
            ("matcap-red-wax", ModelingView(shading: .matcap, matcap: .redWax)),
            ("matcap-pearl", ModelingView(shading: .matcap, matcap: .pearl)),
            ("scene", ModelingView()),
            ("wireframe", ModelingView(shading: .clay, wireframe: true)),
            ("cavity", ModelingView(shading: .clay, cavity: 1)),
        ]
        for (name, shading) in shadings {
            editor.modelingView = shading
            try studio.capture(out.appendingPathComponent("sculpt-shading-\(name).png"))
        }
        editor.modelingView = ModelingView(shading: .clay)

        // Eyelids, nostrils and lips, drawn through the viewport close up, mirrored.
        let close = Self.camera(looking: V3(0, 0, 1), at: D3(0, -0.045, 0.09), distance: 0.16)
        editor.game.camera = close
        studio.settle()
        let view = studio.view
        let before = try XCTUnwrap(editor.game.sculpt("Head"))
        let steps = editor.history.undo.count
        editor.changeSculptMode { $0.symmetry = BrushSymmetry(mirror: ["x"]) }
        let work: [(SculptBrush, SculptKeys, Float, Float, [(Float, Float)])] = [
            (.drawSharp, [], 0.0035, 0.6, [(0.021, -0.0015), (0.028, 0.0035), (0.036, 0.0045)]),
            (.drawSharp, [], 0.0035, 0.5, [(0.022, -0.0085), (0.029, -0.0125), (0.036, -0.0125)]),
            (.crease, [], 0.003, 0.5, [(0.022, -0.005), (0.029, -0.0045), (0.037, -0.0045)]),
            (.draw, [.command], 0.0035, 0.7, [(0.0065, -0.0545), (0.0105, -0.055)]),
            (.inflate, [], 0.004, 0.4, [(0.011, -0.0505), (0.0145, -0.0535)]),
            (.draw, [], 0.005, 0.5, [(-0.018, -0.0785), (-0.008, -0.0765), (0, -0.077), (0.008, -0.0765), (0.018, -0.0785)]),
            (.draw, [], 0.006, 0.5, [(-0.014, -0.0895), (0, -0.0915), (0.014, -0.0895)]),
            (.crease, [], 0.003, 0.6, [(-0.024, -0.0825), (-0.01, -0.0835), (0, -0.0838), (0.01, -0.0835), (0.024, -0.0825)]),
        ]
        for (brush, keys, radius, strength, points) in work {
            editor.changeSculptMode { mode in
                mode.radius = radius
                var settings = mode.settings(brush)
                settings.strength = strength
                mode.brushes[brush] = settings
            }
            let current = try XCTUnwrap(editor.game.sculpt("Head"))
            SculptModeTests.draw(.init(tool: .brush(brush), keys: keys, samples: try Self.path(points, on: current, view: view)),
                                 in: editor, view: view)
        }
        XCTAssertEqual(editor.history.undo.count, steps + work.count, "each stroke is one step")
        let actions = SculptModeTests.storedActions(editor).suffix(work.count)
        var replayed = before
        for action in actions {
            guard case .stroke(let stroke) = action else { return XCTFail("a stroke stores a SculptStroke") }
            try replayed.apply(stroke)
        }
        let worked = try XCTUnwrap(editor.game.sculpt("Head"))
        XCTAssertEqual(replayed.fileData(), worked.fileData(), "the viewport's strokes replay to the same bytes")
        XCTAssertNotEqual(worked.key, before.key)
        try studio.capture(out.appendingPathComponent("sculpt-face-close.png"))

        // The worked head in clay from three sides, with nothing under the pointer.
        editor.changeSculptMode { $0.symmetry = .none }
        editor.sculptBench?.cursor = nil
        editor.sculptBench?.hover = nil
        let sides: [(String, V3)] = [("front", V3(0, 0, 1)), ("side", V3(1, 0, 0)), ("three-quarter", V3(1, 0.15, 1))]
        for (name, toward) in sides {
            editor.game.camera = Self.camera(looking: toward, at: D3(0, -0.03, 0), distance: 0.4)
            try studio.capture(out.appendingPathComponent("sculpt-head-\(name).png"))
        }
        editor.leaveSculptMode()
        XCTAssertNotNil(editor.game.sculpt("Head"), "leaving keeps the sculpt")
    }
}
#endif
