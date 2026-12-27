import Foundation

/// Recover the finest surface of a saved hierarchy over a different base.
public struct MultiresRecoveryOptions: Sendable, Equatable {
    public var levels = 1
    /// Metres in the sculpt's local space. Nil uses 8% of the saved surface diagonal.
    public var maxDistance: Float?
    public var normalAngle: Float = 80 * .pi / 180
    public var preserveBoundary = true
    public var preserveFeatures = true
    /// Also crease cage edges whose dihedral exceeds this angle in radians.
    public var featureAngle: Float?
    public var transferMasks = true
    public var transferGroups = true
    public var transferPaint = true
    public var maxMissFraction: Float = 0.25
    /// Admission limit for the estimated additional working set, including preview.
    public var memoryBytes = 1 << 30

    public init() {}

    func validate() throws {
        guard (1...MultiresSculpt.maximumLevel).contains(levels) else {
            throw ModelingError("Recovery needs 1...\(MultiresSculpt.maximumLevel) subdivision levels")
        }
        try projection.validate()
        if let angle = featureAngle, !preserveFeatures || !angle.isFinite || angle <= 0 || angle > .pi {
            throw ModelingError("featureAngle needs feature preservation and an angle above 0 and at most π radians")
        }
        guard (0...1).contains(maxMissFraction), memoryBytes > 0, memoryBytes <= 2 << 30 else {
            throw ModelingError("Use a missed fraction in 0...1 and a recovery budget above 0 and at most 2 GiB")
        }
    }

    var projection: MultiresReprojectOptions {
        MultiresReprojectOptions(maxDistance: maxDistance, normalAngle: normalAngle)
    }

    func checkBudget(_ bytes: Int) throws {
        guard bytes <= memoryBytes else {
            throw ModelingError("Detail recovery needs an estimated \(bytes) bytes, over the \(memoryBytes) byte budget. Use a lighter cage or fewer levels.")
        }
    }
}

public struct MultiresRecoveryReport: Sendable, Encodable, Equatable {
    public let sourceLevel, levels, estimatedBytes: Int
    public let projected, missed, clamped: Int
    /// Finest-level vertex to checkpoint triangles, in metres.
    public let meanError, maxError: Float
    /// The reverse direction catches details too small for the new mesh to represent.
    public let sourceSamples, sourceMissed: Int
    public let sourceMeanError, sourceMaxError: Float
    /// Deterministic, bounded subset of misses in object space. The preview mask covers every miss.
    public let missedPoints: [V3]
    public let unmatchedMasks, unmatchedGroups: Int
    public let transferredUVs, transferredParts, rejectedPaint: Bool
    public let canApply: Bool
}

/// A detached preview. The optional diagnostic mask never enters the hierarchy or its undo state.
public struct MultiresRecovery: Sendable {
    public let multires: MultiresSculpt
    public let report: MultiresRecoveryReport
    fileprivate let misses: SculptPages<Float>
    fileprivate var origin: (name: String, plain: String, checkpoint: String, saved: String, shape: String?, cage: PolyMesh)?

    public func preview(showMisses: Bool = true) throws -> Sculpt {
        var surface = try multires.sculpt()
        guard showMisses else { return surface }
        // Start with the unpainted positions already in the geometry cache.
        // Only miss pages need a private copy, even if the real mask is dense.
        var marked = try multires.evaluatePositions(at: multires.maxLevel)
        for p in misses.pages.indices where misses.pages[p] !== MultiresSculpt.zeroMaskPage {
            marked.own(p)
            let range = misses.range(p)
            for v in range { marked.table[p][v - range.lowerBound].w = misses[v] }
        }
        surface.vertices = marked
        surface.base = marked
        surface.digests = SculptDigests()
        return surface
    }

    public func validateForApply() throws {
        guard report.canApply else {
            throw ModelingError("Recovery missed \(report.missed) of \(report.projected + report.missed) rebuilt vertices and \(report.sourceMissed) of \(report.sourceSamples) saved samples. Check cage placement, winding and reach, or adjust the allowed miss fraction.")
        }
    }
}

extension Game {
    public func multiresRecoveryCheckpoints(_ name: String) -> [String] {
        sculptCheckpointNames(name).filter { label in
            guard let saved = assets.sculptCheckpoints[name]?[label] else { return false }
            return MultiresSculpt.isMultiresFile(saved.surface)
        }
    }

    /// Publish exactly the inspected result, refusing a stale view of the input.
    public func applyMultiresRecovery(_ recovery: MultiresRecovery, named name: String) throws {
        try recovery.validateForApply()
        guard let input = recovery.origin, input.name == name, multires(name) == nil,
              sculpt(name)?.key == input.plain,
              let saved = assets.sculptCheckpoints[name]?[input.checkpoint],
              MultiresSculpt.fileKey(saved.surface) == input.saved else {
            throw ModelingError("The sculpt or checkpoint changed. Preview detail recovery again.")
        }
        if let shape = input.shape, try shapePolygons(shape) != input.cage {
            throw ModelingError("The cage changed. Preview detail recovery again.")
        }
        try setMultires(recovery.multires, named: name)
    }

    /// Decode just this hierarchy, without building a second snapshot of its active level.
    /// The artist's topology edit is the new cage unless they picked an explicit shape.
    public func previewMultiresRecovery(_ name: String, checkpoint: String, shape: String? = nil,
                                        options: MultiresRecoveryOptions = .init()) throws -> MultiresRecovery {
        try options.validate()
        guard let edited = sculpt(name), multires(name) == nil else {
            throw ModelingError("Recover detail on the plain sculpt left by a topology edit")
        }
        guard let saved = assets.sculptCheckpoints[name]?[checkpoint],
              MultiresSculpt.isMultiresFile(saved.surface) else {
            throw ModelingError("Choose a saved multires checkpoint on \(name) to recover detail")
        }
        try options.checkBudget(saved.surface.count)
        let cage: PolyMesh
        if let shape {
            cage = try sculptSourcePolygons(.shape(shape))
        } else {
            guard !edited.isDynamicTopology else {
                throw ModelingError("Disable dynamic topology or choose a fixed polygon shape as the recovery cage")
            }
            try options.checkBudget(saved.surface.count + edited.vertexCount * 128 + edited.faceCount * 320)
            cage = try edited.polyMesh()
        }
        let baseBytes = try MultiresSculpt.recoveryBytes(cage: cage, options: options) + saved.surface.count
        try options.checkBudget(baseBytes)
        let original = try MultiresSculpt(file: saved.surface) { counts in
            try options.checkBudget(baseBytes + Self.recoverySourceBytes(counts))
        }
        var candidate = try original.recoverDetail(onto: cage, options: options, checkpointBytes: saved.surface.count)
        candidate.origin = (name, edited.key, checkpoint, original.key, shape, cage)
        return candidate
    }

    /// Surface BVH, triangle/face mapping, normals, decoded offsets and subdivision tables.
    static func recoverySourceBytes(_ levels: [MultiresCounts]) -> Int {
        levels.reduce(0) { $0 + $1.vertices * 240 + $1.triangles * 160 }
    }
}

extension MultiresSculpt {
    /// Count before constructing topology. Include parent grids, topology and projected
    /// pages, clamping scratch, attribute lookup, the active Sculpt and the preview.
    static func recoveryBytes(cage: PolyMesh, options: MultiresRecoveryOptions) throws -> Int {
        let counts = try MultiresHierarchy.predictCounts(cage: cage, upTo: options.levels)
        return counts.reduce(0) { $0 + $1.vertices * 320 + $1.sculptFaces * 160 }
    }

    public func recoverDetail(onto cage: PolyMesh, options: MultiresRecoveryOptions = .init()) throws -> MultiresRecovery {
        try recoverDetail(onto: cage, options: options, checkpointBytes: 0)
    }

    fileprivate func recoverDetail(onto cage: PolyMesh, options: MultiresRecoveryOptions,
                                   checkpointBytes: Int) throws -> MultiresRecovery {
        try options.validate()
        let estimated = try Self.recoveryBytes(cage: cage, options: options) + checkpointBytes
            + Game.recoverySourceBytes(Array(hierarchy.counts.prefix(maxLevel + 1)))
        try options.checkBudget(estimated)
        try cage.validateRecoveryCage()
        let source = try sculpt(at: maxLevel)
        guard source.faceCount > 0, source.triangleCount > 0 else { throw ModelingError("The detail source has no faces") }
        let bounds = source.bounds
        let reach = options.maxDistance ?? max(1e-6, length(bounds.high - bounds.low) * 0.08)
        let prepared = try cage.preparingRecovery(from: source, original: self.cage, reach: reach, options: options)
        var rebuilt = try MultiresSculpt(cage: prepared.mesh, levels: options.levels)
        let target = MultiresReprojectTarget(sculpt: source, smoothPatches: false)
        var matches: SculptArray<UInt8>?
        let projection = try rebuilt.reproject(target: target, options: options.projection, recovery: options) {
            matches = $0
        }
        guard let matches else { throw ModelingError("No recovery level was projected") }
        let layers = try rebuilt.recoverLayers(from: source, target: target, matches: matches, reach: reach, options: options)
        rebuilt = rebuilt.trimmedForStorage()
        let surface = try rebuilt.sculpt()
        let stride = max(1, (source.vertexCount + 8191) / 8192)
        var samples = 0, sourceMissed = 0, sum = 0.0, peak: Float = 0
        for v in Swift.stride(from: 0, to: source.vertexCount, by: stride) {
            guard let hit = surface.closest(to: source.position(v)), hit.distance.isFinite else {
                throw ModelingError("The rebuilt surface has no measurable extent")
            }
            samples += 1
            if hit.distance > reach { sourceMissed += 1 }
            sum += Double(hit.distance)
            peak = max(peak, hit.distance)
        }
        var misses = SculptPages<Float>(count: surface.vertexCount, shared: Self.zeroMaskPage)
        var examples: [V3] = []
        for v in 0..<surface.vertexCount where matches[v] != 1 {
            misses[v] = 1
            if examples.count < 64 { examples.append(surface.position(v)) }
        }
        let allowed = Float(projection.missed) <= options.maxMissFraction * Float(surface.vertexCount)
            && Float(sourceMissed) <= options.maxMissFraction * Float(samples)
        let report = MultiresRecoveryReport(
            sourceLevel: maxLevel, levels: options.levels, estimatedBytes: estimated,
            projected: projection.projected, missed: projection.missed, clamped: projection.clamped,
            meanError: projection.meanError, maxError: projection.maxError,
            sourceSamples: samples, sourceMissed: sourceMissed, sourceMeanError: Float(sum / Double(samples)), sourceMaxError: peak,
            missedPoints: examples, unmatchedMasks: layers.vertices, unmatchedGroups: layers.faces,
            transferredUVs: prepared.uvs, transferredParts: prepared.parts, rejectedPaint: prepared.rejected,
            canApply: projection.projected > 0 && allowed)
        return MultiresRecovery(multires: rebuilt, report: report, misses: misses)
    }
}
