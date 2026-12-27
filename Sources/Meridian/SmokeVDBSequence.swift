import Foundation

/// Tick numbers are relative to the source start. Matrices use OpenVDB's
/// row-vector convention, including the half-cell offset in the last row.
public struct SmokeVDBManifest: Codable, Equatable, Sendable {
    public struct Frame: Codable, Equatable, Sendable {
        public let tick: Int
        public let file: String
        public let voxelToWorld: [Double]
        public let resolution: [Int]
        public let activeVoxels, leafNodes, bytes: Int
    }

    public let version: Int
    public let entity: String
    public let source: SimulationCacheSource
    public let cacheKey: String?
    public let ticksPerSecond: Int
    public let firstTick, lastTick, every: Int
    public let grids: [String]
    public let frames: [Frame]
}

extension Game {
    /// Stream a checked bake, or simulate an authored sequence once on a fork.
    /// Publish the folder only after all selected frames and the manifest exist.
    @discardableResult
    public func exportSmokeVDBSequence(
        entity id: String, to directory: URL, firstTick: Int, lastTick: Int, every: Int = 1,
        cache: URL? = nil, sequence: String? = nil
    ) throws -> SmokeVDBManifest {
        guard firstTick >= 0, lastTick >= firstTick, lastTick <= 216_000, (1...216_000).contains(every) else {
            throw SimulationCacheError.range("Expected 0 <= firstTick <= lastTick <= 216000 and every in 1...216000")
        }
        guard entities[id]?.smokeVolume != nil else {
            throw SceneError.invalidEntity(id, reason: "does not have a smokeVolume")
        }
        let fm = FileManager.default
        guard directory.isFileURL, !fm.fileExists(atPath: directory.path) else {
            throw SimulationCacheError.invalid("Choose a new local directory for the OpenVDB sequence")
        }
        let source: SimulationCacheSource
        let player: SimulationCachePlayer?
        let simulation: Game
        if let cache {
            let reader = try SimulationCachePlayer(url: cache, scene: self)
            guard sequence == nil || sequence == reader.manifest.source.sequence else {
                throw SimulationCacheError.invalid("The requested sequence does not match the bake")
            }
            guard lastTick < reader.frames else {
                throw SimulationCacheError.range("The bake contains ticks 0...\(reader.frames - 1)")
            }
            player = reader
            source = reader.manifest.source
            simulation = reader.game
        } else {
            guard let sequence, let shot = cutscenes[sequence] else {
                throw SimulationCacheError.invalid("Specify a simulation cache or an existing sequence")
            }
            guard lastTick <= shot.duration else {
                throw SimulationCacheError.range("The sequence ends at tick \(shot.duration)")
            }
            player = nil
            source = SimulationCacheSource(sequence: sequence)
            simulation = try cacheStart(source)
        }

        let stage = directory.deletingLastPathComponent().appendingPathComponent(".vdb-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }
        var frames: [SmokeVDBManifest.Frame] = []
        var tick = 0
        for target in stride(from: firstTick, through: lastTick, by: every) {
            try Task.checkCancellation()
            if let player {
                try player.seek(target)
            } else {
                while tick < target {
                    try Task.checkCancellation()
                    simulation.step()
                    tick += 1
                }
            }
            // Always provide the same channels, including before ignition and
            // after extinction. A zero field is a valid zero-leaf VDB tree.
            let (encoded, resolution) = try simulation.encodeSmokeVDB(entity: id, localSpace: false, includeFuel: true)
            let file = String(format: "smoke.%06d.vdb", target)
            try encoded.data.write(to: stage.appendingPathComponent(file))
            frames.append(.init(tick: target, file: file, voxelToWorld: encoded.affineMatrix, resolution: resolution,
                                activeVoxels: encoded.activeVoxels, leafNodes: encoded.leafNodes, bytes: encoded.data.count))
        }
        let manifest = SmokeVDBManifest(version: 1, entity: id, source: source, cacheKey: player?.manifest.key,
                                        ticksPerSecond: 60, firstTick: firstTick, lastTick: lastTick, every: every,
                                        grids: ["density", "temperature", "fuel"], frames: frames)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(manifest).write(to: stage.appendingPathComponent("manifest.json"))
        try Task.checkCancellation()
        try fm.moveItem(at: stage, to: directory)
        return manifest
    }
}
