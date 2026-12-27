import Foundation

/// Render geometry only. Work in object units on the final posed, UV-mapped
/// vertices. A shared static mesh keeps its identity across frames and eyes.
final class ShaderRelief: @unchecked Sendable {
    let height: Texture2D
    private let lock = NSLock()
    private weak var source: Mesh?
    private var result: Mesh?

    init(_ height: Texture2D) { self.height = height }

    func displaced(_ mesh: Mesh) -> Mesh {
        lock.lock()
        defer { lock.unlock() }
        if source === mesh, let result { return result }
        let rest = mesh.vertices
        let indices = mesh.indices
        let seams = ChartBoundary(rest, indices)
        var points = rest
        var deltas = rest.map { normalized($0.normal) * height.sample($0.uv, lod: 0).x }
        seams.weld(&deltas, points: rest, preserveCreases: false)
        for i in points.indices { points[i].position += deltas[i] }
        // Transfer the change in face orientation to authored smooth or split
        // normals. A constant offset on a plane preserves custom normals.
        for i in deltas.indices { deltas[i] = .zero }
        var counts = [Int](repeating: 0, count: points.count)
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = Int(indices[i]), b = Int(indices[i + 1]), c = Int(indices[i + 2])
            func face(_ v: [Vertex]) -> V3 {
                cross(v[b].position - v[a].position, v[c].position - v[a].position)
            }
            let before = face(rest), after = face(points)
            let area = length(before)
            guard area > 0, length(after) > 0 else { continue }
            let delta = normalized(after) - before / area
            deltas[a] += delta
            deltas[b] += delta
            deltas[c] += delta
            counts[a] += 1
            counts[b] += 1
            counts[c] += 1
        }
        for i in points.indices where counts[i] > 0 { deltas[i] /= Float(counts[i]) }
        seams.weld(&deltas, points: rest, preserveCreases: true)
        for i in points.indices where deltas[i] != .zero {
            let n = normalized(rest[i].normal + deltas[i])
            if n != .zero { points[i].normal = n }
        }
        let displaced = Mesh(deforming: mesh, vertices: points)
        source = mesh
        result = displaced
        return displaced
    }
}
