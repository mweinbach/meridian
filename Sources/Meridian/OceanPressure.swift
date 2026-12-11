import Foundation

/// Work, participating volume and impulse over one fixed step. Positions
/// are relative to the receiver or the breaker grid, never a Float world origin.
struct OceanPressure: Sendable {
    var flow = FlowWork()
    var impulse = 0.0
    private var momentum = D3.zero
    private var direction = D3.zero, strongest = 0.0, fallback = V3.zero
    private var headMoment = 0.0
    private(set) var peakPoint = V3.zero
    var peakNormal: V3 { fallback }
    var head: Double { flow.energy > 0 ? headMoment / flow.energy : 0 }
    var normal: V3 { direction.norm > flow.energy * 1e-8 ? V3(direction / direction.norm) : fallback }

    init() {}

    init(_ measured: OceanVolumeImpact) {
        flow.add(measured.joules,volume:measured.volume,at:.zero,exposure:1)
        impulse=measured.impulse
        momentum=measured.momentum
        fallback=measured.normal
        headMoment=measured.depth*measured.joules
    }

    mutating func add(point: V3, normal: V3, volume: Double, speed: Double,
                      density: Double, depth: Double, exposure: Double) {
        guard volume > 0, speed > 0 else { return }
        let kick = density * volume * speed
        let work = 0.5 * kick * speed
        flow.add(work, volume: volume, at: point, exposure: exposure)
        impulse += kick
        momentum -= D3(normal) * kick
        direction += D3(normal) * work
        headMoment += depth * work
        if work > strongest { strongest = work; fallback = normal; peakPoint = point }
    }

    /// The incident cross-section is the real contact length times the
    /// available velocity head. A receding face and hydrostatic lift do no work.
    mutating func intercept(from x: V3, to y: V3, face: V3, approach: Float, sea: Ocean) {
        guard approach > 0, sea.gravity > 0 else { return }
        let depth = sea.runUp(speed: approach, limit: 0.146)
        let volume = Double(length(y-x) * approach * depth) * Game.timeStep
        add(point: (x+y)*0.5, normal: face, volume: volume, speed: Double(approach),
            density: Double(sea.waterDensity), depth: Double(depth)*0.5, exposure: 1)
    }

    func load(on id: String, fraction: Double, coupling: Double) -> LiquidBoundaryWork? {
        guard fraction > 0, let volume = flow.effectiveVolume, impulse > 0 else { return nil }
        return LiquidBoundaryWork(collider: id, energy: flow.energy * fraction, volume: flow.volume * fraction,
                                  impulse: impulse * fraction, momentum: momentum * fraction,
                                  point: flow.center, normal: normal, fluidCenter: flow.center,
                                  effectiveVolume: volume * fraction, coupling: coupling,
                                  exposure: flow.exposure, offsetSeconds: 0)
    }
}

/// Keep transforms and mesh lookup on the scene thread. Once captured,
/// receiver integrals share only the immutable wave and shore state.
struct OceanPressureSite: Sendable {
    let id: String
    let owner: String?
    let origin: D3
    let walls: [OceanObstacle]

    private static let workers = min(6, ProcessInfo.processInfo.activeProcessorCount / 4)

    static func measure(_ sites: [Self], sea: Ocean, seconds: Double,
                        returning: [Int:BreakerFlow], beds: BreakerBeds, concurrent: Bool = true) -> [OceanPressure] {
        @Sendable func integrate(_ slice: ArraySlice<Self>) -> [OceanPressure] {
            slice.map { site in
                let field = WaveField(sea,anchor:SIMD2(site.origin.x,site.origin.z),seconds:seconds,
                                      returning:returning,beds:beds)
                return OceanContact.pressure(site.walls,field:field)
            }
        }
        guard concurrent, workers > 1, sites.count > 4 else { return integrate(sites[...]) }
        let costs = sites.map { site in site.walls.reduce(0) { $0 + $1.draw.mesh.indices.count / 3 } }
        let total = costs.reduce(0,+)
        guard total >= 4096 else { return integrate(sites[...]) }
        let batch = max(1024,total/workers)
        var pending = [SceneGeometryTask<[OceanPressure]>]()
        var start = 0, cost = 0
        for i in sites.indices.dropLast() {
            cost += costs[i]
            if cost < batch { continue }
            let group = sites[start...i]
            pending.append(SceneGeometryTask { integrate(group) })
            start = i+1
            cost = 0
            if pending.count == workers-1 { break }
        }
        // Keep summation and ranking in the original scene order.
        let tail = integrate(sites[start...])
        return pending.flatMap { $0.finish() } + tail
    }
}
