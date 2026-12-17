import Foundation

/// Cell-averaged readings at the live world tick. Heights are above the
/// world origin, velocity is in the world XZ plane and pressure is the
/// hydrostatic gauge pressure at the bed in pascals.
public struct BasinReading: Encodable, Equatable, Sendable {
    public let tick: Int
    public let bed, elevation: Double
    public let depth: Float
    public let foam: Float
    public let velocity: V2
    public let bedPressure: Double
}

extension Entity {
    public var isFluid: Bool { liquid != nil || basin != nil }

    public func basinPoint(_ xz: SIMD2<Double>) -> V2 {
        let p = Basis(self).inverse(D3(xz.x - position.x, 0, xz.y - position.z))
        return V2(Float(p.x), Float(p.z))
    }
}

extension Game {
    /// A missing state denotes the initial fill. Read-only probes never
    /// create a simulation record in the level or mark the editor dirty.
    public func basinState(_ id: String) -> BasinState? {
        guard let settings = entities[id]?.basin else { return nil }
        return basinStates[id] ?? BasinState(settings: settings)
    }

    public func basinReport(_ id: String) -> BasinReport? {
        guard let settings = entities[id]?.basin else { return nil }
        var result = basinState(id)?.report(settings: settings, physics: physics)
        result?.tick = tick
        return result
    }

    public func basinSample(_ id: String, at worldXZ: SIMD2<Double>) -> BasinReading? {
        guard let tank = entities[id], let settings = tank.basin, let state = basinState(id),
              let s = state.sample(at: tank.basinPoint(worldXZ), settings: settings) else { return nil }
        let flow = Basis(tank).rotate(D3(Double(s.velocity.x), 0, Double(s.velocity.y)))
        return BasinReading(tick: tick, bed: tank.position.y + Double(s.bed),
                            elevation: tank.position.y + Double(s.elevation), depth: s.depth, foam: s.foam,
                            velocity: V2(Float(flow.x), Float(flow.z)),
                            bedPressure: Double(s.depth) * physics.gravity * physics.waterDensity)
    }

    /// Add or remove a signed number of cubic metres, then impart an
    /// optional world-space XZ velocity change to the wetted footprint.
    @discardableResult
    public func adjustBasin(_ id: String, at worldXZ: SIMD2<Double>, radius: Float,
                            volume: Double = 0, velocity: V2 = .zero) throws -> Double {
        guard let tank = entities[id] else { throw SceneError.invalidEntity(id, reason: "does not exist") }
        guard let settings = tank.basin else { throw SceneError.invalidEntity(id, reason: "has no basin to add water to") }
        guard volume.isFinite else { throw SceneError.invalidEntity(id, reason: "basin volume change must be a finite number of m³") }
        guard radius > 0, radius <= 1e6 else { throw SceneError.invalidEntity(id, reason: "basin radius is \(radius) m; use above 0 and at most 1e6 m") }
        guard (velocity * velocity).sum() <= 10_000 else { throw SceneError.invalidEntity(id, reason: "basin velocity change must be at most 100 m/s") }
        let point = tank.basinPoint(worldXZ)
        let half = settings.size * 0.5
        guard abs(point.x) <= half.x, abs(point.y) <= half.y else {
            throw SceneError.invalidEntity(id, reason: "the point is outside the basin, which spans ±\(half.x) m by ±\(half.y) m around its center")
        }
        if volume < 0 {
            // An immediate scripted drain can precede the very first tick.
            // Record the submerged part of a carrier without aging it.
            let roots = basinCarriers
            basinStates[id, default:BasinState(settings:settings)]
                .trackHulls(roots,tank:tank,settings:settings,elapsed:0)
        }
        let actual = basinStates[id, default: BasinState(settings: settings)]
            .addWater(volume, at: point, radius: radius, settings: settings)
        if velocity != .zero {
            let v = Basis(tank).inverse(D3(Double(velocity.x), 0, Double(velocity.y)))
            basinStates[id]?.addVelocity(V2(Float(v.x), Float(v.z)), at: point, radius: radius, settings: settings)
        }
        basinMeshes[id] = nil
        return actual
    }

    func resetBasin(_ id: String) {
        basinIDs = nil
        basinStates[id] = nil
        basinMeshes[id] = nil
        for key in basinStates.keys where basinStates[key]?.hullMarks?[id] != nil {
            basinStates[key]?.hullMarks?[id] = nil
            if basinStates[key]?.hullMarks?.isEmpty == true { basinStates[key]?.hullMarks = nil }
        }
    }

    func advanceBasins() {
        let ids = orderedBasins
        guard !ids.isEmpty else { return }
        let carriers = basinCarriers
        for id in ids {
            guard let tank = entities[id], let settings = tank.basin else { continue }
            let wind = basinStates[id]?.flight?.drops.isEmpty == false ? currentEnvironment.weather?.wind ?? .zero : .zero
            let local = wind == .zero ? V3.zero : V3(Basis(tank).inverse(D3(wind)))
            if basinStates[id, default: BasinState(settings: settings)].step(settings: settings, physics: physics, wind: local) {
                basinMeshes[id] = nil
            }
            basinStates[id]?.trackHulls(carriers,tank:tank,settings:settings)
        }
    }

    public func basinMesh(_ id: String) -> Mesh? {
        if let mesh = basinMeshes[id] { return mesh }
        guard let tank = entities[id], let settings = tank.basin, let state = basinState(id) else { return nil }
        let mesh = BasinSurface.mesh(state: state, settings: settings, physics: physics, mapping: tank.liquidMapping)
        basinMeshes[id] = mesh
        return mesh
    }
}
