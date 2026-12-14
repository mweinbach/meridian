import XCTest
@testable import Meridian

final class FormQualityTests: XCTestCase {
    /// Shortest altitude of each triangle as a fraction of the cell size, sorted.
    static func altitudes(_ json: String) throws -> [Float] {
        let build = try FormTesting.recipe(json).build(threads: 4)
        var result: [Float] = []
        for part in build.parts {
            let mesh = part.mesh
            for t in stride(from: 0, to: mesh.indices.count, by: 3) {
                let a = mesh.vertices[Int(mesh.indices[t])].position, b = mesh.vertices[Int(mesh.indices[t + 1])].position, c = mesh.vertices[Int(mesh.indices[t + 2])].position
                let longest = max(length(b - a), length(c - b), length(a - c))
                result.append(length(cross(b - a, c - a)) / longest / build.detail)
            }
        }
        return result.sorted()
    }

    static let shapes = [
        ("boulder", #"{"triangleBudget":6000,"form":{"kind":"displace","amplitude":0.08,"frequency":2.5,"seed":3,"children":[{"kind":"ellipsoid","radii":[0.6,0.4,0.5]}]}}"#),
        ("sphere", #"{"resolution":40,"form":{"kind":"sphere","radius":0.5,"position":[0.013,0.007,0.021]}}"#),
        ("blend", #"{"resolution":48,"form":{"kind":"union","blend":0.1,"children":[{"kind":"sphere","radius":0.4},{"kind":"capsule","from":[0,0,0],"to":[0.7,0.5,0.2],"radius":0.15},{"kind":"torus","radius":0.5,"tubeRadius":0.1,"pitch":0.4}]}}"#),
        ("tilted box", #"{"resolution":40,"form":{"kind":"box","size":[1,0.6,0.8],"yaw":0.3,"pitch":0.2,"roll":0.5}}"#),
    ]

    func testSmoothFormsHaveNoNeedleTriangles() throws {
        for (name, json) in Self.shapes.prefix(3) {
            let all = try Self.altitudes(json)
            // Meshing alone leaves about one triangle in a thousand thinner than a fiftieth of a cell.
            XCTAssertGreaterThan(all[0], 0.02, "\(name): thinnest triangle")
            XCTAssertGreaterThan(all[all.count / 100], 0.2, "\(name): thinnest hundredth")
            XCTAssertGreaterThan(all[all.count / 2], 0.6, "\(name): median")
        }
    }

    func testCreasedFormsKeepOnlyAFewNeedlesAlongTheirCreases() throws {
        let all = try Self.altitudes(Self.shapes[3].1)
        XCTAssertLessThan(Double(all.prefix { $0 < 0.02 }.count) / Double(all.count), 0.002)
        XCTAssertGreaterThan(all[all.count / 100], 0.15)
    }
}
