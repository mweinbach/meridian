import Foundation

/// A frozen particle index shared by every textile touching this tank in
/// one tick. The actual positions and velocities share the solver's buffers.
struct FabricTank: Sendable {
    let origin: D3
    let frame: Basis
    private let settings: LiquidSettings
    private let state: LiquidState
    private let half: V3
    private let gravity: V3?
    private let scale: Float
    private let size: SIMD3<Int>
    private let heads, next: [Int]

    init(entity: Entity, settings: LiquidSettings, state: LiquidState) {
        origin = entity.position
        frame = Basis(entity)
        self.settings = settings
        self.state = state
        gravity = entity.liquid?.gravityOverride.map { V3(Basis(entity).rotate(D3($0))) }
        half = settings.size * 0.5
        scale = 1 / (1.5 * settings.spacing)
        size = Self.indices((settings.size * scale).rounded(.up))
        var heads = [Int](repeating: -1, count: size.x * size.y * size.z)
        var next = [Int](repeating: -1, count: state.positions.count)
        for i in state.positions.indices.reversed() {
            let p = Self.indices((state.positions[i] + half) * scale)
            let index = p.x + size.x * (p.y + size.y * p.z)
            next[i] = heads[index]
            heads[index] = i
        }
        self.heads = heads
        self.next = next
    }

    private static func indices(_ p: V3) -> SIMD3<Int> { SIMD3(Int(p.x), Int(p.y), Int(p.z)) }

    func sample(_ offset: D3, thickness: Float) -> FabricWater.Sample? {
        let p = V3(frame.inverse(offset))
        guard (pointwiseMax(p, -p) - half).max() <= 0.002 else { return nil }
        var probe = LiquidPointProbe(at: p, settings: settings)
        // A head h above the surface needs its final centre at h - spacing/2.
        // Include one additional 1.5-spacing connection and the velocity
        // kernel. More distant parcels cannot affect a soaked-through sample.
        let reach = probe.up * (0.5 * thickness + settings.spacing)
        let lateral = 0.9 * settings.spacing
        let radius = V3(repeating: 1.5 * settings.spacing)
        let lo = (p + half + pointwiseMin(-radius, reach - lateral)) * scale
        let hi = (p + half + pointwiseMax(radius, reach + lateral)) * scale
        let first = Self.indices(pointwiseMax(lo, .zero))
        let last = Self.indices(pointwiseMin(hi + 1, V3(size)))
        for z in first.z..<last.z {
            for y in first.y..<last.y {
                let row = size.x * (y + size.y * z)
                for x in first.x..<last.x {
                    var i = heads[row + x]
                    while i >= 0 {
                        probe.include(state.positions[i], velocity: state.velocities[i])
                        i = next[i]
                    }
                }
            }
        }
        guard let hit = probe.contact() else { return nil }
        return FabricWater.Sample(fraction: saturate(0.5 + hit.depth / thickness),
                                  current: V3(frame.rotate(D3(hit.velocity))),
                                  density: Float(settings.massDensity), pressureGravity: gravity)
    }
}

/// Sample the solved cell, including its actual bed and flow. Do not
/// interpolate across a dry barrier or wet fabric underneath a channel.
struct FabricBasin: Sendable {
    let origin: D3
    let frame: Basis
    let settings: BasinSettings
    let state: BasinState

    func sample(_ offset: D3) -> BasinSample? {
        let q = frame.inverse(offset)
        return state.sample(at: V2(Float(q.x), Float(q.z)), settings: settings)
    }
}
