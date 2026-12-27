import Foundation
import Dispatch

extension Duration {
    var millisecondsValue: Double {
        let c = components
        return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
    }
}

public struct IrradianceMetrics: Codable, Sendable, Equatable {
    public internal(set) var chartMS = 0.0
    public internal(set) var accelerationMS = 0.0
    public internal(set) var lightingMS = 0.0
    public internal(set) var tracedPaths = 0
}

/// Wall-clock milliseconds per frame. Offscreen render timings include GPU
/// completion and HDR readback, independent of presentation or monitor refresh.
public struct FrameTimes: Codable, Sendable, Equatable {
    public let mean, median, p95, p99, maximum: Double

    init(_ times: [UInt64]) {
        let sorted = times.sorted()
        func percentile(_ p: Double) -> Double {
            let rank = max(0, Int(ceil(p * Double(sorted.count))) - 1)
            return Double(sorted[rank]) / 1e6
        }
        mean = times.reduce(0.0) { $0 + Double($1) } / Double(times.count) / 1e6
        median = percentile(0.5)
        p95 = percentile(0.95)
        p99 = percentile(0.99)
        maximum = percentile(1)
    }

    init(seconds: [Double]) {
        self.init(seconds.map { UInt64(max(0, ($0 * 1e9).rounded())) })
    }
}

public struct FrameProfile: Codable, Sendable {
    public struct SlowFrame: Codable, Sendable {
        public let tick: Int
        public let totalMS, sceneMS, renderMS: Double
        public let terrainChanged: Bool
        public let irradiance: IrradianceMetrics?
    }
    public let renderer: String
    public let frames, warmup, width, height, outputWidth, outputHeight: Int
    public let simulation, scene, audio, render, total: FrameTimes
    /// Hardware GPU-only command-buffer execution time in milliseconds, when reported.
    public let gpu: FrameTimes?
    public let overBudget, maxDraws, maxTriangles, maxContacts, maxVoices, maxFootstepVoices: Int
    /// Absent in older profile captures. maxVoices counts file-backed sources.
    public let maxImpactVoices, maxFluidVoices: Int?
    public let maxSleepingBodies, maxLights: Int
    public let budgetMS: Double
    public let peakSample: Float
    public let terrainLoads, prefetchedLoads: Int
    public let world: WorldProfile?
    public let slowest: [SlowFrame]

    /// Exercise the actual scene, including character motion, weather and sound.
    /// The caller's game clock, callback, camera and mission remain unchanged.
    public static func measure(_ source: Game, frames: Int, warmup: Int = 8, settings: RenderSettings,
                               renderer: String, input: Input = Input(),
                               gpuDuration: () -> Double? = { nil },
                               draw: (RenderScene, RenderSettings) throws -> HDRFrame) throws -> Self {
        guard (1...3600).contains(frames), (0...600).contains(warmup) else {
            throw SceneError.invalidSnapshot(reason: "A frame profile takes 1...3600 frames and 0...600 warmup frames")
        }
        let game = try source.fork()
        let aspect = settings.renderAspect
        var sound = GameSound()
        sound.update(game)
        var step: [UInt64] = [], scene: [UInt64] = [], audio: [UInt64] = [], render: [UInt64] = [], total: [UInt64] = []
        var gpuSeconds: [Double] = []
        var maxDraws = 0, maxTriangles = 0, maxContacts = 0, maxVoices = 0, maxFootstepVoices = 0
        var maxImpacts = 0, maxFlows = 0
        var peak: Float = 0
        var maxSleepingBodies = 0, maxLights = 0
        var loads = 0, prefetched = 0
        var world = game.worldStreaming.map { _ in WorldProfile() }
        var slowest = [SlowFrame]()
        func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
        for n in 0..<(warmup + frames) {
            let priorLoads = game.terrain?.sectorLoads ?? 0, priorPrefetch = game.terrain?.prefetchedLoads ?? 0
            let start = now()
            game.step(input)
            let advanced = now()
            let snapshot = game.scene(aspect: settings.renderAspect)
            let prepared = now()
            let control = SoundScene(game)
            sound.update(control)
            let steps = sound.footstepVoiceCount
            let samples = sound.render(frames: 800)
            let mixed = now()
            let result = try draw(snapshot, settings)
            let end = now()
            guard n >= warmup else { continue }
            if let frame = snapshot.worldFrame { world?.record(frame) }
            let center = result.pixels[result.width * (result.height / 2) + result.width / 2]
            guard length(center).isFinite else {
                throw SceneError.invalidSnapshot(reason: "Frame \(n - warmup) rendered a value that is not finite at the center pixel")
            }
            step.append(advanced - start)
            scene.append(prepared - advanced)
            audio.append(mixed - prepared)
            render.append(end - mixed)
            total.append(end - start)
            if let seconds = gpuDuration() { gpuSeconds.append(seconds) }
            let changed = (game.terrain?.sectorLoads ?? 0) > priorLoads
            if changed { loads += 1 }
            if (game.terrain?.prefetchedLoads ?? 0) > priorPrefetch { prefetched += 1 }
            let elapsed = Double(end - start) / 1e6
            if slowest.count < 5 || elapsed > slowest.last!.totalMS {
                slowest.append(SlowFrame(tick: game.tick, totalMS: elapsed, sceneMS: Double(prepared - advanced) / 1e6,
                                         renderMS: Double(end - mixed) / 1e6, terrainChanged: changed,
                                         irradiance: game.lightingMetrics))
                slowest.sort { $0.totalMS > $1.totalMS }
                if slowest.count > 5 { slowest.removeLast() }
            }
            let visible = snapshot.visibleDraws(aspect: aspect, height: settings.renderHeight)
            maxDraws = max(maxDraws, visible.count)
            maxTriangles = max(maxTriangles, visible.reduce(0) { $0 + $1.mesh.indexCount / 3 })
            maxContacts = max(maxContacts, game.contacts.count)
            maxSleepingBodies = max(maxSleepingBodies, game.sleepingBodyCount)
            maxLights = max(maxLights, snapshot.lights.count)
            maxVoices = max(maxVoices, control.sources.count)
            maxFootstepVoices = max(maxFootstepVoices, steps)
            maxImpacts = max(maxImpacts, sound.impactVoiceCount)
            maxFlows = max(maxFlows, sound.fluidVoiceCount)
            for sample in samples { peak = max(peak, abs(sample)) }
        }
        let budget = 1000 * Game.timeStep
        return Self(renderer: renderer, frames: frames, warmup: warmup,
                    width: settings.renderWidth, height: settings.renderHeight,
                    outputWidth: settings.width, outputHeight: settings.height,
                    simulation: FrameTimes(step), scene: FrameTimes(scene), audio: FrameTimes(audio),
                    render: FrameTimes(render), total: FrameTimes(total),
                    gpu: gpuSeconds.isEmpty ? nil : FrameTimes(seconds: gpuSeconds),
                    overBudget: total.filter { Double($0) / 1e6 > budget }.count,
                    maxDraws: maxDraws, maxTriangles: maxTriangles, maxContacts: maxContacts,
                    maxVoices: maxVoices, maxFootstepVoices: maxFootstepVoices,
                    maxImpactVoices: maxImpacts, maxFluidVoices: maxFlows, maxSleepingBodies: maxSleepingBodies,
                    maxLights: maxLights, budgetMS: budget, peakSample: peak,
                    terrainLoads: loads, prefetchedLoads: prefetched, world: world, slowest: slowest)
    }
}
