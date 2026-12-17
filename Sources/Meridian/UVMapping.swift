import Foundation

/// Texture coordinates in the object's scaled local space, before rotation and
/// translation. Projected maps put the local origin at the texture center.
public struct UVMapping: Codable, Sendable, Hashable {
    public enum Projection: String, Codable, CaseIterable, Sendable {
        /// The mesh's authored coordinates, independent of entity dimensions.
        case original
        /// One repeat per meter, on the chart each triangle's geometric normal faces. A triangle
        /// that leans between two charts takes the one the triangles round it took.
        case box
        /// Top-down XZ, one repeat per meter.
        case planar
        /// One turn around Y from -Z and one repeat per vertical meter. Flat
        /// caps use the corresponding box chart rather than collapsing to a line.
        case cylindrical
    }

    public var projection: Projection
    public var scale: V2
    public var offset: V2
    /// Radians clockwise in top-origin UV space. Scale, then rotate about
    /// (0.5, 0.5), then add the offset in texture repeats.
    public var rotation: Float
    /// Box only. Zero gives every triangle one chart, with a hard line where
    /// charts meet. Above zero the renderers mix the projections wherever the
    /// surface normal's largest parts differ by less than this, so the line
    /// becomes a fade: 0.3 spreads it over about 12 degrees on either side.
    public var blend: Float

    /// Past the largest blend, a projection could still show where its side
    /// of the box turns away and its map mirrors.
    public static let blendRange: ClosedRange<Float> = 0...0.5

    public init(projection: Projection = .original, scale: V2 = V2(repeating: 1),
                offset: V2 = .zero, rotation: Float = 0, blend: Float = 0) {
        self.projection = projection
        self.scale = scale
        self.offset = offset
        self.rotation = rotation
        self.blend = blend
    }

    private enum CodingKeys: String, CodingKey {
        case projection, scale, offset, rotation, blend
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        projection = try c.decodeIfPresent(Projection.self, forKey: .projection) ?? projection
        scale = try c.decodeIfPresent(V2.self, forKey: .scale) ?? scale
        offset = try c.decodeIfPresent(V2.self, forKey: .offset) ?? offset
        rotation = try c.decodeIfPresent(Float.self, forKey: .rotation) ?? rotation
        blend = try c.decodeIfPresent(Float.self, forKey: .blend) ?? blend
    }

    /// Writes a blend only when there is one, so other scenes read as before.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(projection, forKey: .projection)
        try c.encode(scale, forKey: .scale)
        try c.encode(offset, forKey: .offset)
        try c.encode(rotation, forKey: .rotation)
        if blend != 0 { try c.encode(blend, forKey: .blend) }
    }

    /// Whether renderers mix projections rather than read the charts alone.
    public var blends: Bool { projection == .box && blend > 0 }

    public var isValid: Bool {
        scale.x != 0 && scale.y != 0 && abs(scale.x) <= 1e6 && abs(scale.y) <= 1e6 &&
        abs(offset.x) <= 1e6 && abs(offset.y) <= 1e6 && abs(rotation) <= 1e6 &&
        Self.blendRange.contains(blend)
    }
}

private struct UVCorner: Hashable {
    let source: UInt32
    let uv: V2
}

enum BoxChart {
    case x(Float), y(Float), z(Float)

    init(_ a: V3, _ b: V3, _ c: V3) {
        // Select the chart in scaled space. Interpolated vertex normals could
        // otherwise select three different projection planes on a smooth edge.
        let u = D3(b) - D3(a), v = D3(c) - D3(a)
        let x = u.y * v.z - u.z * v.y, y = u.z * v.x - u.x * v.z, z = u.x * v.y - u.y * v.x
        if abs(x) >= max(abs(y), abs(z)) { self = .x(x < 0 ? -1 : 1) }
        else if abs(y) >= abs(z) { self = .y(y < 0 ? -1 : 1) }
        else { self = .z(z < 0 ? -1 : 1) }
    }

    func project(_ p: V3) -> V2 {
        switch self {
        case .x(let sign): V2(-p.z * sign, -p.y)
        case .y(let sign): V2(p.x, p.z * sign)
        case .z(let sign): V2(p.x * sign, -p.y)
        }
    }
}

/// Find the smallest circular interval containing the face's azimuths. A pole
/// has no azimuth (-1) and gets the midpoint of its wedge *after* unwrapping.
private func unwrapped(_ angles: V3) -> V3? {
    var u = angles
    var pole: Int?
    for i in 0..<3 where u[i] < 0 {
        if pole != nil { return nil }
        pole = i
    }
    if let pole { u[pole] = u[(pole + 1) % 3] }
    var lo = 0, hi = 0
    for i in 1..<3 {
        if u[i] < u[lo] { lo = i }
        if u[i] > u[hi] { hi = i }
    }
    guard lo != hi else { return nil }
    let middle = 3 - lo - hi
    let first = u[middle] - u[lo], second = u[hi] - u[middle]
    if max(first, second) > 1 - (u[hi] - u[lo]) {
        u[lo] += 1
        if second > first { u[middle] += 1 }
    }
    if let pole { u[pole] = (u[(pole + 1) % 3] + u[(pole + 2) % 3]) * 0.5 }
    return u
}

extension Mesh {
    func mapped(_ mapping: UVMapping, scale: V3) -> Mesh {
        if mapping == UVMapping() { return self }
        let mapped = projectUV(mapping, scale: scale)
        return mapped.carryingDetail(from: self) { $0.projectUV(mapping, scale: scale) }
    }

    private func projectUV(_ mapping: UVMapping, scale: V3) -> Mesh {
        let center = V2(repeating: 0.5)
        let c = cosf(mapping.rotation), s = sinf(mapping.rotation)
        func transform(_ centered: V2) -> V2 {
            let p = centered * mapping.scale
            return V2(c * p.x - s * p.y, s * p.x + c * p.y) + center + mapping.offset
        }
        if mapping.projection == .original || mapping.projection == .planar {
            let mapped = vertices.map { source in
                var vertex = source
                if mapping.projection == .original {
                    vertex.uv = transform(source.uv - center)
                    if topology.strandColumns > 0 && source.strandRepeat > 0 {
                        vertex.strandRepeat = mapping.rotation == 0
                            ? Vertex.encodedRepeat(Float(source.strandRepeat) / (8192 * abs(mapping.scale.y))) : 0
                    }
                } else {
                    if topology.strandColumns > 0 { vertex.strandRepeat = 0 }
                    let p = source.position * scale
                    vertex.uv = transform(V2(p.x, p.z))
                }
                return vertex
            }
            return Mesh(deforming: self, vertices: mapped)
        }

        // Compute atan2 once per source vertex, not once for each incident face.
        let angles: [Float] = mapping.projection == .cylindrical ? vertices.map { vertex in
            let p = vertex.position * scale
            if p.x == 0 { return p.z == 0 ? -1 : (p.z < 0 ? 0 : 0.5) }
            let angle = 0.5 + atan2f(p.x, p.z) / (2 * Float.pi)
            return angle >= 1 ? 0 : max(0, angle)
        } : []
        var result = MeshBuilder(vertices: vertices.count, triangles: indices.count / 3)
        var lookup: [UVCorner: UInt32] = [:]
        lookup.reserveCapacity(vertices.count)
        func corner(_ index: UInt32, _ uv: V2) {
            let key = UVCorner(source: index, uv: uv)
            if let existing = lookup[key] {
                result.indices.append(existing)
            } else {
                let next = UInt32(result.vertices.count)
                lookup[key] = next
                var vertex = vertices[Int(index)]
                vertex.uv = transform(uv)
                result.vertices.append(vertex)
                result.indices.append(next)
            }
        }
        // Charts are chosen for the whole mesh at once, so that they meet along clean lines.
        let charts = mapping.projection == .box ? BoxCharts.labels(vertices.map { $0.position * scale }, indices) : []
        for i in stride(from: 0, to: indices.count, by: 3) {
            let ia = indices[i], ib = indices[i + 1], ic = indices[i + 2]
            let a = vertices[Int(ia)].position * scale
            let b = vertices[Int(ib)].position * scale
            let p = vertices[Int(ic)].position * scale
            if mapping.projection == .cylindrical, a.y != b.y || b.y != p.y,
               let u = unwrapped(V3(angles[Int(ia)], angles[Int(ib)], angles[Int(ic)])) {
                corner(ia, V2(u.x - 0.5, -a.y))
                corner(ib, V2(u.y - 0.5, -b.y))
                corner(ic, V2(u.z - 0.5, -p.y))
            } else {
                let chart = charts.isEmpty ? BoxChart(a, b, p) : BoxChart(label: charts[i / 3])
                corner(ia, chart.project(a))
                corner(ib, chart.project(b))
                corner(ic, chart.project(p))
            }
        }
        return result.build()
    }
}
