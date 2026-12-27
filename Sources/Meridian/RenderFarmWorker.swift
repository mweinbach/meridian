import Foundation

extension RenderFarm {
    /// Run at most one claim. Losing a lease can waste computation, but never
    /// lets a late worker publish over its successor's work.
    @discardableResult
    package func work(worker: String, renderer: (RenderJobPlan) throws -> FrameRenderer = { try FrameRenderer.portable($0) },
                      progress: (RenderProgress) -> Void = { _ in }) throws -> RenderItemReport? {
        try Task.checkCancellation()
        guard let lease = try claim(worker: worker) else { return nil }
        do {
            let result = try render(lease, renderer: renderer, progress: progress)
            try finish(lease, report: result)
            return result
        } catch {
            try release(lease, error: error.localizedDescription)
            throw error
        }
    }

    func render(_ lease: Lease, renderer: (RenderJobPlan) throws -> FrameRenderer,
                progress: (RenderProgress) -> Void = { _ in }) throws -> RenderItemReport {
        try heartbeat(lease)
        // A path-traced frame can outlive the initial lease. Renewal must not
        // depend on a progress callback or the renderer's main actor.
        let pulse = Task.detached(priority: .utility) {
            while true {
                try await Task.sleep(for: .seconds(manifest.leaseSeconds / 3))
                try heartbeat(lease)
            }
        }
        defer { pulse.cancel() }
        let shot = manifest.shots[lease.item]
        let plan = try shot.plan(for: lease.frames)
        try Self.validateOutput(plan, in: directory)
        var source = try renderer(plan)
        guard source.name == shot.renderer else {
            throw RenderJobError("\(plan.name): expected \(shot.renderer), got \(source.name)")
        }
        source.assignment = RenderFrameAssignment(frames: lease.frames, key: shot.key) { frame, install in
            try publish(lease, frame: frame) {
                try Self.validateOutput(plan, in: directory)
                try install()
            }
        }
        let result = try RenderSequence.render(plan, base: directory, renderer: source, item: lease.item, progress: progress)
        // Confirm the installed bytes, including skipped frames, before the
        // small atomic checkpoint. Keep large share reads out of the lock.
        let store = RenderFrameStore(plan, base: directory, key: shot.key)
        for frame in lease.frames {
            try Task.checkCancellation()
            guard try store.verified(frame) else {
                throw RenderJobError("\(plan.name): frame \(plan.firstFrame + frame) was interrupted before checkpoint")
            }
        }
        return result
    }
}
