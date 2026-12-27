import Foundation

struct BreakerFrame {
    let tick: Int
    let camera: Camera
    let aspect: Float?
    let wind: V3
    let wake: Draw?
    let film: Texture2D?
    let sheets: [Draw]
}

/// The contact chart and the foam mesh both read the completed water
/// state. Neither waits on the other to build its geometry.
struct BreakerJobs {
    let water: SceneGeometryTask<[Int:BreakerFlow]>
    let visuals: SceneGeometryTask<BreakerPass>
}

/// Only static, transformed rock and structure geometry is cached. The
/// water state can be rebuilt at any requested tick from the wave clock.
struct BreakerPass: Sendable {
    var states: [Int:BreakerFlow] = [:]
    var draws = [Draw]()
    var wash: Texture2D?

    mutating func render(_ ocean: Ocean, tick: Int, camera: Camera, wind: V3, beds: BreakerBeds) {
        for slot in states.keys.sorted() {
            let flow = states[slot]!
            let source = flow.bed.wave
            let age = source.age(at:tick)
            if let plume = BreakerSpray.draw(on:flow.bed,age:age,wind:wind,camera:camera,spray:ocean.spray ?? 0) {
                draws.append(plume)
            }
            draws.append(contentsOf:flow.draws(camera:camera))
        }
        wash = washMap(ocean:ocean,camera:camera,tick:tick,beds:beds)
    }

    /// Only the short-lived impact crests need the finished ocean mesh.
    /// Keep film, falling streams and pressure independent of its build.
    mutating func anchorImpacts(on surface: OceanSurface, camera: Camera) {
        for slot in states.keys.sorted() {
            if let impact = states[slot]?.impactDraw(on:surface,camera:camera) {
                draws.append(impact)
            }
        }
    }
}

extension Game {
    func invalidateOcean() {
        oceanGrid = nil
        oceanFrame = nil
        oceanSurface = nil
        cachedOceanMembers = nil
        cachedOceanCovers = nil
        cachedBreakerBeds = nil
        breakerStates.removeAll()
        breakerFrame = nil
        if environment.ocean != nil { rainField = nil }
    }

    /// A paused pose or relative velocity edit only changes live contact.
    /// Preserve the fixed bed, drainage and the previous tick's ring plan.
    func invalidateOceanFrame() {
        if oceanSurface?.tick == tick { oceanSurface = nil }
        if breakerFrame?.tick == tick { breakerFrame = nil }
    }

    /// A visibility edit can change the live waterline without changing a
    /// single bed cell. Preserve in-flight drainage unless the affected
    /// subtree can enter a breaker grid, including a previously empty one.
    func visibilityAffectsBed(_ id: String) -> Bool {
        guard cachedBreakerBeds != nil, let ocean = environment.ocean,
              let waves = ocean.drivenBreakers else { return false }
        for key in subtree(id) {
            guard let object = worldEntity(key), isFixedShore(object), !object.isFluid,
                  object.garment == nil, object.cloth == nil, object.hair == nil else { continue }
            // Imported multi-part assets can have an offset pivot. If no
            // single bounding sphere is available, resurvey conservatively.
            guard let mesh = assets.meshes[object.mesh] else { return true }
            let scale = object.visualScale
            let radius = mesh.radius * max(abs(scale.x),abs(scale.y),abs(scale.z))
            let low = Float(object.position.y - ocean.level) - radius
            for wave in waves where low <= max(wave.rise, wave.height * 1.061) {
                let d = V2(SIMD2(object.position.x,object.position.z) - wave.center)
                let reach = Float(BreakerBed.side) * BreakerBed.cellSize(wave) + radius
                if max(abs(d.x),abs(d.y)) <= reach { return true }
            }
        }
        return false
    }

    /// A temporarily stationary boat, sliding door or attached prop cannot
    /// be part of the fixed bathymetry. It still participates in contacts.
    func isFixedShore(_ entity: Entity) -> Bool {
        var node: Entity? = entity
        while let e = node {
            if e.moves || e.body?.kind == .dynamic || e.joint != nil || e.animation != nil ||
                e.clips != nil || e.retarget != nil ||
                e.fracture != nil || e.fragment != nil || routes[e.id] != nil || slides[e.id] != nil ||
                e.id == avatar?.entity || cutscenes.values.contains(where: {
                    $0.actors?[e.id] != nil || $0.clips?[e.id] != nil || $0.reaches?[e.id] != nil
                }) ||
                triggers.values.contains(where: { $0.enter?.slide?.target == e.id || $0.exit?.slide?.target == e.id }) ||
                logic.values.contains(where: { $0.graph.moves(e.id) }) {
                return false
            }
            node = e.parent.flatMap { entities[$0] }
        }
        return true
    }

    /// Geometry is independent of visibility and simulation time. A body
    /// behind a seawall receives the same swell with or without a camera.
    var breakerBeds: BreakerBeds {
        if let cachedBreakerBeds { return cachedBreakerBeds }
        guard let ocean = environment.ocean, let sources = ocean.drivenBreakers, !sources.isEmpty else { return [:] }
        var beds = BreakerBeds()
        let clock = poseClock
        for (i,wave) in sources.enumerated() {
            let center = D3(wave.center.x,ocean.level,wave.center.y)
            let solids = oceanObstacles(ocean,eye:center,clock:clock,bedFor:wave)
            beds[i] = BreakerBed(wave:wave,level:ocean.level,obstacles:solids,
                                 gravity:ocean.gravity,waterDensity:ocean.waterDensity,
                                 airDensity:ocean.airDensity,surfaceTension:ocean.tension)
        }
        cachedBreakerBeds = beds
        return beds
    }

    /// A probe may be issued before any view has been rendered. Recreate
    /// the missing history locally without advancing the game or its audio.
    func runoff(near point: SIMD2<Double>, in ocean: Ocean) -> [Int:BreakerFlow] {
        var result = [Int:BreakerFlow]()
        let beds = breakerBeds
        for (slot,wave) in (ocean.drivenBreakers ?? []).enumerated() {
            let age = wave.age(at:tick)
            let d = V2(point-wave.center)
            guard age >= 0, age <= wave.duration+3.58,
                  max(abs(d.x),abs(d.y)) < BreakerWake.reach+2 else { continue }
            guard let bed = beds[slot], !bed.deposits.isEmpty else { continue }
            var flow = breakerStates[slot] ?? BreakerFlow(bed:bed)
            let localTick = Int((age*60).rounded())
            flow.advance(to:localTick,ocean:ocean,strike:tick-localTick,beds:beds)
            breakerStates[slot] = flow
            result[slot] = flow
        }
        return result
    }

    func prepareBreakers(_ ocean: Ocean, camera: Camera, wind: V3) -> BreakerJobs? {
        guard let breakers = ocean.drivenBreakers, !breakers.isEmpty else { return nil }
        let beds = breakerBeds
        var active = [Int:BreakerFlow]()
        var fronts = [BreakerBed]()
        var crestWash = false
        for (i,wave) in breakers.enumerated() {
            let age = wave.age(at:tick)
            let crest = ocean.foam > 0 && BreakerFront.interval.contains(age)
            guard crest || (age >= 0 && age <= wave.duration+3.58) else { continue }
            let center = D3(wave.center.x,ocean.level,wave.center.y)
            guard (center-camera.position).norm < min(70,Double(camera.far)+12) else { continue }
            guard let bed = beds[i] else { continue }
            if crest { fronts.append(bed) }
            // Even a wall too high to overtop leaves a broken lip on its
            // seaward face. It does not need a shelter or a runoff grid.
            if wave.hasCrestWash(at:tick) { crestWash = true }
            guard age >= 0, !bed.deposits.isEmpty else { continue }
            active[i] = breakerStates.removeValue(forKey:i) ?? BreakerFlow(bed:bed)
        }
        guard crestWash || !fronts.isEmpty || !active.isEmpty || breakers.contains(where: { $0.shelter > 0 }) else {
            // A seek may skip the final, faded frame. Rain and spray read
            // the same return water as the ocean mesh, never an old wake.
            breakerStates.removeAll(keepingCapacity: true)
            return nil
        }
        let water = SceneGeometryTask { [active,tick] in
            var states = active
            for i in states.keys.sorted() {
                let age = Int((breakers[i].age(at:tick)*60).rounded())
                states[i]!.advance(to:age,ocean:ocean,strike:tick-age,beds:beds)
            }
            return states
        }
        let visuals = SceneGeometryTask { [tick,fronts] in
            var result = BreakerPass(states:water.finish())
            // The free lip arrives before any overland transport. A blocking
            // seawall can have an incoming crest and no deposited sheet.
            for bed in fronts {
                let wave = bed.wave
                let field = WaveField(ocean,anchor:wave.center,seconds:Double(tick)*Game.timeStep,
                                      returning:result.states,beds:beds)
                if let front = BreakerFront.draw(wave:wave,age:wave.age(at:tick),field:field,
                                                 bed:bed,wind:wind,camera:camera) {
                    result.draws.append(front)
                }
            }
            result.render(ocean,tick:tick,camera:camera,wind:wind,beds:beds)
            return result
        }
        return BreakerJobs(water:water,visuals:visuals)
    }
}
