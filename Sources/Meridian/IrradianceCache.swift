import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// Frame-local receiver selection with persistent, geometry-relative ray history.
/// A static scene needs no ray world rebuild, traces, or texture uploads.
final class IrradianceCache {
    private(set) var metrics = IrradianceMetrics()
    private struct Shape: Hashable {
        let mesh: ObjectIdentifier
        let scale: V3
        let foliage: Bool
        let limit: Int
    }

    private struct Instance: Hashable {
        let mesh: ObjectIdentifier
        let albedo, orm, glow: ObjectIdentifier?
        let scale, color, emission: V3
        let position: D3
        let yaw, metallic, cutoff: Float
        let kind: SurfaceKind
        let blend: BoxBlend?

        init(_ draw: Draw, eye: D3) {
            let m = draw.material
            blend = m.boxBlend
            mesh = ObjectIdentifier(draw.mesh)
            albedo = m.albedo.map(ObjectIdentifier.init)
            orm = m.orm.map(ObjectIdentifier.init)
            glow = m.emissionMap.map(ObjectIdentifier.init)
            color = m.color
            emission = m.emission
            metallic = m.metallic
            cutoff = m.alphaCutoff
            kind = m.kind
            scale = draw.scale
            yaw = draw.yaw
            // Camera-relative Float roundoff should not dirty static geometry.
            // Keep the absolute coordinate in Double even near the world limit.
            let p = (eye + D3(draw.offset)) * 1024
            position = D3(p.x.rounded(), p.y.rounded(), p.z.rounded()) / 1024
        }
    }

    private struct Source {
        // Retain immutable assets for the lifetime of their identity keys.
        let draw: Draw
        let bounds: IrradianceBounds
    }

    /// A receiver can span hundreds of surfels. Each batch has exactly one
    /// writer during concurrentPerform and is read only after the join.
    private final class Batch: @unchecked Sendable {
        let surfels: ArraySlice<IrradianceChart.Surfel>
        var pixels: [V4]
        var paths = [IrradianceTrace.Path]()
        var upload = false
        var traced = 0
        /// The emitter light each surfel's paths bring back, its first
        /// bounce, kept as the paths are lit.
        var glow: [V3]
        /// Where each surfel's paths end, as shares of the surfels the
        /// renderers read there, each a place in the bounce's one list of
        /// every receiver's surfels: `weights[spans[s]..<spans[s + 1]]` read
        /// `reads`. Made again only when a path is traced again or the list
        /// is laid out anew, so a frame in which only the light changes
        /// carries it on without a lookup.
        var spans = [Int]()
        var reads = [Int32]()
        var weights = [V3]()
        var linked = false
        /// Whether most of each surfel's paths end right in front of it: a
        /// surfel on a wall hidden behind a sign, or on a floor under a
        /// crate. Made with the links, from the same paths.
        var buried = [Bool]()
        /// Whether the links last made changed `buried`.
        var reburied = false

        init(_ surfels: ArraySlice<IrradianceChart.Surfel>) {
            self.surfels = surfels
            pixels = Array(repeating: .zero, count: surfels.count)
            glow = Array(repeating: .zero, count: surfels.count)
            paths.reserveCapacity(surfels.count * IrradianceTrace.count)
        }

        func update(_ draw: Draw, trace: IrradianceTrace) {
            traced = 0
            let cold = paths.isEmpty, count = IrradianceTrace.count
            defer { if traced > 0 { linked = false } }
            upload = cold
            guard cold || trace.relight || !trace.changes.isEmpty else { return }
            for (index, surfel) in surfels.enumerated() {
                let n = draw.rotate(surfel.normal)
                let origin = draw.offset + draw.rotate(surfel.position) + n * 0.001
                let first = index * count
                var changed = cold
                for i in 0..<count {
                    if cold {
                        paths.append(trace.trace(i, from: origin, normal: n))
                        traced += 1
                    } else if trace.dirty(paths[first + i], from: origin) {
                        let fresh = trace.trace(i, from: origin, normal: n)
                        traced += 1
                        if fresh.light != paths[first + i].light { changed = true }
                        paths[first + i] = fresh
                    } else {
                        let old = paths[first + i].light
                        trace.updateLighting(&paths[first + i], sample: i, from: origin)
                        if old != paths[first + i].light { changed = true }
                    }
                }
                guard changed else { continue }
                var sum = V3.zero, bright = V3.zero
                for i in first..<(first + count) {
                    sum += paths[i].light
                    if paths[i].diffuse != .zero { bright += paths[i].diffuse * paths[i].glow }
                }
                glow[index] = bright / Float(count)
                let rgb = sum / Float(count)
                func hdr(_ x: Float) -> Float { min(65504, max(0, x)) }
                pixels[index] = V4(hdr(rgb.x), hdr(rgb.y), hdr(rgb.z), 1)
                upload = true
            }
        }
    }

    private struct Receiver: Sendable {
        let chart: IrradianceChart
        let limit: Int
        let batches: [Batch]
        var image: Texture2D?
        /// Emitter light after its first bounce, one a surfel in the
        /// batches' order, added over what the paths bring. Empty in a
        /// scene that lights nothing from emission.
        var extra = [V3]()
        /// Whether `extra` changed since the image was made.
        var rebounced = false

        init(chart: IrradianceChart, limit: Int) {
            self.chart = chart
            self.limit = limit
            let size = 16
            batches = stride(from: 0, to: chart.surfels.count, by: size).map { first in
                Batch(chart.surfels[first..<min(first + size, chart.surfels.count)])
            }
        }

        mutating func publish() {
            guard rebounced || batches.contains(where: \.upload) else { return }
            rebounced = false
            var pixels = Array(repeating: V4.zero, count: chart.width * chart.height)
            var k = 0
            for batch in batches {
                for (surfel, value) in zip(batch.surfels, batch.pixels) {
                    var value = value
                    if k < extra.count {
                        let more = extra[k]
                        func hdr(_ x: Float) -> Float { min(65504, max(0, x)) }
                        value = V4(hdr(value.x + more.x), hdr(value.y + more.y), hdr(value.z + more.z), value.w)
                    }
                    pixels[surfel.pixel] = value
                    k += 1
                }
            }
            let level = Texture2D.Level(validatedWidth: chart.width, height: chart.height, pixels: pixels)
            image = Texture2D(singleLevel: level)
        }
    }

    private struct Job {
        let key: Instance
        let index: Int
        var receiver: Receiver
    }

    private let rays = RayCache()
    private var sources = [Instance: Source]()
    private var meshes = [ObjectIdentifier: IrradianceBounds]()
    private var charts = [Shape: IrradianceChart]()
    private var receivers = [Instance: Receiver]()
    private var lastSun = V3.zero, lastRadiance = V3.zero
    private var shadowDirections: [V3] = []
    private var lastLights = [PointLight]()
    /// An emitter's place and shape, and all of it, held where a moving eye leaves them alone.
    private var lastEmitters = [(shape: [Double], light: [Float])]()
    /// A lasting name for each instance in reach, which paths keep to say what they end on.
    private var ids = [Instance: Int32]()
    private var nextID: Int32 = 0

    func illuminate(_ draws: inout [Draw], camera: Camera, environment: SceneEnvironment, anchor: D3? = nil) {
        metrics = IrradianceMetrics()
        let clock = ContinuousClock()
        let start = clock.now
        let strength = environment.indirect ?? 0
        guard strength > 0 else {
            for i in draws.indices { draws[i].irradiance = nil }
            return
        }
        let eye = camera.position
        let radius: Float = 32
        // Keep nearby cuts in the same lighting region. A remote camera can
        // move the region, but always retains half the radius around its eye.
        let towardAnchor = V3((anchor ?? eye) - eye)
        let focus = towardAnchor * min(1, radius * 0.5 / max(0.0001, length(towardAnchor)))
        let reach = radius + IrradianceTrace.reach + IrradianceTrace.shadowReach
        var active = [Instance: Source]()
        var bounds = [ObjectIdentifier: IrradianceBounds]()
        var candidates = [(key: Instance, index: Int, distance: Float)]()
        var indices = [Int]()
        var keys = [Instance]()
        var changes = [IrradianceBounds]()
        for i in draws.indices {
            draws[i].irradiance = nil
            // A mesh under the brush lights the scene as its last stroke left it.
            let draw = draws[i].settled, m = draw.material
            guard m.kind != .water, m.kind != .glass, m.kind != .whitewater, draw.mesh.indexCount > 0,
                  length(draw.offset - focus) <= draw.radius + reach else { continue }
            let id = ObjectIdentifier(draw.mesh)
            let local = bounds[id] ?? meshes[id] ?? IrradianceBounds(draw.mesh)
            let scaled = local.scaled(draw.scale)
            let box = scaled.placed(draw, at: draw.offset)
            let distance = box.distanceSquared(to: focus)
            guard distance <= reach * reach else { continue }
            bounds[id] = local
            let key = Instance(draw, eye: eye)
            if active[key] == nil {
                active[key] = Source(draw: draw, bounds: scaled)
                indices.append(i)
                keys.append(key)
                if sources.removeValue(forKey: key) == nil { changes.append(box) }
            }
            let crown = m.kind == .foliage && m.orm == nil && m.roughness >= 0.99
            if distance <= radius * radius && m.color != .zero && !crown {
                candidates.append((key, i, distance))
            }
        }
        for (key, old) in sources {
            changes.append(old.bounds.placed(old.draw, at: V3(key.position - eye)))
        }
        sources = active
        meshes = bounds
        ids = ids.filter { active[$0.key] != nil }
        for key in keys where ids[key] == nil {
            ids[key] = nextID
            nextID = nextID == .max ? 0 : nextID + 1
        }
        let sun = normalized(environment.sunDirection), radiance = environment.sunColor
        let lights = PointLight.active(environment.lights, to: eye)
        let pointsChanged = lights != lastLights
        var changedLights: UInt32 = 0
        if pointsChanged {
            for i in lights.indices where i >= lastLights.count || lights[i] != lastLights[i] {
                changedLights |= 1 << i
            }
        }
        // Emitting surfaces within reach light the bounce as they light the frame.
        let budget = environment.emitterBudget ?? EmitterLights.most
        let emitters = EmitterLights(indices.map { draws[$0].settled }, budget: budget, shadows: false).lights
        let glows = emitters.map { light -> (shape: [Double], light: [Float]) in
            let p = (eye + D3(light.position)) * 1024
            return ([p.x.rounded(), p.y.rounded(), p.z.rounded(), Double(light.center.w)]
                        + [light.u, light.v].flatMap { [Double($0.x), Double($0.y), Double($0.z), Double($0.w)] },
                    [light.radiance.x, light.radiance.y, light.radiance.z, light.range.x])
        }
        var changedEmitters: UInt32 = 0
        for i in glows.indices where i >= lastEmitters.count || glows[i].shape != lastEmitters[i].shape {
            changedEmitters |= 1 << i
        }
        let emittersChanged = glows.count != lastEmitters.count || changedEmitters != 0
            || zip(glows, lastEmitters).contains { $0.light != $1.light }
        lastEmitters = glows
        let lightsChanged = pointsChanged || emittersChanged
        let relight = sun != lastSun || radiance != lastRadiance || lightsChanged
        var changedDirections: UInt32 = 0
        if sun != lastSun || shadowDirections.isEmpty {
            let next = IrradianceTrace.solarDirections(sun)
            for i in next.indices where shadowDirections.isEmpty || next[i] != shadowDirections[i] {
                changedDirections |= 1 << i
            }
            shadowDirections = next
        }
        lastSun = sun
        lastRadiance = radiance
        lastLights = lights

        // Resolve close surfaces first. A distant terrain tile uses far fewer
        // probes than a wall at arm's length. Bound work even for a debris cloud.
        candidates.sort { $0.distance < $1.distance }
        var jobs = [Job](), used = [Shape: IrradianceChart]()
        var scheduled = Set<Instance>()
        var remaining = 2560, cold = false
        for (key, i, distance) in candidates {
            if remaining <= 0 { break }
            guard scheduled.insert(key).inserted else { continue }
            let draw = draws[i].settled
            let limit = distance < 100 ? 14 : distance < 400 ? 7 : 3
            let shape = Shape(mesh: ObjectIdentifier(draw.mesh), scale: draw.scale,
                              foliage: draw.material.kind == .foliage, limit: limit)
            let chart = used[shape] ?? charts[shape] ?? IrradianceChart(draw, bounds: active[key]!.bounds, limit: limit)
            used[shape] = chart
            guard !chart.surfels.isEmpty else { continue }
            let receiver: Receiver
            if let previous = receivers.removeValue(forKey: key), previous.limit == limit {
                receiver = previous
            } else {
                receiver = Receiver(chart: chart, limit: limit)
                cold = true
            }
            jobs.append(Job(key: key, index: i, receiver: receiver))
            remaining -= chart.surfels.count
        }
        receivers.removeAll(keepingCapacity: true)
        charts = used
        guard !jobs.isEmpty else { return }
        if cold || relight || !changes.isEmpty {
            // Preserve the scene's draw order for deterministic coincident hits.
            let local = indices.map { draws[$0].settled }
            let beginWorld = clock.now
            var lighting = IrradianceTrace(world: rays.world(local), draws: local, height: Float(eye.y),
                                        sun: sun, radiance: radiance, lights: lights.map { LocalLight($0, eye: eye) },
                                        changes: IrradianceChanges(changes), relight: relight, shadowDirections: shadowDirections,
                                        changedDirections: changedDirections, lightsChanged: lightsChanged, changedLights: changedLights)
            lighting.emitters = emitters
            lighting.direct = budget > 0
            lighting.changedEmitters = changedEmitters
            lighting.ids = keys.map { ids[$0] ?? -1 }
            let trace = lighting
            let beginRays = clock.now
            let input = draws
            let work = jobs.flatMap { job in job.receiver.batches.map { (job.index, $0) } }
            let update: @Sendable (Int) -> Void = { i in
                let (index, batch) = work[i]
                batch.update(input[index], trace: trace)
            }
            #if canImport(Dispatch)
            DispatchQueue.concurrentPerform(iterations: work.count, execute: update)
            #else
            for i in work.indices { update(i) }
            #endif
            if !emitters.isEmpty && budget > 0 {
                rebound(&jobs, draws: input)
            } else {
                for i in jobs.indices where !jobs[i].receiver.extra.isEmpty {
                    jobs[i].receiver.extra = []
                    jobs[i].receiver.rebounced = true
                }
            }
            for i in jobs.indices { jobs[i].receiver.publish() }
            metrics = IrradianceMetrics(chartMS: (beginWorld - start).millisecondsValue,
                                        accelerationMS: (beginRays - beginWorld).millisecondsValue,
                                        lightingMS: (clock.now - beginRays).millisecondsValue,
                                        tracedPaths: work.reduce(0) { $0 + $1.1.traced })
        }
        for job in jobs { receivers[job.key] = job.receiver }
        for (key, i, _) in candidates {
            guard let receiver = receivers[key], let texture = receiver.image else { continue }
            let chart = receiver.chart
            draws[i].irradiance = Irradiance(texture: texture, origin: chart.origin, density: chart.density,
                                             size: chart.size, strength: strength)
        }
    }

    /// The share of its first bounce under which a bounce of emitter light
    /// ends the carrying.
    static let enough: Float = 0.01
    /// The most further bounces emitter light is carried through.
    var bounces = 8
    /// Where each receiver's surfels start in the bounce's one list, and
    /// how many it has, as the links were made against.
    private var linkedAt = [Int32: Int](), linkedSizes = [Int32: Int]()
    /// The buried surfels, by their place in the bounce's one list, each
    /// with the open surfels around it in its chart whose emitter light it
    /// takes instead of its own. In the order they are filled, so a surfel
    /// deeper in can take from one filled before it.
    private var fills = Fills()

    private struct Fills {
        var targets = [Int](), spans = [0], sources = [Int](), weights = [Float]()
        var isEmpty: Bool { targets.isEmpty }

        func apply(_ field: Field) {
            for (f, target) in targets.enumerated() {
                var sum = V3.zero
                for i in spans[f]..<spans[f + 1] { sum += field.store[sources[i]] * weights[i] }
                field.store[target] = sum
            }
        }
    }

    /// A path that ends nearer than this has hit what stands right in front
    /// of the surfel it left.
    static let near: Float = 0.1

    /// A receiver as a path that ends on it reads it: its place, its
    /// chart's frame, and where in one list of all charts' pixels its own
    /// pixels start. Plain values only, so the many threads that read it
    /// share nothing they must count.
    private struct Target: Sendable {
        let offset: V3
        let cosine, sine: Float
        let origin, density, size: V3
        let width, height, start: Int

        func unrotate(_ p: V3) -> V3 {
            V3(p.x * cosine + p.z * sine, p.y, p.z * cosine - p.x * sine)
        }
    }

    /// Carries the emitter light the paths found around the receivers again.
    ///
    /// Each path brings back the light the emitters give where it lands,
    /// which is that light's first bounce. Where a path lands on another
    /// receiver, that receiver's own gathered light, read from its chart at
    /// the place and the way the path's end faces, is the light that has
    /// bounced once more, and so on. No ray is cast: the paths traced for the
    /// first bounce are reused. Where a path ends is turned once into shares
    /// of the few surfels the chart is read from there, and kept until the
    /// path is traced again, so each bounce is a sum of a few shares a
    /// surfel. Only light from emitters is carried. Sky, sun and point lights
    /// keep the one bounce they had, so a scene with no emitter is lit as it
    /// was before, to the bit.
    private func rebound(_ jobs: inout [Job], draws: [Draw]) {
        var at = [Int32: Int](), sizes = [Int32: Int](), starts = [Int](), total = 0
        var items = [(job: Int, batch: Int, first: Int)]()
        for (j, job) in jobs.enumerated() {
            let size = job.receiver.chart.surfels.count
            if let id = ids[job.key] { at[id] = total; sizes[id] = size }
            starts.append(total)
            var first = 0
            for (b, batch) in job.receiver.batches.enumerated() {
                items.append((j, b, first))
                first += batch.surfels.count
            }
            total += size
        }
        // A receiver that moved in the list, or whose chart is another than
        // the links were made for, leaves every link to it pointing at the
        // wrong surfels.
        // The fills name surfels by their place in the list too.
        var refill = false
        if at != linkedAt || sizes != linkedSizes {
            for job in jobs { for batch in job.receiver.batches { batch.linked = false } }
            linkedAt = at
            linkedSizes = sizes
            refill = true
        }
        let work = items, snapshot = jobs, count = IrradianceTrace.count, offsets = starts
        func each(_ body: @escaping @Sendable (Int) -> Void) {
            #if canImport(Dispatch)
            DispatchQueue.concurrentPerform(iterations: work.count, execute: body)
            #else
            for w in work.indices { body(w) }
            #endif
        }
        if snapshot.contains(where: { $0.receiver.batches.contains { !$0.linked } }) {
            var found = [Int32: Target](), held = [Int32]()
            for job in snapshot {
                guard let id = ids[job.key], let place = at[id] else { continue }
                let chart = job.receiver.chart, draw = draws[job.index], start = held.count
                held.append(contentsOf: repeatElement(-1, count: chart.width * chart.height))
                var k = Int32(place)
                for batch in job.receiver.batches {
                    for surfel in batch.surfels { held[start + surfel.pixel] = k; k += 1 }
                }
                found[id] = Target(offset: draw.offset, cosine: draw.cosine, sine: draw.sine, origin: chart.origin,
                                   density: chart.density, size: chart.size, width: chart.width, height: chart.height, start: start)
            }
            let targets = found, pixels = held
            each { w in
                let item = work[w], job = snapshot[item.job], batch = job.receiver.batches[item.batch]
                guard !batch.linked else { return }
                let draw = draws[job.index]
                Self.link(batch, offset: draw.offset, cosine: draw.cosine, sine: draw.sine,
                          targets: targets, pixels: pixels, count: count)
            }
            // Most frames retrace a few paths and bury or free no surfel.
            if refill || snapshot.contains(where: { $0.receiver.batches.contains(where: \.reburied) }) {
                fills = Self.fills(snapshot, ids: ids, targets: targets, pixels: pixels)
                for job in snapshot { for batch in job.receiver.batches { batch.reburied = false } }
            }
        }
        // The first bounce, then each further one from the last.
        var last = Field(total), made = Field(total), first: Float = 0
        for item in work {
            let batch = snapshot[item.job].receiver.batches[item.batch], base = offsets[item.job] + item.first
            for (s, value) in batch.glow.enumerated() {
                last.store[base + s] = value
                first += rayLuminance(value)
            }
        }
        guard first > 0 else {
            for j in jobs.indices where !jobs[j].receiver.extra.isEmpty {
                jobs[j].receiver.extra = []
                jobs[j].receiver.rebounced = true
            }
            return
        }
        var extra = [V3](repeating: .zero, count: total)
        // A buried surfel takes the light of the open ones around it, so
        // that a renderer reading between the two, on the wall right beside
        // a sign, reads the wall's light and not the dark behind the sign.
        if !fills.isEmpty {
            for t in fills.targets { extra[t] -= last.store[t] }
            fills.apply(last)
            for t in fills.targets { extra[t] += last.store[t] }
        }
        for _ in 0..<bounces {
            let from = last, into = made
            each { w in
                let item = work[w], batch = snapshot[item.job].receiver.batches[item.batch]
                let base = offsets[item.job] + item.first
                guard batch.spans.count == batch.surfels.count + 1 else {
                    for s in 0..<batch.surfels.count { into.store[base + s] = .zero }
                    return
                }
                batch.weights.withUnsafeBufferPointer { weights in
                    batch.reads.withUnsafeBufferPointer { reads in
                        for s in 0..<batch.surfels.count {
                            var sum = V3.zero
                            for i in batch.spans[s]..<batch.spans[s + 1] {
                                sum += weights[i] * from.store[Int(reads[i])]
                            }
                            into.store[base + s] = sum
                        }
                    }
                }
            }
            fills.apply(into)
            var added: Float = 0
            for k in 0..<total {
                extra[k] += into.store[k]
                added += rayLuminance(into.store[k])
            }
            swap(&last, &made)
            if added < Self.enough * first { break }
        }
        for j in jobs.indices {
            let mine = Array(extra[offsets[j]..<(offsets[j] + jobs[j].receiver.chart.surfels.count)])
            guard jobs[j].receiver.extra != mine else { continue }
            jobs[j].receiver.extra = mine
            jobs[j].receiver.rebounced = true
        }
    }

    /// Turns where each of a batch's paths ends into shares of the surfels
    /// the renderers read there, as `Irradiance.sample` reads a chart: each
    /// of the three projections the end's normal leans along, between four
    /// pixels, over the pixels that hold a surfel.
    private static func link(_ batch: Batch, offset: V3, cosine: Float, sine: Float,
                             targets: [Int32: Target], pixels: [Int32], count: Int) {
        var spans = [0], reads = [Int32](), weights = [V3]()
        spans.reserveCapacity(batch.surfels.count + 1)
        var taps = [(place: Int32, weight: V3)]()
        func rotate(_ p: V3) -> V3 { V3(p.x * cosine - p.z * sine, p.y, p.x * sine + p.z * cosine) }
        let traced = batch.paths.count == batch.surfels.count * count
        let buried = (0..<batch.surfels.count).map { s in
            traced && batch.paths[(s * count)..<((s + 1) * count)].filter {
                dot($0.delta, $0.delta) < near * near
            }.count * 2 > count
        }
        batch.reburied = buried != batch.buried
        batch.buried = buried
        for (s, surfel) in batch.surfels.enumerated() {
            defer { spans.append(reads.count) }
            guard traced else { continue }
            let n = rotate(surfel.normal)
            let origin = offset + rotate(surfel.position) + n * 0.001
            taps.removeAll(keepingCapacity: true)
            for path in batch.paths[(s * count)..<((s + 1) * count)] {
                guard path.diffuse != .zero, path.hit >= 0, let chart = targets[path.hit] else { continue }
                let begun = taps.count, size = chart.size
                let p = (chart.unrotate(origin + path.delta - chart.offset) - chart.origin) * chart.density
                let q = V3(min(size.x - 0.5, max(0.5, p.x)), min(size.y - 0.5, max(0.5, p.y)), min(size.z - 0.5, max(0.5, p.z)))
                let d = chart.unrotate(path.normal), squared = d * d, w = squared * squared
                var covered: Float = 0
                func read(_ uv: V2, _ side: Float, _ weight: Float) {
                    let x = uv.x - 0.5, y = uv.y + (side < 0 ? Float(chart.height / 2) : 0) - 0.5
                    let fx = x.rounded(.down), fy = y.rounded(.down), tx = x - fx, ty = y - fy
                    let left = fx < 0 ? chart.width - 1 : Int(fx), right = left + 1 == chart.width ? 0 : left + 1
                    let top = fy < 0 ? chart.height - 1 : Int(fy), bottom = top + 1 == chart.height ? 0 : top + 1
                    func tap(_ pixel: Int, _ share: Float) {
                        let k = pixels[chart.start + pixel]
                        guard k >= 0, share > 0 else { return }
                        taps.append((k, V3(repeating: share * weight)))
                        covered += share * weight
                    }
                    tap(top * chart.width + left, (1 - tx) * (1 - ty))
                    tap(top * chart.width + right, tx * (1 - ty))
                    tap(bottom * chart.width + left, (1 - tx) * ty)
                    tap(bottom * chart.width + right, tx * ty)
                }
                if w.x > 0.005 { read(V2(q.y, q.z), d.x, w.x) }
                if w.y > 0.005 { read(V2(q.z + size.y, q.x), d.y, w.y) }
                if w.z > 0.005 { read(V2(q.x + size.y + size.z, q.y), d.z, w.z) }
                guard covered > 0.001 else { taps.removeSubrange(begun...); continue }
                let scale = path.diffuse / (covered * Float(count))
                for t in begun..<taps.count { taps[t].weight *= scale }
            }
            // Many paths read the same few surfels: one share each.
            taps.sort { $0.place < $1.place }
            let open = reads.count
            for tap in taps {
                if reads.count > open, reads[reads.count - 1] == tap.place {
                    weights[weights.count - 1] += tap.weight
                } else {
                    reads.append(tap.place)
                    weights.append(tap.weight)
                }
            }
        }
        batch.spans = spans
        batch.reads = reads
        batch.weights = weights
        batch.linked = true
    }

    /// For each buried surfel, the open surfels beside it in the same
    /// projection of its chart, and how much each counts: those that share
    /// a side twice those that share a corner. A surfel with no open one
    /// beside it waits for a ring filled before it, up to four rings deep.
    private static func fills(_ jobs: [Job], ids: [Instance: Int32], targets: [Int32: Target],
                              pixels: [Int32]) -> Fills {
        var result = Fills()
        var open = [Bool](), waiting = [Int](), later = [Int](), filled = [Int]()
        for job in jobs {
            guard job.receiver.batches.contains(where: { $0.buried.contains(true) }),
                  let id = ids[job.key], let target = targets[id] else { continue }
            let chart = job.receiver.chart, size = chart.size, rows = chart.height / 2
            func place(_ pixel: Int) -> Int32 { pixels[target.start + pixel] }
            open.removeAll(keepingCapacity: true)
            for pixel in 0..<(chart.width * chart.height) { open.append(place(pixel) >= 0) }
            waiting.removeAll(keepingCapacity: true)
            for batch in job.receiver.batches where batch.buried.count == batch.surfels.count {
                for (surfel, deep) in zip(batch.surfels, batch.buried) where deep {
                    open[surfel.pixel] = false
                    waiting.append(surfel.pixel)
                }
            }
            waiting.sort()
            for _ in 0..<4 where !waiting.isEmpty {
                later.removeAll(keepingCapacity: true)
                filled.removeAll(keepingCapacity: true)
                for pixel in waiting {
                    let row = pixel / chart.width, column = pixel % chart.width
                    let side = row / rows, r = row % rows
                    // The projection the pixel lies in: where its columns start and its size.
                    let (start, across, down): (Int, Int, Int) = column < Int(size.y)
                        ? (0, Int(size.y), Int(size.z))
                        : column < Int(size.y + size.z) ? (Int(size.y), Int(size.z), Int(size.x))
                        : (Int(size.y + size.z), Int(size.x), Int(size.y))
                    let c = column - start, begun = result.sources.count
                    var sum: Float = 0
                    for dy in -1...1 {
                        for dx in -1...1 where dx != 0 || dy != 0 {
                            let x = c + dx, y = r + dy
                            guard x >= 0, x < across, y >= 0, y < down else { continue }
                            let other = (y + side * rows) * chart.width + start + x
                            guard open[other] else { continue }
                            let weight: Float = dx == 0 || dy == 0 ? 1 : 0.5
                            result.sources.append(Int(place(other)))
                            result.weights.append(weight)
                            sum += weight
                        }
                    }
                    guard sum > 0 else { later.append(pixel); continue }
                    for i in begun..<result.weights.count { result.weights[i] /= sum }
                    result.targets.append(Int(place(pixel)))
                    result.spans.append(result.sources.count)
                    filled.append(pixel)
                }
                // A ring is filled from the one before it, never from itself.
                for pixel in filled { open[pixel] = true }
                swap(&waiting, &later)
            }
        }
        return result
    }

    /// A value for every surfel of every receiver, in one list. The work
    /// items of a bounce write it at once, each only its own batch's places.
    private final class Field: @unchecked Sendable {
        let store: UnsafeMutableBufferPointer<V3>
        init(_ count: Int) {
            store = .allocate(capacity: max(1, count))
            store.initialize(repeating: .zero)
        }
        deinit { store.deallocate() }
    }
}
