import Foundation

/// A box projection with no edge where it changes direction. Each point reads
/// the maps along every axis its normal leans towards and mixes what it finds,
/// so the pattern fades from one direction into the next over a few degrees.
///
/// The charted coordinates in the mesh stay as they are, for renderers and
/// files that only know coordinates. This reads positions and normals instead.
@_spi(MeridianShaders) public struct BoxBlend: Hashable, Sendable {
    /// The object's axes, in the draw's scaled local space. They differ from
    /// that space's own only when pitch and roll were baked into the mesh.
    let x, y, z: V3
    /// Columns of scale then rotation, as `UVMapping` applies them.
    let u, v: V2
    let origin: V2
    /// How much shorter than its longest part another part of the normal may
    /// be and still have a say. At most 0.5: a projection then always has no
    /// weight where its part of the normal changes sign and its map mirrors.
    let width: Float

    /// Nothing for mappings that use the charts alone, and for surfaces that
    /// must read their maps at one place: a cutout is tested by coordinates in
    /// shadow passes and along rays, and hair, eyes, liquids and the landscape
    /// have coordinates of their own.
    init?(_ mapping: UVMapping?, material: Material, pitch: Float = 0, roll: Float = 0) {
        guard let mapping, mapping.blends, material.alphaCutoff == 0 else { return nil }
        guard material.albedo != nil || material.normalMap != nil || material.orm != nil
                || material.emissionMap != nil else { return nil }
        switch material.kind {
        case .standard, .skin, .fabric, .foliage, .glass: break
        default: return nil
        }
        let sp = sinf(pitch), cp = cosf(pitch), sr = sinf(roll), cr = cosf(roll)
        x = Self.tilt(V3(1, 0, 0), sp, cp, sr, cr)
        y = Self.tilt(V3(0, 1, 0), sp, cp, sr, cr)
        z = Self.tilt(V3(0, 0, 1), sp, cp, sr, cr)
        let c = cosf(mapping.rotation), s = sinf(mapping.rotation)
        u = V2(c, s) * mapping.scale.x
        v = V2(-s, c) * mapping.scale.y
        origin = mapping.offset + V2(repeating: 0.5)
        width = mapping.blend
    }

    /// The rotation `Mesh.applyingTransform` bakes in.
    private static func tilt(_ p: V3, _ sp: Float, _ cp: Float, _ sr: Float, _ cr: Float) -> V3 {
        let q = V3(p.x * cr - p.y * sr, p.x * sr + p.y * cr, p.z)
        return V3(q.x, q.y * cp - q.z * sp, q.y * sp + q.z * cp)
    }

    /// Each direction's share, from the surface normal along the object's axes.
    func weights(_ n: V3) -> V3 {
        let a = pointwiseMax(n, -n)
        let lean = pointwiseMax(a - V3(repeating: a.max() - width), .zero)
        let w = lean * lean
        return w / w.sum()
    }

    /// A step across the object as a step across the chart facing `axis`.
    func step(_ p: V3, axis: Int, sign: Float) -> V2 {
        let c = switch axis {
        case 0: V2(-p.z * sign, -p.y)
        case 1: V2(p.x, p.z * sign)
        default: V2(p.x * sign, -p.y)
        }
        return u * c.x + v * c.y
    }

    func place(_ p: V3, axis: Int, sign: Float) -> V2 { step(p, axis: axis, sign: sign) + origin }

    /// Across the object, the way the map's first coordinate grows while its
    /// second stays put, on the chart facing `axis`.
    func tangent(axis: Int, sign: Float) -> V3 {
        // The first column of the inverse of (u, v), without its length.
        let det = u.x * v.y - u.y * v.x
        let c = V2(v.y, -u.y) * (det < 0 ? -1 : 1)
        return switch axis {
        case 0: V3(0, -c.y, -c.x * sign)
        case 1: V3(c.x, 0, c.y * sign)
        default: V3(c.x * sign, -c.y, 0)
        }
    }

    /// Every chart runs its second coordinate down the surface, so its frame
    /// is left-handed unless one scale is negative.
    var handedness: Float { u.x * v.y - u.y * v.x > 0 ? -1 : 1 }
}

/// A point of a surface as a blended box projection reads it.
struct BoxTaps {
    private let blend: BoxBlend
    /// The object's axes in the space the normals are given in.
    private let axes: (V3, V3, V3)
    private let normal: V3
    private let weights: V3
    private let uv: (SoftwareUV, SoftwareUV, SoftwareUV)

    /// `normal` is the interpolated one, not turned towards the viewer.
    /// `dx` and `dy` are steps along the surface, one sample's footprint.
    init(_ blend: BoxBlend, draw: Draw, position: V3, normal: V3, dx: V3, dy: V3) {
        self.blend = blend
        let axes = (draw.rotate(blend.x), draw.rotate(blend.y), draw.rotate(blend.z))
        func local(_ p: V3) -> V3 { V3(dot(axes.0, p), dot(axes.1, p), dot(axes.2, p)) }
        let n = local(normal), p = local(position - draw.offset), px = local(dx), py = local(dy)
        func tap(_ axis: Int) -> SoftwareUV {
            let sign: Float = n[axis] < 0 ? -1 : 1
            return SoftwareUV(uv: blend.place(p, axis: axis, sign: sign), dx: blend.step(px, axis: axis, sign: sign),
                              dy: blend.step(py, axis: axis, sign: sign))
        }
        self.axes = axes
        self.normal = n
        weights = blend.weights(n)
        uv = (tap(0), tap(1), tap(2))
    }

    /// At a point of a traced triangle, given the corners' shares of it.
    init(_ blend: BoxBlend, draw: Draw, _ a: Vertex, _ b: Vertex, _ c: Vertex, at w: V3, dx: V3, dy: V3) {
        self.init(blend, draw: draw, position: draw.transform(a.position * w.x + b.position * w.y + c.position * w.z),
                  normal: draw.transformNormal(a.normal * w.x + b.normal * w.y + c.normal * w.z), dx: dx, dy: dy)
    }

    private func mix(_ read: (SoftwareUV) -> V4) -> V4 {
        var sum = V4.zero
        if weights.x > 0 { sum += read(uv.0) * weights.x }
        if weights.y > 0 { sum += read(uv.1) * weights.y }
        if weights.z > 0 { sum += read(uv.2) * weights.z }
        return sum
    }

    func sample(_ map: Texture2D) -> V4 { mix { $0.sample(map) } }

    func rgb(_ map: Texture2D) -> V3 {
        let p = sample(map)
        return V3(p.x, p.y, p.z)
    }

    /// A normal map turned on to the surface once for each direction, in that
    /// direction's own frame, and only then mixed: the same texel leans a
    /// different way in each. `encoded` carries how far the mixed texels
    /// shortened, which is all that roughness filtering reads.
    func mapped(_ map: Texture2D, around n: V3) -> (normal: V3, encoded: V3) {
        let around = V3(dot(axes.0, n), dot(axes.1, n), dot(axes.2, n))
        let hand = dot(around, normal) < 0 ? -blend.handedness : blend.handedness
        var sum = V3.zero, span: Float = 0
        func add(_ axis: Int, _ tap: SoftwareUV) {
            let weight = weights[axis]
            guard weight > 0 else { return }
            let m = tap.detail(map) * 2 - V3(repeating: 1)
            span += length(m) * weight
            // Slide the chart's direction along its axis on to the surface.
            var t = blend.tangent(axis: axis, sign: normal[axis] < 0 ? -1 : 1)
            t[axis] -= dot(t, normal) / normal[axis]
            t = normalized(t - around * dot(t, around))
            let leaned = t * m.x + cross(around, t) * (m.y * hand) + around * m.z
            sum += (leaned == .zero ? around : normalized(leaned)) * weight
        }
        add(0, uv.0)
        add(1, uv.1)
        add(2, uv.2)
        let world = axes.0 * sum.x + axes.1 * sum.y + axes.2 * sum.z
        return (sum == .zero ? n : normalized(world), V3(0.5, 0.5, 0.5 + 0.5 * span))
    }
}

/// Where one triangle of a draw reads a map: at its charted coordinates, or
/// through the blended projection. Light lists, fits and path tracers all ask
/// here, so they agree on what each point of an emitter gives off.
struct MapTriangle {
    /// The charted corners. Also how far a blended triangle spans its map: its
    /// chart faces it more squarely than either other direction does.
    let uv: (V2, V2, V2)
    private let box: (blend: BoxBlend, p: (V3, V3, V3), n: (V3, V3, V3))?
    /// A forked triangle's two sets at its corners, and the second's share.
    private let fork: (first: (V2, V2, V2), second: (V2, V2, V2), weight: V3)?

    /// `forked` reads the second set the corners carry, if they do.
    init(_ mesh: Mesh, _ i: Int, scale: V3, box: BoxBlend?, forked: Bool = false) {
        let a = mesh.vertices[Int(mesh.indices[i])], b = mesh.vertices[Int(mesh.indices[i + 1])]
        let c = mesh.vertices[Int(mesh.indices[i + 2])]
        uv = (a.uv, b.uv, c.uv)
        if forked, box == nil, a.liquid != .zero || b.liquid != .zero || c.liquid != .zero {
            let p = a.fork.sets(a.uv), q = b.fork.sets(b.uv), r = c.fork.sets(c.uv)
            fork = ((p.first, q.first, r.first), (p.second, q.second, r.second), V3(a.fork.weight, b.fork.weight, c.fork.weight))
        } else {
            fork = nil
        }
        self.box = box.map { blend in
            func local(_ p: V3) -> V3 { V3(dot(blend.x, p), dot(blend.y, p), dot(blend.z, p)) }
            return (blend, (local(a.position * scale), local(b.position * scale), local(c.position * scale)),
                    (local(a.normal / scale), local(b.normal / scale), local(c.normal / scale)))
        }
    }

    /// `at` gives the second and third corners' shares of the point.
    func sample(_ map: Texture2D, at w: V2, lod: Float) -> V4 {
        let first = 1 - w.x - w.y
        if let fork {
            let share = max(0, min(1, fork.weight.x * first + fork.weight.y * w.x + fork.weight.z * w.y))
            func read(_ c: (V2, V2, V2)) -> V4 { map.sample(c.0 * first + c.1 * w.x + c.2 * w.y, lod: lod) }
            return share <= 0 ? read(fork.first) : share >= 1 ? read(fork.second)
                : read(fork.first) * (1 - share) + read(fork.second) * share
        }
        guard let box else { return map.sample(uv.0 * first + uv.1 * w.x + uv.2 * w.y, lod: lod) }
        let p = box.p.0 * first + box.p.1 * w.x + box.p.2 * w.y
        let n = normalized(box.n.0 * first + box.n.1 * w.x + box.n.2 * w.y)
        let weights = box.blend.weights(n)
        var sum = V4.zero
        for axis in 0..<3 where weights[axis] > 0 {
            sum += map.sample(box.blend.place(p, axis: axis, sign: n[axis] < 0 ? -1 : 1), lod: lod) * weights[axis]
        }
        return sum
    }
}

extension Material {
    /// Light given off at a point of one of a draw's triangles.
    func emitted(_ draw: Draw, triangle: Int, at w: V2, lod: Float = 0) -> V3 {
        guard let emissionMap, emission != .zero else { return emission }
        let texel = MapTriangle(draw.mesh, triangle, scale: draw.scale, box: boxBlend, forked: forked).sample(emissionMap, at: w, lod: lod)
        return emission * V3(max(0, texel.x), max(0, texel.y), max(0, texel.z))
    }
}
