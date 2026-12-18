import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class SculptCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func send(_ json: String, ok: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(json.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response, as: UTF8.self), file: file, line: line)
        let result = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(result.at(ok ? "/result" : "/error"), file: file, line: line)
    }

    private func message(_ json: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        guard case .string(let text)? = try send(json, ok: false, file: file, line: line).at("/message") else { return "" }
        return text
    }

    private func number(_ value: JSON, _ pointer: String, file: StaticString = #filePath, line: UInt = #line) throws -> Float {
        Float(try XCTUnwrap(value.at(pointer)?.number, pointer, file: file, line: line))
    }

    private func vector(_ value: JSON, _ pointer: String, file: StaticString = #filePath, line: UInt = #line) throws -> V3 {
        try XCTUnwrap(value.at(pointer), pointer, file: file, line: line).vector(pointer)
    }

    private func key(_ name: String = "ball") throws -> String {
        var sculpt = try XCTUnwrap(session.game.sculpt(name))
        return sculpt.contentKey()
    }

    /// A ball of radius 1 with 11,522 vertices.
    private func ball(_ name: String = "ball") throws {
        try send(#"{"op":"sculptCreate","name":"\#(name)","mesh":"sphere","subdivide":2}"#)
    }

    func testCreateReportsSizesAndPreviewOnlyAddsNothing() throws {
        let dry = try send(#"{"op":"sculptCreate","name":"ball","mesh":"sphere","subdivide":2,"previewOnly":true,"preview":{"views":["front","right"],"width":256,"height":128}}"#)
        XCTAssertEqual(try dry.at("/previewOnly"), .bool(true))
        XCTAssertNil(session.game.sculpt("ball"))
        try ball()
        let made = try send(#"{"op":"sculptInfo","name":"ball"}"#)
        XCTAssertEqual(try made.at("/vertices"), try dry.at("/vertices"))
        XCTAssertEqual(try number(made, "/vertices"), 11522)
        XCTAssertEqual(try number(made, "/meanEdge"), try number(dry, "/meanEdge"), accuracy: 1e-6)
        XCTAssertEqual(try number(made, "/meanEdge"), 0.036, accuracy: 0.004)
        XCTAssertEqual(try vector(made, "/high").x, 0.99, accuracy: 0.01)
        XCTAssertEqual(try made.at("/closed"), .bool(true))
        XCTAssertEqual(Double(try number(made, "/volume")), 4.08, accuracy: 0.03)
        XCTAssertEqual(try made.at("/symmetry/x/symmetric"), .bool(true))
        XCTAssertEqual(try number(made, "/fileBytes"), Float(try XCTUnwrap(session.game.sculpt("ball")).fileData().count))
        // A name in use, and a sculpt with two sources, are refused.
        XCTAssertTrue(try message(#"{"op":"sculptCreate","name":"ball","mesh":"sphere"}"#).contains("already exists"))
        XCTAssertTrue(try message(#"{"op":"sculptCreate","name":"b","mesh":"sphere","shape":"x"}"#).contains("one of"))
        XCTAssertTrue(try message(#"{"op":"sculptCreate","name":"b","mesh":"sphere","subdivide":7}"#).contains("0...6"))
        // From a form, and a copy of a sculpt that keeps its landmarks.
        let form = try send(#"{"op":"sculptCreate","name":"pebble","form":{"kind":"ellipsoid","radii":[0.2,0.1,0.15]},"resolution":24}"#)
        XCTAssertEqual(try vector(form, "/high").x, 0.2, accuracy: 0.01)
        try send(#"{"op":"sculptLandmarks","name":"ball","set":{"crown":[0,2,0]}}"#)
        let copy = try send(#"{"op":"sculptCreate","name":"finer","sculpt":"ball","subdivide":1}"#)
        XCTAssertEqual(try number(copy, "/vertices"), 46082)
        let top = try vector(try send(#"{"op":"sculptInfo","name":"finer"}"#), "/landmarks/crown")
        XCTAssertEqual(top.y, 0.99, accuracy: 0.01)
    }

    func testAStrokeFromPointsIsTheEngineStroke() throws {
        try ball()
        let before = try XCTUnwrap(session.game.sculpt("ball"))
        let report = try send(#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","stroke":{"radius":0.2,"strength":0.8},"path":{"points":[[-0.3,0.2,1],[0.3,0.2,1]]}}]}"#)
        // The same path laid on the surface as Studio lays a pointer's, applied by the engine.
        var stroke = SculptStroke(.draw, BrushStroke(samples: [], radius: 0.2, strength: 0.8))
        let path = BrushPath(points: [V3(-0.3, 0.2, 1), V3(0.3, 0.2, 1)])
        stroke.stroke.samples = try path.samples(on: before, step: 0.05)[0]
        var expected = before
        try expected.apply(stroke)
        XCTAssertEqual(try key(), expected.contentKey())
        // Per stroke: what moved, how far, and where.
        XCTAssertEqual(try number(report, "/strokes/0/radius"), 0.2)
        XCTAssertEqual(try number(report, "/strokes/0/radiusInEdges"), 0.2 / (try number(report, "/meanEdge")), accuracy: 0.5)
        XCTAssertGreaterThan(try number(report, "/strokes/0/moved"), 100)
        // A long draw stroke raises half its radius times its strength along its middle.
        XCTAssertEqual(try number(report, "/strokes/0/largest"), 0.5 * 0.2 * 0.8, accuracy: 0.015)
        let low = try vector(report, "/changedLow"), high = try vector(report, "/changedHigh")
        XCTAssertEqual(low.x, -0.5, accuracy: 0.1)
        XCTAssertEqual(high.x, 0.5, accuracy: 0.1)
        XCTAssertGreaterThan(low.z, 0.8)
        XCTAssertEqual(try number(report, "/undoable"), 1)
        XCTAssertEqual(session.game.sculptNotes("ball").strokes, 1)
    }

    func testPixelsAimWhereThePictureShows() throws {
        try ball()
        let looked = try send(#"{"op":"sculptInfo","name":"ball","preview":{"views":["front","right"],"width":256,"height":128}}"#)
        let view: InspectionView = try JSONDecoder().decode(InspectionView.self, from: JSONEncoder().encode(XCTUnwrap(looked.at("/preview/pictures/0/view"))))
        XCTAssertEqual(try looked.at("/preview/pictures/0/name"), .string("front"))
        // A dab at the place [0.3, 0.4] of the front picture lands where that pixel's ray meets the ball.
        let report = try send(#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","stroke":{"pictureRadius":0.05,"strength":1},"path":{"pixels":[[0.3,0.4]],"preview":"front"}}]}"#)
        let ray = view.ray(through: V2(0.3, 0.4))
        let sculpt = try XCTUnwrap(session.game.sculpt("ball"))
        let hit = try XCTUnwrap(sculpt.raycast(from: ray.origin, direction: ray.direction))
        let middle = (try vector(report, "/changedLow") + (try vector(report, "/changedHigh"))) * 0.5
        XCTAssertLessThan(length(middle - hit.position), 0.03)
        // pictureRadius is a share of the picture's height at the depth of the surface.
        let depth = dot(hit.position - ray.origin, view.camera.forward)
        XCTAssertEqual(try number(report, "/strokes/0/radius"), 0.05 * 2 * tanf(view.camera.fovY / 2) * depth, accuracy: 1e-3)
        // Looking closer makes the same share a smaller brush.
        try send(#"{"op":"sculptInfo","name":"ball","preview":{"views":["front"],"zoom":2,"width":128,"height":128}}"#)
        let close = try send(#"{"op":"sculptStrokes","name":"ball","previewOnly":true,"strokes":[{"brush":"draw","stroke":{"pictureRadius":0.05},"path":{"pixels":[[0.5,0.5]],"preview":"front"}}]}"#)
        XCTAssertEqual(try number(close, "/strokes/0/radius"), try number(report, "/strokes/0/radius") / 2, accuracy: 0.01)
        // A path that leaves the object is cut where it does.
        let across = try send(#"{"op":"sculptStrokes","name":"ball","previewOnly":true,"strokes":[{"brush":"draw","stroke":{"radius":0.1},"path":{"pixels":[[0.2,0.5],[0.9,0.5]],"preview":"right"}}]}"#)
        XCTAssertNil(try across.at("/strokes/0/runs"))
        // A picture that was never drawn is refused with the names there are.
        XCTAssertTrue(try message(#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","stroke":{"radius":0.1},"path":{"pixels":[[0.5,0.5]],"preview":"sideways"}}]}"#).contains("front"))
    }

    func testARefusedStrokeIsNamedAndChangesNothing() throws {
        try ball()
        let before = try key()
        let text = try message(#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","stroke":{"radius":0.2},"path":{"points":[[0,0,1]]}},{"brush":"draw","stroke":{"radius":0.2,"strength":3},"path":{"points":[[0,0,1]]}}]}"#)
        XCTAssertTrue(text.hasPrefix("strokes[1]"), text)
        XCTAssertTrue(text.contains("strength"), text)
        XCTAssertEqual(try key(), before)
        XCTAssertEqual(session.game.sculptNotes("ball").strokes, 0)
        XCTAssertTrue(try message(#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"paint","stroke":{"radius":0.2},"path":{"points":[[0,0,1]]}}]}"#).hasPrefix("strokes[0]"))
        XCTAssertTrue(try message(#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"grab","stroke":{"radius":0.2},"path":{"points":[[0,0,1]]}}]}"#).contains("move or pull"))
        XCTAssertTrue(try message(#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","stroke":{"radius":0.2},"path":{"points":["nose"]}}]}"#).contains("no landmark named nose"))
        XCTAssertTrue(try message(#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","stroke":{"radius":0.2,"pictureRadius":0.1},"path":{"points":[[0,0,1]]}}]}"#).contains("one of them"))
        XCTAssertEqual(try key(), before)
        XCTAssertEqual(try number(try send(#"{"op":"sculptInfo","name":"ball"}"#), "/undoable"), 0)
    }

    func testMirroredStrokesStaySymmetricAndInfoSaysWhereTheyAreNot() throws {
        try ball()
        try send(#"{"op":"sculptStrokes","name":"ball","symmetry":{"mirror":["x"]},"strokes":[{"brush":"draw","stroke":{"radius":0.25,"strength":1},"path":{"points":[[0.4,0.3,0.85],[0.6,0,0.8]]}},{"brush":"grab","stroke":{"radius":0.3},"path":{"points":[[0.5,-0.5,0.7]]},"move":[0.1,-0.1,0.1]}]}"#)
        var info = try send(#"{"op":"sculptInfo","name":"ball"}"#)
        XCTAssertEqual(try info.at("/symmetry/x/symmetric"), .bool(true))
        XCTAssertEqual(try info.at("/symmetry/y/symmetric"), .bool(false))
        // One side alone: the mirror across x now misses by about the height of the stroke, at the stroke.
        try send(#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","stroke":{"radius":0.2,"strength":1},"path":{"points":[[0.5,0.5,0.7],[0.5,0.6,0.6]]}}]}"#)
        info = try send(#"{"op":"sculptInfo","name":"ball"}"#)
        XCTAssertEqual(try info.at("/symmetry/x/symmetric"), .bool(false))
        XCTAssertEqual(try number(info, "/symmetry/x/largest"), 0.1, accuracy: 0.04)
        let worst = try vector(info, "/symmetry/x/worst")
        XCTAssertLessThan(length(V3(abs(worst.x), worst.y, worst.z) - V3(0.5, 0.55, 0.65)), 0.25)
    }

    func testLandmarksRideTheSurfaceAndStandForPoints() throws {
        try ball()
        let set = try send(#"{"op":"sculptLandmarks","name":"ball","set":{"tip":[0,0,1.5],"chin":[0,-0.7,0.7]},"preview":{"views":["front","right"],"width":256,"height":128}}"#)
        XCTAssertEqual(try vector(set, "/landmarks/tip").z, 0.99, accuracy: 0.01)
        // Every picture lists where each landmark falls, and which pictures it is hidden in.
        let pixel = try XCTUnwrap(set.at("/preview/landmarks/1/pixels/front"))
        let place: V2 = try pixel.vector("front")
        XCTAssertEqual(place.x, 0.5, accuracy: 0.01)
        XCTAssertEqual(try set.at("/preview/landmarks/1/name"), .string("tip"))
        // A grab pulls the tip out and the landmark goes with it.
        try send(#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"grab","stroke":{"radius":0.3},"path":{"points":["tip"]},"pull":0.2}]}"#)
        var info = try send(#"{"op":"sculptInfo","name":"ball"}"#)
        XCTAssertEqual(try vector(info, "/landmarks/tip").z, 1.19, accuracy: 0.02)
        // A landmark as a pivot, as a mask end and as a probe point.
        try send(#"{"op":"sculptMask","name":"ball","mask":{"kind":"gradient","from":"tip","to":[0,0,0.5]}}"#)
        let probed = try send(#"{"op":"sculptProbe","name":"ball","points":["tip","chin"]}"#)
        XCTAssertEqual(try number(probed, "/points/0/mask"), 0, accuracy: 0.05)
        XCTAssertEqual(try number(probed, "/pairs/0/distance"), length(try vector(info, "/landmarks/tip") - (try vector(info, "/landmarks/chin"))), accuracy: 1e-4)
        // A rebuilt surface takes its landmarks to the nearest points.
        try send(#"{"op":"sculptMask","name":"ball","mask":{"kind":"clear"}}"#)
        try send(#"{"op":"sculptRemesh","name":"ball","size":0.05}"#)
        info = try send(#"{"op":"sculptInfo","name":"ball"}"#)
        XCTAssertEqual(try vector(info, "/landmarks/tip").z, 1.19, accuracy: 0.03)
        // Removing, and names that cannot be landmarks.
        try send(#"{"op":"sculptLandmarks","name":"ball","remove":["chin"]}"#)
        XCTAssertNil(session.game.sculptNotes("ball").landmarks["chin"])
        XCTAssertTrue(try message(#"{"op":"sculptLandmarks","name":"ball","set":{"front":[0,0,1]}}"#).contains("names a view"))
        XCTAssertTrue(try message(#"{"op":"sculptLandmarks","name":"ball","remove":["chin"]}"#).contains("no landmark"))
        // Landmarks are saved with the scene.
        let saved = try session.game.save()
        let loaded = try session.game.fork()
        try loaded.load(saved)
        XCTAssertEqual(loaded.sculptNotes("ball"), session.game.sculptNotes("ball"))
    }

    func testMCPListsSculptToolsAndReturnsPicturesInline() throws {
        let server = MCPServer(session: session)
        func rpc(_ method: String, _ params: String) throws -> JSON {
            let request = #"{"jsonrpc":"2.0","id":2,"method":"\#(method)","params":\#(params)}"#
            return try JSONDecoder().decode(JSON.self, from: XCTUnwrap(server.execute(Data(request.utf8))))
        }
        _ = try rpc("initialize", #"{"protocolVersion":"2025-11-25"}"#)
        guard case .array(let tools) = try rpc("tools/list", "{}").at("/result/tools") else { return XCTFail("Missing tools") }
        func tool(_ name: String) throws -> JSON { try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) }, name) }
        for name in Catalog.sculptCommands.keys { XCTAssertNotNil(try? tool(name), name) }
        XCTAssertEqual(try tool("sculptProbe").at("/annotations/readOnlyHint"), .bool(true))
        XCTAssertEqual(try tool("sculptStrokes").at("/annotations/readOnlyHint"), .bool(false))
        XCTAssertEqual(try tool("sculptStrokes").at("/annotations/destructiveHint"), .bool(false))
        XCTAssertEqual(try tool("sculptStrokes").at("/inputSchema/properties/includeMedia/type"), .string("boolean"))
        XCTAssertNil(try tool("sculptProbe").at("/inputSchema/properties/includeMedia"))
        _ = try rpc("tools/call", #"{"name":"sculptCreate","arguments":{"name":"ball","mesh":"sphere","subdivide":1}}"#)
        // A sculpt picture comes inline at up to 1024 pixels, larger than other operations' 640.
        let reply = try rpc("tools/call", #"{"name":"sculptInfo","arguments":{"name":"ball","preview":{"views":["front","right"],"width":2048,"height":1024}}}"#)
        guard case .array(let content) = try reply.at("/result/content") else { return XCTFail("No content") }
        let image = try XCTUnwrap(content.first { try $0.at("/type") == .string("image") })
        guard case .string(let base64) = try image.at("/data"), let png = Data(base64Encoded: base64) else { return XCTFail("No picture") }
        let width = png[16..<20].reduce(0) { $0 << 8 | Int($1) }, height = png[20..<24].reduce(0) { $0 << 8 | Int($1) }
        XCTAssertEqual([width, height], [1024, 512])
    }

    func testUndoRedoAndCheckpoints() throws {
        try ball()
        let start = try key()
        try send(#"{"op":"sculptCheckpoint","name":"ball","checkpoint":"start"}"#)
        try send(#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","stroke":{"radius":0.3},"path":{"points":[[0,0,1],[0,0.5,0.8]]}}]}"#)
        let drawn = try key()
        try send(#"{"op":"sculptFilter","name":"ball","filter":{"kind":"smooth","count":2}}"#)
        try send(#"{"op":"sculptRemesh","name":"ball","size":0.06}"#)
        let remeshed = try key()
        XCTAssertEqual(session.game.sculpt("ball")?.vertexCount == 11522, false)
        var reply = try send(#"{"op":"sculptUndo","name":"ball","count":2}"#)
        XCTAssertEqual(try key(), drawn)
        XCTAssertEqual(try number(reply, "/undone"), 2)
        XCTAssertEqual(try number(reply, "/redoable"), 2)
        reply = try send(#"{"op":"sculptRedo","name":"ball","count":2,"preview":{"views":["front"],"width":128,"height":128}}"#)
        XCTAssertEqual(try key(), remeshed)
        reply = try send(#"{"op":"sculptUndo","name":"ball","to":"start"}"#)
        XCTAssertEqual(try key(), start)
        XCTAssertEqual(try number(reply, "/undone"), 3)
        XCTAssertTrue(try message(#"{"op":"sculptUndo","name":"ball"}"#).contains("nothing to undo"))
        XCTAssertTrue(try message(#"{"op":"sculptRedo","name":"ball","count":4}"#).contains("Only 3"))
        // A new edit after undoing leaves nothing to redo.
        try send(#"{"op":"sculptFilter","name":"ball","filter":{"kind":"inflate","distance":0.01}}"#)
        XCTAssertTrue(try message(#"{"op":"sculptRedo","name":"ball"}"#).contains("nothing to redo"))
        XCTAssertTrue(try message(#"{"op":"sculptUndo","name":"ball","to":"later"}"#).contains("start"))
        // A change made another way starts the history afresh.
        try session.game.editSculpt("ball") { try $0.apply(SculptFilter(.smooth)) }
        XCTAssertTrue(try message(#"{"op":"sculptUndo","name":"ball"}"#).contains("nothing to undo"))
    }

    func testProbeMeasuresTheSurface() throws {
        try send(#"{"op":"sculptCreate","name":"ball","form":{"kind":"sphere","radius":1},"resolution":48}"#)
        try send(#"{"op":"sculptRemesh","name":"ball","size":0.04}"#)
        let probe = try send(#"{"op":"sculptProbe","name":"ball","points":[[0,0,2],[2,0,0],[0,2,0]]}"#)
        XCTAssertEqual(try number(probe, "/points/0/curvature"), 1, accuracy: 0.1)
        XCTAssertEqual(try number(probe, "/points/0/thickness"), 2, accuracy: 0.02)
        XCTAssertEqual(try number(probe, "/points/0/offset"), 1, accuracy: 0.01)
        XCTAssertEqual(try vector(probe, "/points/1/normal").x, 1, accuracy: 0.01)
        XCTAssertEqual(try number(probe, "/pairs/0/distance"), Float(2).squareRoot(), accuracy: 0.01)
        XCTAssertEqual(try number(probe, "/pairs/0/normalAngle"), 90, accuracy: 1)
        XCTAssertEqual(try number(probe, "/corners/0/angle"), 60, accuracy: 0.5)
        // An inward bend reads below zero.
        try send(#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","invert":true,"stroke":{"radius":0.3,"strength":1},"path":{"points":[[0,0,1]]}}]}"#)
        XCTAssertLessThan(try number(try send(#"{"op":"sculptProbe","name":"ball","points":[[0,0,1]]}"#), "/points/0/curvature"), 0)
        XCTAssertTrue(try message(#"{"op":"sculptProbe","name":"ball","points":[]}"#).contains("1...64"))
        // A ray answers with the first surface along it, here the far side of the dent.
        let ray = try send(#"{"op":"sculptProbe","name":"ball","points":[{"from":[0.3,0,3],"direction":[0,0,-1]}]}"#)
        XCTAssertEqual(try vector(ray, "/points/0/position").x, 0.3, accuracy: 0.001)
        XCTAssertEqual(try vector(ray, "/points/0/position").z, (1 - 0.09 as Float).squareRoot(), accuracy: 0.02)
        XCTAssertTrue(try message(#"{"op":"sculptProbe","name":"ball","points":[{"from":[0,5,0],"direction":[0,1,0]}]}"#).contains("meets nothing"))
    }

    func testFilterMaskGroupsTransformAndExtract() throws {
        try ball()
        try send(#"{"op":"sculptMask","name":"ball","mask":{"kind":"normal","direction":[0,1,0],"angle":0.6},"preview":{"views":["front"],"width":128,"height":128,"show":"mask"}}"#)
        var info = try send(#"{"op":"sculptInfo","name":"ball"}"#)
        // The cap within 0.6 rad of up holds, with a soft edge beyond it.
        XCTAssertGreaterThan(try number(info, "/maskCoverage"), (1 - cosf(0.6)) / 2)
        XCTAssertLessThan(try number(info, "/maskCoverage"), (1 - cosf(0.9)) / 2)
        let groups = try send(#"{"op":"sculptGroups","name":"ball","groups":{"kind":"mask","group":4}}"#)
        XCTAssertGreaterThan(try number(groups, "/groupsChanged"), 100)
        // The masked transform moves only what is free: the cap stays.
        let moved = try send(#"{"op":"sculptTransform","name":"ball","transform":{"move":[0,-0.2,0]}}"#)
        XCTAssertLessThan(try vector(moved, "/changedHigh").y, 0.9)
        XCTAssertEqual(try vector(moved, "/high").y, 0.99, accuracy: 0.01)
        // The cap as a shell of its own.
        let shell = try send(#"{"op":"sculptExtract","name":"ball","as":"cap","thickness":0.02}"#)
        XCTAssertEqual(try vector(shell, "/low").y, 0.75, accuracy: 0.05)
        info = try send(#"{"op":"sculptInfo","name":"cap"}"#)
        XCTAssertEqual(try info.at("/closed"), .bool(true))
        // A filter limited to a group leaves the rest alone.
        try send(#"{"op":"sculptMask","name":"ball","mask":{"kind":"clear"}}"#)
        let inflated = try send(#"{"op":"sculptFilter","name":"ball","filter":{"kind":"inflate","distance":0.05,"groups":[4]}}"#)
        XCTAssertGreaterThan(try vector(inflated, "/changedLow").y, 0.7)
        XCTAssertTrue(try message(#"{"op":"sculptFilter","name":"ball","filter":{"kind":"melt"}}"#).hasPrefix("filter"))
        XCTAssertTrue(try message(#"{"op":"sculptTransform","name":"ball","transform":{"scale":[0,1,1]}}"#).contains("scale"))
    }

    func testFormsJoinCarveAndIntersectKeepingMaskAndGroups() throws {
        try send(#"{"op":"sculptCreate","name":"ball","form":{"kind":"sphere","radius":0.5},"resolution":40}"#)
        let remeshed = try send(#"{"op":"sculptRemesh","name":"ball","size":0.025}"#)
        try send(#"{"op":"sculptMask","name":"ball","mask":{"kind":"fill"}}"#)
        let r: Float = 0.5, d: Float = 0.5, s: Float = 0.3
        // Two balls meeting: the lens they share, by the usual formula.
        let lens = Float.pi * powf(r + s - d, 2) * (d * d + 2 * d * s - 3 * s * s + 2 * d * r + 6 * s * r - 3 * r * r) / (12 * d)
        let ball = 4 / 3 * Float.pi * r * r * r, small = 4 / 3 * Float.pi * s * s * s
        let form = #""form":{"kind":"sphere","radius":0.3,"position":[0.5,0,0]}"#
        let joined = try send(#"{"op":"sculptForm","name":"ball",\#(form),"previewOnly":true}"#)
        XCTAssertEqual(try joined.at("/rebuilt"), .bool(true))
        XCTAssertEqual(try number(joined, "/formGroup"), 1)
        XCTAssertEqual(try vector(joined, "/high").x, 0.8, accuracy: 0.01)
        // With no size the skin stays as fine as it was.
        XCTAssertEqual(try number(joined, "/meanEdge") / number(remeshed, "/meanEdge"), 1, accuracy: 0.1)
        try send(#"{"op":"sculptForm","name":"ball",\#(form)}"#)
        var info = try send(#"{"op":"sculptInfo","name":"ball"}"#)
        XCTAssertEqual(try number(info, "/volume"), ball + small - lens, accuracy: 0.01 * ball)
        XCTAssertEqual(try info.at("/closed"), .bool(true))
        // The old surface is still held; what came from the form is free and in a group of its own.
        let probe = try send(#"{"op":"sculptProbe","name":"ball","points":[[-0.5,0,0],[0.8,0,0]]}"#)
        XCTAssertEqual(try number(probe, "/points/0/mask"), 1, accuracy: 0.01)
        XCTAssertEqual(try number(probe, "/points/1/mask"), 0, accuracy: 0.01)
        XCTAssertEqual(try number(probe, "/points/1/group"), 1)
        try send(#"{"op":"sculptUndo","name":"ball"}"#)
        try send(#"{"op":"sculptForm","name":"ball","mode":"carve",\#(form)}"#)
        info = try send(#"{"op":"sculptInfo","name":"ball"}"#)
        XCTAssertEqual(try number(info, "/volume"), ball - lens, accuracy: 0.01 * ball)
        try send(#"{"op":"sculptUndo","name":"ball"}"#)
        try send(#"{"op":"sculptForm","name":"ball","mode":"intersect",\#(form)}"#)
        info = try send(#"{"op":"sculptInfo","name":"ball"}"#)
        XCTAssertEqual(try number(info, "/volume"), lens, accuracy: 0.03 * lens)
        try send(#"{"op":"sculptUndo","name":"ball"}"#)
        // A blended join fills the crease where the two meet and leaves the rest where a sharp join puts it.
        // The two spheres meet on a circle at x = 0.41 of radius 0.286. Rays aimed at the axis there,
        // from 16 sides, stop on that circle for a sharp join and further out where a fillet fills it.
        func crease(_ name: String) throws -> Float {
            let sculpt = try XCTUnwrap(session.game.sculpt(name))
            var total: Float = 0
            for k in 0..<16 {
                let a = Float(k) * Float.pi / 8, out = V3(0, cosf(a), sinf(a))
                let hit = try XCTUnwrap(sculpt.raycast(from: V3(0.41, 0, 0) + out, direction: -out))
                total += 1 - hit.distance
            }
            return total / 16
        }
        // A mask holds the blend too: with the whole ball masked, only the form's side of the join moves.
        try send(#"{"op":"sculptCreate","name":"sharp","sculpt":"ball"}"#)
        try send(#"{"op":"sculptForm","name":"sharp",\#(form)}"#)
        try send(#"{"op":"sculptForm","name":"ball","blend":0.08,\#(form)}"#)
        let sharp = try crease("sharp"), held = try crease("ball")
        XCTAssertEqual(sharp, 0.286, accuracy: 0.01)
        XCTAssertEqual(try number(try send(#"{"op":"sculptProbe","name":"ball","points":[[-0.5,0,0]]}"#), "/points/0/mask"), 1, accuracy: 0.01)
        try send(#"{"op":"sculptUndo","name":"ball"}"#)
        try send(#"{"op":"sculptMask","name":"ball","mask":{"kind":"clear"}}"#)
        try send(#"{"op":"sculptForm","name":"ball","blend":0.08,\#(form)}"#)
        let blended = try crease("ball")
        XCTAssertGreaterThan(blended, sharp + 0.01)
        XCTAssertGreaterThan(blended, held + 0.005)
        info = try send(#"{"op":"sculptInfo","name":"ball"}"#)
        XCTAssertEqual(try vector(info, "/high").x, 0.8, accuracy: 0.01)
        XCTAssertEqual(try vector(info, "/low").x, -0.5, accuracy: 0.01)
        XCTAssertTrue(try message(#"{"op":"sculptForm","name":"ball","mode":"melt",\#(form)}"#).contains("add, carve or intersect"))
    }

    func testRemeshAndSubdivideKeepMaskAndGroups() throws {
        try ball()
        try send(#"{"op":"sculptMask","name":"ball","mask":{"kind":"normal","direction":[1,0,0],"angle":0.8}}"#)
        try send(#"{"op":"sculptGroups","name":"ball","groups":{"kind":"mask","group":2}}"#)
        let finer = try send(#"{"op":"sculptRemesh","name":"ball","subdivide":1}"#)
        XCTAssertEqual(try number(finer, "/vertices"), 46082)
        var probe = try send(#"{"op":"sculptProbe","name":"ball","points":[[1,0,0],[-1,0,0]]}"#)
        XCTAssertEqual(try number(probe, "/points/0/mask"), 1, accuracy: 0.01)
        XCTAssertEqual(try number(probe, "/points/0/group"), 2)
        XCTAssertEqual(try number(probe, "/points/1/group"), 0)
        let quads = try send(#"{"op":"sculptRemesh","name":"ball","quads":3000}"#)
        XCTAssertEqual(try number(quads, "/faces"), 3000, accuracy: 600)
        probe = try send(#"{"op":"sculptProbe","name":"ball","points":[[1,0,0],[-1,0,0]]}"#)
        XCTAssertEqual(try number(probe, "/points/0/mask"), 1, accuracy: 0.05)
        XCTAssertEqual(try number(probe, "/points/0/group"), 2)
        XCTAssertTrue(try message(#"{"op":"sculptRemesh","name":"ball","quads":3000,"size":0.1}"#).contains("voxel"))
        XCTAssertTrue(try message(#"{"op":"sculptRemesh","name":"ball","subdivide":0}"#).contains("1...6"))
    }

    func testCompareFindsTheGapsToAReference() throws {
        try ball()
        // A reference twice as wide as it is tall, drawn on white: the ball must come out at the sides and in at the top and bottom.
        let width = 200, height = 200
        var rgb = [UInt8](repeating: 255, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let u = (Float(x) + 0.5 - 100) / 99, v = (Float(y) + 0.5 - 100) / 40
                if u * u + v * v <= 1 { for c in 0..<3 { rgb[(y * width + x) * 3 + c] = 40 } }
            }
        }
        try Data.pngData(width: width, height: height, rgb: rgb).write(to: root.appendingPathComponent("wide.png"))
        let report = try send(#"{"op":"sculptCompare","name":"ball","reference":"wide.png","view":"front","fit":false,"size":200,"gaps":8,"png":"compare.png"}"#)
        XCTAssertLessThan(try number(report, "/overlap"), 0.7)
        XCTAssertGreaterThan(try number(report, "/overlap"), 0.3)
        guard case .array(let gaps)? = try report.at("/gaps") else { return XCTFail("Expected gaps") }
        let directions = Set(gaps.compactMap { gap -> String? in if case .string(let d)? = try? gap.at("/direction") { d } else { nil } })
        XCTAssertEqual(directions, ["in", "out"])
        // The largest gap that wants the surface out is at a side, and its move points away from the middle.
        let out = try XCTUnwrap(gaps.first { (try? $0.at("/direction")) == .string("out") })
        let move = try vector(out, "/move"), point = try vector(out, "/point")
        XCTAssertGreaterThan(abs(move.x), 2 * abs(move.y))
        XCTAssertGreaterThan(move.x * point.x, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("compare.png").path))
        // The comparison is a picture a stroke can aim at.
        let from: V2 = try XCTUnwrap(out.at("/from")).vector("from")
        try send(#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"grab","stroke":{"radius":0.3},"path":{"pixels":[[\#(from.x),\#(from.y)]],"preview":"compare"},"move":[\#(move.x),\#(move.y),\#(move.z)]}]}"#)
        let again = try send(#"{"op":"sculptCompare","name":"ball","reference":"wide.png","view":"front","fit":false,"size":200}"#)
        XCTAssertGreaterThan(try number(again, "/overlap"), try number(report, "/overlap"))
        // Fitting scales the reference's outline to the sculpt's height, so a same-shaped circle matches.
        XCTAssertTrue(try message(#"{"op":"sculptCompare","name":"ball","reference":"missing.png"}"#).contains("missing.png"))
    }

    func testDifferencePicturesAndTheSameRequestsGiveTheSameBytes() throws {
        func run() throws -> (String, Data) {
            session = try AgentSession(workspace: root)
            try ball()
            var replies = Data()
            for request in [
                #"{"op":"sculptLandmarks","name":"ball","set":{"tip":[0,0,1]}}"#,
                #"{"op":"sculptStrokes","name":"ball","symmetry":{"mirror":["x"]},"strokes":[{"brush":"clay","stroke":{"radius":0.2},"path":{"points":[[0.2,0.3,0.9],[0.5,0,0.8]]}},{"brush":"crease","stroke":{"radius":0.1},"path":{"points":[[-0.3,-0.3,0.9],[0.3,-0.3,0.9]]}}],"preview":{"views":["front","threeQuarter"],"width":192,"height":96,"difference":true}}"#,
                #"{"op":"sculptForm","name":"ball","form":{"kind":"box","size":[0.3,0.3,0.3],"position":[0,1,0]},"preview":{"width":96,"show":"groups"}}"#,
            ] { replies += try session.execute(Data(request.utf8)).response }
            return (try key(), replies)
        }
        let first = try run(), second = try run()
        XCTAssertEqual(first.0, second.0)
        XCTAssertEqual(first.1, second.1)
        // The difference tints say how far the surface moved each way.
        let tinted = try send(#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","invert":true,"stroke":{"radius":0.2,"strength":1},"path":{"points":[[0,-0.5,0.85],[0,-0.7,0.7]]}}],"preview":{"width":96,"difference":true}}"#)
        XCTAssertEqual(try number(tinted, "/preview/difference/inward"), try number(tinted, "/largest"), accuracy: 1e-5)
        XCTAssertEqual(try number(tinted, "/preview/difference/outward"), 0)
        XCTAssertTrue(try message(#"{"op":"sculptInfo","name":"ball","preview":{"width":96,"difference":true}}"#).contains("changes nothing"))
    }
}

extension Data {
    /// An 8-bit RGB PNG, for reference pictures in tests.
    static func pngData(width: Int, height: Int, rgb: [UInt8]) -> Data { HDRFrame.png(width: width, height: height, rgb: rgb) }
}

final class SculptDraftTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var file: URL { root.appendingPathComponent("Dock/Art/Models/Pebble.sculpt") }
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
        try send(##"{"op":"createProject","path":"Dock","folders":{"models":"Art/Models","textures":"Art/Textures"}}"##)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func send(_ json: String, ok: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(json.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response, as: UTF8.self), file: file, line: line)
        let result = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(result.at(ok ? "/result" : "/error"), file: file, line: line)
    }

    private func revision(_ reply: JSON) throws -> Int { Int(try XCTUnwrap(try reply.at("/revision")?.number, "no revision")) }

    func testAWorkerSculptsInADraftAndTheFileMergesAndIsReplacedByALaterDraft() throws {
        try send(##"{"op":"planWork","tasks":[{"task":"make","title":"Make the pebble","scopes":["/assets/Pebble","/sculpts","/sculptNotes"]},{"task":"dent","title":"Dent the pebble","scopes":["/assets/Pebble","/sculpts","/sculptNotes"]}]}"##)
        var reply = try send(##"{"op":"claimWork","worker":"sculptor","task":"make"}"##)
        reply = try send(##"{"op":"stageWork","task":"make","worker":"sculptor","revision":\##(try revision(reply)),"submit":true,"commands":[{"op":"sculptCreate","name":"Pebble","form":{"kind":"sphere","radius":0.1},"resolution":32},{"op":"sculptStrokes","name":"Pebble","strokes":[{"brush":"flatten","stroke":{"radius":0.08,"strength":1},"path":{"points":[[0,-0.1,0]]}}]}]}"##)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertNil(session.game.sculpt("Pebble"))
        try send(##"{"op":"mergeWork","task":"make","revision":\##(try revision(reply))}"##)
        let made = try Data(contentsOf: file)
        var reopened = try AgentSession(workspace: root, project: "Dock")
        let first = try XCTUnwrap(reopened.game.sculpt("Pebble"))
        XCTAssertGreaterThan(first.bounds.0.y, -0.1)

        // A second draft strokes the same sculpt; its file is replaced under the same path.
        reply = try send(##"{"op":"claimWork","worker":"sculptor","task":"dent"}"##)
        reply = try send(##"{"op":"stageWork","task":"dent","worker":"sculptor","revision":\##(try revision(reply)),"submit":true,"commands":[{"op":"sculptStrokes","name":"Pebble","strokes":[{"brush":"grab","stroke":{"radius":0.05},"path":{"points":[[0,0.1,0]]},"pull":0.05}]}]}"##)
        XCTAssertEqual(try Data(contentsOf: file), made)
        try send(##"{"op":"mergeWork","task":"dent","revision":\##(try revision(reply))}"##)
        XCTAssertNotEqual(try Data(contentsOf: file), made)
        reopened = try AgentSession(workspace: root, project: "Dock")
        let second = try XCTUnwrap(reopened.game.sculpt("Pebble"))
        XCTAssertEqual(second.bounds.1.y, 0.15, accuracy: 0.005)
        XCTAssertEqual(second.bounds.0.y, first.bounds.0.y, accuracy: 1e-6)
    }
}
