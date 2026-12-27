#if canImport(Metal)
import Foundation
import Metal

/// One shared scratch arena, leased until readback. A scene fork, a preview
/// and a simulation worker may solve independently without sharing state.
/// No buffer holds authoritative water between calls.
final class LiquidMetalPressure: @unchecked Sendable {
    private typealias Failure = LiquidPerformance.Fallback
    private let lock = NSLock()
    private static let shared = LiquidMetalPressure()
    private let device: (any MTLDevice)?
    private let queue: (any MTLCommandQueue)?
    private let pipelines: [any MTLComputePipelineState]
    private let pipelineFailure: String?
    private var buffers = [any MTLBuffer]()

    private init() {
        device = MTLCreateSystemDefaultDevice()
        queue = device?.makeCommandQueue()
        guard let device else { pipelines = []; pipelineFailure = nil; return }
        let options = MTLCompileOptions()
        if #available(macOS 15, iOS 18, *) { options.mathMode = .safe }
        else { options.fastMathEnabled = false }
        do {
            let library = try device.makeLibrary(source: liquidPressureSource, options: options)
            pipelines = try ["liquidBin", "liquidOrder", "liquidDensity", "liquidCorrect", "liquidSmooth"].map { name in
                guard let function = library.makeFunction(name: name) else { throw Failure.pipeline }
                return try device.makeComputePipelineState(function: function)
            }
            pipelineFailure = nil
        } catch {
            pipelines = []
            pipelineFailure = error.localizedDescription
        }
    }

    static func solve(_ positions: inout [V3], samples: inout [LiquidSolver.Sample], settings: LiquidSettings,
                      iterations: Int, nozzle: Int?, dt: Float, smoothing: Float,
                      work: inout LiquidPerformance) throws(LiquidPerformance.Fallback) {
        let engine = shared
        engine.lock.lock()
        defer { engine.lock.unlock() }
        try engine.run(&positions, samples: &samples, settings: settings, iterations: iterations,
                       nozzle: nozzle, dt: dt, smoothing: smoothing, work: &work)
    }

    private struct Uniforms {
        var grid: SIMD4<UInt32>
        var box, mass, solve: V4
    }

    private func run(_ positions: inout [V3], samples: inout [LiquidSolver.Sample], settings: LiquidSettings,
                     iterations: Int, nozzle: Int?, dt: Float, smoothing: Float,
                     work: inout LiquidPerformance) throws(Failure) {
        guard let device, let queue else { throw .unavailable }
        guard !pipelines.isEmpty else {
            work.diagnostic = pipelineFailure
            throw .pipeline
        }
        let n = positions.count, h = settings.spacing
        let cells = settings.size / (2 * h)
        let row = Int(cells.x) + 3, plane = row * (Int(cells.y) + 3)
        let count = plane * (Int(cells.z) + 3)
        let limit = (settings.size - h) * 0.5
        let passes = iterations + (smoothing > 0 ? 1 : 0)
        var params = Uniforms(grid: SIMD4(UInt32(n), UInt32(row), UInt32(plane), UInt32(nozzle ?? n)),
                              box: V4(limit, h), mass: LiquidSolver.pressureConstants,
                              solve: V4(LiquidSolver.minimumSeparation, 1 / h, dt, smoothing))
        // Two position fields, density/pressure, initial pose for XSPH,
        // bin counts, bin slots, active cells, directed neighbours and stats.
        // float3 in an MSL array and Swift SIMD3<Float> both stride 16.
        let lengths = [16*n, 16*n, 16*n, 16*n, 4*count, 4*32*count, 4*n, 4*96*n, 16*passes]
        for (slot, bytes) in lengths.enumerated() where slot == buffers.count || buffers[slot].length < bytes {
            guard let buffer = device.makeBuffer(length: bytes, options: .storageModeShared) else { throw .allocation }
            if slot == buffers.count { buffers.append(buffer) } else { buffers[slot] = buffer }
            work.bufferAllocations += 1
        }
        work.metalBufferBytes = buffers.reduce(0) { $0 + $1.length }
        positions.withUnsafeBytes { bytes in
            buffers[0].contents().copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
        }
        if smoothing > 0 {
            let prior = buffers[3].contents().bindMemory(to: V3.self, capacity: n)
            for i in samples.indices { prior[i] = samples[i].previous }
        }
        guard let command = queue.makeCommandBuffer(), let clear = command.makeBlitCommandEncoder() else {
            throw .command
        }
        for slot in [4, 8] {
            clear.fill(buffer: buffers[slot], range: NSRange(location: 0, length: lengths[slot]), value: 0)
        }
        clear.endEncoding()
        guard let encoder = command.makeComputeCommandEncoder() else { throw .command }
        command.label = "Liquid pressure"
        for slot in 2...7 { encoder.setBuffer(buffers[slot], offset: 0, index: slot) }
        encoder.setBytes(&params, length: MemoryLayout<Uniforms>.stride, index: 9)
        func dispatch(_ index: Int) {
            let pipeline = pipelines[index]
            let threads = min(128, pipeline.maxTotalThreadsPerThreadgroup)
            encoder.setComputePipelineState(pipeline)
            encoder.dispatchThreadgroups(MTLSize(width: (n + threads - 1) / threads, height: 1, depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: threads, height: 1, depth: 1))
            encoder.memoryBarrier(scope: .buffers)
        }
        var front = 0
        for pass in 0..<passes {
            encoder.setBuffer(buffers[front], offset: 0, index: 0)
            encoder.setBuffer(buffers[1 - front], offset: 0, index: 1)
            encoder.setBuffer(buffers[8], offset: pass * 16, index: 8)
            dispatch(0)
            dispatch(1)
            if pass < iterations {
                dispatch(2)
                dispatch(3)
                front = 1 - front
            } else {
                dispatch(4)
            }
        }
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else {
            work.diagnostic = command.error?.localizedDescription
            throw .command
        }
        let stats = buffers[8].contents().bindMemory(to: SIMD4<UInt32>.self, capacity: passes)
        for pass in 0..<passes {
            work.peakActiveCells = max(work.peakActiveCells, Int(stats[pass].x))
            if stats[pass].y & 1 != 0 { throw .cellCapacity }
            if stats[pass].y & 2 != 0 { throw .neighborCapacity }
            if stats[pass].y & 4 != 0 { throw .invalidResult }
        }
        // Commit as a unit. A command error or an overfull bin leaves the
        // entire input (including the pump and CPU contact history) intact.
        let next = buffers[front].contents().bindMemory(to: V3.self, capacity: n)
        let fields = buffers[2].contents().bindMemory(to: V4.self, capacity: n)
        let delta = buffers[1 - front].contents().bindMemory(to: V3.self, capacity: n)
        for i in positions.indices {
            positions[i] = next[i]
            samples[i].density = fields[i].x
            if smoothing > 0 { samples[i].delta = delta[i] }
        }
        work.metalPasses += iterations
        work.metalGrids += passes
        work.metalBatches += 1
        if command.gpuEndTime > command.gpuStartTime {
            work.metalMilliseconds = (work.metalMilliseconds ?? 0) + 1000 * (command.gpuEndTime - command.gpuStartTime)
        }
    }
}
#endif
