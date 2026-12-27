import Foundation

/// Meridian's draw layout has a single pair of texture coordinates. Rasterize
/// a non-overlapping chart once per mixed-mapping primitive. Each map reads
/// its own authored accessor, even when several maps share one image.
final class GLTFUVAtlas {
    let mesh: Mesh
    let origins: [Int]
    private let coordinates: [Int: [V2]]
    private let indices: [UInt32]
    private var raster: BoxBlendBake.Raster?

    init(mappings: [GLTFMapping], attributes: [String: Int], vertices: [Vertex], indices: [UInt32],
         source: GLTFSource) throws {
        var sets: [Int: [V2]] = [:]
        for mapping in mappings where sets[mapping.set] == nil {
            let name = "TEXCOORD_\(mapping.set)"
            guard let accessor = attributes[name] else { throw GLTFError("Missing \(name) for material") }
            sets[mapping.set] = try source.values(accessor, "VEC2", count: vertices.count, zero: V2.zero) {
                try V2($0.scalar(), $0.scalar(1))
            }
        }
        for mapping in mappings {
            guard let values = sets[mapping.set], values.allSatisfy({ uv in
                let p = mapping.apply(uv)
                return p.x.isFinite && p.y.isFinite
            }) else { throw GLTFError("Non-finite texture coordinates") }
        }
        coordinates = sets
        self.indices = indices
        let input = Mesh(vertices: vertices, indices: indices)
        let layout = try input.uvUnwrapped(.init(angle: 40, maximumStretch: 1.6, resolution: 256, margin: 4, projected: true)).mesh

        // Unwrapping preserves triangle order, but may split vertices or
        // weld coincident ones. Keep distinct skin and morph inputs distinct.
        var lookup: [SIMD2<UInt32>: UInt32] = [:]
        var result: [Vertex] = [], original: [Int] = [], topology: [UInt32] = []
        for (i, index) in indices.enumerated() {
            let chart = layout.indices[i], key = SIMD2(index, chart)
            if let existing = lookup[key] { topology.append(existing); continue }
            let next = UInt32(result.count)
            lookup[key] = next
            var vertex = vertices[Int(index)]
            vertex.uv = layout.vertices[Int(chart)].uv
            result.append(vertex)
            original.append(Int(index))
            topology.append(next)
        }
        origins = original
        mesh = Mesh(vertices: result, indices: topology)
    }

    func bake(_ texture: Texture2D, mapping: GLTFMapping, normal: Bool = false) throws -> Texture2D {
        guard let uv = coordinates[mapping.set] else { throw GLTFError("Missing TEXCOORD_\(mapping.set) for material") }
        let base = texture.levels[0]
        var size = 256
        while size < 2048 && size < 2 * max(base.width, base.height) { size *= 2 }
        let chart: BoxBlendBake.Raster
        if let raster, raster.size == size { chart = raster }
        else {
            chart = BoxBlendBake.Raster(mesh, size: size)
            raster = chart
        }
        let vertices = mesh.vertices, topology = mesh.indices
        let original = indices
        return chart.texture { point in
            let i = point.triangle * 3
            let a = uv[Int(original[i])]
            let s = uv[Int(original[i + 1])] - a
            let t = uv[Int(original[i + 2])] - a
            let sample = mapping.apply(a + s * point.weights.x + t * point.weights.y)
            let pixel = texture.sample(sample, lod: 0)
            guard normal else { return pixel }

            // Convert a tangent-space normal from the source chart's basis
            // to the new chart's basis, including mirrored triangles.
            let p = vertices[Int(topology[i])].position
            let ab = vertices[Int(topology[i + 1])].position - p
            let ac = vertices[Int(topology[i + 2])].position - p
            let det = s.x * t.y - s.y * t.x
            guard abs(det) > 1e-12 else { return pixel }
            let n = vertices[Int(topology[i])].normal == .zero ? normalized(cross(ab, ac)) : point.normal
            func frame(_ u: V3, _ v: V3) -> (V3, V3) {
                let tangent = normalized(u - n * dot(n, u))
                let b = cross(n, tangent)
                return (tangent, dot(b, v) < 0 ? -b : b)
            }
            let old = frame((ab * t.y - ac * s.y) / det, (ac * s.x - ab * t.x) / det)
            let new = frame(point.tangent, point.bitangent)
            let delta = old.0 * (pixel.x - 0.5) + old.1 * (pixel.y - 0.5)
            return V4(0.5 + dot(delta, new.0), 0.5 + dot(delta, new.1), pixel.z, pixel.w)
        }
    }
}
