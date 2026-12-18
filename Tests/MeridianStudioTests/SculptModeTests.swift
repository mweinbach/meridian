#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

/// Sculpt mode in Studio: entering and leaving, strokes drawn through the
/// viewport stored as the engine values an agent sends, and every action one
/// undo step that the engine's change records take back.
final class SculptModeTests: XCTestCase {
    /// One pointer event of a recorded pen stroke: a pixel and the pen's pressure, nil for a mouse.
    struct PenSample {
        var x, y: Float
        var pressure: Float?
    }

    /// A recorded stroke: the tool, the keys held at the press, and the pointer's path.
    struct PenStroke {
        var tool: SculptTool
        var keys: SculptKeys = []
        var samples: [PenSample]
    }

    @MainActor static func sculptEditor(levels: Int = 2) throws -> (editor: Editor, view: ViewRays) {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        editor.game.camera = Camera(position: D3(0, 0, 3), yaw: 0, pitch: 0)
        editor.create("sphere")
        editor.modify { $0.position = .zero }
        editor.sculptThis(subdivide: levels)
        return (editor, ViewRays(camera: editor.game.camera, size: V2(800, 600)))
    }

    /// An arc of pointer events across the middle of the view, pressing harder toward its end.
    static func arc(from a: V2, to b: V2, bend: Float = 30, count: Int = 24, pen: Bool = true) -> [PenSample] {
        (0..<count).map { i in
            let t = Float(i) / Float(count - 1), along = a + (b - a) * t
            let side = V2(-(b - a).y, (b - a).x) / max(1, screenLength(b - a))
            let p = along + side * (sinf(t * .pi) * bend)
            return PenSample(x: p.x, y: p.y, pressure: pen ? 0.35 + 0.6 * t : nil)
        }
    }

    /// Drive the viewport's pointer functions with a recorded stroke.
    @MainActor static func draw(_ stroke: PenStroke, in editor: Editor, view: ViewRays) {
        editor.changeSculptMode { $0.tool = stroke.tool }
        guard let first = stroke.samples.first else { return }
        _ = editor.sculptPointerMoved(V2(first.x, first.y), view: view)
        _ = editor.sculptPointerDown(V2(first.x, first.y), view: view, keys: stroke.keys, pressure: first.pressure)
        for sample in stroke.samples.dropFirst() {
            _ = editor.sculptPointerDragged(V2(sample.x, sample.y), view: view, pressure: sample.pressure)
        }
        let last = stroke.samples.last!
        _ = editor.sculptPointerUp(V2(last.x, last.y), view: view)
    }

    /// The engine values the history stored for sculpt steps, oldest first.
    @MainActor static func storedActions(_ editor: Editor) -> [SculptAction] {
        editor.history.undo.compactMap { record in
            if case .sculpt(let step) = record.change { return step.action }
            return nil
        }
    }

    @MainActor func testSculptThisIsOneStepAndTheModeComesAndGoes() throws {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        editor.create("sphere")
        let shape = try XCTUnwrap(editor.entity).mesh
        let source = try XCTUnwrap(editor.sculptSource)
        XCTAssertTrue(editor.canSculpt)
        let level = editor.proposedSubdivision(source)
        let size = try editor.game.sculptSize(from: source, subdivide: level)
        XCTAssertGreaterThanOrEqual(size.vertices, 60_000)
        let steps = editor.history.undo.count
        editor.sculptThis(subdivide: 1)
        XCTAssertEqual(editor.history.undo.count, steps + 1, "making the sculpt and switching the object is one step")
        let mode = try XCTUnwrap(editor.sculptMode)
        let sculpt = try XCTUnwrap(editor.game.sculpt(mode.name))
        XCTAssertEqual(editor.entity?.mesh, mode.name)
        XCTAssertEqual(sculpt.vertexCount, try editor.game.sculptSize(from: .shape(shape), subdivide: 1).vertices)
        XCTAssertEqual(editor.modelingView.shading, .clay, "a scene view turns to clay while sculpting")
        XCTAssertEqual(editor.sculptBench?.live.vertexCount, sculpt.mesh().vertexCount)
        editor.leaveSculptMode()
        XCTAssertNil(editor.sculptMode)
        XCTAssertTrue(editor.modelingView.isScene, "the view the mode changed comes back")
        XCTAssertNotNil(editor.game.sculpt(mode.name), "the sculpt stays in the scene")
        editor.toggleSculptMode()
        XCTAssertNotNil(editor.sculptMode, "the key enters the mode on a sculpt")
        editor.undo()
        XCTAssertEqual(editor.entity?.mesh, shape)
        XCTAssertNil(editor.game.sculpt(mode.name))
        editor.syncSculptBench()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNil(editor.sculptMode, "the mode leaves when its sculpt goes")
        editor.redo()
        XCTAssertNil(editor.message)
        XCTAssertEqual(editor.entity?.mesh, mode.name)
    }

    /// Recorded pen samples through the viewport give the same sculpt, byte
    /// for byte, as the strokes they stored applied directly through the
    /// engine, and as the same strokes handed in from outside as an agent does.
    @MainActor func testPenSamplesThroughTheViewportMatchTheEngineByteForByte() throws {
        let (editor, view) = try Self.sculptEditor()
        let mode = try XCTUnwrap(editor.sculptMode)
        let start = try XCTUnwrap(editor.game.sculpt(mode.name))
        editor.changeSculptMode { $0.symmetry = BrushSymmetry(mirror: ["x"]) }
        editor.changeSculptMode { mode in
            var steady = mode.settings(.clay)
            steady.method = .stabilized
            steady.trail = 0.5
            mode.brushes[.clay] = steady
            var line = mode.settings(.crease)
            line.method = .line
            mode.brushes[.crease] = line
            var anchored = mode.settings(.inflate)
            anchored.method = .anchored
            mode.brushes[.inflate] = anchored
            var dots = mode.settings(.blob)
            dots.method = .dots
            dots.pressureRadius = 0.5
            dots.pressureCurve = 2
            mode.brushes[.blob] = dots
        }
        let strokes = [
            PenStroke(tool: .brush(.draw), samples: Self.arc(from: V2(340, 280), to: V2(390, 330))),
            PenStroke(tool: .brush(.clay), samples: Self.arc(from: V2(360, 250), to: V2(440, 260), bend: -20)),
            PenStroke(tool: .brush(.crease), samples: Self.arc(from: V2(350, 320), to: V2(450, 320), count: 12)),
            PenStroke(tool: .brush(.inflate), samples: Self.arc(from: V2(400, 300), to: V2(412, 308), bend: 0, count: 6)),
            PenStroke(tool: .brush(.blob), samples: Self.arc(from: V2(330, 300), to: V2(380, 360))),
            PenStroke(tool: .brush(.draw), keys: [.command], samples: Self.arc(from: V2(420, 270), to: V2(450, 300), pen: false)),
            PenStroke(tool: .brush(.draw), keys: [.eraser], samples: Self.arc(from: V2(380, 340), to: V2(420, 350))),
            PenStroke(tool: .brush(.grab), samples: Self.arc(from: V2(400, 260), to: V2(400, 240), bend: 0, count: 8)),
            PenStroke(tool: .brush(.snakeHook), samples: Self.arc(from: V2(370, 300), to: V2(350, 300), bend: 0, count: 8)),
            PenStroke(tool: .brush(.mask), samples: Self.arc(from: V2(380, 300), to: V2(430, 300))),
            PenStroke(tool: .brush(.draw), keys: [.shift], samples: Self.arc(from: V2(360, 290), to: V2(440, 310))),
        ]
        for stroke in strokes { Self.draw(stroke, in: editor, view: view) }
        let actions = Self.storedActions(editor)
        XCTAssertEqual(actions.count, strokes.count, "each stroke is one undo step")
        var replayed = start, sent: [SculptStroke] = []
        for action in actions {
            guard case .stroke(let stroke) = action else { return XCTFail("a stroke stores a SculptStroke") }
            sent.append(stroke)
            try replayed.apply(stroke)
        }
        XCTAssertEqual(sent.map(\.brush), [.draw, .clay, .crease, .inflate, .blob, .draw, .draw, .grab, .snakeHook, .mask, .smooth])
        XCTAssertTrue(sent[5].invert && sent[6].invert, "Command and the pen's eraser end invert")
        XCTAssertEqual(sent[2].stroke.samples.count, 2, "a line stores its two ends")
        XCTAssertEqual(sent[3].stroke.samples.count, 1, "an anchored stroke stores one dab, sized by the drag")
        XCTAssertNotEqual(sent[3].stroke.radius, mode.radius)
        XCTAssertEqual(sent[4].stroke.spacing, 2, "dots are spaced widely")
        XCTAssertTrue(sent[0].stroke.samples.contains { $0.pressure < 1 }, "the pen's pressure is stored with each sample")
        XCTAssertTrue(sent[5].stroke.samples.allSatisfy { $0.pressure == 1 }, "a mouse presses fully")
        XCTAssertEqual(sent[0].stroke.symmetry.mirror, ["x"])
        let shown = try XCTUnwrap(editor.game.sculpt(mode.name))
        XCTAssertEqual(replayed.fileData(), shown.fileData(), "the engine gives the viewport's bytes")
        XCTAssertNotEqual(start.fileData(), shown.fileData())
        // The same strokes from outside, as an agent's call would apply them.
        let (other, _) = try Self.sculptEditor()
        let name = try XCTUnwrap(other.sculptMode?.name)
        for stroke in sent { try other.applySculptStroke(stroke, to: name) }
        XCTAssertEqual(try XCTUnwrap(other.game.sculpt(name)).fileData(), shown.fileData())
        XCTAssertEqual(other.history.undo.count, editor.history.undo.count, "an agent's stroke is one step too")
        // What is drawn is what is stored.
        other.showSculptMode(in: other.game)
        XCTAssertEqual(other.sculptBench?.shown.key, shown.key)
        let live = try XCTUnwrap(editor.sculptBench?.live), vertices = shown.meshVertices(0..<live.vertexCount)
        for v in stride(from: 0, to: live.vertexCount, by: 97) { XCTAssertEqual(live.vertex(v).position, vertices[v].position) }
    }

    @MainActor func testUndoTakesBackOneStepThroughTheChangeRecord() throws {
        let (editor, view) = try Self.sculptEditor()
        let name = try XCTUnwrap(editor.sculptMode?.name)
        let before = try XCTUnwrap(editor.game.sculpt(name)).key
        Self.draw(PenStroke(tool: .brush(.draw), samples: Self.arc(from: V2(350, 280), to: V2(450, 320))), in: editor, view: view)
        let after = try XCTUnwrap(editor.game.sculpt(name)).key
        XCTAssertNotEqual(before, after)
        guard case .sculpt(let step) = editor.history.undo.last?.change, case .change = step.edit else {
            return XCTFail("a stroke is undone in place")
        }
        editor.undo()
        XCTAssertEqual(editor.game.sculpt(name)?.key, before)
        XCTAssertEqual(editor.sculptBench?.shown.key, before, "the viewport shows the undone surface")
        editor.redo()
        XCTAssertEqual(editor.game.sculpt(name)?.key, after)
        XCTAssertNotNil(editor.sculptMode, "undo keeps the mode")
        // A press off the surface draws nothing and records nothing.
        let steps = editor.history.undo.count
        Self.draw(PenStroke(tool: .brush(.draw), samples: Self.arc(from: V2(20, 20), to: V2(60, 40))), in: editor, view: view)
        XCTAssertEqual(editor.history.undo.count, steps)
        // Escape mid-stroke leaves the surface as it was.
        XCTAssertTrue(editor.sculptPointerDown(V2(400, 300), view: view, keys: []))
        XCTAssertTrue(editor.sculptPointerDragged(V2(420, 300), view: view))
        XCTAssertTrue(editor.sculptKey(code: 53, keys: [], repeating: false, view: view))
        XCTAssertEqual(editor.sculptBench?.shown.key, after)
        XCTAssertFalse(editor.sculptPointerUp(V2(420, 300), view: view), "the release after a cancel is the viewport's")
        XCTAssertEqual(editor.history.undo.count, steps)
    }

    @MainActor func testKeysChooseToolsAndChangeTheBrush() throws {
        let (editor, view) = try Self.sculptEditor(levels: 1)
        for entry in SculptToolEntry.all {
            XCTAssertTrue(editor.sculptKey(code: entry.keyCode, keys: entry.shift ? [.shift] : [], repeating: false, view: view))
            XCTAssertEqual(editor.sculptMode?.tool, entry.tool, entry.title)
        }
        XCTAssertEqual(Set(SculptToolEntry.all.compactMap(\.tool.brush)), Set(SculptBrush.allCases), "every engine brush has a key")
        let keys = SculptToolEntry.all.map { "\($0.shift)\($0.key)" }
        XCTAssertEqual(Set(keys).count, keys.count, "no two tools share a key")
        editor.changeSculptMode { $0.tool = .brush(.draw) }
        let radius = try XCTUnwrap(editor.sculptMode?.radius)
        XCTAssertTrue(editor.sculptKey(code: 30, keys: [], repeating: false, view: view))
        XCTAssertEqual(try XCTUnwrap(editor.sculptMode?.radius), radius * 1.15, accuracy: radius * 1e-4)
        XCTAssertTrue(editor.sculptKey(code: 33, keys: [.shift], repeating: false, view: view))
        XCTAssertEqual(try XCTUnwrap(editor.sculptMode?.current.strength), 0.45, accuracy: 1e-5)
        // Hold F and move: the radius follows the pointer, and letting go keeps it.
        _ = editor.sculptPointerMoved(V2(400, 300), view: view)
        XCTAssertTrue(editor.sculptKey(code: 3, keys: [], repeating: false, view: view))
        _ = editor.sculptPointerMoved(V2(500, 300), view: view)
        XCTAssertEqual(try XCTUnwrap(editor.sculptMode?.radius), radius * 1.15 * 2, accuracy: radius * 1e-3)
        XCTAssertTrue(editor.sculptKeyUp(code: 3))
        XCTAssertNil(editor.sculptBench?.gesture)
        XCTAssertTrue(editor.sculptKey(code: 7, keys: [], repeating: false, view: view))
        XCTAssertEqual(editor.sculptMode?.symmetry.mirror, ["x"])
        let file = try XCTUnwrap(SculptModeFile.read(in: editor.root))
        XCTAssertEqual(file.symmetry.mirror, ["x"], "symmetry and brushes stay with the workspace")
        XCTAssertEqual(file.brushes["draw"]?.strength ?? 0, 0.45, accuracy: 1e-5)
        XCTAssertFalse(editor.sculptKey(code: 13, keys: [], repeating: false, view: view), "W is left to the viewport to fly")
        XCTAssertTrue(editor.sculptKey(code: 48, keys: [.shift], repeating: false, view: view))
        XCTAssertNil(editor.sculptMode)
        XCTAssertTrue(editor.sculptKey(code: 48, keys: [.shift], repeating: false, view: view))
        XCTAssertEqual(editor.sculptMode?.symmetry.mirror, ["x"], "entering again reads the workspace's settings")
    }
}
#endif
