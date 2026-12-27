import Foundation

struct RayHit: Sendable {
    let draw: Int
    let distance: Float
    let normal: V3
    let uv: V2
    let geometric: V3
    let triangle: Int
    /// The three corners' shares of the hit point.
    let weights: V3
    /// True when the ray struck the outward-facing side of the triangle.
    let frontFace: Bool

    /// A mirrored instance reverses triangle winding, but its inverse-
    /// transpose normals still point out of the modeled volume.
    func entersSolid(_ draw: Draw) -> Bool {
        draw.scale.x * draw.scale.y * draw.scale.z < 0 ? !frontFace : frontFace
    }
}

final class RayMesh: Sendable {
    // Keep the object alive as long as its identity is used as a cache key.
    let mesh: Mesh
    let tree: RayBVH

    init(_ mesh: Mesh) {
        self.mesh = mesh
        var triangles = [RayPrimitive]()
        triangles.reserveCapacity(mesh.indices.count / 3)
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = mesh.vertices[Int(mesh.indices[i])].position
            let b = mesh.vertices[Int(mesh.indices[i + 1])].position
            let c = mesh.vertices[Int(mesh.indices[i + 2])].position
            guard cross(b - a, c - a) != .zero else { continue }
            var box = RayBounds(low: a, high: a)
            box.include(b)
            box.include(c)
            triangles.append(RayPrimitive(box: box, index: i))
        }
        tree = RayBVH(&triangles, leafSize: 4)
    }
}

private struct RayInstance: Sendable {
    let index: Int
    let geometry: RayMesh
    let inverseScale: V3
    let cosine, sine: Float

    init(_ draw: Draw, index: Int, geometry: RayMesh) {
        self.index = index
        self.geometry = geometry
        inverseScale = 1 / draw.scale
        cosine = cosf(draw.yaw)
        sine = sinf(draw.yaw)
    }

    // Do not normalize after transforming. Object-space t must still measure
    // distance along the original ray even under a nonuniform or negative scale.
    func inverse(_ p: V3) -> V3 {
        V3(p.x * cosine + p.z * sine, p.y, p.z * cosine - p.x * sine) * inverseScale
    }
}

/// Build on the caller's thread; each returned snapshot can be traversed in
/// parallel and continues to own its geometry after subsequent cache updates.
final class RayCache {
    private var meshes: [ObjectIdentifier: RayMesh] = [:]

    func world(_ draws: [Draw]) -> RayWorld {
        // Rays read vertices by index all the time: gather a live mesh's pages once.
        let draws = draws.contains { $0.mesh.isLive } ? draws.map { $0.replacing(mesh: $0.mesh.resolved) } : draws
        var next = [ObjectIdentifier: RayMesh]()
        next.reserveCapacity(min(meshes.count, draws.count))
        var instances = [RayInstance](), boxes = [RayPrimitive]()
        instances.reserveCapacity(draws.count)
        boxes.reserveCapacity(draws.count)
        for (i, draw) in draws.enumerated() {
            guard draw.scale.x != 0, draw.scale.y != 0, draw.scale.z != 0 else { continue }
            let id = ObjectIdentifier(draw.mesh)
            let geometry: RayMesh
            if let cached = next[id] { geometry = cached }
            else {
                geometry = meshes[id] ?? RayMesh(draw.mesh)
                next[id] = geometry
            }
            guard let box = geometry.tree.bounds else { continue }
            boxes.append(RayPrimitive(box: box.transformed(draw), index: instances.count))
            instances.append(RayInstance(draw, index: i, geometry: geometry))
        }
        meshes = next
        return RayWorld(draws: draws, instances: instances, tree: RayBVH(&boxes, leafSize: 1))
    }
}

// Watertight ray/triangle test. Permute the dominant direction to Z, shear
// along it and evaluate signed edges at the origin. Each shared edge uses the
// same endpoint arithmetic on both triangles, including opposite windings.
struct TriangleRay {
    let origin: V3
    let x, y, z: Int
    let sx, sy, sz: Float

    init(_ origin: V3, _ direction: V3) {
        self.origin = origin
        let ax = abs(direction.x), ay = abs(direction.y), az = abs(direction.z)
        z = ax >= ay && ax >= az ? 0 : (ay >= az ? 1 : 2)
        x = z == 2 ? 0 : z + 1
        y = x == 2 ? 0 : x + 1
        sz = 1 / direction[z]
        sx = direction[x] * sz
        sy = direction[y] * sz
    }

    @inline(__always)
    func intersect(_ a: V3, _ b: V3, _ c: V3, _ minimum: Float, _ maximum: Float) -> (Float, V3)? {
        let p = a - origin, q = b - origin, r = c - origin
        let px = p[x] - sx * p[z], py = p[y] - sy * p[z]
        let qx = q[x] - sx * q[z], qy = q[y] - sy * q[z]
        let rx = r[x] - sx * r[z], ry = r[y] - sy * r[z]
        var u = qx * ry - qy * rx, v = rx * py - ry * px, w = px * qy - py * qx
        if u == 0 || v == 0 || w == 0 {
            u = Float(Double(qx) * Double(ry) - Double(qy) * Double(rx))
            v = Float(Double(rx) * Double(py) - Double(ry) * Double(px))
            w = Float(Double(px) * Double(qy) - Double(py) * Double(qx))
        }
        if (u < 0 || v < 0 || w < 0) && (u > 0 || v > 0 || w > 0) { return nil }
        let det = u + v + w
        guard det != 0 else { return nil }
        let inv = 1 / det
        let distance = (u * p[z] + v * q[z] + w * r[z]) * inv * sz
        guard distance >= minimum, distance <= maximum, distance.isFinite else { return nil }
        return (distance, V3(u, v, w) * inv)
    }
}

private struct Candidate {
    var draw = -1
    var triangle = 0
    var weights = V3.zero
}

struct RayWorld: Sendable {
    let draws: [Draw]
    fileprivate let instances: [RayInstance]
    fileprivate let tree: RayBVH
    let hasTransparentShadows: Bool

    var causticTargets: [CausticTarget] {
        var targets = [CausticTarget]()
        for instance in instances {
            let draw = draws[instance.index], material = draw.material
            guard material.kind == .liquid || (material.kind != .glass && !material.kind.isLiquid
                && material.thinWalled != true && (material.transmission ?? (material.transmissionMap == nil ? 0 : 1)) > 0),
                let bounds = instance.geometry.tree.bounds?.transformed(draw) else { continue }
            let radius = bounds.high - bounds.center
            targets.append(CausticTarget(center: bounds.center, radiusSquared: dot(radius, radius)))
            if targets.count == 16 { break }
        }
        return targets
    }

    fileprivate init(draws: [Draw], instances: [RayInstance], tree: RayBVH) {
        self.draws = draws
        self.instances = instances
        self.tree = tree
        hasTransparentShadows = draws.contains { $0.material.hasTransparentShadow }
    }

    /// The nearest surface. `asShadow` passes through what a shadow ray
    /// passes through: glass, foam and water.
    func hit(origin: V3, direction: V3, minimum: Float, maximum: Float, oceanNormals: Bool = false,
             asShadow: Bool = false, onlyDraw: Int? = nil, transport: RayTransport = .standard) -> RayHit? {
        var best = Candidate(), limit = maximum
        _ = trace(origin, direction, minimum, &limit, any: false, skipWater: asShadow && transport == .standard, asShadow: asShadow,
                  onlyDraw: onlyDraw, result: &best)
        guard best.draw >= 0 else { return nil }
        let draw = draws[best.draw], mesh = draw.mesh, i = best.triangle
        let a = mesh.vertices[Int(mesh.indices[i])], b = mesh.vertices[Int(mesh.indices[i + 1])]
        let c = mesh.vertices[Int(mesh.indices[i + 2])]
        let w = best.weights
        let uv = a.uv * w.x + b.uv * w.y + c.uv * w.z
        var face = draw.transformNormal(cross(b.position - a.position, c.position - a.position))
        let handed: Float = draw.scale.x * draw.scale.y * draw.scale.z < 0 ? -1 : 1
        let frontFace = dot(face, direction) * handed <= 0
        if dot(face, direction) > 0 { face = -face }
        // Lakes pack signed bed depth here. Generated oceans carry true
        // surface normals, including the resolved run-up and backwash.
        var normal = face
        if draw.material.kind != .water || oceanNormals {
            let interpolated = a.normal * w.x + b.normal * w.y + c.normal * w.z
            normal = draw.transformNormal(interpolated)
            if dot(normal, direction) > 0 { normal = -normal }
            if dot(normal, face) <= 0 { normal = face }
        }
        return RayHit(draw: best.draw, distance: limit, normal: normal, uv: uv, geometric: face,
                      triangle: i, weights: w, frontFace: frontFace)
    }

    func occluded(origin: V3, direction: V3, minimum: Float, maximum: Float) -> Bool {
        occluded(origin: origin, direction: direction, minimum: minimum, maximum: maximum, skipWater: false)
    }

    func occluded(origin: V3, direction: V3, minimum: Float, maximum: Float, skipWater: Bool) -> Bool {
        var unused = Candidate(), limit = maximum
        return trace(origin, direction, minimum, &limit, any: true, skipWater: skipWater, result: &unused)
    }

    /// Shadow transmittance along a ray. Returns `(1, 1, 1)` when unoccluded, `.zero` on any opaque
    /// hit, and the product of per-crossing factors across `opacity < 1` or transmissive surfaces.
    func shadowTransmittance(origin: V3, direction: V3, minimum: Float, maximum: Float, skipWater: Bool,
                             transport: RayTransport = .standard) -> V3 {
        guard hasTransparentShadows else {
            return occluded(origin: origin, direction: direction, minimum: minimum, maximum: maximum, skipWater: skipWater)
                ? .zero : V3(repeating: 1)
        }
        guard maximum >= minimum, direction != .zero else { return V3(repeating: 1) }
        var limit = maximum
        var pass = V3(repeating: 1)
        let blocked = tree.visit(RaySlabs(origin, direction), minimum: minimum, maximum: &limit) { index, upperLimit in
            let instance = instances[index], draw = draws[instance.index]
            let material = draw.material
            if material.kind == .glass || material.kind == .whitewater || (skipWater && !material.kind.castsShadow) {
                return false
            }
            let local = instance.inverse(origin - draw.offset), delta = instance.inverse(direction)
            let ray = TriangleRay(local, delta)
            let mesh = instance.geometry.mesh
            let transparent = material.hasTransparentShadow
            return instance.geometry.tree.visit(RaySlabs(local, delta), minimum: minimum, maximum: &upperLimit) { i, upper in
                let a = mesh.vertices[Int(mesh.indices[i])], b = mesh.vertices[Int(mesh.indices[i + 1])]
                let c = mesh.vertices[Int(mesh.indices[i + 2])]
                guard let (_, w) = ray.intersect(a.position, b.position, c.position, minimum, upper) else { return false }
                if material.alphaCutoff > 0, let map = material.albedo {
                    let uv = a.uv * w.x + b.uv * w.y + c.uv * w.z
                    if map.sample(uv, lod: 0).w < material.alphaCutoff { return false }
                }
                if !transparent {
                    pass = .zero
                    return true
                }
                let raw = draw.transformNormal(cross(b.position - a.position, c.position - a.position))
                let uv: V2? = (material.opacityMap != nil || material.transmissionMap != nil)
                    ? (a.uv * w.x + b.uv * w.y + c.uv * w.z) : nil
                // The continuation estimator samples the bent path to the
                // emitter. A second, straight-through estimate would add it twice.
                if transport == .offline && material.thinWalled != true {
                    let mask = uv.flatMap { uv in material.opacityMap?.sample(uv, lod: 0).x } ?? 1
                    pass *= 1 - saturate((material.opacity ?? 1) * saturate(mask))
                } else {
                    pass *= PrincipledMath.shadowPass(material: material, cosTheta: dot(raw, direction), scale: draw.scale, uv: uv)
                }
                return pass.max() < 0.001
            }
        }
        return blocked ? .zero : pass
    }

    func foamBed(origin: V3, direction: V3, minimum: Float, maximum: Float) -> Float {
        var best = Candidate(), distance = maximum
        _ = trace(origin,direction,minimum,&distance,any:false,skipWater:false,throughFoam:true,result:&best)
        return best.draw >= 0 ? distance : .infinity
    }

    @inline(__always)
    private func trace(_ origin: V3, _ direction: V3, _ minimum: Float, _ maximum: inout Float,
                       any: Bool, skipWater: Bool, throughFoam: Bool = false, asShadow: Bool = false,
                       onlyDraw: Int? = nil, result: inout Candidate) -> Bool {
        guard maximum >= minimum, direction != .zero else { return false }
        return tree.visit(RaySlabs(origin, direction), minimum: minimum, maximum: &maximum) { index, limit in
            let instance = instances[index], draw = draws[instance.index]
            if let onlyDraw, instance.index != onlyDraw { return false }
            if throughFoam && (draw.material.kind == .whitewater || draw.material.kind == .glass || draw.material.isRainStreak) { return false }
            if (any || asShadow) && (draw.material.kind == .glass || draw.material.kind == .whitewater ||
                       (skipWater && !draw.material.kind.castsShadow)) { return false }
            let local = instance.inverse(origin - draw.offset), delta = instance.inverse(direction)
            let ray = TriangleRay(local, delta)
            let mesh = instance.geometry.mesh
            return instance.geometry.tree.visit(RaySlabs(local, delta), minimum: minimum, maximum: &limit) { i, upper in
                let a = mesh.vertices[Int(mesh.indices[i])], b = mesh.vertices[Int(mesh.indices[i + 1])]
                let c = mesh.vertices[Int(mesh.indices[i + 2])]
                guard let (t, w) = ray.intersect(a.position, b.position, c.position, minimum, upper) else { return false }
                if draw.material.alphaCutoff > 0, let map = draw.material.albedo {
                    let uv = a.uv * w.x + b.uv * w.y + c.uv * w.z
                    if map.sample(uv, lod: 0).w < draw.material.alphaCutoff { return false }
                }
                if any { return true }
                if t == upper && result.draw >= 0 {
                    // At a flush joint an opaque frame owns the shared plane,
                    // independent of traversal order or scene insertion order.
                    let pane = draw.material.kind == .glass
                    if pane != (draws[result.draw].material.kind == .glass) {
                        if pane { return false }
                    } else if instance.index > result.draw || (instance.index == result.draw && i >= result.triangle) {
                        return false
                    }
                }
                upper = t
                result = Candidate(draw: instance.index, triangle: i, weights: w)
                return false
            }
        }
    }
}
