import Foundation
#if canImport(simd)
import simd
#endif

/// An open-water surface. Height is the approximate peak displacement from
/// mean sea level. Direction is the XZ travel direction of the dominant swell.
public struct Ocean: Codable, Sendable, Equatable {
    public struct Shoal: Codable, Sendable, Equatable {
        public var center: SIMD2<Double>
        public var radius: Float
        public init(center: SIMD2<Double>, radius: Float) { self.center = center; self.radius = radius }
    }

    public var level: Double
    public var height, wavelength, chop, foam: Float
    /// Spray from hulls, water entry, moving contacts and crest droplets.
    public var spray: Float?
    /// Sustained wind at 10 m in m/s. Drives short wind waves independently
    /// of the instantaneous gusts that move the rigging.
    public var windSpeed: Float?
    public var direction: V2
    public var color: V3
    public var shoals: [Shoal]
    public var breakers: [Breaker]?
    public var volume: OceanVolume?
    // Runtime data is checkpointed once by Game, never in a sky preset.
    var field3D: OceanVolumeFrame?
    public var reflections: Bool

    // The live scene binds these to WorldPhysics. A saved ocean or a
    // weather preset must never override the gravity of its destination.
    var gravity = Float(WorldPhysics.standardGravity)
    var waterDensity: Float = 1000
    /// Newtons per metre. The same interface drives capillary ripples
    /// on the surface and the recoil of a rupturing airborne sheet.
    static let surfaceTension = WorldPhysics.standardTension
    var tension = WorldPhysics.standardTension
    var airDensity = Float(WorldPhysics().airDensity)
    var kinematicViscosity: Float = 0
    // Derived from world bindings. A background swell can strike an
    // authored solid even in still air. Never persist this with a preset.
    var hasReceivers = false
    private enum CodingKeys: String, CodingKey {
        case level, height, wavelength, chop, foam, spray, windSpeed, direction, color, shoals, breakers, reflections, volume
    }

    /// Relative celerity for a wave crossing the same depth on Earth.
    var waveRate: Float { sqrtf(gravity / Float(WorldPhysics.standardGravity)) }
    var swellHeight: Float { gravity > 0 ? height : 0 }
    var drivenBreakers: [Breaker]? { waveRate > 0 && volume == nil ? breakers : nil }

    func sameSpectrum(as other: Self) -> Bool {
        var a=self, b=other
        a.field3D=nil; b.field3D=nil
        return a==b
    }

    /// Maximum rise available by converting the incident kinetic energy
    /// to gravitational potential energy. A zero-g plane has no run-up.
    func runUp(speed: Float, limit: Float) -> Float {
        gravity > 0 ? min(limit, speed*speed/(2*gravity)) : 0
    }

    public init(level: Double = 0, height: Float = 0.62, wavelength: Float = 12,
                chop: Float = 0.75, foam: Float = 0.56, direction: V2 = V2(-0.45, 0.9),
                color: V3 = V3(0.033, 0.157, 0.19), shoals: [Shoal] = [], reflections: Bool = true,
                spray: Float? = nil, windSpeed: Float? = nil, breakers: [Breaker]? = nil,
                volume: OceanVolume? = nil) {
        self.level = level
        self.height = height
        self.wavelength = wavelength
        self.chop = chop
        self.foam = foam
        self.spray = spray
        self.windSpeed = windSpeed
        self.direction = direction
        self.color = color
        self.shoals = shoals
        self.breakers = breakers
        self.volume = volume
        self.reflections = reflections
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        level = try c.decodeIfPresent(Double.self, forKey: .level) ?? level
        height = try c.decodeIfPresent(Float.self, forKey: .height) ?? height
        wavelength = try c.decodeIfPresent(Float.self, forKey: .wavelength) ?? wavelength
        chop = try c.decodeIfPresent(Float.self, forKey: .chop) ?? chop
        foam = try c.decodeIfPresent(Float.self, forKey: .foam) ?? foam
        spray = try c.decodeIfPresent(Float.self, forKey: .spray)
        windSpeed = try c.decodeIfPresent(Float.self, forKey: .windSpeed)
        direction = try c.decodeIfPresent(V2.self, forKey: .direction) ?? direction
        color = try c.decodeIfPresent(V3.self, forKey: .color) ?? color
        shoals = try c.decodeIfPresent([Shoal].self, forKey: .shoals) ?? []
        breakers = try c.decodeIfPresent([Breaker].self, forKey: .breakers)
        volume = try c.decodeIfPresent(OceanVolume.self, forKey: .volume)
        reflections = try c.decodeIfPresent(Bool.self, forKey: .reflections) ?? reflections
    }

    public var isValid: Bool {
        let d = (direction * direction).sum()
        return abs(level) <= 1e12 && (0...16).contains(height) && (1...200).contains(wavelength)
            && (0...1).contains(chop) && (0...1).contains(foam) && (0...1).contains(spray ?? 0)
            && (0...40).contains(windSpeed ?? 0)
            && (breakers?.count ?? 0) <= 8 && breakers?.allSatisfy(\.isValid) != false
            && volume?.isValid != false && (volume == nil || (breakers ?? []).isEmpty)
            && d.isFinite && d > 1e-12
            && color.validRadiance && color.max() <= 1 && shoals.count <= 64 && shoals.allSatisfy {
                abs($0.center.x) <= 1e13 && abs($0.center.y) <= 1e13 && (0.1...5000).contains($0.radius)
            }
    }

    /// Sample the same gravity waves used by the rendered mesh and dynamics.
    public func sample(x: Double, z: Double, seconds: Double) -> OceanSample {
        sample(x:x,z:z,seconds:seconds,beds:[:])
    }

    func sample(x: Double, z: Double, seconds: Double, beds: BreakerBeds) -> OceanSample {
        let surface = WaveField(self, anchor: SIMD2(x, z), seconds: seconds, beds: beds)
        return surface.sample(.zero)
    }
}

public struct OceanSample: Codable, Sendable, Equatable {
    public let elevation: Double
    public let normal, velocity: V3
    public let crest: Float
    public internal(set) var contact: OceanIntersection?
    public internal(set) var runoff: [OceanRunoff]?
}

/// A sum of deep-water gravity waves with a second harmonic to sharpen the
/// crests. Reduce phases in Double at the local origin, then sample in Float.
struct WaveField: Sendable {
    struct Wave: Sendable {
        let k: V2
        let phase, omega, velocityScale, amplitude, sharpness, wavelength: Float
    }
    let sea: Ocean
    let anchor: SIMD2<Double>
    let waves: [Wave]
    #if canImport(simd)
    /// A shoreline survey needs many point heights, with no tangent or
    /// orbital motion. Pack the spectrum once and evaluate four waves per
    /// sine call. The last two lanes of a six-wave sea have zero amplitude.
    private struct HeightBand: Sendable {
        var x = V4.zero, z = V4.zero, phase = V4.zero, rate = V4.zero
        var amplitude = V4.zero, sharpness = V4.zero

        init(_ waves: ArraySlice<Wave>) {
            for (i, wave) in waves.enumerated() {
                x[i] = wave.k.x
                z[i] = wave.k.y
                phase[i] = wave.phase
                rate[i] = wave.omega
                amplitude[i] = wave.amplitude
                sharpness[i] = wave.sharpness
            }
        }
    }

    private let bands: [HeightBand]
    #endif
    let breakers: [BreakerWave]
    let shelters: [BreakerShelter]
    let runoff: [(center: V2, wake: BreakerWake)]

    init(_ sea: Ocean, anchor: SIMD2<Double>, seconds: Double, returning: [Int:BreakerFlow] = [:],
         beds: BreakerBeds = [:]) {
        self.sea = sea
        self.anchor = anchor
        runoff = returning.keys.sorted().compactMap { i in
            guard let flow = returning[i], flow.wake.active else { return nil }
            return (V2(flow.bed.wave.center-anchor),flow.wake)
        }
        breakers = sea.drivenBreakers?.enumerated().compactMap { i, wave in
            BreakerWave(wave, anchor: anchor, seconds: seconds, shadow: beds[i]?.shadow, gravity: sea.gravity)
        } ?? []
        shelters = sea.breakers?.compactMap { BreakerShelter($0, anchor: anchor) } ?? []
        let heading = atan2f(sea.direction.y, sea.direction.x)
        var ratios: [(Float, Float, Float)] = [
            (1, 0, 0.48), (0.624, 0.53, 0.244), (0.387, -0.69, 0.136),
            (0.207, -0.23, 0.082), (0.127, 1.12, 0.043), (0.074, -1.36, 0.026)
        ]
        if let speed = sea.windSpeed, speed > 0, sea.swellHeight > 0, sea.volume == nil {
            // The longest wind waves carry enough water to lift a hull.
            // Keep those on the physical surface. The much shorter optical
            // bands are integrated separately in WindSea.
            let gain = min(0.091, 0.067 / sea.height) * min(1.28, sqrtf(speed / 9))
            let length = 1 / sea.wavelength
            ratios += [
                (3.17 * length, 0.193, 0.44 * gain), (2.38 * length, -0.504, 0.34 * gain),
                (1.72 * length, 0.861, 0.255 * gain), (1.27 * length, 0.061, 0.177 * gain),
                (0.912 * length, -0.86, 0.113 * gain), (0.661 * length, 0.573, 0.076 * gain)
            ]
        }
        // Reduce each product before adding axes and time. Recover the low
        // bits rounded off a large product so moving the mesh origin does
        // not shift the crests relative to a buoy sampling the same point.
        func phaseTerm(_ coordinate: Double, _ frequency: Float) -> Double {
            let rate = Double(frequency), product = coordinate * rate
            return product.remainder(dividingBy: 2 * .pi) + (-product).addingProduct(coordinate, rate)
        }
        // This surface models gravity waves. With no restoring force its
        // reference is flat. Wind may still excite short capillary ripples.
        if sea.gravity == 0 { ratios = [] }
        var components = ratios.map { ($0.0 * sea.wavelength, $0.1, $0.2 * sea.height) }
        if let volume=sea.volume {
            components.removeAll { $0.0 < 3*volume.cellSize || $0.2 == 0 }
            components += sea.field3D?.windBands ?? volume.windBands(sea:sea)
        }
        let spectrum = components.enumerated().map { i, wave in
            let direction = V2(cosf(heading + wave.1), sinf(heading + wave.1))
            let wavelength = wave.0, number = 2 * Float.pi / wavelength
            let k = direction * number
            let depthFactor=sea.volume.map { tanhf(number*$0.depth) } ?? 1
            let omega = sqrtf(sea.gravity * number * depthFactor)
            let phase = phaseTerm(anchor.x, k.x) + phaseTerm(anchor.y, k.y)
                - phaseTerm(seconds, omega) + Double(i * i) * 1.327
            return Wave(k: k, phase: Float(phase.remainder(dividingBy: 2 * .pi)), omega: omega,
                        velocityScale: omega > 0 ? sea.gravity / omega : 0,
                        amplitude: wave.2, sharpness: 0.16 * sea.chop, wavelength: wavelength)
        }
        waves = spectrum
        #if canImport(simd)
        bands = stride(from: 0, to: spectrum.count, by: 4).map { HeightBand(spectrum[$0...].prefix(4)) }
        #endif
    }

    /// Used by shoreline triangles and recently exposed surfaces. The
    /// local height needs neither the spatial derivatives nor the velocity.
    func height(_ p: V2, history: Float = 0) -> Float {
        #if canImport(simd)
        var heights = V4.zero
        for band in bands {
            let s = simd.sin(band.x*p.x + band.z*p.y + band.phase + band.rate*history)
            heights += band.amplitude * (s + band.sharpness * (2*s*s - 1))
        }
        var h = heights.sum()
        #else
        var h: Float = 0
        for wave in waves {
            let s = sinf((p * wave.k).sum() + wave.phase + wave.omega * history)
            h += wave.amplitude * (s + wave.sharpness * (2*s*s - 1))
        }
        #endif
        if !shelters.isEmpty { h *= 1-shelter(p).amount }
        for group in breakers { h += group.evaluate(p,history:history).h }
        for patch in runoff { h += patch.wake.ripple(p-patch.center,history:history).height }
        if let grid=sea.field3D, let s=grid.surface(grid.coordinates(anchor+SIMD2<Double>(p)),history:history) {
            h+=(s.height-h)*s.mixing
        }
        return h
    }

    func shelter(_ p: V2) -> (amount: Float, gradient: V2) {
        var strongest: (amount: Float, gradient: V2) = (0,.zero)
        for reef in shelters {
            let s = reef.at(p)
            if s.amount > strongest.amount { strongest = s }
        }
        return strongest
    }

    /// Bound each sinusoid over a horizontal disk and the preceding half
    /// second of spray history. This rejects raised decks whose bounding
    /// spheres overlap the sea but whose triangles cannot reach a crest.
    func canReach(_ p: V2, radius: Float, low: Float, high: Float) -> Bool {
        if let grid=sea.field3D, low<=grid.report.highestSurface, high>=grid.report.lowestSurface {return true}
        if low <= 0 && high >= 0 { return true }
        let above = low > 0
        var limit: Float = 0
        for wave in waves {
            let sweep = radius*(2 * Float.pi / wave.wavelength) + wave.omega*0.25
            var extremum: Float = above ? 1 : -1
            if sweep < .pi {
                let phase = (p*wave.k).sum() + wave.phase + wave.omega*0.25
                let sine = sinf(phase), threshold = cosf(sweep)
                if (above ? sine : -sine) < threshold {
                    extremum = sine*threshold + extremum*abs(cosf(phase))*sinf(sweep)
                }
            }
            limit += wave.amplitude * (extremum+wave.sharpness*(2*extremum*extremum-1))
        }
        if above {
            limit = max(0,limit)
            for group in breakers { limit += group.reach(at:p,radius:radius,crestOnly:true) }
            return low <= limit+0.0002
        }
        if !breakers.isEmpty {
            limit = min(0,limit)
            for group in breakers { limit -= group.reach(at:p,radius:radius) }
        }
        return high >= limit-0.0002
    }

    func reach(at p: V2, radius: Float) -> Float {
        var peak = OceanContact.band(sea) + runoffBound(at:p,radius:radius)
        if let grid=sea.field3D { peak=max(peak,grid.report.highestSurface,-grid.report.lowestSurface) }
        for group in breakers { peak += group.reach(at:p,radius:radius) }
        return peak
    }

    func runoffBound(at point: V2, radius: Float) -> Float {
        var bound: Float = 0
        for patch in runoff {
            let d = point-patch.center
            if max(abs(d.x),abs(d.y)) < BreakerWake.reach+radius { bound += BreakerWake.maximumRise }
        }
        return bound
    }

    func sample(_ p: V2, footprint: Float = 0, history: Float = 0) -> OceanSample {
        var h: Float = 0, vertical: Float = 0
        var gradient = V2.zero, orbital = V2.zero
        var curl: Float = 0
        for wave in waves {
            let attenuation = 1 - softwareSmooth(0.13, 0.43, footprint / wave.wavelength)
            if attenuation <= 0 { continue }
            let a = wave.amplitude * attenuation
            let phase = (p * wave.k).sum() + wave.phase + wave.omega * history
            let s = sinf(phase), c = cosf(phase)
            let slope = a * c * (1 + 4 * wave.sharpness * s)
            h += a * (s + wave.sharpness * (2*s*s - 1))
            gradient += wave.k * slope
            vertical -= wave.omega * slope
            orbital += wave.k * (s * a * wave.velocityScale)
            curl += (s + wave.sharpness * 4 * (2*s*s - 1)) * (a / wave.wavelength)
        }
        return resolve(p,footprint:footprint,history:history,height:h,gradient:gradient,
                       velocity:V3(orbital.x,vertical,orbital.y),curl:curl)
    }

    /// Shared by scalar contact queries and the four-wide visual lattice.
    @inline(__always)
    func resolve(_ p: V2, footprint: Float, history: Float, height: Float,
                 gradient: V2, velocity: V3, curl: Float) -> OceanSample {
        var h = height, gradient = gradient, v = velocity
        var crest = saturate(curl*6.8)
        if !shelters.isEmpty {
            let lee = shelter(p)
            let gain = 1-lee.amount
            gradient = gradient*gain + h*lee.gradient
            h *= gain
            v *= gain
            crest *= gain
        }
        for group in breakers {
            let local = group.evaluate(p,history:history,footprint:footprint)
            h += local.h
            v += local.flow
            gradient += local.slope
            crest = max(crest,local.crest)
        }
        for patch in runoff {
            let local = patch.wake.ripple(p-patch.center,history:history)
            h += local.height
            gradient += local.slope
        }
        if let grid=sea.field3D, let s=grid.surface(grid.coordinates(anchor+SIMD2<Double>(p)),history:history) {
            h+=(s.height-h)*s.mixing
            gradient+=(s.slope-gradient)*s.mixing
            v+=(s.velocity-v)*s.mixing
            crest+=(s.foam-crest)*s.mixing
        }
        let n = normalized(V3(-gradient.x, 1, -gradient.y))
        return OceanSample(elevation: sea.level + Double(h), normal: n, velocity: v, crest: crest)
    }
}

/// Concentric rings concentrate vertices near the viewer. Coarse rings
/// progressively shed unresolved waves instead of aliasing at the horizon.
struct OceanSurface {
    private static let classicSlices = 176
    private static let classic = grid(slices: classicSlices, rings: 105, wind: false)
    private static let windSlices = 256
    private static let windGrid = grid(slices: windSlices, rings: 136, wind: true)

    private static func grid(slices: Int, rings: Int, wind: Bool) -> Mesh {
        var mesh = MeshBuilder(vertices: slices * rings + 1, triangles: 2 * slices * rings)
        mesh.vertices.append(Vertex(position: .zero, normal: V3(0, 1, 0), uv: .zero))
        var previous: Float = 0
        for j in 0..<rings {
            let t = Float(j + 1)
            let radius: Float
            if wind {
                radius = 0.055 * t + 0.000012 * t * t * t + 608 * powf(t / Float(rings), 12)
            } else {
                radius = 0.122 * t + 0.00017 * t * t * t + 440 * powf(t / Float(rings), 11)
            }
            let footprint = max(radius - previous, radius * (2 * .pi / Float(slices)))
            let start = UInt32(mesh.vertices.count)
            for k in 0..<slices {
                let angle = Float(k) * (2 * .pi / Float(slices))
                let p = V3(sinf(angle) * radius, 0, cosf(angle) * radius)
                mesh.vertices.append(Vertex(position: p, normal: V3(0, 1, 0), uv: V2(footprint, 0)))
                let a = start + UInt32(k), b = start + UInt32((k + 1) % slices)
                if j == 0 { mesh.triangle(0, a, b) }
                else { mesh.quad(a - UInt32(slices), a, b, b - UInt32(slices)) }
            }
            previous = radius
        }
        return mesh.build()
    }

    let settings: Ocean
    let tick: Int
    let origin: D3
    let mesh: Mesh
    let slopes: Texture2D?
    let contact: OceanContact?
    private var chart: ShoreChart?

    mutating func shoreline(film: Texture2D?) -> ShoreChart? {
        guard let data = film ?? contact?.texture else { return nil }
        if chart?.data !== data { chart = ShoreChart(data,cuts:contact?.cuts) }
        return chart
    }
    let viewDirection: V3
    let eyeHeight: Double
    let projection: ShoreProjection?
    let rings: WaveField.RingPlan?

    init(_ settings: Ocean, eye: D3, tick: Int, impacts: [HullSplash] = [], obstacles: [OceanObstacle] = [],
         viewDirection: V3 = .zero, wind: V3 = .zero, projection: ShoreProjection? = nil,
         reuse: WaveField.RingPlan? = nil, concurrent: Bool = false,
         drainage: SceneGeometryTask<[Int:BreakerFlow]>? = nil, beds: BreakerBeds = [:]) {
        self.settings = settings
        self.tick = tick
        self.viewDirection = viewDirection
        self.projection = projection
        eyeHeight = eye.y
        origin = D3(eye.x, settings.level, eye.z)
        let anchor = SIMD2(eye.x, eye.z)
        let seconds = Double(tick) * Game.timeStep
        // Overlap the independent spectrum with the bed solver when it
        // is running, or with the shoreline survey on open water.
        let windSea = (settings.windSpeed ?? 0) > 0
        func windSlopes() -> Texture2D {
            WindSea.slopes(seconds: seconds, gravity: settings.gravity, waterDensity: settings.waterDensity,
                           surfaceTension: settings.tension, kinematicViscosity: settings.kinematicViscosity)
        }
        let earlySlopes = windSea && drainage != nil ? windSlopes() : nil
        let field = WaveField(settings, anchor: anchor, seconds: seconds, returning: drainage?.finish() ?? [:], beds: beds)
        let windy = settings.hasCoastalSurface
        let prepareShore: @Sendable () -> OceanContact? = {
            OceanContact(field: field, obstacles: obstacles, tick: tick, wind: wind,
                         view: viewDirection, eyeHeight: Float(eye.y-settings.level), concurrent: concurrent)
        }
        let survey = concurrent && windy && !obstacles.isEmpty ? SceneGeometryTask(prepareShore) : nil
        slopes = windSea ? (earlySlopes ?? windSlopes()) : nil
        if let grid=settings.field3D {
            let delta=V2(grid.box.center-anchor)
            if max(abs(delta.x)-grid.box.span.x*0.5,abs(delta.y)-grid.box.span.y*0.5)<24 {
                rings=nil
                contact=survey?.finish() ?? (survey == nil ? prepareShore() : nil)
                mesh=grid.mesh(for:field,contact:contact)
                return
            }
        }
        let shoals = settings.shoals.compactMap { shoal -> (V2, Float, Float)? in
            let p = shoal.center - anchor
            let width = windy ? min(1.65, 0.17 + shoal.radius * 1.33) : 1.65
            return (p*p).sum() <= 4e7 ? (V2(p), shoal.radius, shoal.radius + width) : nil
        }
        let grid = windy ? Self.windGrid : Self.classic
        var vertices = grid.vertices
        rings = windy ? (reuse ?? WaveField.RingPlan(field,grid:vertices,slices:Self.windSlices)) : nil
        if let rings {
            rings.fill(field,vertices:&vertices)
        } else {
            for i in vertices.indices {
                let v = vertices[i], p = V2(v.position.x,v.position.z)
                let s = field.sample(p,footprint:v.uv.x)
                let h = Float(s.elevation-settings.level)
                vertices[i] = Vertex(position: V3(p.x,h,p.y),normal:s.normal,uv:V2(s.crest,0))
            }
        }
        for i in vertices.indices where !shoals.isEmpty {
            let p = V2(vertices[i].position.x,vertices[i].position.z)
            var shore: Float = 0
            for (center, radius, edge) in shoals {
                let q = p - center
                let squared = (q * q).sum()
                if squared >= edge * edge { continue }
                shore = max(shore, 1 - softwareSmooth(radius * 0.66, edge, squared.squareRoot()))
            }
            vertices[i].uv.y = shore
        }
        if let survey { contact = survey.finish() }
        else { contact = windy ? prepareShore() : nil }
        if let contact {
            for i in vertices.indices {
                let p = vertices[i].position
                let run = contact.displacement(at: V2(p.x,p.z))
                if run.height == 0 && run.slope == .zero { continue }
                let n = vertices[i].normal
                vertices[i].position.y += run.height
                vertices[i].normal = normalized(n - V3(run.slope.x,0,run.slope.y)*n.y)
            }
        }
        if windy && settings.foam > 0 {
            for impact in impacts {
                impact.depositFoam(at: tick, anchor: anchor, vertices: &vertices, slices: Self.windSlices)
            }
        }
        mesh = Mesh(deforming: grid, vertices: vertices)
    }

    /// A ray from the eye stays within one angular sector of the displaced
    /// rings. Test its immediate neighbours too for roundoff at a seam.
    /// This picks the rendered triangles without building a BVH per frame.
    func distance(from offset: V3 = .zero, along direction: V3, minimum: Float, maximum: Float) -> Float? {
        let ray = TriangleRay(V3(0,Float(eyeHeight-origin.y),0) + offset,direction)
        // Parallel rays can cross many sectors. The single-bearing shortcut only applies at the eye.
        if offset != .zero { return volumeIntersection(ray, minimum: minimum, maximum: maximum) }
        if settings.field3D != nil && rings==nil {
            return volumeIntersection(ray,minimum:minimum,maximum:maximum)
        }
        return intersection(ray, bearing:V2(direction.x,direction.z), minimum:minimum, maximum:maximum,
                            rows:0..<ringCount)
    }

    private var ringCount: Int { (mesh.vertices.count-1)/(rings?.slices ?? Self.classicSlices) }

    /// Height above the ocean datum at a position relative to the grid
    /// origin. Use the displaced triangles, including local run-up, when
    /// anchoring foam to the visible surface. Physics stays view-independent.
    func renderedHeight(at p: V2) -> Float? {
        if settings.field3D != nil && rings==nil {
            let ray=TriangleRay(V3(p.x,0,p.y),V3(0,-1,0))
            return volumeIntersection(ray,minimum:-.infinity,maximum:.infinity).map { -$0 }
        }
        let slices = rings?.slices ?? Self.classicSlices
        let vertices = mesh.vertices, count = ringCount
        let radius = (p*p).sum().squareRoot()
        var lo = 0, hi = count-1
        while lo < hi {
            let mid = (lo+hi)/2
            if vertices[1+mid*slices].position.z < radius { lo = mid+1 } else { hi = mid }
        }
        // The chord between two vertices lies just inside the ring radius.
        // A point on that thin fringe can be in the following row.
        let ray = TriangleRay(V3(p.x,0,p.y),V3(0,1,0))
        return intersection(ray, bearing:p, minimum:-.infinity, maximum:.infinity,
                            rows:lo..<min(lo+2,count))
    }

    private func volumeIntersection(_ ray:TriangleRay,minimum:Float,maximum:Float) -> Float? {
        var nearest:Float?
        for i in stride(from:0,to:mesh.indices.count,by:3) {
            let a=mesh.vertices[Int(mesh.indices[i])].position
            let b=mesh.vertices[Int(mesh.indices[i+1])].position
            let c=mesh.vertices[Int(mesh.indices[i+2])].position
            if let hit=ray.intersect(a,b,c,minimum,nearest ?? maximum) { nearest=hit.0 }
        }
        return nearest
    }

    private func intersection(_ ray: TriangleRay, bearing: V2, minimum: Float, maximum: Float,
                              rows: Range<Int>) -> Float? {
        let slices = rings?.slices ?? Self.classicSlices
        let cell = Int(floorf(atan2f(bearing.x,bearing.y)*Float(slices)/(2*Float.pi)))
        let faces = mesh.indices, points = mesh.vertices
        for ring in rows {
            var hit: Float?
            for delta in -1...1 {
                let sector = (cell+slices+delta)%slices
                let start = ring == 0 ? sector : (2*ring-1)*slices+2*sector
                for triangle in start...(ring == 0 ? start : start+1) {
                    let i = triangle*3
                    let a = points[Int(faces[i])].position
                    let b = points[Int(faces[i+1])].position
                    let c = points[Int(faces[i+2])].position
                    if let (t,_) = ray.intersect(a,b,c,minimum,hit ?? maximum) { hit = t }
                }
            }
            if let hit { return hit }
        }
        return nil
    }

    func draw(eye: D3, wash: Texture2D? = nil) -> Draw {
        let foam = settings.hasCoastalSurface && settings.foam > 0 ? WindSea.foam : nil
        let water = Material(color: settings.color, roughness: 0.14, albedo: wash, normalMap: slopes ?? TerrainMaterials.lake.normalMap,
                             kind: .water, orm: foam)
        return Draw(mesh: mesh, material: water, offset: V3(origin - eye))
    }
}

public extension Game {
    /// Contact queries include the local rise and surface normal at a solid.
    /// The reported velocity is the incoming orbital flow, before deflection.
    func oceanSample(x: Double, z: Double, includeContact: Bool = false) -> OceanSample? {
        guard let ocean = includeContact ? contactOcean : liveOcean else { return nil }
        let point = SIMD2(x,z)
        let returning = includeContact ? runoff(near:point,in:ocean) : [:]
        let field = WaveField(ocean, anchor: point, seconds: Double(tick)*Self.timeStep, returning:returning,
                              beds:includeContact ? breakerBeds : [:])
        let wave = field.sample(.zero)
        guard includeContact, ocean.hasCoastalSurface else { return wave }
        let walls = oceanObstacles(ocean, eye: D3(x,ocean.level,z), clock: poseClock, nearProbe:true)
        let chart = OceanContact(field: field, obstacles: walls, probe: .zero)
        let run = chart?.displacement(at:.zero) ?? (height:0,slope:V2.zero)
        let normal = normalized(wave.normal - V3(run.slope.x,0,run.slope.y)*wave.normal.y)
        let hits = returning.keys.sorted().compactMap { returning[$0]?.report(at:point,breaker:$0,now:tick) }
        return OceanSample(elevation: wave.elevation+Double(run.height), normal: normal,
                           velocity: wave.velocity, crest: wave.crest, contact: chart?.intersection,
                           runoff: hits.isEmpty ? nil : hits)
    }

    var waterLevel: Double? { environment.ocean?.level ?? (terrainEnabled ? 0 : nil) }
}
