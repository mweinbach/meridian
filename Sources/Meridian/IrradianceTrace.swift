import Foundation

struct IrradianceBounds: Sendable {
    let low, high: V3

    init(low: V3, high: V3) {
        self.low = low
        self.high = high
    }

    init(_ mesh: Mesh) {
        var a = V3(repeating: .infinity), b = -a
        for vertex in mesh.vertices {
            let p = vertex.position
            a = V3(min(a.x, p.x), min(a.y, p.y), min(a.z, p.z))
            b = V3(max(b.x, p.x), max(b.y, p.y), max(b.z, p.z))
        }
        self.init(low: a, high: b)
    }

    func scaled(_ scale: V3) -> Self {
        let a = low * scale, b = high * scale
        return Self(low: V3(min(a.x, b.x), min(a.y, b.y), min(a.z, b.z)),
                    high: V3(max(a.x, b.x), max(a.y, b.y), max(a.z, b.z)))
    }

    func placed(_ draw: Draw, at offset: V3) -> Self {
        let center = draw.rotate((low + high) * 0.5) + offset
        let size = (high - low) * 0.5
        let x = draw.rotate(V3(size.x, 0, 0)), z = draw.rotate(V3(0, 0, size.z))
        // Enclose the secondary-ray bias and world-key quantization too.
        let half = V3(abs(x.x) + abs(z.x), size.y, abs(x.z) + abs(z.z)) + V3(repeating: 0.005)
        return Self(low: center - half, high: center + half)
    }

    func distanceSquared(to p: V3) -> Float {
        let q = V3(max(0, low.x - p.x, p.x - high.x), max(0, low.y - p.y, p.y - high.y),
                   max(0, low.z - p.z, p.z - high.z))
        return dot(q, q)
    }

    func intersects(_ origin: V3, delta: V3) -> Bool {
        let end = origin + delta
        if min(origin.x, end.x) > high.x || max(origin.x, end.x) < low.x ||
           min(origin.y, end.y) > high.y || max(origin.y, end.y) < low.y ||
           min(origin.z, end.z) > high.z || max(origin.z, end.z) < low.z { return false }
        // The remaining separating axes are perpendicular to this segment and
        // each box axis. No reciprocal, including for rays parallel to a wall.
        let p = origin - low + end - high, width = high - low
        let r = cross(p, delta)
        let x = abs(delta.x), y = abs(delta.y), z = abs(delta.z)
        return abs(r.x) <= width.y * z + width.z * y && abs(r.y) <= width.x * z + width.z * x
            && abs(r.z) <= width.x * y + width.y * x
    }
}

// A fracture can replace one wall with hundreds of moving instances. Traverse
// their bounds in a stackless tree rather than checking every shard per ray.
struct IrradianceChanges: Sendable {
    private struct Node: Sendable {
        let box: IrradianceBounds
        var end: Int
    }
    private var nodes = [Node]()
    var isEmpty: Bool { nodes.isEmpty }

    init(_ changes: [IrradianceBounds]) {
        guard !changes.isEmpty else { return }
        nodes.reserveCapacity(2 * changes.count - 1)
        var boxes = changes
        build(&boxes, changes.indices)
    }

    private mutating func build(_ boxes: inout [IrradianceBounds], _ range: Range<Int>) {
        let index = nodes.count
        if range.count == 1 {
            nodes.append(Node(box: boxes[range.lowerBound], end: index + 1))
            return
        }
        var a = V3(repeating: .infinity), b = -a
        for i in range {
            let p = boxes[i].low, q = boxes[i].high
            a = V3(min(a.x, p.x), min(a.y, p.y), min(a.z, p.z))
            b = V3(max(b.x, q.x), max(b.y, q.y), max(b.z, q.z))
        }
        nodes.append(Node(box: IrradianceBounds(low: a, high: b), end: 0))
        let extent = b - a
        let axis = extent.z > max(extent.x, extent.y) ? 2 : extent.x > extent.y ? 0 : 1
        boxes[range].sort { $0.low[axis] + $0.high[axis] < $1.low[axis] + $1.high[axis] }
        let mid = range.lowerBound + range.count / 2
        build(&boxes, range.lowerBound..<mid)
        build(&boxes, mid..<range.upperBound)
        nodes[index].end = nodes.count
    }

    func intersects(_ origin: V3, delta: V3) -> Bool {
        var i = 0
        while i < nodes.count {
            let node = nodes[i]
            if node.box.intersects(origin, delta: delta) {
                i += 1
                if node.end == i { return true }
            } else {
                i = node.end
            }
        }
        return false
    }
}

private func hemisphere(_ sample: V3, normal n: V3) -> V3 {
    // Stable orthonormal frame even at either pole.
    let sign: Float = n.z >= 0 ? 1 : -1
    let a = -1 / (sign + n.z), b = n.x * n.y * a
    let t = V3(1 + sign * n.x * n.x * a, sign * b, -sign * n.x)
    let u = V3(b, sign + n.y * n.y * a, -n.y)
    return t * sample.x + u * sample.y + n * sample.z
}

struct IrradianceTrace: Sendable {
    struct Path: Sendable {
        let delta, sky: V3
        let emission, normal, diffuse: V3
        let occlusion: Float
        var skylight = V3.zero
        var local = V3.zero
        var light: V3
        var sunlit = false
        var visibleLights: UInt32 = 0
        var visibleEmitters: UInt32 = 0
        /// What the emitter lights alone give the hit, before its colour:
        /// the part of `local` the cache carries on for later bounces.
        var glow = V3.zero
        /// The surface the path ends on, by `IrradianceTrace.ids`, or -1.
        var hit: Int32 = -1

        init(light: V3, delta: V3, sky: V3 = .zero, normal: V3 = .zero, diffuse: V3 = .zero, occlusion: Float = 1) {
            self.light = light
            emission = light
            self.delta = delta
            self.sky = sky
            self.normal = normal
            self.diffuse = diffuse
            self.occlusion = occlusion
        }
    }

    static let count = 24
    static let reach: Float = 12
    static let shadowReach: Float = 24
    private static let pattern: [V3] = (0..<count).map { i in
        // Fibonacci disk, lifted to a cosine density. Identical sequences at
        // neighboring surfels keep low sample counts coherent under motion.
        let r2 = (Float(i) + 0.5) / Float(count), angle = Float(i) * 2.3999632
        return V3(cosf(angle) * r2.squareRoot(), sinf(angle) * r2.squareRoot(), (1 - r2).squareRoot())
    }

    let world: RayWorld
    let draws: [Draw]
    let height: Float
    let sun, radiance: V3
    let lights: [LocalLight]
    let changes: IrradianceChanges
    let relight: Bool
    let shadowDirections: [V3]
    let changedDirections: UInt32
    let lightsChanged: Bool
    let changedLights: UInt32
    /// The emitting surfaces the real-time renderers light from directly.
    /// A path that ends on one takes none of its glow, which the renderer
    /// adds itself; where a path lands, they light it as they light a pixel.
    var emitters = [SurfaceLight]()
    var direct = false
    var changedEmitters: UInt32 = 0
    /// A name for each of `draws` that holds from frame to frame, so a
    /// path kept from an earlier frame still says what it ends on.
    var ids = [Int32]()

    // Only indirect solar visibility is discretized. Stagger the 24 ray
    // directions on a sub-solar-disc grid. Small sun motion advances a few
    // shadow tests, not the full diffuse path set. This is a function of the
    // current sun alone, independent of camera frame rate and history.
    static func solarDirections(_ sun: V3) -> [V3] {
        (0..<count).map { i in
            let phase = V3(Float(i), Float((i * 7) % count), Float((i * 11) % count)) / Float(count)
            let p = sun * 256 + phase
            return normalized(V3(p.x.rounded(), p.y.rounded(), p.z.rounded()) - phase)
        }
    }

    /// Geometry changes on a shadow leg must not invalidate the primary hit,
    /// its material sample or the visibility of every other light at that hit.
    func updateLighting(_ path: inout Path, sample i: Int, from origin: V3, fresh: Bool = false) {
        guard path.sky != .zero else { return }
        let p = origin + path.delta
        let hit = p + path.normal * 0.001
        let direction = shadowDirections[i]
        if fresh || changedDirections & (1 << i) != 0 || changes.intersects(hit, delta: direction * Self.shadowReach) {
            path.sunlit = dot(path.normal, direction) > 0 &&
                !world.occluded(origin: hit, direction: direction, minimum: 0.0005, maximum: Self.shadowReach)
        }
        if fresh || changes.intersects(hit, delta: path.sky) {
            let bounce = path.sky / Self.reach
            let shade = world.occluded(origin: hit, direction: bounce, minimum: 0.0005, maximum: Self.reach)
            path.skylight = shade ? .zero : sky(bounce) * path.occlusion
        }
        if fresh || lightsChanged || !changes.isEmpty {
            var local = V3.zero
            path.visibleLights &= ~changedLights
            for (index, light) in lights.enumerated() {
                let toLight = light.center - p, d2 = dot(toLight, toLight)
                let fade = 1 - d2 * light.position.w
                guard d2 > 0, fade > 0 else { continue }
                let cosine = dot(path.normal, toLight)
                guard cosine > 0 else { continue }
                let distance = d2.squareRoot(), direction = toLight / distance
                let cone = light.weight(towardLight: direction)
                guard cone > 0 else { continue }
                let limit = min(distance - 0.001, Self.shadowReach)
                let bit: UInt32 = 1 << index
                if fresh || changedLights & bit != 0 || changes.intersects(hit, delta: direction * limit) {
                    if limit > 0.0005 && world.occluded(origin: hit, direction: direction, minimum: 0.0005, maximum: limit) {
                        path.visibleLights &= ~bit
                    } else { path.visibleLights |= bit }
                }
                if path.visibleLights & bit == 0 { continue }
                local += light.radiance * ((cosine / distance) * cone * fade * fade / (Float.pi * max(d2, 0.01)))
            }
            path.visibleEmitters &= ~changedEmitters
            var glow = V3.zero
            for (index, light) in emitters.enumerated() {
                guard let g = EmitterMath.gather(light, at: p, normal: path.normal, reflected: path.normal) else { continue }
                // One ray, toward the middle of what the point sees of the light.
                let limit = min(EmitterMath.distance(light, from: hit, along: g.toward) * 0.98 - 0.001, Self.shadowReach)
                let bit: UInt32 = 1 << index
                if fresh || changedEmitters & bit != 0 || changes.intersects(hit, delta: g.toward * limit) {
                    if limit > 0.0005 && world.occluded(origin: hit, direction: g.toward, minimum: 0.0005, maximum: limit) {
                        path.visibleEmitters &= ~bit
                    } else { path.visibleEmitters |= bit }
                }
                if path.visibleEmitters & bit == 0 { continue }
                glow += light.color * (g.form * g.fade * g.fade)
            }
            path.local = local + glow
            path.glow = glow
        }
        var incoming = path.skylight + path.local
        if path.sunlit {
            let nl = max(0, dot(path.normal, sun))
            incoming += radiance * (nl / Float.pi)
        }
        path.light = path.emission + incoming * path.diffuse
    }

    func dirty(_ path: Path, from origin: V3) -> Bool {
        changes.intersects(origin, delta: path.delta)
    }

    private func sky(_ d: V3) -> V3 {
        // Low-frequency sky only. The solar disk is integrated explicitly at
        // the bounce, never sampled a second time in the diffuse estimate.
        let horizon = V3(0.28, 0.33, 0.43)
        if d.y < 0 { return mix(horizon, V3(0.065, 0.052, 0.042), (-d.y).squareRoot()) }
        return mix(horizon, V3(0.36, 0.47, 0.64), d.y)
    }

    func trace(_ i: Int, from origin: V3, normal: V3) -> Path {
        let ray = hemisphere(Self.pattern[i], normal: normal)
        guard let hit = world.hit(origin: origin, direction: ray, minimum: 0.0005, maximum: Self.reach) else {
            return Path(light: sky(ray), delta: ray * Self.reach, sky: .zero)
        }
        let delta = ray * hit.distance, p = origin + delta, n = hit.normal
        let draw = draws[hit.draw], m = draw.material
        let place = V2(hit.weights.y, hit.weights.z)
        // Where the surface fades between box projections, so do its maps.
        let blended = m.boxBlend != nil || m.forked
            ? MapTriangle(draw.mesh, hit.triangle, scale: draw.scale, box: m.boxBlend, forked: m.forked) : nil
        var base = m.color
        if let map = m.albedo {
            let texel = blended?.sample(map, at: place, lod: 1) ?? map.sample(hit.uv, lod: 1)
            base *= V3(texel.x, texel.y, texel.z)
        }
        if m.kind == .terrain { base *= TerrainMaterials.biomeTint(height: height + p.y, slope: 1 - n.y) }
        let orm = m.orm.map { blended?.sample($0, at: place, lod: 1) ?? $0.sample(hit.uv, lod: 1) } ?? V4(repeating: 1)
        let diffuse = base * ((1 - saturate(m.metallic * orm.z)) * 0.96)
        let emitted = direct && EmitterLights.casts(m) ? V3.zero : m.emitted(draw, triangle: hit.triangle, at: place, lod: 1)
        guard diffuse != .zero else { return Path(light: emitted, delta: delta, sky: .zero) }
        let bounce = hemisphere(Self.pattern[(i * 7 + 5) % Self.count], normal: n)
        var path = Path(light: emitted, delta: delta, sky: bounce * Self.reach,
                        normal: n, diffuse: diffuse, occlusion: saturate(orm.x))
        if hit.draw < ids.count { path.hit = ids[hit.draw] }
        updateLighting(&path, sample: i, from: origin, fresh: true)
        return path
    }
}
