import Foundation

/// Geometry budgets are in bytes and distances are in metres. Nil on Game
/// keeps the normal authoring/render path, including for marked entities.
public struct WorldStreaming: Codable, Equatable, Sendable {
    public var cellSize, detailDistance, range, hysteresis: Double
    public var cpuBytes, gpuBytes, maxPending: Int

    public init(cellSize: Double = 32, detailDistance: Double = 80, range: Double = 320,
                hysteresis: Double = 8, cpuBytes: Int = 128 << 20, gpuBytes: Int = 96 << 20,
                maxPending: Int = 4) {
        self.cellSize = cellSize
        self.detailDistance = detailDistance
        self.range = range
        self.hysteresis = hysteresis
        self.cpuBytes = cpuBytes
        self.gpuBytes = gpuBytes
        self.maxPending = maxPending
    }

    func validate() throws {
        guard (1...4096).contains(cellSize), (1...1e8).contains(detailDistance),
              range >= detailDistance, range <= 1e9, (0...detailDistance).contains(hysteresis),
              (4096...Int(clamping: UInt64(64) << 30)).contains(cpuBytes),
              (4096...Int(clamping: UInt64(64) << 30)).contains(gpuBytes),
              (1...32).contains(maxPending) else {
            throw SceneError.invalidSnapshot(reason: "Check world cell size, detail and visibility distances, hysteresis and geometry budgets")
        }
    }
}

public struct WorldFrame: Sendable, Equatable {
    public struct Cell: Sendable, Equatable {
        public enum State: Sendable, Equatable { case detail, proxy, loading, limited, retained }
        public let center: D3
        public let state: State
        public let objects: Int
    }

    public internal(set) var cells: [Cell] = []
    public internal(set) var eye = D3.zero
    public internal(set) var forward = V3.zero
    public internal(set) var manifestCount = 0
    public internal(set) var objects = 0
    public internal(set) var directObjects = 0
    public internal(set) var cpuBytes = 0
    public internal(set) var gpuBytes = 0
    public internal(set) var loads = 0
    public internal(set) var evictions = 0
    /// Visible requests still waiting for a worker. Never a blocking wait.
    public internal(set) var stalls = 0
    public internal(set) var limited = 0
    public internal(set) var pending = 0
    public internal(set) var draws = 0
}

public struct WorldProfile: Codable, Sendable, Equatable {
    public private(set) var loads = 0
    public private(set) var stalls = 0
    public private(set) var evictions = 0
    public private(set) var draws = 0
    public private(set) var limited = 0
    public private(set) var maxCPUBytes = 0
    public private(set) var maxGPUBytes = 0

    mutating func record(_ frame: WorldFrame) {
        loads += frame.loads
        stalls += frame.stalls
        evictions += frame.evictions
        draws += frame.draws
        limited += frame.limited
        maxCPUBytes = max(maxCPUBytes, frame.cpuBytes)
        maxGPUBytes = max(maxGPUBytes, frame.gpuBytes)
    }
}

extension Game {
    func streamedWorld(_ camera: Camera, aspect: Float?, pinned: Set<String>,
                       mask: CollectionVisibilityFilter?) -> WorldPresentation? {
        guard let policy = worldStreaming else { return nil }
        var keep = pinned
        keep.formUnion(modelingStage.meshes.keys)
        keep.formUnion(modelingStage.looks.keys)
        keep.formUnion(modelingStage.displays.keys)
        keep.formUnion(modelingStage.poses.keys)
        keep.formUnion(slides.keys)
        keep.formUnion(routes.keys)
        if let avatar { keep.insert(avatar.entity) }
        if worldPager?.pins != keep {
            worldPager = WorldPager(game: self, policy: policy, pins: keep, mask: mask)
        }
        return worldPager?.present(camera, aspect: aspect)
    }

    /// Only standalone static surfaces may be baked together. All simulation,
    /// identity-dependent shading and time-dependent bindings stay on the
    /// ordinary draw path, including the parents of attached entities.
    func streamSources(_ e: Entity, protected: Set<String>) -> [Draw]? {
        guard e.streamed == true, !protected.contains(e.id), e.parent == nil,
              e.hidden != true, e.camera == nil, !e.moves, !e.collides,
              e.poseStack == nil, e.animation == nil, e.clips == nil,
              e.fracture == nil, e.cellFracture == nil, e.fragment == nil,
              e.cloth == nil, e.garment == nil, e.deformable == nil, e.hair == nil,
              !e.isFluid, e.smokeVolume == nil, e.smokeEmitter == nil, e.particles == nil,
              e.light == nil, e.areaLight == nil, e.audio == nil, e.forceField == nil, e.reverb == nil,
              e.emission == .zero, e.emissionMap == nil, e.uv == nil,
              e.visualMaterial == nil, e.alphaCutoff == nil, e.scale.min() > 0,
              e.shapeKeys == nil, e.retarget == nil,
              // Live instances share a mesh and have their own transforms at each tick.
              assets.instanceShapes[e.mesh] == nil,
              assets.models[e.mesh]?.hasAnimationData != true, assets.dynamicGuideCount(e.mesh) == nil else { return nil }
        let id: Set<String> = [e.id]
        guard !cutscenes.values.contains(where: { $0.references(anyOf: id) }),
              !animations.values.contains(where: { $0.references(anyOf: id) }),
              !driversReference(anyOf: id),
              mission?.references(anyOf: id) != true, !triggers.values.contains(where: { $0.references(id) }),
              !deformablesReference(id), !mechanismsReference(id) else { return nil }
        // Resolve the same imported part materials as ordinary draws, but
        // leave transforms for the worker. No main-thread tilted variants.
        var local = e
        local.orientation = nil
        local.pitch = nil
        local.roll = nil
        local.yaw = 0
        let parts = draws(for: local, eye: e.position)
        guard !parts.isEmpty, parts.allSatisfy({
            let m = $0.material
            return $0.mesh.live == nil && $0.mesh.indexCount > 0 && m.kind == .standard &&
                m.shader == nil && m.emission == .zero && m.emissionMap == nil &&
                m.alphaCutoff == 0 && !m.hasPrincipledLayers
        }) else { return nil }
        return parts
    }
}
