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

        init(_ surfels: ArraySlice<IrradianceChart.Surfel>) {
            self.surfels = surfels
            pixels = Array(repeating: .zero, count: surfels.count)
            paths.reserveCapacity(surfels.count * IrradianceTrace.count)
        }

        func update(_ draw: Draw, trace: IrradianceTrace) {
            traced = 0
            let cold = paths.isEmpty, count = IrradianceTrace.count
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
                var sum = V3.zero
                for i in first..<(first + count) { sum += paths[i].light }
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

        init(chart: IrradianceChart, limit: Int) {
            self.chart = chart
            self.limit = limit
            let size = 16
            batches = stride(from: 0, to: chart.surfels.count, by: size).map { first in
                Batch(chart.surfels[first..<min(first + size, chart.surfels.count)])
            }
        }

        mutating func publish() {
            guard batches.contains(where: \.upload) else { return }
            var pixels = Array(repeating: V4.zero, count: chart.width * chart.height)
            for batch in batches {
                for (surfel, value) in zip(batch.surfels, batch.pixels) { pixels[surfel.pixel] = value }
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
        var changes = [IrradianceBounds]()
        for i in draws.indices {
            draws[i].irradiance = nil
            let draw = draws[i], m = draw.material
            guard m.kind != .water, m.kind != .glass, m.kind != .whitewater, !draw.mesh.indices.isEmpty,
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
                if sources.removeValue(forKey: key) == nil { changes.append(box) }
            }
            if distance <= radius * radius && m.color != .zero {
                candidates.append((key, i, distance))
            }
        }
        for (key, old) in sources {
            changes.append(old.bounds.placed(old.draw, at: V3(key.position - eye)))
        }
        sources = active
        meshes = bounds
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
        let emitters = EmitterLights(indices.map { draws[$0] }, budget: budget, shadows: false).lights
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
            let draw = draws[i]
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
            let local = indices.map { draws[$0] }
            let beginWorld = clock.now
            var lighting = IrradianceTrace(world: rays.world(local), draws: local, height: Float(eye.y),
                                        sun: sun, radiance: radiance, lights: lights.map { LocalLight($0, eye: eye) },
                                        changes: IrradianceChanges(changes), relight: relight, shadowDirections: shadowDirections,
                                        changedDirections: changedDirections, lightsChanged: lightsChanged, changedLights: changedLights)
            lighting.emitters = emitters
            lighting.direct = budget > 0
            lighting.changedEmitters = changedEmitters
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
}
