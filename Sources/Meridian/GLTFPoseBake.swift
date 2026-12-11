import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// One immutable mesh deformation. A pose owns all of its work, including
/// the results, so independently sampled copies of a model never share state.
struct GLTFPoseJob: Sendable {
    let part: Int
    let primitive: GLTFPrimitive
    let transform: GLTFAffine
    let weights: [Float]
    let palette: GLTFPalette?
    let rest: Mesh

    func bake() throws -> Model.Part {
        try primitive.bake(transform, weights: weights, palette: palette, rest: rest)
    }

    private static let verticesPerWorker = 40_000

    static func workerLimit(vertices: Int, processors: Int) -> Int {
        #if canImport(Dispatch)
        // Leave room for rendering, streaming, and the rest of the simulation.
        return max(1, min(4, processors / 2, vertices / verticesPerWorker))
        #else
        return 1
        #endif
    }

    static func bake(_ jobs: [Self], limit: Int, into parts: inout [Model.Part]) throws {
        #if canImport(Dispatch)
        // Only count primitives that actually moved in this pose.
        let vertices = jobs.reduce(0) { $0 + $1.rest.vertices.count }
        let workers = min(limit, jobs.count, vertices / verticesPerWorker)
        if workers > 1 {
            let queue = PoseQueue(jobs)
            DispatchQueue.concurrentPerform(iterations: workers) { _ in
                while let index = queue.claim() {
                    let part = Result { try jobs[index].bake() }
                    queue.complete(index, part)
                }
            }
            // Join first, then publish in scene order, including the first
            // error. No worker ever mutates the caller's mesh array.
            let completed = queue.results()
            for i in jobs.indices { parts[jobs[i].part] = try completed[i]!.get() }
            return
        }
        #endif
        for job in jobs { parts[job.part] = try job.bake() }
    }
}

#if canImport(Dispatch)
/// The lock protects both the cursor and the result slots. Start larger
/// primitives first and let workers pick up small pieces as they finish.
private final class PoseQueue: @unchecked Sendable {
    typealias Outcome = Result<Model.Part, any Error>
    private let lock = NSLock()
    private let order: [Int]
    private var next = 0
    private var slots: [Outcome?]

    init(_ jobs: [GLTFPoseJob]) {
        order = jobs.indices.sorted { jobs[$0].rest.vertices.count > jobs[$1].rest.vertices.count }
        slots = Array(repeating: nil, count: jobs.count)
    }

    func claim() -> Int? {
        lock.withLock {
            guard next < order.count else { return nil }
            defer { next += 1 }
            return order[next]
        }
    }

    func complete(_ index: Int, _ value: Outcome) {
        lock.withLock { slots[index] = value }
    }

    func results() -> [Outcome?] { lock.withLock { slots } }
}
#endif
