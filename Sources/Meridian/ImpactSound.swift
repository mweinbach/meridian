import Foundation

/// Resolve direct sound once, before crossing onto the audio thread.
struct ContactArrival: Sendable {
    let pan: V2
    let delay: Int
    let filter, interaural: Float
    let echoes: [ReflectionTap]

    init?(point: D3, game: Game, camera: Camera, near: Float, reach: Float, balance: Float = 0,
          selfContact: Bool = false, a: String? = nil, b: String? = nil, atInterface: Bool = false,
          propagation: AcousticPath? = nil) {
        let offset = V3(point - camera.position)
        let distance = length(offset)
        guard distance < reach else { return nil }
        let side = dot(camera.right, offset) / max(distance, 0.25)
        let weight = min(0.96, max(-0.96, side + balance / max(1, distance * 0.5)))
        var gain = min(1, near / max(0.1, distance)) * (1 - softwareSmooth(0.8 * reach, reach, distance))
        var lowPass = 1 / (1 + 0.021 * distance)
        let path = propagation ?? game.acousticPath(from: camera.position, to: point, excluding: a, and: b, atInterface: atInterface)
        if !selfContact, distance > 0.06 {
            let screen = path.transmission
            gain *= screen.gain
            lowPass = min(lowPass, screen.filter)
        } else if path.interfaceCrossings > 0 {
            gain *= Float(pow(10, -path.interfaceLossDB / 20))
        }
        pan = V2(1 - weight, 1 + weight).squareRoot() * gain
        filter = lowPass
        let samplesPerMeter = 48_000 / Float(path.receiverSpeed)
        interaural = side * 0.17 * samplesPerMeter
        let travel = path.liquidDistance > 0 ? Float(path.delaySeconds * 48_000) : distance * samplesPerMeter
        delay = Int(max(0, travel - 0.5 * abs(interaural)).rounded())
        let base = delay
        echoes = path.reflections.compactMap { path in
            let r = Float(path.distance)
            guard r < reach else { return nil }
            let level = min(1, near / r) * (1 - softwareSmooth(0.8 * reach, reach, r))
            return ReflectionTap(path, camera: camera, samplesPerMeter: samplesPerMeter, base: base, level: level)
        }
    }
}

/// A fixed voice budget for any source exciting two solids. A missed
/// simulation update only consumes the propagation time that elapsed.
struct ContactVoices: Sendable {
    struct Pair: Equatable, Sendable {
        let a, b: String
        func reversed(_ other: Pair) -> Bool { a == other.b && b == other.a }
    }

    private struct Playing: Sendable {
        var source: ContactResonator
        let arrival: ContactArrival
        let pair: Pair?
        let due: Int
        var filtered: Float = 0
        var ears = EarDelay()
        var reflected = V4.zero

        var priority: Float { source.strength * arrival.pan.sum() }

        mutating func sample(send: inout ReflectionLine) -> V2 {
            let input = source.sample()
            filtered += (input - filtered) * arrival.filter
            send.send(input, to: arrival.echoes, state: &reflected)
            return arrival.pan * ears.stereo(filtered, offset: arrival.interaural)
        }
    }
    private let limit: Int
    private var voices = [Playing]()
    private var pending = [Playing]()
    private var clock = 0
    private var returns = ReflectionLine()
    var count: Int { min(limit, voices.count + pending.count) }

    init(limit: Int) {
        self.limit = limit
        voices.reserveCapacity(limit)
        pending.reserveCapacity(limit)
    }

    mutating func trigger(_ event: ContactExcitation, arrival: ContactArrival, seed: UInt64,
                          elapsed: Int = 0, solid: Bool = true, pair: Pair? = nil) {
        trigger(ContactResonator(event, seed: seed, solid: solid), arrival: arrival, elapsed: elapsed, pair: pair)
    }

    mutating func trigger(_ source: ContactResonator, arrival: ContactArrival, elapsed: Int, pair: Pair?) {
        guard source.strength > 0 else { return }
        let due = clock + max(0, arrival.delay - elapsed * 800)
        let voice = Playing(source: source, arrival: arrival, pair: pair, due: due)
        if due == clock { start(voice); return }
        // Four new contacts per simulation tick and at most 23 ticks
        // in flight over 100 m, even in the coldest supported atmosphere.
        if pending.count == 96 {
            let weakest = pending.indices.min { pending[$0].priority < pending[$1].priority }!
            guard voice.priority > pending[weakest].priority else { return }
            pending.remove(at: weakest)
        }
        let index = pending.firstIndex { $0.due <= due } ?? pending.endIndex
        pending.insert(voice, at: index)
    }

    private mutating func start(_ voice: Playing) {
        if let pair = voice.pair,
           let i = voices.firstIndex(where: { $0.pair.map { $0 == pair || $0.reversed(pair) } == true }) {
            var next = voice
            next.source.continueMotion(from: voices[i].source, swapping: voices[i].pair != pair)
            next.filtered = voices[i].filtered
            next.ears = voices[i].ears
            next.reflected = voices[i].reflected
            voices[i] = next
            return
        }
        if voices.count < limit { voices.append(voice); return }
        let softest = voices.indices.min { voices[$0].priority < voices[$1].priority }!
        if voice.priority > voices[softest].priority { voices[softest] = voice }
    }

    mutating func sample() -> V2 {
        while !pending.isEmpty, pending[pending.count - 1].due <= clock {
            let next = pending.removeLast()
            start(next)
        }
        var mix = V2.zero
        for i in voices.indices.reversed() {
            mix += voices[i].sample(send: &returns)
            if voices[i].source.finished {
                voices.swapAt(i, voices.count - 1)
                voices.removeLast()
            }
        }
        clock &+= 1
        return mix + returns.sample()
    }
}

struct ImpactCue: Sendable {
    let waterOnly: Bool
    var burst: UInt32?
    var crack = V2.zero
    var contacts = [(ContactSoundEvent, ContactArrival)]()
    var receivers = [LiquidReceiverCue]()

    init(_ game: Game, solo: String? = nil, waterOnly: Bool = false, receiverOnly: Bool = false) {
        self.waterOnly = waterOnly
        guard !receiverOnly else { return }
        let camera = game.viewCamera
        if !waterOnly, solo == nil, let event = game.fractureEvents.last, game.tick - event.tick <= 8,
           let path = ContactArrival(point: event.point, game: game, camera: camera, near: 4, reach: 90) {
            burst = event.seed
            crack = path.pan * (0.21 + 0.79 * event.intensity)
        }
        for impact in game.recentContactSounds {
            if let solo, !impact.involves(solo, in: game) { continue }
            if waterOnly && impact.excitation.waterWork <= 0 { continue }
            if let path = ContactArrival(point: impact.point, game: game, camera: camera, near: 1, reach: 100,
                                         a: impact.a, b: impact.b, atInterface: impact.excitation.crossesSurface) {
                contacts.append((impact, path))
            }
        }
    }
}

/// Fracture dust and debris retain their separate breakup transient. All
/// actual collider impacts, including loose fragments, use the same bank.
struct ImpactVoice: Sendable {
    private var contacts = ContactVoices(limit: 12)
    var count: Int { contacts.count }
    private var grit = V2.zero, low = V2.zero, band = V2.zero

    mutating func update(_ cue: ImpactCue, previous: SoundScene?, tick: Int) {
        if cue.burst != nil && cue.burst != previous?.impact.burst { grit = cue.crack }
        let last = previous?.tick ?? tick - 1
        guard last < tick else { return }
        for hit in cue.receivers where hit.tick > last {
            contacts.trigger(hit.source, arrival: hit.arrival, elapsed: tick - hit.tick, pair: hit.pair)
        }
        for (event, path) in cue.contacts where event.tick > last {
            let hit = event.excitation
            let pair = hit.sustainedMotion
                ? ContactVoices.Pair(a: hit.a.shellID ?? event.a, b: hit.b.shellID ?? event.b) : nil
            contacts.trigger(hit, arrival: path, seed: event.seed, elapsed: tick - event.tick,
                             solid: !cue.waterOnly, pair: pair)
        }
    }

    mutating func sample(noise: inout SoundNoise) -> V2 {
        let impacts = contacts.sample()
        guard grit.sum() > 0.00002 else { return impacts }
        let grain = noise.stereo()
        low += 0.04 * (grain - low)
        band += 0.4 * (grain - band)
        let chips = grit * (grain * 0.25 + band * 0.23 + low)
        grit *= 0.99972
        return impacts + chips
    }
}
