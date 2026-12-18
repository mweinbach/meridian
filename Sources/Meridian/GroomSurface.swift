import Foundation

/// A triangle surface prepared for growing and brushing hair guides. Wraps a
/// `SurfaceTree` with optional per-triangle smooth normals, UVs, face groups,
/// named polygon selections and vertex masks.
public struct GroomSurface: Sendable {
    public let tree: SurfaceTree
    /// Per-triangle corner UVs (three per triangle), or empty.
    public let uvs: [V2]
    /// Per-triangle corner smooth normals (three per triangle), or empty.
    public let normals: [V3]
    /// Per-triangle face group number (one per triangle), or empty.
    public let groups: [Int32]
    /// Named polygon selections mapped to one flag per triangle.
    public let selections: [String: [Bool]]
    /// Per-triangle corner vertex mask values in 0...1 (three per triangle), or empty.
    public let masks: [Float]
    /// Precomputed angle-weighted pseudonormals for scalp collision.
    let collider: GroomCollider

    public init(tree: SurfaceTree, uvs: [V2] = [], normals: [V3] = [], groups: [Int32] = [],
                selections: [String: [Bool]] = [:], masks: [Float] = []) {
        self.tree = tree
        self.uvs = uvs
        self.normals = normals
        self.groups = groups
        self.selections = selections
        self.masks = masks
        self.collider = GroomCollider(tree)
    }

    public init(_ tree: SurfaceTree) {
        self.init(tree: tree)
    }

    public init(_ mesh: Mesh) {
        self.init([mesh])
    }

    public init(_ meshes: [Mesh]) {
        var positions: [V3] = []
        var triangles: [SIMD3<Int32>] = []
        var uvs: [V2] = []
        var normals: [V3] = []
        var groups: [Int32] = []
        for (partIndex, mesh) in meshes.enumerated() {
            let base = Int32(positions.count)
            let verts = mesh.vertices
            let idx = mesh.indices
            positions.reserveCapacity(positions.count + verts.count)
            for v in verts { positions.append(v.position) }
            let triCount = idx.count / 3
            triangles.reserveCapacity(triangles.count + triCount)
            uvs.reserveCapacity(uvs.count + triCount * 3)
            normals.reserveCapacity(normals.count + triCount * 3)
            groups.reserveCapacity(groups.count + triCount)
            for t in stride(from: 0, to: triCount * 3, by: 3) {
                let a = Int(idx[t]), b = Int(idx[t + 1]), c = Int(idx[t + 2])
                triangles.append(SIMD3(base + Int32(a), base + Int32(b), base + Int32(c)))
                uvs.append(verts[a].uv)
                uvs.append(verts[b].uv)
                uvs.append(verts[c].uv)
                normals.append(verts[a].normal)
                normals.append(verts[b].normal)
                normals.append(verts[c].normal)
                groups.append(Int32(partIndex))
            }
        }
        self.init(tree: SurfaceTree(positions: positions, triangles: triangles), uvs: uvs, normals: normals, groups: groups)
    }

    public init(_ poly: PolyMesh) {
        var triangles: [SIMD3<Int32>] = []
        var uvs: [V2] = []
        var groups: [Int32] = []
        var triFaces: [Int] = []
        let hasUVs = !poly.uvs.isEmpty
        triangles.reserveCapacity(poly.triangleCount)
        if hasUVs { uvs.reserveCapacity(poly.triangleCount * 3) }
        groups.reserveCapacity(poly.triangleCount)
        triFaces.reserveCapacity(poly.triangleCount)
        for f in 0..<poly.faceCount {
            var cornerIndices: [Int] = []
            poly.triangulate(f, normal: poly.faceNormal(f)) { cornerIndices.append($0) }
            let part = Int32(poly.parts[f])
            for t in stride(from: 0, to: cornerIndices.count, by: 3) {
                let ca = cornerIndices[t], cb = cornerIndices[t + 1], cc = cornerIndices[t + 2]
                triangles.append(SIMD3(Int32(poly.corners[ca]), Int32(poly.corners[cb]), Int32(poly.corners[cc])))
                if hasUVs {
                    uvs.append(poly.uvs[ca])
                    uvs.append(poly.uvs[cb])
                    uvs.append(poly.uvs[cc])
                }
                groups.append(part)
                triFaces.append(f)
            }
        }
        var selections: [String: [Bool]] = [:]
        for group in poly.groups {
            if let faces = group.faces {
                selections[group.name] = triFaces.map { faces[$0] }
            } else {
                selections[group.name] = triangles.map { t in
                    group.vertices[Int(t.x)] && group.vertices[Int(t.y)] && group.vertices[Int(t.z)]
                }
            }
        }
        self.init(tree: SurfaceTree(positions: poly.positions, triangles: triangles), uvs: uvs, groups: groups, selections: selections)
    }

    public init(_ sculpt: Sculpt) {
        let count = sculpt.vertexSlotCount
        var positions = [V3](repeating: .zero, count: count)
        var vNormals = [V3](repeating: V3(0, 1, 0), count: count)
        var vMasks = [Float](repeating: 0, count: count)
        for v in 0..<count where sculpt.isVertexAlive(v) {
            positions[v] = sculpt.position(v)
            vNormals[v] = sculpt.normal(v)
            vMasks[v] = sculpt.mask(v)
        }
        var triangles: [SIMD3<Int32>] = []
        var normals: [V3] = []
        var masks: [Float] = []
        var uvs: [V2] = []
        var groups: [Int32] = []
        triangles.reserveCapacity(sculpt.triangleCount)
        normals.reserveCapacity(sculpt.triangleCount * 3)
        masks.reserveCapacity(sculpt.triangleCount * 3)
        groups.reserveCapacity(sculpt.triangleCount)
        if let dynamic = sculpt.dynamic {
            let table = dynamic.faces.table
            for page in 0..<dynamic.facePageCount {
                let range = dynamic.faces.range(page), slice = table[page]
                for i in 0..<range.count {
                    let f = range.lowerBound + i
                    let t = slice[i]
                    guard t.x >= 0 else { continue }
                    let a = Int(t.x), b = Int(t.y), c = Int(t.z)
                    triangles.append(SIMD3(t.x, t.y, t.z))
                    normals.append(vNormals[a]); normals.append(vNormals[b]); normals.append(vNormals[c])
                    masks.append(vMasks[a]); masks.append(vMasks[b]); masks.append(vMasks[c])
                    groups.append(sculpt.group(f))
                }
            }
        } else {
            let topo = sculpt.topology
            let hasUVs = topo.uvs.count > 0
            if hasUVs { uvs.reserveCapacity(sculpt.triangleCount * 3) }
            for f in 0..<topo.faceCount {
                let face = topo.faces[f]
                let g = sculpt.group(f)
                let a = Int(face.x), b = Int(face.y), c = Int(face.z)
                triangles.append(SIMD3(face.x, face.y, face.z))
                normals.append(vNormals[a]); normals.append(vNormals[b]); normals.append(vNormals[c])
                masks.append(vMasks[a]); masks.append(vMasks[b]); masks.append(vMasks[c])
                groups.append(g)
                if hasUVs {
                    uvs.append(topo.uvs[4 * f]); uvs.append(topo.uvs[4 * f + 1]); uvs.append(topo.uvs[4 * f + 2])
                }
                if face.w >= 0 {
                    let d = Int(face.w)
                    triangles.append(SIMD3(face.x, face.z, face.w))
                    normals.append(vNormals[a]); normals.append(vNormals[c]); normals.append(vNormals[d])
                    masks.append(vMasks[a]); masks.append(vMasks[c]); masks.append(vMasks[d])
                    groups.append(g)
                    if hasUVs {
                        uvs.append(topo.uvs[4 * f]); uvs.append(topo.uvs[4 * f + 2]); uvs.append(topo.uvs[4 * f + 3])
                    }
                }
            }
        }
        self.init(tree: SurfaceTree(positions: positions, triangles: triangles), uvs: uvs, normals: normals, groups: groups, masks: masks)
    }

    public var bounds: (low: V3, high: V3)? { tree.bounds }
    public var isEmpty: Bool { tree.triangles.isEmpty }

    /// Interpolated smooth normal at `hit`, falling back to the geometric triangle normal.
    public func normal(at hit: SurfaceTree.Hit) -> V3 {
        normal(triangle: hit.triangle, weights: hit.weights, fallback: hit.normal)
    }

    /// Interpolated smooth normal for a triangle and barycentric weights.
    public func normal(triangle t: Int, weights w: V3, fallback: V3 = V3(0, 1, 0)) -> V3 {
        guard normals.count >= (t + 1) * 3 else { return fallback == .zero ? V3(0, 1, 0) : fallback }
        let base = t * 3
        let n = normals[base] * w.x + normals[base + 1] * w.y + normals[base + 2] * w.z
        let len = length(n)
        if len > 1e-8 { return n / len }
        return fallback == .zero ? V3(0, 1, 0) : fallback
    }

    /// Interpolated UV for a triangle and barycentric weights.
    public func uv(triangle t: Int, weights w: V3) -> V2 {
        guard uvs.count >= (t + 1) * 3 else { return .zero }
        let base = t * 3
        return uvs[base] * w.x + uvs[base + 1] * w.y + uvs[base + 2] * w.z
    }

    /// Interpolated mask value in 0...1 for a triangle and barycentric weights.
    public func mask(triangle t: Int, weights w: V3) -> Float {
        guard masks.count >= (t + 1) * 3 else { return 0 }
        let base = t * 3
        return saturate(masks[base] * w.x + masks[base + 1] * w.y + masks[base + 2] * w.z)
    }
}

extension GroomSurface: BrushSurface {
    public func brushPoint(from origin: V3, direction: V3) -> (position: V3, normal: V3)? {
        tree.raycast(from: origin, direction: direction, frontOnly: true).map { ($0.position, normal(at: $0)) }
    }

    public func brushPoint(near p: V3) -> (position: V3, normal: V3)? {
        tree.closest(to: p).map { ($0.position, normal(at: $0)) }
    }
}
