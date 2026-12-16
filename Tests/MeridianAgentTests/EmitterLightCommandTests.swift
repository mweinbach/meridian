#if canImport(Metal)
import Metal
#endif
import Foundation
import XCTest
@_spi(MeridianShaders) @testable import Meridian
@testable import MeridianAgent

/// The switch and the budget for light from emitting surfaces as an agent
/// sets them, what a render reports, and the three presets in
/// Examples/Emission held against the CPU path tracer.
final class EmitterLightCommandTests: XCTestCase {
    private static let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        session = try AgentSession(workspace: root)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult private func call(_ command: String, ok: Bool = true,
                                        file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(command.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response.prefix(768), as: UTF8.self), file: file, line: line)
        let body = try JSONDecoder().decode(JSON.self, from: response.response)
        return try body.at(ok ? "/result" : "/error") ?? .null
    }

    func testSchemaListsTheSwitchOnPutAndTheBudgetOnEnvironment() throws {
        let server = MCPServer(session: session)
        func request(_ method: String, _ parameters: String = "{}") throws -> JSON {
            let json = #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":\#(parameters)}"#
            return try JSONDecoder().decode(JSON.self, from: XCTUnwrap(server.execute(Data(json.utf8))))
        }
        _ = try request("initialize", #"{"protocolVersion":"2025-11-25"}"#)
        guard case .array(let tools) = try request("tools/list").at("/result/tools") else { return XCTFail("MCP tools missing") }
        let put = try XCTUnwrap(tools.first { try $0.at("/name") == .string("put") })
        XCTAssertEqual(try put.at("/inputSchema/properties/emissionLight/type"), .array([.string("boolean"), .string("null")]))
        let environment = try XCTUnwrap(tools.first { try $0.at("/name") == .string("environment") })
        let budget = try XCTUnwrap(environment.at("/inputSchema/properties/emitterBudget"))
        XCTAssertEqual(try budget.at("/type"), .array([.string("integer"), .string("null")]))
        XCTAssertEqual(try budget.at("/maximum")?.number, Double(SceneEnvironment.emitterLimit))
        XCTAssertEqual(try budget.at("/minimum")?.number, 0)
        let render = try XCTUnwrap(tools.first { try $0.at("/name") == .string("render") })
        guard case .string(let description)? = try render.at("/description") else { return XCTFail("render has no description") }
        XCTAssertTrue(description.contains("emitters"))
    }

    func testPutSetsTheSwitchEnvironmentSetsTheBudgetAndRenderReportsTheLights() throws {
        try call(#"{"op":"reset","terrain":false}"#)
        try call(#"{"op":"environment","sunColor":[0,0,0],"fogDensity":0}"#)
        try call(#"{"op":"put","name":"floor","mesh":"cube","position":[0,-0.5,-4],"scale":[8,1,8],"color":[0.6,0.6,0.6]}"#)
        try call(#"{"op":"put","name":"lamp","mesh":"sphere","position":[0,1,-4],"scale":[0.4,0.4,0.4],"emission":[6,5,4]}"#)
        try call(#"{"op":"put","name":"block","mesh":"cube","position":[1,0.3,-4],"scale":[0.4,0.6,0.4]}"#)
        try call(#"{"op":"camera","position":[0,1.5,0],"yaw":0,"pitch":-0.3}"#)
        let render = #"{"op":"render","width":64,"height":36}"#
        func luminance(_ result: JSON) throws -> Double { try XCTUnwrap(result.at("/meanLuminance")?.number) }

        let lit = try call(render)
        XCTAssertEqual(try lit.at("/emitters"), .object(["found": .integer(1), "kept": .integer(1), "merged": .integer(0),
                                                        "shadowed": .integer(1)]))
        XCTAssertNil(try call(#"{"op":"render","width":32,"height":18,"samples":2,"bounces":2}"#).at("/emitters"))

        try call(#"{"op":"put","name":"lamp","emissionLight":false}"#)
        XCTAssertEqual(session.game.entities["lamp"]?.emissionLight, false)
        let glow = try call(render)
        XCTAssertNil(try glow.at("/emitters"))
        // The sky lights most of this frame; the lamp's share of it is what goes.
        XCTAssertLessThan(try luminance(glow), try luminance(lit) * 0.97)
        try call(#"{"op":"put","name":"lamp","emissionLight":"on"}"#, ok: false)
        try call(#"{"op":"put","name":"lamp","emissionLight":null}"#)
        XCTAssertNil(session.game.entities["lamp"]?.emissionLight)
        XCTAssertFalse(String(decoding: try session.game.save(), as: UTF8.self).contains("emissionLight"))
        XCTAssertEqual(try luminance(call(render)), try luminance(lit))

        // Its own light stands in for the glow until the switch says both.
        try call(#"{"op":"put","name":"lamp","light":{"position":[0,0,0],"intensity":3,"radius":6}}"#)
        XCTAssertNil(try call(render).at("/emitters"))
        try call(#"{"op":"put","name":"lamp","emissionLight":true}"#)
        XCTAssertEqual(try call(render).at("/emitters/kept"), .integer(1))
        try call(#"{"op":"put","name":"lamp","light":null,"emissionLight":null}"#)

        try call(#"{"op":"environment","emitterBudget":0}"#)
        XCTAssertEqual(session.game.environment.emitterBudget, 0)
        let off = try call(render)
        XCTAssertNil(try off.at("/emitters"))
        XCTAssertEqual(try luminance(off), try luminance(glow))
        for bad in ["33", "-1", "1.5", #""all""#] {
            try call(#"{"op":"environment","emitterBudget":\#(bad)}"#, ok: false)
            XCTAssertEqual(session.game.environment.emitterBudget, 0)
        }
        try call(#"{"op":"environment","emitterBudget":null}"#)
        XCTAssertNil(session.game.environment.emitterBudget)
        XCTAssertFalse(String(decoding: try session.game.save(), as: UTF8.self).contains("emitterBudget"))

        // Forty lamps: the report says how many were folded together.
        for i in 0..<40 {
            try call(#"{"op":"put","name":"bulb \#(i)","mesh":"sphere","position":[\#(Double(i) * 0.4 - 8),2,-6],"scale":[0.1,0.1,0.1],"emission":[2,2,2]}"#)
        }
        XCTAssertEqual(try call(render).at("/emitters"), .object(["found": .integer(41), "kept": .integer(32), "merged": .integer(17),
                                                                 "shadowed": .integer(4)]))
        try call(#"{"op":"environment","emitterBudget":8}"#)
        XCTAssertEqual(try call(render).at("/emitters/kept"), .integer(8))
        XCTAssertEqual(try call(render).at("/emitters/merged"), .integer(35))
    }

    /// Runs a preset from Examples/Emission without its renders, with its
    /// maps made at a quarter of their size.
    private func load(_ name: String) throws {
        let text = try String(contentsOf: Self.repository.appendingPathComponent("Examples/Emission/\(name).jsonl"),
                              encoding: .utf8)
        for (n, line) in text.split(separator: "\n").enumerated() where !line.contains(#""op":"render""#) {
            // The presets make their maps at a size for a full frame.
            let small = line.replacingOccurrences(of: #""size":1024"#, with: #""size":256"#)
                .replacingOccurrences(of: #""width":1024,"height":512"#, with: #""width":256,"height":128"#)
            let reply = try session.execute(Data(small.utf8))
            XCTAssertTrue(reply.ok, "\(name):\(n + 1) " + String(decoding: reply.response.prefix(400), as: UTF8.self))
        }
    }

    private func rasterisers(_ settings: RenderSettings) throws -> [(String, (RenderScene) throws -> HDRFrame)] {
        var renderers: [(String, (RenderScene) throws -> HDRFrame)] = [("software", { SoftwareRenderer().render($0, settings: settings) })]
        #if canImport(MetalKit)
        if MTLCreateSystemDefaultDevice() != nil {
            let metal = try MetalRenderer()
            renderers.append(("metal", { try metal.render($0, settings: settings) }))
            #if compiler(>=6.4) && canImport(MetalFX)
            if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
                let direct = try DirectMetalRenderer()
                renderers.append(("metal 4", { try direct.render($0, settings: settings) }))
            }
            #endif
        }
        #endif
        return renderers
    }

    /// The wall right above the neon sign, which is mounted two centimetres
    /// off it, takes the light of the sign's top edge smoothly along the
    /// edge in every rasteriser. The light the sign adds there is compared
    /// with itself two pixels to either side: streaks of a texel or two wide
    /// made that difference three quarters of the light, and it is now
    /// under a tenth, the grain of the software rasteriser's shadow rays.
    func testWallBesideTheNeonSignIsLitWithoutStreaks() throws {
        try load("NeonSign")
        try call(#"{"op":"camera","position":[-0.6,2.6,-4.6],"yaw":0,"pitch":-0.1,"fovY":0.6}"#)
        let width = 320, height = 180
        let settings = try RenderSettings(width: width, height: height)
        let scene = session.game.scene(indirect: false, from: session.game.viewCamera, aspect: Float(width) / Float(height))
        var dark = scene
        dark.emitterBudget = 0
        let sign = PassTracer().render(scene, previous: nil, width: width, height: height, passes: [.emission]).emission
        for (label, render) in try rasterisers(settings) {
            let added = zip(try render(scene).pixels, try render(dark).pixels).map { rayLuminance($0) - rayLuminance($1) }
            var rough: Float = 0, level: Float = 0, count = 0
            for x in 2..<(width - 2) {
                // The rows of wall from two to twenty-four pixels, five to sixty millimetres, above the sign's edge.
                guard let edge = (0..<height).first(where: { sign[$0 * width + x] != .zero }), edge > 30 else { continue }
                for y in (edge - 24)...(edge - 2) {
                    let i = y * width + x
                    rough += abs(added[i + 2] - 2 * added[i] + added[i - 2])
                    level += added[i]
                    count += 1
                }
            }
            XCTAssertGreaterThan(count, 5000, label)
            XCTAssertGreaterThan(level / Float(count), 0.01, "\(label): the sign lights the wall beside it")
            XCTAssertLessThan(rough / level, 0.1, "\(label): streaks on the wall beside the sign")
            print("wall beside the neon sign, \(label): \(rough / level) of the light it adds varies from pixel to pixel")
        }
    }

    /// The wall to the left and the right of the neon sign, from its edge
    /// out to half a metre, is as bright in every rasteriser as in the path
    /// trace, give or take a tenth. The irradiance chart's texels are about
    /// 0.7 m wide, and those that lie on the wall hidden behind the sign see
    /// nothing but the sign's back. The renderers read between them and the
    /// open wall beside the sign, which came out a fifth darker than the
    /// path trace there; the hidden texels now take the emitter light of the
    /// open ones around them, and the band is within 2% in each rasteriser.
    func testWallBesideTheNeonSignsSidesReadsLikeItsPathTrace() throws {
        try load("NeonSign")
        try call(#"{"op":"camera","position":[0,1.75,-2.4],"yaw":0,"pitch":0,"fovY":0.9}"#)
        let width = 192, height = 108
        let settings = try RenderSettings(width: width, height: height)
        let game = session.game, aspect = Float(width) / Float(height)
        let traced = game.scene(indirect: false, from: game.viewCamera, aspect: aspect)
        let passes = PassTracer().render(traced, previous: nil, width: width, height: height, passes: [.object])
        let sign = passes.coverage(of: "sign")
        // The rows the sign spans, less two at top and bottom, and in each
        // the wall from two pixels off the sign's side to half a metre.
        var mask = [Bool](repeating: false, count: width * height)
        let rows = (0..<height).filter { y in (0..<width).contains { sign[y * width + $0] > 0.5 } }
        let top = try XCTUnwrap(rows.first), bottom = try XCTUnwrap(rows.last)
        for y in (top + 2)...(bottom - 2) {
            let row = (0..<width).filter { sign[y * width + $0] > 0.5 }
            let left = row.first!, right = row.last!
            let band = Int((0.5 / 3.2 * Float(right - left + 1)).rounded())
            for x in max(0, left - band)...(left - 3) { mask[y * width + x] = true }
            for x in (right + 3)...min(width - 1, right + band) { mask[y * width + x] = true }
        }
        XCTAssertGreaterThan(mask.filter { $0 }.count, 800)
        let reference = lit(try RayRenderer().render(traced, settings: settings, samples: 48, bounces: 6), mask)
        XCTAssertGreaterThan(reference, 0.02)
        let scene = game.scene(indirect: true, from: game.viewCamera, aspect: aspect)
        for (label, render) in try rasterisers(settings) {
            let found = lit(try render(scene), mask)
            print("wall beside the neon sign's sides, \(label): mean \(found) against path traced \(reference), \(found / reference - 1)")
            XCTAssertEqual(found, reference, accuracy: reference * 0.1, label)
        }
    }

    /// The glossy red ball of the lamp room reflects the sky's horizon, as
    /// the room has no probe, and the reflection is blurred by the ball's
    /// roughness in every rasteriser. Down a column through the ball's
    /// middle the reflected blue of the sky fades from row to row no faster
    /// in Metal than in the software rasteriser, give or take a half. Metal
    /// read the sky, which is brightest right at the horizon, along one ray
    /// even for a rough lobe, which drew a hard line across the ball: its
    /// steepest step was 3.3 times the software rasteriser's, and is now
    /// about the same.
    func testGlossyBallReflectsTheHorizonAsSoftlyInMetalAsInSoftware() throws {
        try load("LampPanel")
        let width = 320, height = 180
        let settings = try RenderSettings(width: width, height: height)
        let scene = session.game.scene(indirect: true, from: session.game.viewCamera, aspect: Float(width) / Float(height))
        let renderers = try rasterisers(settings)
        let reference = try renderers[0].1(scene)
        // The red ball is the only red thing in the room.
        let red = reference.pixels.map { $0.x > 0.02 && $0.x > 2 * $0.y && $0.x > 2 * $0.z }
        let columns = red.indices.filter { red[$0] }.map { $0 % width }
        let x = (try XCTUnwrap(columns.min()) + XCTUnwrap(columns.max())) / 2
        let rows = (0..<height).filter { red[$0 * width + x] }
        let top = try XCTUnwrap(rows.first), bottom = try XCTUnwrap(rows.last)
        XCTAssertGreaterThan(bottom - top, 40)
        // The middle of the ball, clear of its rim and of the floor below it.
        let band = (top + (bottom - top) / 5)...(bottom - (bottom - top) / 5)
        // The sky is blue and the ball red: the reflected horizon is where
        // the blue goes. Its steepest step from one row to the next, as a
        // share of all it changes across the band.
        func steepest(_ frame: HDRFrame) -> Float {
            let blue = band.map { frame.pixels[$0 * width + x].z }
            let steps = zip(blue, blue.dropFirst()).map { abs($1 - $0) }
            return steps.max()! / max(1e-6, blue.max()! - blue.min()!)
        }
        let soft = steepest(reference)
        for (label, render) in renderers.dropFirst() {
            let found = steepest(try render(scene))
            print("red ball, \(label): steepest step \(found) of its light, software \(soft)")
            XCTAssertLessThan(found, soft * 1.5, "\(label): a hard horizon across the glossy ball")
        }
    }

    /// Mean luminance over the pixels that show a surface which does not
    /// itself emit: the part of the frame that is lit, not the lights.
    private func lit(_ frame: HDRFrame, _ mask: [Bool]) -> Float {
        var total = 0.0, count = 0
        for i in frame.pixels.indices where mask[i] {
            total += Double(rayLuminance(frame.pixels[i]))
            count += 1
        }
        return Float(total / Double(max(1, count)))
    }

    /// The software rasteriser and both Metal rasterisers give the lit part
    /// of each preset the path tracer's mean luminance, at the presets' own
    /// four to six bounces: within 8% in the neon room and 10% in the other
    /// two. `indirect` carries the emitters' light around a room past its
    /// first bounce, so the neon room, whose pale walls return most of what
    /// they take, is a fifth brighter than a path trace of one bounce, as its
    /// own path trace is. Before, the rasterisers matched that one bounce and
    /// the neon room was 23% darker than its path trace. The lamp room's dark
    /// walls give a path trace only 5% past its first bounce.
    func testEachEmissionPresetReadsLikeItsPathTraceInEveryRasteriser() throws {
        let width = 192, height = 108
        let settings = try RenderSettings(width: width, height: height)
        for (name, tolerance, bounces, closed) in [("LampPanel", Float(0.1), 5, false), ("LavaCracks", 0.1, 4, false),
                                                   ("NeonSign", 0.08, 6, true)] {
            try load(name)
            let game = session.game, aspect = Float(width) / Float(height)
            let traced = game.scene(indirect: false, from: game.viewCamera, aspect: aspect)
            let passes = PassTracer().render(traced, previous: nil, width: width, height: height, passes: [.emission, .depth])
            // A pixel beside an emitter or the sky carries some of it in every
            // renderer's own way of filtering, so those are left out.
            let plain = passes.emission.indices.map { passes.emission[$0] == .zero && passes.depth[$0] < PassFrame.background }
            let mask = plain.indices.map { i in
                let x = i % width, y = i / width
                return (max(0, y - 1)...min(height - 1, y + 1)).allSatisfy { row in
                    (max(0, x - 1)...min(width - 1, x + 1)).allSatisfy { plain[row * width + $0] }
                }
            }
            XCTAssertGreaterThan(mask.filter { $0 }.count, 400, name)
            let reference = lit(try RayRenderer().render(traced, settings: settings, samples: 48, bounces: bounces), mask)
            XCTAssertGreaterThan(reference, 0.02, name)
            let once = lit(try RayRenderer().render(traced, settings: settings, samples: 48, bounces: 1), mask)

            var scene = game.scene(indirect: true, from: game.viewCamera, aspect: aspect)
            XCTAssertGreaterThanOrEqual(scene.emitterReport.found, 1, name)
            for (label, render) in try rasterisers(settings) {
                let found = lit(try render(scene), mask)
                XCTAssertEqual(found, reference, accuracy: reference * tolerance, "\(name) \(label)")
                if closed { XCTAssertGreaterThan(found, once * 1.1, "\(name) \(label) carries light past one bounce") }
                print("emission preset \(name) \(label): lit mean \(found) against path traced \(reference), \(once) at one bounce")
            }
            // Without the emitters' light the same frame is far from it.
            scene.emitterBudget = 0
            let dark = lit(SoftwareRenderer().render(scene, settings: settings), mask)
            XCTAssertLessThan(dark, reference * 0.6, "\(name) is lit by its emitters")
        }
    }
}
