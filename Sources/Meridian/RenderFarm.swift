import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// One job directory on a volume with coherent advisory locks and atomic
/// replacement. The immutable manifest is the lock inode. Never lock the
/// mutable state file, whose inode changes on every checkpoint.
package struct RenderFarm: Sendable {
    package enum Mode: String, Codable, Sendable { case running, paused, cancelled }
    package struct Status: Encodable, Sendable {
        package let mode: Mode
        package let completedFrames, totalFrames, completedChunks, totalChunks: Int
        package let workerLimit, framesPerChunk, leaseSeconds: Int
        package let active: [Lease]
        package let workerBytes, outputBytes, stagingBytes: Int64
        package let sampledFrames: Int
        package let etaSeconds: Double?
        package let lastError: String?
    }

    package struct Lease: Codable, Sendable, Equatable {
        package let worker: String
        let token: UUID
        package let chunk, item: Int
        let frames: Range<Int>
        package let first, last: Int
        package var expires: Date
    }

    struct Manifest: Codable, Sendable {
        let version: Int
        let jobDigest: String
        let shots: [Shot]
        let framesPerChunk, workerLimit, leaseSeconds: Int

        var totalFrames: Int { shots.reduce(0) { $0 + $1.frames.count } }
        var totalChunks: Int { shots.reduce(0) { $0 + chunks($1) } }
        func chunks(_ shot: Shot) -> Int { (shot.frames.count + framesPerChunk - 1) / framesPerChunk }

        /// Stable order is expanded job order, then ascending output number.
        func chunk(_ index: Int) throws -> (item: Int, frames: Range<Int>) {
            var offset = index
            for (i, shot) in shots.enumerated() {
                let count = chunks(shot)
                if offset < count {
                    let lower = shot.frames.lowerBound + offset * framesPerChunk
                    return (i, lower..<min(shot.frames.upperBound, lower + framesPerChunk))
                }
                offset -= count
            }
            throw RenderJobError("Invalid render chunk \(index)")
        }
    }

    private struct State: Codable, Equatable {
        let manifest: String
        var mode = Mode.running
        var leases = [Lease]()
        var completed = IndexSet()
        var lastClaim: UUID?
        var frames = 0
        var sampleSeconds = 0.0
        var samples = 0
        var lastError: String?

        func owner(_ lease: Lease, at time: Date) throws -> Int {
            guard mode == .running, let i = leases.firstIndex(where: { $0.token == lease.token }),
                  leases[i].expires > time else {
                throw RenderJobError("\(lease.worker): lease expired, released or stopped for chunk \(lease.chunk)")
            }
            return i
        }
    }

    let directory: URL
    let manifest: Manifest
    private let digest: String
    private var metadata: URL { directory.appendingPathComponent(".meridian-farm", isDirectory: true) }
    private var stateFile: URL { metadata.appendingPathComponent("state.json") }

    private static func root(_ url: URL) -> URL {
        URL(fileURLWithPath: url.path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
    }

    @discardableResult
    package static func create(in folder: URL, framesPerChunk: Int = 8, workerLimit: Int = 2, leaseSeconds: Int = 120,
                               renderer: (RenderJobPlan) throws -> FrameRenderer = { try FrameRenderer.portable($0) }) throws -> Self {
        guard (1...4096).contains(framesPerChunk), (1...128).contains(workerLimit), (3...86_400).contains(leaseSeconds) else {
            throw RenderJobError("Choose 1...4096 frames per chunk, 1...128 workers and a 3...86400 second lease")
        }
        let directory = root(folder)
        let input = try Data(contentsOf: directory.appendingPathComponent("job.json"))
        let job = try RenderJob.decode(input)
        let shots = try prepare(job, in: directory, renderer: renderer)
        let manifest = Manifest(version: 1, jobDigest: RenderDigest.of(input), shots: shots,
                                framesPerChunk: framesPerChunk, workerLimit: workerLimit, leaseSeconds: leaseSeconds)
        let data = try JSONEncoder().encode(manifest)
        let target = directory.appendingPathComponent(".meridian-farm", isDirectory: true)
        // Publish a complete directory without touching another submitter's files.
        let stage = directory.appendingPathComponent(".meridian-farm-\(UUID().uuidString)", isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: stage) }
        try data.write(to: stage.appendingPathComponent("manifest.json"), options: .withoutOverwriting)
        let state = State(manifest: RenderDigest.of(data))
        try JSONEncoder().encode(state).write(to: stage.appendingPathComponent("state.json"), options: .withoutOverwriting)
        try files.moveItem(at: stage, to: target)
        return try Self(directory: directory)
    }

    package init(directory folder: URL) throws {
        directory = Self.root(folder)
        let data = try Data(contentsOf: directory.appendingPathComponent(".meridian-farm/manifest.json"))
        manifest = try JSONDecoder().decode(Manifest.self, from: data)
        guard manifest.version == 1 else { throw RenderJobError("Incompatible shared render version") }
        digest = RenderDigest.of(data)
    }

    private func locked<T>(save: Bool = true, _ operation: (inout State) throws -> T) throws -> T {
        #if canImport(Darwin) || canImport(Glibc)
        // A regular, writable file also permits an exclusive byte-range lock
        // on shares that implement flock with server-side record locks.
        let file = try FileHandle(forUpdating: metadata.appendingPathComponent("manifest.json"))
        defer { try? file.close() }
        while flock(file.fileDescriptor, LOCK_EX) != 0 {
            if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        defer { _ = flock(file.fileDescriptor, LOCK_UN) }
        var state = try JSONDecoder().decode(State.self, from: Data(contentsOf: stateFile))
        guard state.manifest == digest else { throw RenderJobError("Shared render manifest changed. Reopen the job.") }
        let before = state
        let result = try operation(&state)
        if save && state != before { try JSONEncoder().encode(state).write(to: stateFile, options: .atomic) }
        return result
        #else
        throw RenderJobError("Shared rendering needs a volume with cross-host file locks on macOS or Linux")
        #endif
    }

    package func status() throws -> Status {
        try locked(save: false) { state in
            let now = Date()
            let active = state.leases.filter { $0.expires > now }
            let remaining = manifest.totalFrames - state.frames
            let eta: Double? = state.samples > 0 && state.mode == .running
                ? state.sampleSeconds / Double(state.samples) * Double(remaining) / Double(max(1, active.count)) : nil
            let budgets = manifest.shots.map(\.budget)
            return Status(mode: state.mode, completedFrames: state.frames, totalFrames: manifest.totalFrames,
                          completedChunks: state.completed.count, totalChunks: manifest.totalChunks,
                          workerLimit: manifest.workerLimit, framesPerChunk: manifest.framesPerChunk, leaseSeconds: manifest.leaseSeconds,
                          active: active, workerBytes: budgets.map(\.workerBytes).max() ?? 0,
                          outputBytes: budgets.reduce(0) { $0 + $1.outputBytes },
                          stagingBytes: (budgets.map(\.stageBytes).max() ?? 0) * Int64(manifest.workerLimit),
                          sampledFrames: state.samples, etaSeconds: eta, lastError: state.lastError)
        }
    }

    /// Expiration is checked under the same lock as claim and publication.
    /// A worker name is for display. Only a fresh, unique token grants a write.
    func claim(worker: String, at date: Date? = nil) throws -> Lease? {
        guard !worker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, worker.utf8.count <= 128 else {
            throw RenderJobError("Supply a worker name of 1...128 bytes")
        }
        guard try RenderDigest.file(directory.appendingPathComponent("job.json")) == manifest.jobDigest else {
            throw RenderJobError("job.json changed after submission. Restore the original file or submit a new directory.")
        }
        return try locked { state in
            let now = date ?? Date()
            state.leases.removeAll { $0.expires <= now }
            guard state.mode == .running else { return nil }
            guard !state.leases.contains(where: { $0.worker == worker }) else {
                throw RenderJobError("Worker \(worker) already has an active claim")
            }
            guard state.leases.count < manifest.workerLimit else { return nil }
            var busy = state.completed
            for lease in state.leases { busy.insert(lease.chunk) }
            var index = 0
            for range in busy.rangeView {
                if range.lowerBound > index { break }
                index = range.upperBound
            }
            guard index < manifest.totalChunks else { return nil }
            let (item, frames) = try manifest.chunk(index)
            let first = manifest.shots[item].item.firstFrame ?? 1
            let lease = Lease(worker: worker, token: UUID(), chunk: index, item: item, frames: frames,
                              first: first + frames.lowerBound, last: first + frames.upperBound - 1,
                              expires: now.addingTimeInterval(Double(manifest.leaseSeconds)))
            state.leases.append(lease)
            state.lastClaim = lease.token
            return lease
        }
    }

    func heartbeat(_ lease: Lease, at date: Date? = nil) throws {
        try locked { state in
            let now = date ?? Date()
            let i = try state.owner(lease, at: now)
            state.leases[i].expires = now.addingTimeInterval(Double(manifest.leaseSeconds))
        }
    }

    func publish(_ lease: Lease, frame: Int, _ install: () throws -> Void) throws {
        try locked(save: false) { state in
            let i = try state.owner(lease, at: Date())
            guard state.leases[i].frames.contains(frame) else { throw RenderJobError("Frame is outside this lease") }
            try Task.checkCancellation()
            try install()
        }
    }

    func finish(_ lease: Lease, report: RenderItemReport) throws {
        try locked { state in
            let i = try state.owner(lease, at: Date())
            guard report.frames == lease.frames.count, report.written + report.skipped == report.frames else {
                throw RenderJobError("Incomplete chunk \(lease.chunk)")
            }
            state.leases.remove(at: i)
            state.completed.insert(lease.chunk)
            state.frames += report.frames
            if report.written > 0 {
                state.samples += report.written
                state.sampleSeconds += report.seconds
            }
            state.lastError = nil
        }
    }

    func release(_ lease: Lease, error: String? = nil) throws {
        try locked { state in
            guard let i = state.leases.firstIndex(where: { $0.token == lease.token }) else { return }
            state.leases.remove(at: i)
            if let error { state.lastError = "\(lease.worker) · chunk \(lease.chunk): \(error)" }
        }
    }

    package func setMode(_ mode: Mode) throws {
        try locked { state in
            guard state.mode != .cancelled else { throw RenderJobError("Cancelled shared render is closed") }
            state.mode = mode
            if mode != .running { state.leases.removeAll() }
        }
    }

    /// An explicit, offline audit. Missing and truncated owned frames reopen
    /// their chunks. Unknown content and foreign receipts fail closed.
    package func verify() throws {
        let generation = try locked { state in
            guard !state.leases.contains(where: { $0.expires > Date() }) else {
                throw RenderJobError("Pause before verifying an active shared render")
            }
            state.leases.removeAll()
            return state.lastClaim
        }
        // The audit can scan terabytes. Keep status and controls available,
        // and discard the result if any worker has claimed work meanwhile.
        var completed = IndexSet(), frames = 0
        var problem: (any Error)?
        let count = manifest.totalChunks
        for index in 0..<count {
            try Task.checkCancellation()
            do {
                let (item, range) = try manifest.chunk(index)
                let shot = manifest.shots[item]
                let plan = try shot.item.plan()
                try Self.validateOutput(plan, in: directory)
                let store = RenderFrameStore(plan, base: directory, key: shot.key)
                var complete = true
                for frame in range {
                    if try !store.verified(frame) { complete = false }
                }
                if complete {
                    completed.insert(index)
                    frames += range.count
                }
            } catch {
                problem = error
                break
            }
        }
        try locked { state in
            guard state.lastClaim == generation else {
                throw RenderJobError("A worker started during verification. Pause and verify again.")
            }
            state.completed = completed
            state.frames = frames
            state.lastError = problem?.localizedDescription
            if problem != nil && state.mode == .running { state.mode = .paused }
        }
        if let problem { throw problem }
    }
}
