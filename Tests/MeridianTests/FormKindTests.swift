import XCTest
@testable import Meridian

/// Every kind of node, meshed and held to the promises of a solid, and its
/// field held to the promises the mesher relies on.
final class FormKindTests: XCTestCase {
    static let box = #"{"kind":"box","size":[0.8,0.4,0.5]}"#

    static let kinds: [(String, String)] = [
        ("sphere", #"{"kind":"sphere","radius":0.4}"#),
        ("ellipsoid", #"{"kind":"ellipsoid","radii":[0.5,0.3,0.2]}"#),
        ("thin ellipsoid", #"{"kind":"ellipsoid","radii":[0.6,0.08,0.3]}"#),
        ("rounded box", #"{"kind":"box","size":[0.8,0.5,0.6],"round":0.08,"yaw":0.3,"pitch":0.2}"#),
        ("capsule", #"{"kind":"capsule","from":[-0.3,0,0],"to":[0.3,0.2,0],"radius":0.2,"radius2":0.1}"#),
        ("cylinder", #"{"kind":"cylinder","radius":0.3,"height":0.8}"#),
        ("cylinder between points", #"{"kind":"cylinder","radius":0.2,"from":[0,0,0],"to":[0.4,0.5,0.1]}"#),
        ("cone", #"{"kind":"cone","radius":0.4,"height":0.7}"#),
        ("frustum", #"{"kind":"cone","radius":0.4,"radius2":0.15,"height":0.7,"round":0.03}"#),
        ("torus", #"{"kind":"torus","radius":0.4,"tubeRadius":0.12}"#),
        ("wedge", #"{"kind":"wedge","size":[0.8,0.5,0.6]}"#),
        ("prism", #"{"kind":"prism","sides":6,"radius":0.4,"height":0.5}"#),
        ("tube", #"{"kind":"tube","points":[[0,0,0],[0.4,0.3,0],[0.8,0.2,0.3],[1,0.6,0.3]],"radii":[0.1,0.08,0.06,0.04],"blend":0.03}"#),
        ("revolve", #"{"kind":"revolve","profile":[[0.1,0],[0.4,0],[0.45,0.3],[0.2,0.6],[0.1,0.6]]}"#),
        ("extrude", #"{"kind":"extrude","outline":[[0,0],[0.6,0],[0.6,0.2],[0.2,0.2],[0.2,0.6],[0,0.6]],"height":0.3}"#),
        ("union", #"{"kind":"union","blend":0.1,"children":[{"kind":"sphere","radius":0.3},{"kind":"sphere","radius":0.25,"position":[0.4,0.1,0]},\#(box)]}"#),
        ("intersect", #"{"kind":"intersect","blend":0.05,"children":[{"kind":"sphere","radius":0.4},\#(box)]}"#),
        ("subtract", #"{"kind":"subtract","blend":0.03,"children":[\#(box),{"kind":"cylinder","radius":0.12,"height":1},{"kind":"sphere","radius":0.2,"position":[0.4,0.2,0]}]}"#),
        ("scaled", #"{"kind":"torus","radius":0.3,"tubeRadius":0.1,"scale":[1.5,0.6,1],"roll":0.5}"#),
        ("round", #"{"kind":"round","radius":0.06,"children":[\#(box)]}"#),
        ("shell", #"{"kind":"subtract","children":[{"kind":"shell","thickness":0.05,"children":[{"kind":"sphere","radius":0.4}]},{"kind":"box","size":[1,1,1],"position":[0,0.6,0]}]}"#),
        ("elongate", #"{"kind":"elongate","size":[0.4,0,0.2],"children":[{"kind":"torus","radius":0.25,"tubeRadius":0.08}]}"#),
        ("twist", #"{"kind":"twist","angle":2.5,"axis":"y","children":[{"kind":"box","size":[0.4,1,0.25]}]}"#),
        ("bend", #"{"kind":"bend","angle":1.4,"axis":"x","toward":"y","children":[{"kind":"box","size":[1.2,0.15,0.3]}]}"#),
        ("taper", #"{"kind":"taper","axis":"y","start":1,"end":0.3,"children":[{"kind":"box","size":[0.5,1,0.5]}]}"#),
        ("mirror", #"{"kind":"mirror","axis":"x","blend":0.05,"children":[{"kind":"sphere","radius":0.25,"position":[0.2,0,0]}]}"#),
        ("repeat line", #"{"kind":"repeat","count":4,"spacing":[0.3,0.1,0],"children":[{"kind":"sphere","radius":0.12}]}"#),
        ("repeat grid", #"{"kind":"repeat","count":[3,1,2],"spacing":[0.3,0.3,0.4],"centered":true,"blend":0.04,"children":[{"kind":"box","size":[0.2,0.2,0.2]}]}"#),
        ("repeat off centre", #"{"kind":"repeat","count":[2,3,1],"spacing":[0.4,0.25,1],"children":[{"kind":"sphere","radius":0.1,"position":[0.7,-0.45,0.2]}]}"#),
        ("radial", #"{"kind":"radial","count":7,"axis":"y","children":[{"kind":"box","size":[0.2,0.1,0.1],"position":[0.4,0,0]}]}"#),
        ("radial arc", #"{"kind":"radial","count":4,"angle":2,"axis":"z","blend":0.03,"children":[{"kind":"sphere","radius":0.1,"position":[0.4,0,0]}]}"#),
        ("displace fbm", #"{"kind":"displace","amplitude":0.05,"frequency":4,"children":[{"kind":"sphere","radius":0.4}]}"#),
        ("displace ridged", #"{"kind":"displace","amplitude":0.05,"frequency":3,"noise":"ridged","seed":3,"children":[\#(box)]}"#),
        ("displace cellular", #"{"kind":"displace","amplitude":0.04,"frequency":6,"noise":"cellular","octaves":2,"children":[{"kind":"sphere","radius":0.4}]}"#),
        ("strata", #"{"kind":"strata","thickness":0.12,"amplitude":0.02,"angle":0.2,"seed":2,"children":[\#(box)]}"#),
        ("fracture", #"{"kind":"fracture","count":6,"amplitude":0.1,"seed":4,"children":[{"kind":"sphere","radius":0.4}]}"#),
    ]

    func testEveryKindMeshesToASolid() throws {
        for (name, node) in FormKindTests.kinds {
            do {
                let (build, report) = try FormTesting.solid(#"{"form":\#(node),"resolution":40}"#)
                XCTAssertGreaterThan(build.triangles, 200, name)
                XCTAssertTrue(report.isSolid, name)
            } catch {
                XCTFail("\(name): \(error)")
            }
        }
    }

    func testTheReferenceDescribesExactlyTheFieldsEachKindReads() {
        XCTAssertEqual(FormNode.reference.map(\.kind), FormNode.kinds)
        for kind in FormNode.reference {
            XCTAssertEqual(Set(kind.fields.keys), FormNode.accepted[kind.kind], kind.kind)
            XCTAssertTrue(["solid", "combination", "modifier"].contains(kind.role))
        }
        XCTAssertEqual(Set(FormNode.commonReference.keys), FormNode.common)
        for kind in FormNode.kinds where kind != "plane" {
            XCTAssertTrue(FormKindTests.kinds.contains { $0.1.contains("\"kind\":\"\(kind)\"") }, "\(kind) has no meshing test")
        }
    }

    func testAPlaneNeedsABoxAndIsClosedByIt() throws {
        XCTAssertThrowsError(try FormTesting.recipe(#"{"form":{"kind":"plane"}}"#).build())
        let (_, report) = try FormTesting.solid(#"{"form":{"kind":"plane","offset":0.1},"lower":[-1,-0.5,-1],"upper":[1,0.5,1],"resolution":32}"#)
        XCTAssertEqual(report.volume, 2 * 2 * 0.6, accuracy: 0.001)
    }

    /// The three promises of `FormField`, checked at random points.
    func testFieldsKeepTheirPromises() throws {
        var random = SystemRandomNumberGenerator.seeded(11)
        for (name, node) in FormKindTests.kinds {
            var compiler = FormCompiler()
            let field = try compiler.compile(try JSONDecoder().decode(FormNode.self, from: Data(node.utf8)))
            XCTAssertTrue(field.bounds.isFinite, name)
            let box = field.bounds.expanded(by: 0.3)
            func point() -> V3 { box.low + box.size * V3(random.unit(), random.unit(), random.unit()) }
            for _ in 0..<300 {
                let p = point(), radius = 0.02 + 0.3 * random.unit(), range = field.range(p, radius)
                for _ in 0..<12 {
                    var offset = V3(random.unit(), random.unit(), random.unit()) * 2 - 1
                    if length(offset) > 1 { offset = normalized(offset) }
                    let d = field.distance(p + offset * radius)
                    XCTAssertGreaterThanOrEqual(d, range.low - 1e-4, "\(name): range too high by \(range.low - d) at \(p) radius \(radius)")
                    XCTAssertLessThanOrEqual(d, range.high + 1e-4, "\(name): range too low by \(d - range.high) at \(p) radius \(radius)")
                }
                if let shield = field.guardBox, shield.distance(to: p) > 0 {
                    XCTAssertGreaterThanOrEqual(field.distance(p), shield.distance(to: p) - 1e-4, "\(name): closer than its guard box at \(p)")
                }
                // The surface never leaves the stated bounds.
                if field.bounds.distance(to: p) > 1e-3 { XCTAssertGreaterThan(field.distance(p), 0, "\(name): inside beyond its bounds at \(p)") }
            }
            // Cutting the field down to a box keeps its sign there, and its value near the surface.
            for _ in 0..<40 {
                let a = point(), size = V3(repeating: 0.05 + 0.3 * random.unit())
                let region = FormBounds(low: a, high: a + size), window: Float = 0.03
                let cut = field.pruned(to: region, window: window)
                for _ in 0..<20 {
                    let p = a + size * V3(random.unit(), random.unit(), random.unit()), d = field.distance(p)
                    guard let cut else { XCTAssertGreaterThan(d, 0, "\(name): pruned away but inside at \(p)"); continue }
                    let c = cut.distance(p)
                    XCTAssertEqual(c < 0, d < 0, "\(name): pruning changed the sign at \(p)")
                    if Swift.abs(d) < window { XCTAssertEqual(c, d, accuracy: 1e-5, "\(name): pruning changed the surface at \(p)") }
                }
            }
        }
    }
}

/// A small fixed-sequence generator, so a failure names the same point every run.
struct SeededGenerator {
    var state: UInt64
    mutating func unit() -> Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Float(state >> 40) / Float(1 << 24)
    }
}

extension SystemRandomNumberGenerator {
    static func seeded(_ seed: UInt64) -> SeededGenerator { SeededGenerator(state: seed) }
}
