import XCTest
@testable import Meridian

/// Forms with one feature of a known thickness, and what a mesh of each
/// must come out as. Shared by the thin-feature tests.
struct FormThinCase {
    var name: String
    /// The form node as JSON, with the thickness already written in.
    var form: String
    /// Separate closed surfaces a right mesh has, and its Euler characteristic.
    var shells: Int
    var euler: Int
    /// Volume in m³ and surface area in m² of the true solid.
    var volume, area: Double

    /// How far the volume and the area may be from the true ones: a hundredth
    /// for flat features, a twentieth for a rod, whose round section the mesh makes a polygon of.
    var tolerance: Double { name.hasPrefix("rod") ? 0.05 : 0.01 }

    static let cell: Float = 0.02
    static let tilt = #""yaw":0.3,"pitch":0.2,"roll":0.5"#

    /// A plate, a rod, an open bowl with a thin wall, a block with a slot
    /// through it, and two blocks a slot apart; each straight and tilted.
    /// `thickness` is in metres.
    static func all(_ thickness: Float, poses: [(name: String, turn: String)] = [("straight", ""), ("tilted", tilt)]) -> [FormThinCase] {
        let t = Double(thickness)
        var cases: [FormThinCase] = []
        for (pose, angles) in poses {
            let turn = #""position":[0.003,0.0071,0.001]"# + (angles.isEmpty ? "" : "," + angles)
            cases.append(FormThinCase(name: "plate \(pose)", form: #"{"kind":"box","size":[0.5,\#(t),0.3],\#(turn)}"#,
                                      shells: 1, euler: 2, volume: 0.5 * 0.3 * t, area: 2 * (0.15 + 0.5 * t + 0.3 * t)))
            let r = t / 2
            cases.append(FormThinCase(name: "rod \(pose)", form: #"{"kind":"cylinder","radius":\#(r),"height":0.5,\#(turn)}"#,
                                      shells: 1, euler: 2, volume: .pi * r * r * 0.5, area: 2 * .pi * r * 0.5 + 2 * .pi * r * r))
            // A hollow ball cut open by a flat plane through its middle: one surface, wall of thickness t.
            let outer = 0.25, inner = outer - t
            cases.append(FormThinCase(name: "bowl \(pose)", form: #"""
                {"kind":"intersect",\#(turn),"children":[{"kind":"shell","thickness":\#(t),"children":[{"kind":"sphere","radius":0.25}]},{"kind":"box","size":[1,0.5,1],"position":[0,-0.25,0]}]}
                """#, shells: 1, euler: 2, volume: 2.0 / 3 * .pi * (pow(outer, 3) - pow(inner, 3)),
                                      area: 2 * .pi * (outer * outer + inner * inner) + .pi * (outer * outer - inner * inner)))
            // A block with a slot cut right through it from top to bottom: a ring, so its Euler characteristic is 0.
            cases.append(FormThinCase(name: "slot \(pose)", form: #"""
                {"kind":"subtract",\#(turn),"children":[{"kind":"box","size":[0.4,0.2,0.3]},{"kind":"box","size":[\#(t),0.4,0.2]}]}
                """#, shells: 1, euler: 0, volume: 0.4 * 0.2 * 0.3 - t * 0.2 * 0.2,
                                      area: 2 * (0.4 * 0.2 + 0.2 * 0.3 + 0.4 * 0.3) - 2 * t * 0.2 + 2 * 0.2 * (0.2 + t)))
            // Two blocks with a gap between them.
            let side = 0.2 - t / 2
            cases.append(FormThinCase(name: "gap \(pose)", form: #"""
                {"kind":"union",\#(turn),"children":[{"kind":"box","size":[\#(side),0.2,0.3],"position":[\#(-(side + t) / 2),0,0]},{"kind":"box","size":[\#(side),0.2,0.3],"position":[\#((side + t) / 2),0,0]}]}
                """#, shells: 2, euler: 4, volume: 2 * side * 0.2 * 0.3, area: 4 * (side * 0.2 + 0.2 * 0.3 + side * 0.3)))
        }
        return cases
    }

    struct Outcome {
        var triangles = 0, shells = 0, euler = 0, boundary = 0, nonManifold = 0
        var volume = 0.0, area = 0.0
        /// Furthest any vertex lies from the true surface, in cells.
        var offSurface: Float = 0
        var build: FormBuild?
        var failure: String?

        func isRight(_ expect: FormThinCase, tolerance: Double) -> Bool {
            failure == nil && boundary == 0 && nonManifold == 0 && shells == expect.shells && euler == expect.euler
                && abs(volume / expect.volume - 1) <= tolerance && abs(area / expect.area - 1) <= tolerance
        }
    }

    func recipe(_ extra: String = "") -> String { #"{"detail":\#(FormThinCase.cell),"form":\#(form)\#(extra)}"# }

    /// Build the case and measure what came out.
    /// `shift` sets the grid that many cells lower on each axis.
    func measure(_ extra: String = "", threads: Int = 8, shift: V3 = .zero) -> Outcome {
        var out = Outcome()
        do {
            let recipe = try FormTesting.recipe(recipe(extra))
            let build = try recipe.build(threads: threads, shift: shift)
            let mesh = try FormTesting.whole(build), report = try mesh.topologyReport()
            out.build = build
            out.triangles = report.triangles
            out.shells = report.shells
            out.euler = report.eulerCharacteristic
            out.boundary = report.boundaryEdges
            out.nonManifold = report.nonManifoldEdges + report.nonManifoldVertices
            out.volume = report.volume
            out.area = report.area
            let field = try recipe.prepared({ _ in nil }, threads: 1).field
            for v in mesh.vertices { out.offSurface = max(out.offSurface, Swift.abs(field.distance(v.position)) / FormThinCase.cell) }
        } catch {
            out.failure = "\(error)"
        }
        return out
    }
}
