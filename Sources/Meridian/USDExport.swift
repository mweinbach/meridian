import Foundation

public struct USDExportOptions: Sendable, Equatable {
    /// Entity subtree to export; nil exports every entity.
    public var root: String?
    /// Simulated ticks after the current state. A sequence defaults to its full length.
    public var ticks: Int?
    /// Play this cutscene from its first tick on the private copy.
    public var sequence: String?
    /// Ticks between samples. Time codes stay in 60 Hz ticks from the first sample.
    public var stride = 1
    /// Time-sample the points of skinned, cloth, hair, liquid and fractured geometry.
    public var deforming = false
    public var camera = true
    public var lights = true
    /// Image aspect used for the camera apertures.
    public var aspect: Float = 16.0 / 9.0
    /// A shot of `sequence`: its range, camera and look, pinned throughout.
    public var shot: String?
    /// A world-clock loop, sampled over one cycle that closes on its first sample.
    public var loop: String?
    /// Tick range `start..<end` on the sequence, shot or loop clock, or in
    /// ticks after the current state. Overrides a shot's own range, for handles.
    public var start: Int?
    public var end: Int?
    /// Sample at this many frames per second on the clock's frame grid
    /// (frame f at tick f·60/fps) and write time codes in frames.
    public var frameRate: Int?
    /// Error bound for dropping samples, relative to each value above 1.
    /// Giving it or any range option samples every channel: animated lights,
    /// material inputs, sun and sky, with held segments kept stepped.
    public var tolerance: Double?
    /// Camera entities become `UsdGeomCamera` prims, and every camera uses
    /// focal length and apertures in tenths of a stage unit, as USD defines them.
    public var cameras = false
    /// Rigged models become `UsdSkel` skeletons, skinned meshes and blend shapes,
    /// with their posed joints sampled into a `SkelAnimation`.
    public var skeletons = false
    /// Polygon-modelled shapes keep their n-gon faces and creases.
    public var polygons = false
    /// With `polygons`, a stack ending in subdivision exports its cage with
    /// `subdivisionScheme = "catmullClark"` instead of the refined faces.
    public var subdivision = false
    /// A part whose box projection blends is unwrapped and its maps baked as
    /// the renderers blend them, since USD can only carry coordinates. Off,
    /// the part keeps its charted coordinates and their lines. Parts whose
    /// points are time-sampled keep them either way.
    public var bakeBlend = true
    /// Active `SmokeVolume` entities export as `UsdVol` `Volume` prims referencing
    /// companion OpenVDB `.vdb` files placed beside the `.usda` or inside the `.usdz`.
    public var exportVolumes = true

    public static let defaultTolerance = 1e-6

    public init(root: String? = nil, ticks: Int? = nil, sequence: String? = nil, stride: Int = 1,
                deforming: Bool = false, camera: Bool = true, lights: Bool = true, aspect: Float = 16.0 / 9.0) {
        self.root = root
        self.ticks = ticks
        self.sequence = sequence
        self.stride = stride
        self.deforming = deforming
        self.camera = camera
        self.lights = lights
        self.aspect = aspect
    }

    public static let maximumTicks = 216_000
}

/// A root `.usda` layer plus the files it references by relative path.
public struct USDPackage: Sendable {
    public let layer: String
    public let files: [(path: String, data: Data)]
    public let samples: Int

    /// Write `name.usda` and its texture folder, or a single `.usdz` archive.
    public func write(to url: URL) throws {
        let fm = FileManager.default
        switch url.pathExtension.lowercased() {
        case "usdz":
            let base = url.deletingPathExtension().lastPathComponent
            let entries = [(name: USDNames.identifier(base) + ".usda", data: Data(layer.utf8))] + files.map { ($0.path, $0.data) }
            try USDZip.archive(entries).write(to: url, options: .atomic)
        case "usda":
            let folder = url.deletingLastPathComponent()
            for (path, data) in files {
                let target = folder.appendingPathComponent(path)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target, options: .atomic)
            }
            try Data(layer.utf8).write(to: url, options: .atomic)
        default: throw ModelingError("Export to .usda or .usdz")
        }
    }
}

extension Game {
    /// Simulate on a fork and write the transform hierarchy, meshes, materials,
    /// camera and lights. The caller's scene, clock and caches are never touched.
    public func exportUSD(_ options: USDExportOptions = USDExportOptions(), textureFolder: String = "textures") throws -> USDPackage {
        let plan = try options.plan(for: self)
        if let root = options.root, entities[root] == nil { throw ModelingError("No entity named \(root)") }
        let copy = try fork()
        if let name = plan.sequence {
            try copy.playCutscene(name)
            if let shot = plan.shot { try copy.pinShot(shot) }
        }
        var stage = USDStageWriter(options: options, textureFolder: textureFolder, game: copy)
        var at = 0
        for (tick, code) in zip(plan.ticks, plan.codes) {
            if tick > at { copy.step(ticks: tick - at) }
            at = tick
            try stage.capture(copy, time: code)
        }
        return try stage.finish(plan: plan)
    }

    /// Entities in parent-before-child order with siblings sorted by ID.
    func exportOrder(root: String?) -> [String] {
        if let root { return entities[root] == nil ? [] : subtree(root) }
        var children: [String: [String]] = [:], roots: [String] = []
        for (id, e) in entities {
            if let parent = e.parent, entities[parent] != nil { children[parent, default: []].append(id) } else { roots.append(id) }
        }
        var order = roots.sorted(), i = 0
        while i < order.count {
            order.append(contentsOf: (children[order[i]] ?? []).sorted())
            i += 1
        }
        return order
    }
}
