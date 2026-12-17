import Foundation

/// A value-only snapshot. No Game, scene graph or asset access on the audio thread.
public struct SoundScene: Sendable {
    let generation: UUID
    let solo: String?
    let oceanContacts: Set<String>?
    let waterOnly: Bool
    let receiverOnly: Bool
    let gains: V4
    let room: ReverbZone?
    let tick: Int
    let seed: UInt64
    let position: D3
    let flying, paused: Bool
    let footsteps: [FootstepCue]
    let fluids: [FluidSoundSource]
    let sources: [SpatialSource]
    let completed: Int?
    let finished: Bool
    let impact: ImpactCue
    let thunder: ThunderCue?
    let oceanControl: SeaResponse?
    let surfaceWash: SurfaceWash?
    var beacon = V2.zero
    var interval = 0
    var wind: Float = 0, surf: Float = 0, birds: Float = 0, rain: Float = 0
    var rainTone = RainTone.open

    public init(_ game: Game, paused: Bool = false, solo: String? = nil, waterOnly: Bool = false,
                receiverOnly: Bool = false, oceanContacts: Set<String>? = nil) {
        let index = game.collisionIndex
        game.spatialIndex = index.samplingMotion(in: game)
        defer { game.spatialIndex = index }
        generation = game.soundGeneration
        self.solo = solo
        self.oceanContacts = oceanContacts
        self.waterOnly = waterOnly
        self.receiverOnly = receiverOnly
        tick = game.tick
        seed = game.seed
        let drivenOnly = receiverOnly || oceanContacts != nil
        var impacts = ImpactCue(game, solo: solo, waterOnly: waterOnly, receiverOnly: drivenOnly)
        let camera = game.viewCamera, player = game.player
        let sky = game.currentEnvironment
        let landscape = solo == nil && !drivenOnly
        thunder = landscape && !waterOnly ? ThunderCue(sky.weatherSystem, listener: camera, tick: game.tick, soundSpeed: game.physics.soundSpeed) : nil
        oceanControl = landscape ? SeaResponse(sky.ocean, camera: camera, game: game) : nil
        surfaceWash = landscape ? SurfaceWash(sky.ocean?.volume == nil ? sky.ocean : game.liveOcean, camera: camera, game: game) : nil
        room = game.room(at: camera.position)
        let levels = sky.soundMix ?? SoundMix()
        gains = V4(levels.ambience * (room?.outdoorGain ?? 1), levels.effects, levels.interface, levels.master)
        self.paused = paused || game.playback?.paused == true
        footsteps = drivenOnly ? [] : game.recentFootfalls.compactMap { step in
            if let solo, (step.actor ?? "player") != solo && step.support != solo { return nil }
            if waterOnly && (step.excitation?.waterWork ?? 0) <= 0 { return nil }
            var event = step
            if solo != nil || waterOnly { event.sound = nil }
            return FootstepCue(event, game: game, camera: camera)
        }
        sources = landscape && !waterOnly && game.usesRecordedAudio ? SpatialSource.capture(game, camera: camera) : []
        if levels.master > 0 && levels.effects > 0 {
            let water = FluidSoundSource.capture(game, camera: camera, solo: solo, waterOnly: waterOnly,
                                                 oceanContacts: oceanContacts)
            fluids = receiverOnly ? [] : water
            if !waterOnly { impacts.receivers = game.fluidSoundHistory?.receivers ?? [] }
        } else { fluids = [] }
        impact = impacts
        position = player?.feet ?? camera.position
        flying = player == nil
        if !landscape {
            completed = nil
            finished = false
            return
        }
        let receiver = game.soundMedium(at: camera.position)
        if let level = game.waterLevel {
            let height = Float(max(0, camera.position.y - level))
            let submerged: Float = receiver.isLiquid ? 1 : 0
            wind = (0.21 + 0.18 * saturate(height / 90)) * (1 - submerged)
            surf = 0.25 / (1 + height * 0.09) * (1 - 0.6 * submerged)
            surf *= min(1.6, Float(sqrt(game.physics.gravity / WorldPhysics.standardGravity)))
            birds = saturate(normalized(sky.sunDirection).y * 4) * (1 - submerged) / (1 + height * 0.018)
            if let ocean = sky.ocean {
                // A flat, undriven free surface has no orbital or breaking
                // power. Separate driven fronts may still arrive in a lull.
                surf *= min(1, ocean.swellHeight / 0.25) * (1.12 + min(1.6, ocean.swellHeight))
                wind = min(0.65, (ocean.windSpeed ?? 0) * 0.032) * (1 - submerged)
                birds *= 0.24
            } else {
                surf = 0
            }
        }
        if let weather = sky.weather {
            rain = weather.rain * min(1.6, game.physics.rainSpeedScale)
            wind = min(0.65, length(weather.wind) * 0.032)
            if receiver.isLiquid {
                wind = 0
                rain *= Float(sqrt(receiver.transmittedPower(to: AcousticMedium(air: game.physics))))
            }
            birds *= 1 - weather.rain
            let roof = rain > 0 ? game.castSegment(from: camera.position, to: camera.position + D3(0, 48, 0)) : nil
            if room?.shelter == true || roof != nil {
                rain *= 0.22
                wind *= 0.4
                if let roof { rainTone = RainTone.contact(roof, wetness: weather.wetness, game: game) }
            } else if rain > 0, let floor = game.castSegment(from: camera.position, to: camera.position - D3(0, 5, 0)),
                      floor.point.y >= (game.waterLevel ?? -.infinity) {
                rainTone = RainTone.contact(floor, wetness: weather.wetness, game: game)
            }
        }
        let mission = waterOnly ? nil : game.missionStatus
        completed = mission?.completedCount
        finished = mission?.finished == true
        if game.playback == nil, let target = mission?.position {
            // Subtract before narrowing: objectives can be metres apart in a trillion-metre world.
            let delta = V3(target - camera.position)
            let distance = length(delta)
            let pan = dot(camera.right, delta) / max(1, distance)
            let near = 1 / (1 + distance / 25)
            let gains = V2((0.5 - 0.46 * pan).squareRoot(), (0.5 + 0.46 * pan).squareRoot())
            beacon = gains * (0.012 + 0.065 * near)
            interval = Int((4.7 - 2.5 * near) * 48_000)
        }
    }
}

/// Procedural stereo sound at 48 kHz. Update on simulation changes and pull any
/// number of frames. All oscillators and envelopes run on the sample clock.
public struct GameSound: Sendable {
    private var previous: SoundScene?
    private var landscape = SoundLandscape()
    private var footsteps = FootstepMixer()
    private var signals = SoundSignals()
    private var impact = ImpactVoice()
    private var fluids = FluidMixer()
    private var thunder = ThunderVoice()
    private var samples = SampleMixer()
    private var room = RoomReverb()
    private var gains = V4(repeating: 1), targetGains = V4(repeating: 1)
    private var noise = SoundNoise()
    var footstepVoiceCount: Int { footsteps.count }
    var impactVoiceCount: Int { impact.count }
    var fluidVoiceCount: Int { fluids.count }

    public init() {}

    /// The 48 kHz output clock gives exactly 800 frames per fixed tick. Capture
    /// on a private copy so even an automatic objective leaves the source alone.
    public static func preview(_ game: Game, frames: Int, simulating input: Input? = nil,
                               solo: String? = nil, waterOnly: Bool = false, receiverOnly: Bool = false,
                               oceanContacts: Set<String>? = nil) throws -> Data {
        guard frames > 0 && frames <= 48_000 * 30, !(waterOnly && receiverOnly) else { throw AudioClip.Failure.invalidSamples }
        if let solo, game.entities[solo] == nil, !(solo == "player" && game.player != nil) {
            throw SceneError.invalidEntity(solo, reason: "does not exist, so it cannot be soloed")
        }
        if let oceanContacts {
            guard solo == nil, !oceanContacts.isEmpty else { throw AudioClip.Failure.invalidSamples }
            for id in oceanContacts where game.entities[id] == nil {
                throw SceneError.invalidEntity(id, reason: "does not exist, so its ocean contacts cannot be heard")
            }
        }
        var mixer = GameSound()
        let simulation = try game.fork()
        if solo != nil || waterOnly || receiverOnly || oceanContacts != nil {
            simulation.usesRecordedAudio = false
            simulation.fluidSoundHistory = nil
        }
        var samples = [Float]()
        samples.reserveCapacity(2 * frames)
        for start in stride(from: 0, to: frames, by: 800) {
            mixer.update(SoundScene(simulation, solo: solo, waterOnly: waterOnly, receiverOnly: receiverOnly,
                                    oceanContacts: oceanContacts))
            guard let input else { return wave(mixer.render(frames: frames)) }
            samples.append(contentsOf: mixer.render(frames: min(800, frames - start)))
            if start + 800 < frames { simulation.step(input) }
        }
        return wave(samples)
    }

    public mutating func update(_ game: Game) { update(SoundScene(game)) }

    public mutating func update(_ scene: SoundScene) {
        if let prior = previous, prior.generation != scene.generation || prior.solo != scene.solo ||
            prior.waterOnly != scene.waterOnly || prior.receiverOnly != scene.receiverOnly ||
            prior.oceanContacts != scene.oceanContacts || scene.tick < prior.tick {
            samples.reset()
            room.reset()
            footsteps = FootstepMixer()
            signals = SoundSignals()
            impact = ImpactVoice()
            fluids = FluidMixer()
            thunder = ThunderVoice()
            previous = nil
        }
        targetGains = scene.gains
        if previous == nil { gains = targetGains }
        room.update(scene.room)
        if previous?.seed != scene.seed {
            noise = SoundNoise(seed: scene.seed)
            landscape = SoundLandscape(seed: scene.seed)
        }
        var speed: Float = 0
        if let last = previous, scene.tick > last.tick, last.flying == scene.flying {
            let seconds = Double(scene.tick - last.tick) * Game.timeStep
            let delta = scene.position - last.position
            let travel = hypot(delta.x, delta.z)
            // A teleport or respawn is not a very fast stride.
            if travel <= 41 * seconds && abs(delta.y) <= 56 * seconds + 0.32 {
                speed = Float(travel / seconds)
            }
        }
        if let previous {
            for step in scene.footsteps where previous.tick < step.event.tick {
                footsteps.trigger(step, waterOnly: scene.waterOnly)
            }
        }
        samples.update(scene.sources, tick: scene.tick)
        landscape.rain = scene.rain
        landscape.rainTone = scene.rainTone
        landscape.waterOnly = scene.waterOnly
        landscape.oceanControl = scene.oceanControl
        landscape.surfaceWash = scene.surfaceWash
        landscape.level = V3(scene.wind * (1 + 0.55 * saturate(speed / 10)), scene.surf, scene.birds)
        signals.update(from: previous, to: scene)
        impact.update(scene.impact, previous: previous, tick: scene.tick)
        fluids.update(scene.fluids, tick: scene.tick, seed: scene.seed)
        thunder.update(scene.thunder, tick: scene.tick)
        previous = scene
    }

    /// Interleaved L/R samples in -1...1. Splitting a render into blocks does not change the result.
    public mutating func render(frames: Int) -> [Float] {
        guard frames > 0 else { return [] }
        return Array(unsafeUninitializedCapacity: frames * 2) { buffer, count in
            let start = buffer.baseAddress!
            render(frames: frames, left: start, right: start + 1, stride: 2)
            count = buffer.count
        }
    }

    /// Pull interleaved stereo into a reusable host buffer.
    public mutating func render(into buffer: UnsafeMutableBufferPointer<Float>) {
        guard buffer.count >= 2, let start = buffer.baseAddress else { return }
        render(frames: buffer.count / 2, left: start, right: start + 1, stride: 2)
    }

    // Also writes directly into AVAudioSourceNode's non-interleaved output.
    mutating func render(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, stride: Int) {
        if previous?.paused == true {
            for i in 0..<frames {
                left[i * stride] = 0
                right[i * stride] = 0
            }
            return
        }
        for i in 0..<frames {
            gains += (targetGains - gains) * 0.003
            var mix = (landscape.sample(noise: &noise) + thunder.sample()) * gains.x
            var send = (footsteps.sample(noise: &noise) + impact.sample(noise: &noise) + fluids.sample()) * gains.y
            mix += send + signals.sample() * gains.z
            mix += samples.sample(send: &send)
            mix += room.sample(send)
            mix *= gains.w
            let output = mix / (1 + mix * mix).squareRoot()
            left[i * stride] = output.x
            right[i * stride] = output.y
        }
    }

    /// Encode complete stereo frames as little-endian 16-bit PCM in a RIFF/WAVE container.
    public static func wave(_ samples: [Float]) -> Data {
        let count = samples.count / 2 * 2
        let bytes = UInt32(count * 2)
        var data = Data(capacity: 44 + Int(bytes))
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        append(36 + bytes)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(2))
        append(UInt32(48_000))
        append(UInt32(192_000))
        append(UInt16(4))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(bytes)
        data.count += Int(bytes)
        data.withUnsafeMutableBytes { storage in
            let pcm = storage.bindMemory(to: Int16.self)
            for i in 0..<count {
                let sample = samples[i].isNaN ? 0 : min(1, max(-1, samples[i]))
                pcm[22 + i] = Int16(clamping: Int((sample * 32768).rounded())).littleEndian
            }
        }
        return data
    }
}
