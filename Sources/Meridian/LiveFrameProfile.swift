#if canImport(MetalKit)
import Dispatch
import Foundation
import MetalKit

/// Fixed-step gameplay and GPU-completed SDR output, with no window, display
/// pacing or pixel readback. The caller supplies a dedicated simulation.
package struct LiveFrameProfile: Encodable, Sendable {
    let mode = "offscreen SDR presentation"
    let renderer: String
    let frames, warmup, completedFrames, maxPendingFrames: Int
    let width, height, outputWidth, outputHeight: Int
    let elapsedSeconds, completedFramesPerSecond: Double
    let cpuSubmissionP50MS, cpuSubmissionP95MS: Double
    let cpuFrameP50MS, cpuFrameP95MS, cpuFrameP99MS: Double
    let gpuFrameMeanMS, gpuFrameP50MS, gpuFrameP95MS, gpuFrameP99MS: Double?
    struct SlowFrame: Encodable, Sendable {
        let tick: Int
        let cpuFrameMS, submissionMS: Double
        let uploadBytes, prefetchUploadBytes: Int
    }
    let world: WorldProfile?
    let slowest: [SlowFrame]

    // Matches the renderer's three reusable command and uniform slots.
    static let depth = 3

    @MainActor package static func measure(_ game: Game, frames: Int, warmup: Int, settings: RenderSettings,
                                           renderer: AppleRenderer) throws -> Self {
        guard (1...3600).contains(frames), (0...600).contains(warmup) else {
            throw SceneError.invalidSnapshot(reason: "A frame profile takes 1...3600 frames and 0...600 warmup frames")
        }
        let targets = try (0..<min(depth, max(frames, warmup))).map { _ in
            try metalTarget(.bgra8Unorm_srgb, width: settings.width, height: settings.height,
                            device: renderer.device, usage: [])
        }
        return try run(game, frames: frames, warmup: warmup, settings: settings,
                       renderer: renderer.name + " · " + renderer.device.name,
                       residency: { renderer.textureResidency },
                       gpuDuration: { renderer.lastGPUDuration }) { scene, slot in
            guard let finish = try renderer.submit(scene, settings: settings, to: .offscreen(targets[slot]))
            else { throw MetalFailure("Missing offscreen Metal submission") }
            return finish
        }
    }

    // The timing loop runs synchronously on the caller's executor. Only
    // measure owns a Metal renderer and its nonescaping callbacks.
    static func run(_ game: Game, frames: Int, warmup: Int, settings: RenderSettings, renderer: String,
                    residency: () -> TextureResidency = { TextureResidency() },
                    gpuDuration: () -> Double? = { nil },
                    now: () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
                    submit: (RenderScene, Int) throws -> MetalCompletion) throws -> Self {
        var sound = GameSound()
        sound.update(game)
        var samples = [Float](repeating: 0, count: 800 * 2)
        var pending = [MetalCompletion]()
        var cpu = [UInt64](), submission = [UInt64]()
        var gpuSeconds = [Double]()
        var slowest = [SlowFrame]()
        cpu.reserveCapacity(frames)
        submission.reserveCapacity(frames)
        gpuSeconds.reserveCapacity(frames)
        var maxPending = 0
        var world = game.worldStreaming.map { _ in WorldProfile() }
        func batch(_ count: Int, timed: Bool) throws -> Int {
            var completed = 0
            func retire() throws {
                let finish = pending.removeFirst()
                try finish()
                if timed, let seconds = gpuDuration() { gpuSeconds.append(seconds) }
                completed += 1
            }
            // Keep waiting for every other committed frame if an encode or
            // a completion fails. Preserve the original error for the caller.
            defer { for finish in pending { try? finish() } }
            for index in 0..<count {
                if pending.count == depth { try retire() }
                try autoreleasepool {
                    let start = now()
                    game.step()
                    let scene = game.scene(aspect: settings.renderAspect)
                    sound.update(game)
                    samples.withUnsafeMutableBufferPointer { sound.render(into: $0) }
                    let encoding = now()
                    pending.append(try submit(scene, index % depth))
                    if timed {
                        let end = now()
                        if let frame = scene.worldFrame { world?.record(frame) }
                        submission.append(end - encoding)
                        cpu.append(end - start)
                        let ms = Double(end - start) / 1e6
                        if slowest.count < 5 || ms > slowest[4].cpuFrameMS {
                            let maps = residency()
                            slowest.append(SlowFrame(tick: game.tick, cpuFrameMS: ms,
                                                     submissionMS: Double(end - encoding) / 1e6,
                                                     uploadBytes: maps.uploadBytes,
                                                     prefetchUploadBytes: maps.prefetchUploadBytes))
                            slowest.sort { $0.cpuFrameMS > $1.cpuFrameMS }
                            if slowest.count > 5 { slowest.removeLast() }
                        }
                        maxPending = max(maxPending, pending.count)
                    }
                }
            }
            while !pending.isEmpty { try retire() }
            return completed
        }

        let warmed = try batch(warmup, timed: false)
        let start = now()
        let completed = try batch(frames, timed: true)
        let elapsed = Double(now() - start) / 1e9
        let encoding = FrameTimes(submission), work = FrameTimes(cpu)
        let gpu = gpuSeconds.isEmpty ? nil : FrameTimes(seconds: gpuSeconds)
        return Self(renderer: renderer, frames: frames, warmup: warmed,
                    completedFrames: completed, maxPendingFrames: maxPending,
                    width: settings.renderWidth, height: settings.renderHeight,
                    outputWidth: settings.width, outputHeight: settings.height,
                    elapsedSeconds: elapsed, completedFramesPerSecond: Double(completed) / elapsed,
                    cpuSubmissionP50MS: encoding.median, cpuSubmissionP95MS: encoding.p95,
                    cpuFrameP50MS: work.median, cpuFrameP95MS: work.p95, cpuFrameP99MS: work.p99,
                    gpuFrameMeanMS: gpu?.mean, gpuFrameP50MS: gpu?.median,
                    gpuFrameP95MS: gpu?.p95, gpuFrameP99MS: gpu?.p99,
                    world: world, slowest: slowest)
    }
}
#endif
