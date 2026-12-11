import Foundation

/// The contribution from one active breaker at the requested XZ position.
/// The index addresses Ocean.breakers. Rise is in metres. Foam and fresh
/// impact are the two normalized return-water channels used for shading.
public struct OceanRunoff: Codable, Equatable, Sendable {
    public let breaker: Int
    public let rise, foam, impact: Float
    /// Drift of this breaker's returning foam in world XZ metres per
    /// second. The current on the sea is separate from the overland film.
    public let foamVelocity: V2?
    public let film: Film?

    /// Point is the sampled triangle position at the bed cell center.
    /// Depth is in metres and velocity is XZ in metres per second.
    public struct Film: Codable, Equatable, Sendable {
        public let entity: String
        public let surface: FootstepSurface
        public let point: D3
        public let depth: Float
        public let velocity: V2
        public let aeration: Float
        public let lastWetTick: Int?
        /// True for ground with no scene entity. Its ID is empty.
        public internal(set) var isTerrain: Bool?
    }
}

extension BreakerFlow {
    func report(at point: SIMD2<Double>, breaker: Int, now: Int) -> OceanRunoff? {
        let p = V2(point - bed.wave.center)
        let i = bed.index(at: p)
        let q = water[i]
        let owner = Int(bed.owner[i])
        var film: OceanRunoff.Film?
        if owner >= 0 && (wet[i] >= 0 || q.x >= 0.00035) {
            let solid = bed.surfaces[owner]
            let inverse: Float = q.x > 0 ? 1 / q.x : 0
            let velocity = (bed.across * q.y + bed.forward * q.z) * inverse
            let last = wet[i] < 0 ? nil : now - tick + Int(wet[i])
            film = .init(entity: solid.id, surface: solid.kind, point: bed.origin + D3(bed.point(i)),
                         depth: q.x, velocity: velocity, aeration: saturate(q.w * inverse), lastWetTick: last,
                         isTerrain: solid.isTerrain ? true : nil)
        }
        let rise = wake.ripple(p).height
        let response = wake.wash(at: p)
        guard film != nil || rise != 0 || response.x > 0 || response.y > 0 else { return nil }
        return OceanRunoff(breaker: breaker, rise: rise, foam: response.x, impact: response.y,
                           foamVelocity: response.x > 0 ? V2(response.z,response.w) : nil, film: film)
    }
}
