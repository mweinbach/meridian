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

extension CurveGeometry {
    /// Pairs of triangles that cross each other without sharing a vertex: a mesh that
    /// folds or runs through itself has some. Touching within `tolerance` does not count.
    static func selfIntersections(_ mesh: PolyMesh, tolerance: Double = 1e-7, limit: Int = 8) -> [(Int, Int)] {
        let triangles = mesh.triangles()
        let count = triangles.vertices.count / 3
        let p = mesh.positions.map { D3($0) }
        func corners(_ t: Int) -> (Int, Int, Int) {
            (Int(triangles.vertices[3 * t]), Int(triangles.vertices[3 * t + 1]), Int(triangles.vertices[3 * t + 2]))
        }
        var low = [D3](), high = [D3]()
        for t in 0..<count {
            let (a, b, c) = corners(t)
            low.append(pointwiseMin(p[a], pointwiseMin(p[b], p[c])) - tolerance)
            high.append(pointwiseMax(p[a], pointwiseMax(p[b], p[c])) + tolerance)
        }
        let order = (0..<count).sorted { low[$0].x < low[$1].x || (low[$0].x == low[$1].x && $0 < $1) }
        var active: [Int] = [], found: [(Int, Int)] = []
        for t in order {
            active.removeAll { high[$0].x < low[t].x }
            let (a, b, c) = corners(t)
            for u in active {
                guard high[u].y >= low[t].y, low[u].y <= high[t].y, high[u].z >= low[t].z, low[u].z <= high[t].z else { continue }
                let (d, e, f) = corners(u)
                if [d, e, f].contains(where: { $0 == a || $0 == b || $0 == c }) { continue }
                if crosses([p[a], p[b], p[c]], [p[d], p[e], p[f]], tolerance) {
                    found.append((min(t, u), max(t, u)))
                    if found.count >= limit { return found }
                }
            }
            active.append(t)
        }
        return found
    }

    /// Whether two triangles share interior points further than `tolerance` from both their boundaries' contact.
    static func crosses(_ t: [D3], _ u: [D3], _ tolerance: Double) -> Bool {
        func cross(_ a: D3, _ b: D3) -> D3 { D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
        func dot(_ a: D3, _ b: D3) -> Double { (a * b).sum() }
        let n1 = cross(t[1] - t[0], t[2] - t[0]), n2 = cross(u[1] - u[0], u[2] - u[0])
        let l1 = dot(n1, n1).squareRoot(), l2 = dot(n2, n2).squareRoot()
        guard l1 > 1e-30, l2 > 1e-30 else { return false }
        let du = u.map { dot(n1, $0 - t[0]) / l1 }, dt = t.map { dot(n2, $0 - u[0]) / l2 }
        if du.allSatisfy({ $0 > -tolerance }) || du.allSatisfy({ $0 < tolerance }) { return false }
        if dt.allSatisfy({ $0 > -tolerance }) || dt.allSatisfy({ $0 < tolerance }) { return false }
        // Both cross the other's plane: compare their spans along the line where the planes meet.
        let line = cross(n1, n2)
        func span(_ v: [D3], _ d: [Double]) -> (Double, Double) {
            var values: [Double] = []
            for i in 0..<3 {
                let j = (i + 1) % 3
                if (d[i] > 0) != (d[j] > 0) {
                    let f = d[i] / (d[i] - d[j])
                    values.append(dot(line, v[i] + (v[j] - v[i]) * f))
                }
                if d[i] == 0 { values.append(dot(line, v[i])) }
            }
            return (values.min() ?? 0, values.max() ?? 0)
        }
        let a = span(t, dt), b = span(u, du), scale = dot(line, line).squareRoot()
        return min(a.1, b.1) - max(a.0, b.0) > tolerance * scale
    }
}
