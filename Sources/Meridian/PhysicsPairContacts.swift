import Dispatch

/// Optional measurement of collider-pair work, including retries and discarded
/// TOI slices. Only the calling thread records measurements, outside the solve.
final class ContactProbe {
    var slices = 0, candidates = 0, patches = 0, points = 0, rows = 0
    var dispatches = 0, parallelPairs = 0, peakWorkers = 1
    var fastDispatches = 0, calmDispatches = 0, wakes = 0
    var nanoseconds: UInt64 = 0
}

extension ContactPatch {
    mutating func configure(_ changes: PhysicsChanges) {
        convex.bounded = changes.depths
        convex.exact = changes.parted
        claims = changes.claimed
    }
}

/// Registration changes neither the poses nor the previous slice's loads.
/// These are the only world inputs to a pair's geometry.
private struct ContactInputs: Sendable {
    let bodies: [RigidBody]
    let manifolds: ManifoldCache
    let changes: PhysicsChanges

    /// Nil means registration still needs to look up the load. An empty
    /// slice means we already looked it up and found nothing.
    func intersect(_ i: Int, _ j: Int, into patch: inout ContactPatch) -> ArraySlice<ContactLoad>? {
        let a = bodies[i], b = bodies[j]
        let isBoxBox = a.shape == nil && b.shape == nil && a.radius == 0 && b.radius == 0
        let canPair = changes.paired && !a.sleeping && !b.sleeping
            && bodies[a.owner ?? i].inverseMass > 0 && bodies[b.owner ?? j].inverseMass > 0
            && (isBoxBox || ((a.shape != nil || b.shape != nil) && a.mesh == nil && b.mesh == nil))
        let canKeepFace = changes.stacked && isBoxBox
        let lookedUp = (canPair || canKeepFace) && !manifolds.isEmpty
        let prior: ArraySlice<ContactLoad> = lookedUp ? manifolds.loads(ManifoldCache.key(i, j)) : []
        let previousFace = canKeepFace ? prior.first.flatMap { ContactPatch.boxReferenceFace(of: $0.feature) } : nil
        patch.intersect(a, b, paired: canPair && !prior.isEmpty, previousFace: previousFace)
        return lookedUp ? prior : nil
    }
}

/// One range of the original pair list. Keep hits flat so a worker can reuse
/// its clipping and convex scratch without allocating an array per contact.
struct ContactBatch {
    private var patch = ContactPatch()
    fileprivate var hits = [PhysicsHit]()
    fileprivate var matches = [(index: Int, hits: Range<Int>, prior: Range<Int>?)]()

    fileprivate mutating func find(_ pairs: ArraySlice<(Int, Int)>, in inputs: ContactInputs) {
        patch.configure(inputs.changes)
        hits.removeAll(keepingCapacity: true)
        matches.removeAll(keepingCapacity: true)
        for index in pairs.indices {
            let (i, j) = pairs[index]
            let prior = inputs.intersect(i, j, into: &patch)
            guard !patch.hits.isEmpty else { continue }
            let start = hits.count
            hits.append(contentsOf: patch.hits)
            // Indices into the same, still read-only cache. Scratch must
            // not retain a slice of that cache after the solve starts.
            matches.append((index, start..<hits.count, prior?.indices))
        }
    }
}

extension PhysicsWorld {
    enum PairPass { case global, fast, calm }

    /// Use the island budget in a separate, synchronous stage. Bound the
    /// temporary hits even if a crowded slice admits millions of pairs.
    static let pairsPerWorker = 64
    static let maxPairsPerBatch = 512

    mutating func findPairContacts(duration: Double, pass: PairPass = .global, addedReport: (UInt64) -> Void = { _ in }) {
        let candidates = pass == .calm ? pairs.filter { !toi.isFast(slot($0.0)) && !toi.isFast(slot($0.1)) } : pairs
        guard !candidates.isEmpty else { return }
        let began = contactProbe.map { _ in DispatchTime.now().uptimeNanoseconds }
        let firstRow = constraints.count
        defer {
            if let began, let contactProbe {
                contactProbe.nanoseconds += DispatchTime.now().uptimeNanoseconds - began
                contactProbe.rows += constraints.count - firstRow
            }
        }
        let inputs = ContactInputs(bodies: bodies, manifolds: manifolds, changes: changes)
        contactProbe?.slices += 1
        contactProbe?.candidates += candidates.count
        let budget = min(threads, 64)
        var start = 0
        while start < candidates.count {
            let remaining = candidates.count - start
            let workers = min(budget, remaining / Self.pairsPerWorker)
            guard workers > 1 else {
                // One thread or a short tail: intersect and commit directly.
                for index in start..<candidates.count {
                    let (i, j) = candidates[index]
                    let kept = inputs.intersect(i, j, into: &patch)
                    guard !patch.hits.isEmpty else { continue }
                    acceptPair(i, j, duration: duration, hits: patch.hits[...], kept: kept, addedReport: addedReport)
                    if wake != nil { return }
                }
                return
            }

            let count = min(remaining, workers * Self.maxPairsPerBatch)
            let first = start
            while contactBatches.count < workers { contactBatches.append(ContactBatch()) }
            contactBatches.withUnsafeMutableBufferPointer { buffer in
                // Each iteration owns exactly one different element. The
                // synchronous join precedes both reduction and buffer release.
                nonisolated(unsafe) let output = buffer.baseAddress!
                DispatchQueue.concurrentPerform(iterations: workers) { worker in
                    let low = first + worker * count / workers
                    let high = first + (worker + 1) * count / workers
                    output[worker].find(candidates[low..<high], in: inputs)
                }
            }
            if let contactProbe {
                contactProbe.dispatches += 1
                contactProbe.parallelPairs += count
                contactProbe.peakWorkers = max(contactProbe.peakWorkers, workers)
                if pass == .calm { contactProbe.calmDispatches += 1 }
                if pass == .fast { contactProbe.fastDispatches += 1 }
            }
            // Ranges are contiguous, so this is exactly admission order,
            // including the first sleeper to wake and the first report of
            // a fractured collider. Each patch retains its own feature order.
            for worker in 0..<workers {
                let batch = contactBatches[worker]
                for match in batch.matches {
                    let (i, j) = candidates[match.index]
                    let kept = match.prior.map { manifolds.loads[$0] }
                    acceptPair(i, j, duration: duration, hits: batch.hits[match.hits], kept: kept, addedReport: addedReport)
                    if wake != nil { return }
                }
            }
            start += count
        }
    }

    private mutating func acceptPair(_ i: Int, _ j: Int, duration: Double, hits: ArraySlice<PhysicsHit>,
                                     kept: ArraySlice<ContactLoad>?, addedReport: (UInt64) -> Void) {
        contactProbe?.patches += 1
        contactProbe?.points += hits.count
        if (bodies[i].sleeping || bodies[j].sleeping) &&
            bodies[i].material.kind != .trigger && bodies[j].material.kind != .trigger {
            if holds, grazes(i, j, duration, hits: hits) { return }
            contactProbe?.wakes += 1
            wake = bodies[slot(bodies[i].sleeping ? i : j)].id
            return
        }
        let before = contacts.count
        register(i, j, duration: duration, hits: hits, kept: kept)
        if contacts.count > before { addedReport(pairKey(i, j)) }
    }
}
