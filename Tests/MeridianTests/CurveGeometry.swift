import Foundation
@testable import Meridian

/// Checks shared by the curve, text and loft tests.
enum CurveGeometry {
    /// Signed volume of a closed polygon mesh: positive when its faces wind outward.
    static func volume(_ mesh: PolyMesh) -> Double {
        var sum = 0.0
        for f in 0..<mesh.faceCount {
            let v = mesh.faceVertices(f).map { D3(mesh.positions[$0]) }
            for k in 1..<(v.count - 1) {
                let a = v[0], b = v[k], c = v[k + 1]
                sum += (a.x * (b.y * c.z - b.z * c.y) - a.y * (b.x * c.z - b.z * c.x) + a.z * (b.x * c.y - b.y * c.x)) / 6
            }
        }
        return sum
    }

    /// Area of the faces whose normals point along `axis`.
    static func area(_ mesh: PolyMesh, facing axis: V3) -> Double {
        (0..<mesh.faceCount).reduce(0.0) { sum, f in dot(mesh.faceNormal(f), axis) > 0.999 ? sum + Double(mesh.faceArea(f)) : sum }
    }

    static func digest(_ mesh: PolyMesh) -> [Float] {
        mesh.positions.flatMap { [$0.x, $0.y, $0.z] }
    }
}
