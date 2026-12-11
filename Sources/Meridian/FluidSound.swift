import Foundation

/// A bounded set of acoustic controls, reduced on the game thread. The
/// open-ocean voice owns the free swell. Local sources include the same
/// wet contacts used to excite the solids at the coast.
struct FluidSoundSource: Sendable {
    /// Absent only for a caller supplying a live, standalone control.
    var emittedTick: Int?
    let key: UInt64
    let delayedFrames: Int
    let pressure: V2
    let tone: WaterTone
    let interaural, transmittedBand: Float
    let spread: V2
    let headFilter, headShadow: Float
    let echoes: [ReflectionTap]

    /// Maximum pressure at the receiver before an obstruction is tested.
    /// The shortlist and the final voice must use the same compression and
    /// distance fade, even for a very powerful flow at the audible limit.
    static func level(_ flow: FluidRadiation, distance: Float, physics: WorldPhysics,
                      transmission: Float = 1, submerged: Bool = false) -> Float {
        let transfer = submerged ? flow.submergedCoupling ?? flow.coupling : flow.coupling
        guard distance < 64, transfer > 0 else { return 0 }
        // Hemisphere spreading into air. One part per million is an
        // effective radiation efficiency, with 1 Pa of pressure mapped to
        // digital unity. Compress extreme source levels before spreading.
        let intensity = flow.power * transfer * 1e-6 / (2 * Double.pi)
        let pressureSquared = intensity * (physics.airDensity * physics.soundSpeed)
        let gain = sqrt(pressureSquared / (1 + pressureSquared / (0.18 * 0.18)))
        let directivity = saturate(1 - softwareSmooth(48, 64, distance))
        return Float(gain) * directivity * transmission / max(1, distance)
    }

    init?(id: String, flow: FluidRadiation, camera: Camera, transmission: AcousticTransmission = .open,
          physics: WorldPhysics = .init(), propagation: AcousticPath? = nil, boundary: PhysicalMaterial? = nil) {
        let relative = V3(flow.point - camera.position), distance = length(relative)
        let soundSpeed = Float(propagation?.receiverSpeed ?? physics.soundSpeed)
        let screen = propagation?.transmission ?? transmission
        let submerged = (propagation?.liquidDistance ?? 0) > 0 && propagation?.interfaceCrossings == 0
        let level = Self.level(flow, distance: distance, physics: physics, transmission: screen.gain, submerged: submerged)
        transmittedBand = screen.filter
        guard level > 0.000001 else { return nil }
        let pan = 0.96 * dot(camera.right, relative) / max(0.2, distance)
        pressure = V2(0.5 - 0.5 * pan, 0.5 + 0.5 * pan).squareRoot() * level
        interaural = pan * (0.17 * 48_000 / soundSpeed)
        // The far ear loses detail once a wavelength is short relative
        // to the head. Keep bass arrival times and the near ear intact.
        headFilter = -expm1f(-soundSpeed / (0.085 * 48_000))
        headShadow = pan * (submerged ? 0.19 : 0.76)
        let travel: Float
        if let propagation, propagation.liquidDistance > 0 { travel = Float(48_000 * propagation.delaySeconds) }
        else { travel = distance * (48_000 / soundSpeed) }
        delayedFrames = Int(max(0, (travel - 0.5 * abs(interaural)).rounded()))
        let base = delayedFrames
        // Equivalent diameter of the cross section Q/v. Its standard
        // deviation along a diameter is one quarter of the diameter.
        let span = Float(2 * sqrt(min(100, flow.volumeRate / max(0.001, flow.speed)) / .pi))
        echoes = (propagation?.reflections ?? []).compactMap { path in
            let level = Self.level(flow, distance: Float(path.distance), physics: physics, submerged: submerged)
            guard level > 0 else { return nil }
            let reflected = normalized(V3(path.point - flow.point))
            let variation = 0.25 * span * length(reflected + normalized(relative))
            return ReflectionTap(path, camera: camera, samplesPerMeter: 48_000 / soundSpeed,
                                 base: base, level: level * 0.70710678, pathSpread: variation)
        }
        key = id.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        // Spread turbulent sources over the active cross section Q/v.
        // Nearby spray arrives from many directions. A compact, distant
        // source still approaches one coherent pressure signal.
        let width = 0.95 * span / hypotf(span, max(0.1, distance) * 0.15)
        spread = V2(1, width) / sqrtf(1 + width * width)
        tone = WaterTone(flow, boundary: boundary)
    }

    private static func current(_ game: Game, camera: Camera, solo: String?, ocean: OceanTransfers) -> [Self] {
        var result = [Self]()
        func capture(_ key: String, source: FluidRadiation, face: String? = nil, up: D3? = nil,
                     propagation: AcousticPath? = nil) {
            let distance = (source.point - camera.position).norm
            guard distance < 64 else { return }
            let path = propagation ?? game.acousticPath(from: camera.position, to: source.point, clearance: 0.12, excluding: key, and: face,
                                         atInterface: source.airFraction > 0 || source.submergedCoupling != nil,
                                         surfaceNormal: up ?? D3(0,1,0))
            let tag = face.map { key + "\0face/" + $0 } ?? key
            let boundary = face.flatMap { game.entities[$0] }.map { game.physicalMaterial(of: $0) }
            guard var cue = Self(id: tag, flow: source, camera: camera, physics: game.physics,
                                 propagation: path, boundary: boundary) else { return }
            cue.emittedTick = game.tick
            result.append(cue)
        }
        for contact in ocean.receivers {
            capture("\0" + contact.response.tank, source: contact.water, face: contact.response.input.collider,
                    up: D3(0,1,0), propagation: contact.propagation)
        }
        if ocean.boundariesOnly { return result }
        for (slot, flow) in ocean.returns {
            capture("\0ocean/return/\(slot)", source: flow, up: D3(0,1,0))
        }
        for key in game.dragWork.keys.sorted() where solo == nil || solo == key {
            if game.entities[key]?.hidden != true,
               let source = game.fluidRadiation(key, excludingOceanWork: ocean.spent[key]) {
                capture(key, source: source)
            }
        }
        for key in game.liquidStates.keys.sorted() {
            guard let state = game.liquidStates[key], let work = state.dissipation, work.energy > 0,
                  let tank = game.worldEntity(key), tank.hidden != true, let recipe = tank.liquid,
                  (tank.position - camera.position).norm < 64 + D3(recipe.size).norm * 0.5 else { continue }
            let settings = game.effectiveLiquidSettings(recipe)
            let up = Basis(tank).rotate(-D3(settings.gravity))
            work.regions { face, center, energy, volume, exposure, coupling in
                if let solo, solo != key {
                    guard let face, game.liquidReceiver(face, involves: solo) else { return }
                }
                if let flow = state.radiation(tank: tank, settings: settings, physics: game.physics, center: center,
                                              energy: energy, volume: volume, exposure: exposure, coupling: coupling) {
                    capture(key, source: flow, face: face, up: up)
                }
            }
        }
        // A distant, noisy reach should not mask a bank beside the ear.
        // Rank local powers before the more expensive transmission casts.
        // Keep spare candidates so an occluded tile can lose its slot.
        typealias Candidate = (id: String, tile: Int?, source: FluidRadiation, score: Float)
        var shortlist = [Candidate]()
        for key in game.basinStates.keys.sorted() {
            if let solo, key != solo { continue }
            guard let entity = game.entities[key], entity.hidden != true, let basin = entity.basin,
                  let state = game.basinStates[key] else { continue }
            let local = entity.basinPoint(SIMD2(camera.position.x, camera.position.z))
            if abs(local.x) <= 64 + 0.5 * basin.size.x && abs(local.y) <= 64 + 0.5 * basin.size.y {
                state.localRadiation(grid: basin, physics: game.physics, origin: entity.position,
                                     frame: Basis(entity), listener: local, reach: 64) { tile, source in
                    let distance = length(V3(source.point - camera.position))
                    let level = Self.level(source, distance: distance, physics: game.physics)
                    guard level > 0.000001 else { return }
                    let item: Candidate = (key, tile, source, level)
                    if shortlist.count < 2 * FluidMixer.maximumSources {
                        shortlist.append(item)
                    } else if let i = shortlist.indices.min(by: { shortlist[$0].score < shortlist[$1].score }),
                              item.score > shortlist[i].score {
                        shortlist[i] = item
                    }
                }
            }
        }
        for item in shortlist {
            let path = game.acousticPath(from: camera.position, to: item.source.point,
                                         clearance: 0.12, excluding: item.id, atInterface: true, surfaceNormal: D3(0,1,0))
            let tag = item.tile.map { item.id + "\u{0}basin/\($0)" } ?? item.id
            guard var cue = Self(id: tag, flow: item.source, camera: camera, physics: game.physics, propagation: path) else { continue }
            cue.emittedTick = game.tick
            result.append(cue)
        }
        if result.count > FluidMixer.maximumSources {
            result.sort {
                let a = dot2($0.pressure), b = dot2($1.pressure)
                return a == b ? $0.key < $1.key : a > b
            }
            result.removeLast(result.count - FluidMixer.maximumSources)
        }
        return result
    }

    static func capture(_ game: Game, camera: Camera, solo: String? = nil, waterOnly: Bool = false,
                        oceanContacts: Set<String>? = nil) -> [Self] {
        let ocean = game.oceanTransfers(involving: solo, listener: camera.position, contacts: oceanContacts)
        let live = current(game, camera: camera, solo: solo, ocean: ocean)
        // An explicit off-camera query is not a publication to the host.
        guard camera == game.viewCamera else { return live }
        var history = game.fluidSoundHistory ?? FluidSoundHistory()
        if history.solo != solo || history.waterOnly != waterOnly || history.oceanContacts != oceanContacts {
            history = FluidSoundHistory(solo: solo, waterOnly: waterOnly, oceanContacts: oceanContacts)
        }
        if !waterOnly {
            if history.sampledTick == game.tick { history.receivers.removeAll { $0.tick == game.tick } }
            history.receivers += LiquidReceiverCue.capture(game, camera: camera, solo: solo, ocean: ocean)
        }
        history.sampledTick = game.tick
        history.sampled = live
        game.fluidSoundHistory = history
        return history.recent.isEmpty ? live : history.recent + live
    }

    /// Preserve the finished step just before its solver data is replaced.
    /// Reuse controls already published at this tick. A skipped frame still
    /// samples its source and path at emission, not at the next camera pose.
    static func retain(_ game: Game) {
        guard var history = game.fluidSoundHistory else { return }
        guard !history.recent.isEmpty || !history.sampled.isEmpty || !history.receivers.isEmpty ||
              !game.liquidStates.isEmpty || !game.basinStates.isEmpty || !game.dragWork.isEmpty ||
              (game.environment.ocean != nil && !game.oceanMembers.isEmpty) else { return }
        game.fluidSoundHistory = nil
        let cutoff = game.tick + 1 - FluidSoundHistory.ticks
        if let first = history.receivers.first, first.tick <= cutoff {
            history.receivers.removeAll { $0.tick <= cutoff }
        }
        if let first = history.recent.first, (first.emittedTick ?? game.tick) <= cutoff {
            history.recent.removeAll { ($0.emittedTick ?? game.tick) <= cutoff }
        }
        if history.sampledTick == game.tick {
            history.recent.append(contentsOf: history.sampled)
        } else {
            let mix = game.environment.soundMix ?? SoundMix()
            if mix.master > 0 && mix.effects > 0 {
                let ocean = game.oceanTransfers(involving: history.solo, listener: game.viewCamera.position,
                                                contacts: history.oceanContacts)
                history.recent.append(contentsOf: current(game, camera: game.viewCamera, solo: history.solo, ocean: ocean))
                if !history.waterOnly {
                    history.receivers += LiquidReceiverCue.capture(game, camera: game.viewCamera, solo: history.solo,
                                                                 ocean: ocean)
                }
            }
        }
        history.sampled = []
        game.fluidSoundHistory = history
    }

    private static func dot2(_ v: V2) -> Float { (v * v).sum() }
}

/// No history is allocated until a listener observes the game. The mixer
/// discards older controls it already received. Cold starts use only the
/// current tick, including a checkpoint's saved dissipation.
struct FluidSoundHistory {
    static let ticks = 15
    var solo: String?
    var waterOnly = false
    var oceanContacts: Set<String>?
    var receivers = [LiquidReceiverCue]()
    var sampledTick: Int?
    var sampled = [FluidSoundSource]()
    var recent = [FluidSoundSource]()
}

private struct FluidVoice: Sendable {
    var source: FluidSoundSource
    var until: Int
    var pressure = V2.zero
    private(set) var output = V2.zero
    private var field: WaterPressureField
    private var transmitted = V2.zero
    private var earOffset, transmission: Float
    private var spread: V2
    private var shadow: Float, low = V2.zero
    private var envelope = WaterPressureEnvelope()
    private var left = EarDelay(), right = EarDelay()
    private var reflected = V4.zero

    init(source: FluidSoundSource, seed: UInt64, until: Int) {
        self.source = source
        self.until = until
        field = WaterPressureField(source.tone, seed: seed ^ source.key)
        transmission = source.transmittedBand
        earOffset = source.interaural
        spread = source.spread
        shadow = source.headShadow
    }

    mutating func sample(at clock: Int, returns: inout ReflectionLine) -> V2 {
        let current = clock < until
        let power = current ? V3(source.pressure * source.pressure, 1) : .zero
        let level = envelope.sample(power: power, release: source.tone.release, discreteLoads: source.tone.scattering.y > 0)
        pressure = V2(level.x, level.y)
        spread += (source.spread - spread) * 0.0008
        let surface = field.sample(source.tone, spread: spread)
        returns.send(surface.sum() * (0.5 * level.z), to: source.echoes, state: &reflected)
        // Interpolate the pole as an extended front clears an occluder.
        // An abrupt jump from a filtered signal to white spray clicks.
        transmission += 0.0015 * (source.transmittedBand - transmission)
        transmitted = transmission == 1 ? surface : transmitted + (surface - transmitted) * transmission
        // A source to the right reaches the left ear a fraction later.
        // The fractional tap moves continuously as the listener turns.
        earOffset += (source.interaural - earOffset) * 0.0018
        shadow += (source.headShadow - shadow) * 0.0018
        low += (transmitted - low) * source.headFilter
        let ears = transmitted + V2(max(0, shadow), max(0, -shadow)) * (low - transmitted)
        output = pressure * V2(left.stereo(ears.x, offset: earOffset).x, right.stereo(ears.y, offset: earOffset).y)
        return output
    }
}

struct FluidMixer: Sendable {
    static let maximumSources = 8

    private struct Arrival: Sendable {
        let source: FluidSoundSource
        let stamp: Int
        let seed: UInt64
        var duration: Int
    }
    private var voices = [FluidVoice]()
    var count: Int { voices.count }
    private var pending = [Arrival]()
    private var previous: Int?
    private var clock = 0
    private var returns = ReflectionLine()
    private var released = V2.zero

    mutating func update(_ sources: [FluidSoundSource], tick: Int, seed: UInt64) {
        guard tick != previous else { return }
        let last = previous ?? (tick - 1)
        previous = tick
        guard !sources.isEmpty else { return }
        if voices.capacity < Self.maximumSources { voices.reserveCapacity(Self.maximumSources) }
        // Keep a bounded queue at 60 Hz, including flight through air.
        // Stale controls can accumulate if the host publishes without
        // pulling any audio, e.g. when the audio device is suspended.
        let capacity = 16 * Self.maximumSources
        if pending.capacity < capacity { pending.reserveCapacity(capacity) }
        // Appending a batch temporarily breaks the reverse deadline order.
        var latest = pending.first?.stamp ?? clock
        for cue in sources {
            let emitted = cue.emittedTick ?? tick
            guard emitted > last, emitted <= tick else { continue }
            let remaining = max(0, cue.delayedFrames - (tick - emitted) * 800)
            let gap = min(FluidSoundHistory.ticks, tick - last)
            let continuous = gap > 1 && emitted == tick &&
                sources.contains { $0.key == cue.key && $0.emittedTick == tick - 1 }
            let duration = continuous ? max(800, gap * 800 - remaining) : 800
            let event = Arrival(source: cue, stamp: clock + remaining,
                                seed: seed ^ UInt64(truncatingIfNeeded: emitted), duration: duration)
            // A teleport can put this cue ahead of one still travelling
            // toward the old listener. Never reinstate an earlier control
            // after a newer one for the same spatial source.
            if latest > event.stamp {
                pending.removeAll { $0.stamp > event.stamp && $0.source.key == cue.key }
            }
            // An overdue impulse cannot be backdated into audio that
            // already played. Keep the strongest of coincident controls
            // for a source, including the longer hold of sustained flow.
            if latest >= event.stamp,
               let i = pending.lastIndex(where: { $0.stamp == event.stamp && $0.source.key == cue.key }) {
                let old = pending[i]
                if (cue.pressure * cue.pressure).sum() > (old.source.pressure * old.source.pressure).sum() {
                    pending[i] = event
                }
                pending[i].duration = max(old.duration, duration)
                continue
            }
            if pending.count == capacity {
                let stale = pending.indices.min { (pending[$0].source.emittedTick ?? tick) < (pending[$1].source.emittedTick ?? tick) }!
                pending.remove(at: stale)
            }
            pending.append(event)
            latest = max(latest, event.stamp)
        }
        pending.sort { $0.stamp > $1.stamp }
    }

    mutating func sample() -> V2 {
        guard !pending.isEmpty || !voices.isEmpty || !returns.idle || released != .zero else { return .zero }
        while let arrival = pending.last, arrival.stamp <= clock {
            pending.removeLast()
            if let i = voices.firstIndex(where: { $0.source.key == arrival.source.key }) {
                voices[i].source = arrival.source
                voices[i].until = clock + arrival.duration
            } else {
                if voices.count == Self.maximumSources {
                    // Several fronts can swap rank in one sample. Release
                    // the quietest expired source first. Carry its last
                    // pressure briefly to avoid a step in the waveform.
                    let index = voices.indices.min {
                        let a = voices[$0], b = voices[$1]
                        if (a.until <= clock) != (b.until <= clock) { return a.until <= clock }
                        if a.until > clock { return a.until < b.until }
                        return a.pressure.sum() < b.pressure.sum()
                    }!
                    released += voices.remove(at: index).output
                }
                voices.append(FluidVoice(source: arrival.source, seed: arrival.seed,
                                         until: clock + arrival.duration))
            }
        }
        var mix = released
        if released != .zero {
            released *= 0.933
            if (released*released).sum() < 1e-14 { released = .zero }
        }
        for i in voices.indices.reversed() {
            if clock > voices[i].until && voices[i].pressure.sum() < 0.000001 {
                voices.remove(at: i)
            } else { mix += voices[i].sample(at: clock, returns: &returns) }
        }
        clock &+= 1
        return mix + returns.sample()
    }
}
