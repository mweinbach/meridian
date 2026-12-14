import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

public enum RayRenderError: Error, LocalizedError, Sendable, Equatable {
    case invalidSamples, invalidBounces, invalidCamera

    public var errorDescription: String? {
        switch self {
        case .invalidSamples: "Ray samples per pixel must be between 1 and 4096."
        case .invalidBounces: "Ray bounces must be between 1 and 16."
        case .invalidCamera: "Ray tracing requires a valid camera."
        }
    }
}

/// Portable scene-linear path tracer. Reuse a renderer across frames to share
/// mesh acceleration structures even as instances move or change material.
public final class RayRenderer {
    public static let sampleRange = 1...4096
    public static let bounceRange = 1...16
    /// Sample emitting surfaces and bright environments directly at every
    /// bounce. Off, they are found only by scattered rays: the same image in
    /// the limit with far more noise. Kept as a switch to check one against
    /// the other.
    public var samplesLights = true
    let cache = RayCache()

    public init() {}

    /// Bounces count scattering events after the primary hit. One bounce
    /// includes direct lighting there and one reflected or transmitted ray.
    /// Parallel transmission through a thin pane preserves the bounce budget.
    /// Seed 0 is the still-image sequence; sequences pass a per-frame seed.
    public func render(_ scene: RenderScene, settings: RenderSettings, samples: Int, bounces: Int,
                       seed: UInt32 = 0) throws -> HDRFrame {
        guard Self.sampleRange.contains(samples) else { throw RayRenderError.invalidSamples }
        guard Self.bounceRange.contains(bounces) else { throw RayRenderError.invalidBounces }
        guard scene.camera.isValid else { throw RayRenderError.invalidCamera }
        let width = settings.renderWidth, height = settings.renderHeight
        let world = cache.world(scene.allDraws)
        let pass = RayPass(scene, world: world, width: width, height: height, samples: samples, bounces: bounces, seed: seed,
                           samplesLights: samplesLights)
        let side = 16, columns = (width + side - 1) / side
        let tiles = columns * ((height + side - 1) / side)
        let frost = SoftwareFrost(width: width, height: height, side: side, draws: scene.draws)
        let pixels = [V3](unsafeUninitializedCapacity: width * height) { buffer, count in
            // Tile rectangles are disjoint. concurrentPerform joins all workers
            // before the uninitialized storage leaves this closure.
            nonisolated(unsafe) let output = buffer.baseAddress!
            let trace: @Sendable (Int) -> Void = { tile in
                let left = (tile % columns) * side, top = (tile / columns) * side
                for y in top..<min(height, top + side) {
                    for x in left..<min(width, left + side) {
                        let i = y * width + x
                        output.advanced(by: i).initialize(to: pass.pixel(x, y, index: i, frost: frost))
                    }
                }
            }
            #if canImport(Dispatch)
            DispatchQueue.concurrentPerform(iterations: tiles, execute: trace)
            #else
            for tile in 0..<tiles { trace(tile) }
            #endif
            frost?.resolve(into: output)
            count = width * height
        }
        return HDRFrame(width: width, height: height, pixels: pixels)
    }
}

struct RayPass: Sendable {
    let world: RayWorld
    let lighting: SoftwareLighting
    let lights: RayLights
    let samples, bounces: Int
    let seed: UInt32
    let center: V2
    let pixelSize, spread, near, far, fog: Float
    let optics: V4
    let clip: Float?
    let softContact: Bool

    init(_ scene: RenderScene, world: RayWorld, width: Int, height: Int, samples: Int, bounces: Int, seed: UInt32,
         samplesLights: Bool = true) {
        self.world = world
        self.seed = seed
        self.samples = samples
        self.bounces = bounces
        let camera = scene.camera
        softContact = scene.ocean.map { $0.hasCoastalSurface && camera.position.y > $0.level } == true
            && scene.allDraws.contains { $0.material.kind == .water }
        optics = camera.opticalParameters(height: height)
        center = V2(Float(width), Float(height)) * 0.5
        pixelSize = tanf(camera.fovY * 0.5) / center.y
        spread = pixelSize / Float(samples).squareRoot()
        near = camera.near
        far = camera.far
        fog = max(0, scene.fogDensity)
        clip = scene.clipBelowWater ? scene.waterLevel.map { Float($0 - camera.position.y) } : nil
        lighting = SoftwareLighting(scene, extent: center * pixelSize, shadows: nil, reflection: nil)
        lights = RayLights(scene, sampling: samplesLights)
    }

    struct PrimaryPane {
        var front = V3.zero
        var transmission = V3.zero
        var radius: Float = 0
    }

    func pixel(_ x: Int, _ y: Int, index: Int, frost: SoftwareFrost?) -> V3 {
        var color = V3.zero
        var transmitted = V4.zero, transmission = V3.zero, covered = 0
        let corner = V2(Float(x), Float(y)) - center
        for s in 0..<samples {
            var rng = RaySampler(pixel: index, sample: s, seed: seed)
            let p = (corner + RaySampler.offset(pixel: index, sample: s, samples: samples, seed: seed)) * pixelSize
            var ray = lighting.forward + lighting.right * p.x - lighting.up * p.y
            var aperture = V3.zero
            if optics.z > 0 {
                let radius = optics.z * rng.next().squareRoot(), angle = 2 * Float.pi * rng.next()
                aperture = (lighting.right * cosf(angle) + lighting.up * sinf(angle)) * radius
                ray -= aperture / optics.y
            }
            let distance = length(ray)
            let direction = ray / distance
            // Near/far are camera planes, not distances along the unit ray.
            var minimum = near * distance, maximum = far * distance
            if let clip {
                if direction.y > 0 { minimum = max(minimum, clip / direction.y) }
                else if direction.y < 0 { maximum = min(maximum, clip / direction.y) }
                else if clip > 0 { maximum = 0 }
            }
            var pane = PrimaryPane()
            let light = path(direction, aperture: aperture, minimum: minimum, maximum: maximum,
                             cone: spread / distance, rng: &rng, pane: &pane)
            if pane.radius > 0 {
                transmitted += V4(light - pane.front, pane.radius)
                transmission += pane.transmission
                covered += 1
            }
            color += light
        }
        // A partially covered pixel might contain an opaque mullion.
        if covered == samples {
            frost?.store(transmitted / Float(samples), transmission: transmission / Float(samples), x: x, y: y)
        }
        return color / Float(samples)
    }

    func path(_ initial: V3, aperture: V3, minimum: Float, maximum: Float, cone: Float,
                      rng: inout RaySampler, pane: inout PrimaryPane, reflected: (width: Float, pdf: Float)? = nil) -> V3 {
        var radiance = V3.zero, throughput = V3(repeating: 1)
        var origin = aperture, direction = initial
        var width = reflected?.width ?? 0, divergence = cone, previousPDF = reflected?.pdf ?? 0
        var water: V3?
        let freshwater = V3(0.89, 0.41, 0.34)
        var extinction = freshwater
        var depth = reflected == nil ? 0 : 1
        var lower = minimum, upper = maximum, traveled: Float = 0
        var foamBed: Float?
        while depth <= bounces {
            let hit = world.hit(origin: origin, direction: direction, minimum: lower, maximum: upper,
                                oceanNormals: lighting.bedAbsorption != nil)
            let segment = (hit?.distance ?? upper) - traveled
            if depth == 0 && lighting.scattering.active {
                radiance += throughput * lighting.scattering.radiance(direction, distance: segment,
                                                                      origin: origin + direction * traveled)
            }
            guard let hit else {
                let probe = depth == 0 ? nil : lighting.imageLighting.map { $0.radiance(direction) * lights.environmentWeight(direction, previousPDF: previousPDF) }
                radiance += throughput * (water ?? probe ?? lighting.sky(direction))
                break
            }
            if let water {
                // The refracted segment measures the actual distance to the bed.
                let a = extinction * -segment
                let transmission = V3(expf(a.x), expf(a.y), expf(a.z))
                radiance += throughput * water * (V3(repeating: 1) - transmission)
                throughput *= transmission
            } else if fog > 0 {
                radiance += throughput * lighting.fog(.zero, direction, segment)
                throughput *= expf(-fog * segment)
            }
            if throughput == .zero { break }
            let position = origin + direction * hit.distance
            let draw = world.draws[hit.draw], material = draw.material
            if depth == 0, pane.radius > 0, material.kind != .glass {
                pane.radius *= segment / hit.distance
            }
            let view = -direction
            width += divergence * segment
            if material.kind == .whitewater {
                let blocked = world.occluded(origin: position, direction: lighting.sun, minimum: 0.0001,
                                             maximum: far, skipWater: true)
                let layer = lighting.whitewater(material, at: position, normal: hit.normal, view: view,
                                                flow: hit.uv, pixel: width, shadow: blocked ? 0 : 1)
                var coverage = layer.w
                if softContact, depth == 0 {
                    let back = foamBed ?? world.foamBed(origin:origin,direction:direction,minimum:hit.distance,maximum:upper)
                    foamBed = back
                    let gap = (back-hit.distance)*dot(direction,lighting.forward)
                    let z = dot(position,lighting.forward)
                    let fade = softwareSmooth(0,min(0.032,0.008+2.5*pixelSize*z),gap)
                    coverage *= fade+(1-fade)*softwareSmooth(10,30,z)
                }
                radiance += throughput * V3(layer.x,layer.y,layer.z) * coverage
                throughput *= 1-coverage
                if throughput.max() < 0.0001 { break }
                traveled = hit.distance
                lower = hit.distance.nextUp
                continue
            }
            foamBed = nil
            let surface = SoftwareSurface.traced(hit, draw: draw, view: view, position: position,
                                                 footprint: width, lighting: lighting)
            let vertex = RayVertex(position: position, face: hit.geometric, view: view,
                                   surface: surface, kind: material.kind)
            let emitted = material.tracedEmission(hit, draw: draw, direction: direction, footprint: width,
                                                  primary: previousPDF == 0 && depth == 0)
            let emission = lights.emission(emitted, hit: hit, view: view, previousPDF: previousPDF)
            let direct = lights.direct(world, vertex, &rng, last: depth == bounces)
            radiance += throughput * (emission + direct)
            if surface.seaFoam > 0 {
                radiance += throughput * lighting.oceanAmbient * SoftwareCoast.bubbles * surface.seaFoam
                throughput *= 1 - surface.seaFoam
            }
            var bounceWeight = surface.occlusion
            if material.kind == .glass {
                let sheet = ThinGlass(surface, view: view)
                let f = sheet.reflection
                // Split the camera ray so even a single sample sees the room
                // and its reflection. Secondary paths pick one lobe instead.
                if depth == 0 {
                    let ray = normalized(vertex.bsdf.sample(&rng).direction)
                    let response = vertex.bsdf.evaluate(ray, plate: true)
                    if dot(ray, hit.geometric) > 0, response.pdf > 0 {
                        let light = path(ray, aperture: vertex.offset(toward: ray), minimum: 0, maximum: .infinity,
                                         cone: max(divergence, vertex.bsdf.alpha), rng: &rng, pane: &pane,
                                         reflected: (width, response.pdf))
                        radiance += throughput * (response.factor / response.pdf) * light
                    }
                    if traveled == 0 {
                        pane = PrimaryPane(front: radiance, transmission: sheet.tint * (1 - f),
                                           radius: sheet.spread / pixelSize)
                    }
                }
                let split = depth == 0 || depth == bounces
                if split || rng.next() >= f {
                    throughput *= sheet.tint * (split ? 1 - f : 1)
                    if throughput == .zero { break }
                    // Move the parallel ray to the exit point without changing
                    // the medium or resetting distance to sampled lights.
                    let advance = dot(sheet.displacement, direction)
                    let shift = sheet.displacement - direction * advance
                    origin += shift
                    if depth == 0 { upper -= dot(shift, lighting.forward) / dot(direction, lighting.forward) }
                    traveled = hit.distance
                    // Start just across the front plane of the displaced ray.
                    // A frame recessed less than 6 mm must still be hit.
                    let crossing = dot(shift, hit.geometric) / max(1e-6, dot(view, hit.geometric))
                    lower = max(traveled.nextUp, traveled + max(0, crossing) + vertex.epsilon)
                    divergence = max(divergence, sheet.spread)
                    continue
                }
                bounceWeight = 1 / f
            }
            guard depth < bounces else { break }
            if material.kind == .water || material.kind == .liquid {
                let entering = material.kind == .liquid ? water == nil : hit.geometric.y >= 0
                let event = dielectric(vertex, entering: entering, &rng)
                direction = event.direction
                throughput *= event.weight
                previousPDF = 0
                if event.transmitted {
                    if material.kind == .water, let ocean = lighting.bedAbsorption {
                        water = entering ? surface.base : nil
                        extinction = ocean
                    } else if material.hasLiquidMaps || material.liquidIsOpen {
                        let ambient = lighting.imageLighting?.irradiance(surface.normal) ?? V3(0.23, 0.32, 0.46)
                        water = entering ? surface.base * (0.32 + ambient * surface.occlusion) : nil
                        extinction = liquidAbsorption(surface.base)
                    } else {
                        let light = V3(repeating: 0.45 * surface.occlusion)
                            + lighting.radiance * (saturate(lighting.sun.y) * 0.29)
                        water = entering ? surface.base * light : nil
                        extinction = freshwater
                    }
                } else if material.kind == .liquid {
                    throughput *= surface.occlusion
                }
            } else {
                let event = vertex.bsdf.sample(&rng)
                direction = normalized(event.direction)
                guard dot(direction, hit.geometric) > 0 else { break }
                let response = vertex.bsdf.evaluate(direction, plate: material.kind == .glass)
                guard response.pdf > 0 else { break }
                throughput *= response.factor * (bounceWeight / response.pdf)
                previousPDF = response.pdf
                divergence = max(divergence, event.specular ? vertex.bsdf.alpha : 0.5)
            }
            if throughput == .zero { break }
            if depth >= 2 {
                let survive = min(0.95, max(0.05, throughput.max()))
                if rng.next() >= survive { break }
                throughput /= survive
            }
            origin = vertex.offset(toward: direction)
            depth += 1
            lower = 0
            upper = .infinity
            traveled = 0
        }
        return radiance
    }

    private func dielectric(_ v: RayVertex, entering: Bool, _ rng: inout RaySampler)
        -> (direction: V3, weight: Float, transmitted: Bool) {
        let n = v.bsdf.frame.z, view = v.bsdf.view
        let eta: Float = entering ? 1 / 1.333 : 1.333
        let cosine = saturate(dot(view, n))
        let discriminant = 1 - eta * eta * (1 - cosine * cosine)
        let grazing = 1 - cosine, square = grazing * grazing
        let fresnel: Float = discriminant <= 0 ? 1 : 0.0204 + 0.9796 * square * square * grazing
        // Spend more samples on faint, high-contrast reflections while retaining
        // the Fresnel energy split. Total internal reflection always reflects.
        let probability = fresnel.squareRoot()
        if rng.next() < probability {
            var reflection = n * (2 * cosine) - view
            if dot(v.face, reflection) <= 0 { reflection = v.face * (2 * dot(v.face, view)) - view }
            return (normalized(reflection), fresnel / probability, false)
        }
        let refraction = n * (eta * cosine - discriminant.squareRoot()) - view * eta
        return (normalized(refraction), (1 - fresnel) / (1 - probability), true)
    }
}
